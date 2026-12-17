#!/bin/bash
# Обновление шлюза: копии баз и .env → новые образы → запуск → сквозная проверка.
# GPU-ноды этот скрипт не меняет; их обновляют отдельно на каждой ноде.
# Переменные: OFFLINE_INSTALL=1, PLAN_ONLY=1, ALLOW_DIRTY=1, MIN_FREE_GB=30, SETTLE_SECONDS=45.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source scripts/lib.sh

HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-300}"
SETTLE_SECONDS="${SETTLE_SECONDS:-45}"
MIN_FREE_GB="${MIN_FREE_GB:-30}"
stamp="$(date +%Y%m%d-%H%M%S)"

[ -f .env ] || fail "нет .env — первая установка: bash install.sh"
DD="$(data_dir)"
[ -d "$DD/pg" ] || fail "нет $DD/pg: это первая установка, запустите bash install.sh"
"${COMPOSE[@]}" config -q || fail "docker-compose.yml или .env не проходят проверку"
CHAT_IMAGE="${PREVIOUS_CHAT_IMAGE:-$(env_get OPENWEBUI_CUSTOM_IMAGE)}"
CHAT_IMAGE="${CHAT_IMAGE:-llm-platform/open-webui:pdf}"

rollback_help() {
    cat >&2 <<MSG
Откат:
  1. cp $DD/backups/pre-$stamp.env .env
  2. docker tag llm-platform/open-webui:pre-$stamp $CHAT_IMAGE
  3. bash scripts/render-litellm-config.sh && docker compose up -d --remove-orphans --no-build
  4. Если база повреждена миграцией:
     docker compose exec -T postgres pg_restore -U llm -d litellm --clean --if-exists < $DD/backups/pre-$stamp-litellm.dump
     docker compose exec -T postgres pg_restore -U llm -d openwebui --clean --if-exists < $DD/backups/pre-$stamp-openwebui.dump
MSG
}

if [ "${PLAN_ONLY:-0}" = "1" ]; then
    echo "== предварительная проверка Compose с текущим .env"
    if [ "${OFFLINE_INSTALL:-0}" = "1" ]; then
        assert_local_images
    else
        "${COMPOSE[@]}" --dry-run pull --ignore-buildable
    fi
    "${COMPOSE[@]}" --dry-run up -d
    exit 0
fi

if git rev-parse --git-dir >/dev/null 2>&1; then
    echo "== версия проекта: $(git log -1 --format='%h %s' 2>/dev/null)"
    if [ -n "$(git status --porcelain --untracked-files=no -- . 2>/dev/null)" ] && [ "${ALLOW_DIRTY:-0}" != "1" ]; then
        git status --short --untracked-files=no -- . >&2
        fail "в каталоге шлюза есть правки поверх коммита. Верните их или ALLOW_DIRTY=1"
    fi
fi

cp "${PREVIOUS_ENV_FILE:-.env}" "$DD/backups/pre-$stamp.env" 2>/dev/null || { mkdir -p "$DD/backups"; cp "${PREVIOUS_ENV_FILE:-.env}" "$DD/backups/pre-$stamp.env"; }
chmod 600 "$DD/backups/pre-$stamp.env"
env_changes=()
while IFS= read -r line; do
    case "$line" in ''|\#*|*=) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    val="$(printf '%s' "$val" | sed -E -e 's/[[:space:]]+#.*$//' -e 's/[[:space:]]+$//')"
    [[ "$key" =~ ^[A-Z0-9_]+$ ]] || continue
    cur="$(env_get "$key")"
    if ! grep -qE "^$key=" .env; then
        [ "$val" = "GENERATE" ] && continue
        env_changes+=("добавлено $key=$val")
        env_set "$key" "$val"
    elif [[ "$key" == *_IMAGE ]] && [ "$cur" != "$val" ] && [ "${OFFLINE_INSTALL:-0}" != "1" ]; then
        env_changes+=("$key: $cur → $val")
        env_set "$key" "$val"
    fi
done < .env.example
for key in $(grep -E '^[A-Z0-9_]+=GENERATE$' .env.example | cut -d= -f1); do
    if ! grep -qE "^$key=" .env; then
        case "$key" in *MASTER_KEY|OPENWEBUI_LITELLM_KEY) env_set "$key" "sk-$(openssl rand -hex 24)" ;; *) env_set "$key" "$(openssl rand -hex 24)" ;; esac
        env_changes+=("создан секрет $key")
    fi
