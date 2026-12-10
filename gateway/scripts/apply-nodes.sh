#!/bin/bash
# Применяет GPU_NODES / FORM13_NODES из .env: пересобирает конфиг LiteLLM,
# перезапускает только LiteLLM и проверяет доступность всех заданных нод.
# Чат, база, Redis и nginx не перезапускаются; выполняющиеся запросы LiteLLM оборвутся.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
ensure_vllm_key
bash scripts/nodes-check.sh
bash scripts/render-litellm-config.sh
"${COMPOSE[@]}" up -d litellm >/dev/null
"${COMPOSE[@]}" restart litellm >/dev/null
wait_healthy litellm 300 || fail "LiteLLM не запустился с новой конфигурацией"
bash scripts/configure-chat.sh || warn "маршруты применены, но настройки чата не обновлены; повторите bash scripts/configure-chat.sh"
say "список GPU-нод применён; чат обновлён без переустановки"
bash scripts/smoke-test.sh
