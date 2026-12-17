#!/bin/bash
# Установка шлюза доступа. GPU-ноды необязательны: чат и API ключей работают без моделей.
# Адреса и ключ нод задаются в защищённом .env перед подключением.
# Повторный запуск безопасен: сделанное пропускается.
# Переменные: OFFLINE_INSTALL=1, SKIP_NODE_CHECK=1, SKIP_SMOKE=1.
set -euo pipefail
cd "$(dirname "$0")"
source scripts/lib.sh
umask 077
gen() { openssl rand -hex "${1:-24}"; }

if [ ! -f .env ]; then
    cp .env.example .env; chmod 600 .env
    say "создан .env из .env.example"
fi
[ -z "${GPU_NODES:-}" ] || env_set GPU_NODES "$GPU_NODES"
[ -z "${VLLM_API_KEY:-}" ] || env_set VLLM_API_KEY "$VLLM_API_KEY"
[ -z "${FORM13_NODES:-}" ] || env_set FORM13_NODES "$FORM13_NODES"
for key in POSTGRES_PASSWORD REDIS_PASSWORD LITELLM_UI_PASSWORD WEBUI_SECRET_KEY LITELLM_SALT_KEY; do
    [ "$(env_get "$key")" != "GENERATE" ] || env_set "$key" "$(gen 24)"
done
for key in LITELLM_MASTER_KEY OPENWEBUI_LITELLM_KEY; do
    [ "$(env_get "$key")" != "GENERATE" ] || env_set "$key" "sk-$(gen 24)"
done
[ "$(env_get WEBUI_ADMIN_PASSWORD)" != "GENERATE" ] || env_set WEBUI_ADMIN_PASSWORD "$(gen 9)"
if [ "$(env_get PUBLIC_HOST)" = "llm-gateway.example.local" ]; then
    guess="$(hostname -I 2>/dev/null | awk '{print $1}')"
    if [ -n "$guess" ]; then env_set PUBLIC_HOST "$guess"; say "PUBLIC_HOST не задан, взят адрес шлюза: $guess"; fi
fi
ensure_proxy_base_url
ensure_vllm_key
bash scripts/preflight.sh
DD="$(data_dir)"
mkdir -p certs "$DD"/{openwebui,backups}
bash scripts/render-litellm-config.sh
"${COMPOSE[@]}" config -q || fail "docker-compose.yml или .env не проходят проверку"

if [ "${OFFLINE_INSTALL:-0}" = "1" ]; then
    say "офлайн-режим: проверяю образы без pull и build"
    assert_local_images
else
    say "скачиваю образы Docker"
    "${COMPOSE[@]}" pull --ignore-buildable
    say "собираю образ чата (Open WebUI + pypdfium2)"
    "${COMPOSE[@]}" build open-webui
fi

say "запускаю базу данных и Redis"
"${COMPOSE[@]}" up -d postgres redis
wait_healthy postgres 120 || fail "база данных не запустилась"
wait_healthy redis 60 || fail "Redis не запустился"
if ! "${COMPOSE[@]}" exec -T postgres psql -U llm -d litellm -tAc "SELECT 1 FROM pg_database WHERE datname='openwebui'" | grep -q 1; then
    "${COMPOSE[@]}" exec -T postgres psql -U llm -d litellm -c "CREATE DATABASE openwebui" >/dev/null
    say "создана база openwebui"
fi
say "запускаю LiteLLM"
"${COMPOSE[@]}" up -d litellm
wait_healthy litellm 300 || fail "шлюз не запустился"

svc_key="$(env_get OPENWEBUI_LITELLM_KEY)"
if litellm_call GET "/key/info?key=$svc_key" >/dev/null 2>&1; then
    say "служебный ключ чата уже есть в шлюзе"
else
    body="$(python3 -c 'import json,sys; print(json.dumps({"key": sys.argv[1], "key_alias": "open-webui", "max_parallel_requests": int(sys.argv[2]), "metadata": {"purpose": "служебный ключ веб-чата"}}))' "$svc_key" "$(env_get CHAT_MAX_PARALLEL)")"
    litellm_call POST /key/generate "$body" >/dev/null || fail "не удалось создать служебный ключ чата"
    say "служебный ключ чата создан"
fi

say "запускаю веб-чат и nginx"
prepare_chat_data
"${COMPOSE[@]}" up -d open-webui nginx
wait_healthy open-webui 300 || fail "веб-чат не запустился"
wait_healthy nginx 60 || fail "nginx не запустился"
bash scripts/configure-chat.sh
if [ "${SKIP_SMOKE:-0}" != "1" ]; then bash scripts/smoke-test.sh; fi

nodes="$(env_get GPU_NODES)$(env_get FORM13_NODES)"
[ -n "${nodes//[[:space:],]/}" ] || say "модели пока не подключены; чат, история и управление ключами готовы"

cat <<MSG

== Шлюз готов. GPU-нод в GPU_NODES: $(python3 -c 'import sys; print(len([x for x in sys.argv[1].split(",") if x.strip()]))' "$(env_get GPU_NODES)")
   DeltaChat: $(public_url chat)
   Администратор: $(env_get WEBUI_ADMIN_EMAIL) (пароль WEBUI_ADMIN_PASSWORD в .env)
   Админка ключей: $(public_url ui)/ui (admin / LITELLM_UI_PASSWORD)
   API для приложений: $(public_url api)/v1
   Личный ключ: bash scripts/key-create.sh имя@компания.ru
   Пользователь чата: bash scripts/user-create.sh ivanov --name "Иван Петров"
   Проверка нод: bash scripts/nodes-check.sh
MSG