done

if [ "${#env_changes[@]}" -eq 0 ]; then echo "== настройки .env: без изменений"; else printf '== %s\n' "${env_changes[@]}"; fi
ensure_proxy_base_url

bash scripts/render-litellm-config.sh >/dev/null
free_gb=$(( $(df -Pk "$DD" | awk 'NR==2 {print $4}') / 1048576 ))
[ "$free_gb" -ge "$MIN_FREE_GB" ] || fail "мало места: ${free_gb} ГБ в $DD, нужно ≥ $MIN_FREE_GB"
droot="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || echo /var/lib/docker)"
dfree=$(( $(df -Pk "$droot" | awk 'NR==2 {print $4}') / 1048576 ))
[ "$dfree" -ge "$MIN_FREE_GB" ] || fail "мало места для образов: ${dfree} ГБ, нужно ≥ $MIN_FREE_GB"

for db in litellm openwebui; do
    "${COMPOSE[@]}" exec -T postgres pg_dump -U llm -Fc "$db" > "$DD/backups/pre-$stamp-$db.dump" \
        || fail "не удалось снять копию базы $db — обновление остановлено"
    [ -s "$DD/backups/pre-$stamp-$db.dump" ] || fail "копия базы $db пустая — обновление остановлено"
done
echo "== копии баз сняты: $DD/backups/pre-$stamp-*"

docker image inspect "$CHAT_IMAGE" >/dev/null 2>&1 && docker tag "$CHAT_IMAGE" "llm-platform/open-webui:pre-$stamp"
if [ "${OFFLINE_INSTALL:-0}" = "1" ]; then
    echo "== офлайн-режим: образы уже загружены, pull и build пропущены"
    assert_local_images
else
    "${COMPOSE[@]}" build open-webui >/dev/null || { cp "$DD/backups/pre-$stamp.env" .env; fail "не удалось собрать образ чата, .env возвращён"; }
    "${COMPOSE[@]}" pull --ignore-buildable || { cp "$DD/backups/pre-$stamp.env" .env; fail "не удалось скачать образы, .env возвращён"; }
fi

"${COMPOSE[@]}" config -q || { cp "$DD/backups/pre-$stamp.env" .env; fail "новые настройки не проходят проверку, .env возвращён"; }
before="$("${COMPOSE[@]}" ps -q | xargs -r docker inspect --format '{{index .Config.Labels "com.docker.compose.service"}} {{.RestartCount}}' | sort)"
prepare_chat_data
"${COMPOSE[@]}" up -d --remove-orphans
"${COMPOSE[@]}" restart nginx >/dev/null

for svc in postgres redis litellm open-webui nginx; do
    wait_healthy "$svc" "$HEALTH_TIMEOUT" || { rollback_help; exit 1; }
done
bash scripts/configure-chat.sh || { rollback_help; exit 1; }

echo "== все службы готовы; слежу за ними ${SETTLE_SECONDS} с"
sleep "$SETTLE_SECONDS"
bad=()
while read -r name status count; do
    [ -n "$name" ] || continue
    was="$(echo "$before" | awk -v n="$name" '$1 == n {print $2}')"
    if [ "$status" != "running" ] || [ "$count" != "${was:-$count}" ]; then bad+=("$name ($status)"); fi
done <<< "$("${COMPOSE[@]}" ps -q | xargs -r docker inspect --format '{{index .Config.Labels "com.docker.compose.service"}} {{.State.Status}} {{.RestartCount}}')"
if [ "${#bad[@]}" -gt 0 ]; then echo "Не работают или перезапускаются: ${bad[*]}" >&2; rollback_help; exit 1; fi

bash scripts/smoke-test.sh || { rollback_help; exit 1; }
docker image ls llm-platform/open-webui --format '{{.Tag}}' | grep -E '^pre-' | grep -vx "pre-$stamp" | xargs -r -I{} docker rmi "llm-platform/open-webui:{}" >/dev/null 2>&1 || true
[ "${KEEP_OLD_IMAGES:-0}" = "1" ] || docker image prune -f >/dev/null
say "шлюз обновлён"
"${COMPOSE[@]}" ps
