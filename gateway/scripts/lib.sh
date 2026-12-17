#!/bin/bash
# Общие функции скриптов. Подключается через `source scripts/lib.sh`.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
COMPOSE=(docker compose)

say()  { echo "== $*"; }
warn() { echo "ВНИМАНИЕ: $*" >&2; }
fail() { echo "ОШИБКА: $*" >&2; exit 1; }

# env_get КЛЮЧ — значение из .env (последнее), без кавычек и без хвостового комментария « # …» (как делает Docker Compose)
env_get() { grep -E "^$1=" .env 2>/dev/null | tail -1 | cut -d= -f2- | sed -E -e '/^"/!s/[[:space:]]+#.*$//' -e 's/[[:space:]]+$//' -e 's/^"//' -e 's/"$//' || true; }

# env_set КЛЮЧ ЗНАЧЕНИЕ — заменить или дописать строку в .env (значение не должно содержать | и переводов строк)
env_set() {
    local key="$1" val="$2"
    case "$val" in *'|'*|*$'\n'*) fail "недопустимое значение для $key" ;; esac
    if grep -qE "^$key=" .env 2>/dev/null; then
        sed -i.bak "s|^$key=.*|$key=$val|" .env && rm -f .env.bak
    else
        printf '%s=%s\n' "$key" "$val" >> .env
    fi
}

# env_unset КЛЮЧ — убрать строку из .env
env_unset() { sed -i.bak "/^$1=/d" .env && rm -f .env.bak; }

# Запрашивает ключ только при настроенных нодах; скрытый ввод не попадает в историю команд.
ensure_vllm_key() {
    local nodes key
    nodes="$(env_get GPU_NODES)$(env_get FORM13_NODES)"
    [ -n "${nodes//[[:space:],]/}" ] || return 0
    key="$(env_get VLLM_API_KEY)"
    if [ -n "$key" ] && [ "$key" != "CHANGE_ME" ] && [ "$key" != "GENERATE" ]; then return 0; fi
    [ -t 0 ] || fail "задайте VLLM_API_KEY в защищённом gateway/.env или запустите команду в интерактивном терминале"
    read -r -s -p "VLLM_API_KEY из защищённого хранилища (ввод скрыт): " key
    printf '\n'
    [ -n "$key" ] || fail "VLLM_API_KEY не задан"
    env_set VLLM_API_KEY "$key"
}

data_dir() {
    local d; d="$(env_get DATA_DIR)"; d="${d:-./data}"
    case "$d" in /*) echo "$d" ;; *) echo "$ROOT/${d#./}" ;; esac
}

# wait_healthy СЛУЖБА СЕКУНДЫ — ждать, пока compose-служба станет healthy
wait_healthy() {
    local svc="$1" timeout="${2:-300}" id state end
    end=$(( $(date +%s) + timeout ))
    while :; do
        id="$("${COMPOSE[@]}" ps -q "$svc" 2>/dev/null || true)"
        state="none"
        [ -n "$id" ] && state="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$id" 2>/dev/null || echo none)"
        [ "$state" = "healthy" ] && return 0
        if [ "$state" = "exited" ] || [ "$state" = "dead" ]; then
            echo "Служба $svc остановилась. Журнал:" >&2
            "${COMPOSE[@]}" logs --tail 60 "$svc" >&2 || true
            return 1
        fi
        if [ "$(date +%s)" -ge "$end" ]; then
            echo "Служба $svc не стала готовой за $timeout с (состояние: $state). Журнал:" >&2
            "${COMPOSE[@]}" logs --tail 60 "$svc" >&2 || true
            return 1
        fi
        sleep 5
    done
}

# api_base — адрес API LiteLLM с самого сервера (через nginx, по loopback)
api_base() { echo "http://127.0.0.1:$(env_get API_PORT)"; }
chat_base() { echo "http://127.0.0.1:$(env_get CHAT_PORT)"; }

# json_get 'выражение python над d' — читает JSON со stdin
json_get() { python3 -c "import sys,json; d=json.load(sys.stdin); print($1)"; }

# litellm_call МЕТОД ПУТЬ [ТЕЛО_JSON] — вызов админского API LiteLLM мастер-ключом изнутри контейнера
# (не зависит от nginx). Печатает тело ответа; код возврата ≠ 0 при HTTP ≥ 400.
litellm_call() {
    "${COMPOSE[@]}" exec -T -e M="$1" -e P="$2" -e B="${3:-}" -e K="$(env_get LITELLM_MASTER_KEY)" litellm python3 -c '
import os, sys, urllib.request, urllib.error
body = os.environ.get("B") or None
req = urllib.request.Request("http://127.0.0.1:4000" + os.environ["P"], data=body.encode() if body else None,
                             method=os.environ["M"], headers={"Authorization": "Bearer " + os.environ["K"], "Content-Type": "application/json"})
try:
    print(urllib.request.urlopen(req, timeout=60).read().decode())
except urllib.error.HTTPError as e:
    print(e.read().decode()); sys.exit(1)
'
}

# chat_token — токен администратора веб-чата (для API чата); пусто, если войти не удалось
chat_token() {
    python3 -c 'import json,sys; print(json.dumps({"email": sys.argv[1], "password": sys.argv[2]}))' "$(env_get WEBUI_ADMIN_EMAIL)" "$(env_get WEBUI_ADMIN_PASSWORD)" \
        | curl -sk -m 30 "$(chat_base)/api/v1/auths/signin" -H 'Content-Type: application/json' -d @- | json_get "d.get('token','')" 2>/dev/null || true
}

public_url() {
    local port_name=CHAT_PORT tls_port=HTTPS_PORT default=443
    if [ "$1" = api ]; then port_name=API_PORT; tls_port=HTTPS_API_PORT; default=8443; fi
    if [ "$1" = ui ]; then port_name=API_PORT; tls_port=HTTPS_UI_PORT; default=9443; fi
    if [ "$(env_get TLS_ENABLED)" = true ]; then
        local port
        port="$(env_get "$tls_port")"
        echo "https://$(env_get PUBLIC_HOST):${port:-$default}"
    else
        echo "http://127.0.0.1:$(env_get "$port_name")"
    fi
}

ensure_proxy_base_url() {
    local current desired
    current="$(env_get PROXY_BASE_URL)"
    desired="$(public_url ui)"
    case "$current" in
        ""|http://127.0.0.1:8080) env_set PROXY_BASE_URL "$desired" ;;
    esac
}

assert_local_images() {
    local image missing=0
    while IFS= read -r image; do
        [ -n "$image" ] || continue
        if docker image inspect "$image" >/dev/null 2>&1; then
            say "локальный образ: $image"
        else
            echo "ОШИБКА: нет локального образа $image" >&2
            missing=1
        fi
    done < <("${COMPOSE[@]}" config --images | sort -u)
    [ "$missing" -eq 0 ] || fail "в офлайн-режиме все образы должны быть загружены заранее"
}

prepare_chat_data() {
    # Ограничиваем одноразовую миграцию выделенной папкой данных, без сети и секретов.
    local dir image
    dir="$(data_dir)/openwebui"
    image="$(env_get OPENWEBUI_CUSTOM_IMAGE)"
    image="${image:-llm-platform/open-webui:pdf}"
    [ -d "$dir" ] && [ ! -L "$dir" ] || fail "проверьте каталог данных чата"
    docker run --rm --network none --user 0:0 --entrypoint chown \
        -v "$dir:/chat-data" "$image" -Rh 10001:10001 /chat-data
}
