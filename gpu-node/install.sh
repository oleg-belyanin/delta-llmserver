#!/bin/bash
# Установка GPU-ноды. Запускать на каждом сервере с видеокартой; повтор безопасен.
# После установки адрес этой ноды и VLLM_API_KEY указываются в gateway/.env.
# Переменные: SKIP_MODEL_DOWNLOAD=1, SKIP_SMOKE=1, NO_GPU_CHECK=1,
#             VLLM_START_TIMEOUT=2400 (секунд на загрузку модели в видеопамять).
set -euo pipefail
cd "$(dirname "$0")"
source scripts/lib.sh
umask 077

if [ ! -f .env ]; then
    cp .env.example .env; chmod 600 .env
    say "создан .env из .env.example"
fi
[ -z "${VLLM_BIND_IP:-}" ] || env_set VLLM_BIND_IP "$VLLM_BIND_IP"
[ -z "${FORM13_BIND_IP:-}" ] || env_set FORM13_BIND_IP "$FORM13_BIND_IP"
[ -z "${VLLM_API_KEY:-}" ] || env_set VLLM_API_KEY "$VLLM_API_KEY"
[ -z "${PUBLIC_HOST:-}" ] || env_set PUBLIC_HOST "$PUBLIC_HOST"
[ -z "${QWEN_MODEL_REVISION:-}" ] || env_set QWEN_MODEL_REVISION "$QWEN_MODEL_REVISION"
[ "$(env_get VLLM_API_KEY)" != "GENERATE" ] || env_set VLLM_API_KEY "sk-$(openssl rand -hex 24)"
if [ "$(env_get PUBLIC_HOST)" = "gpu-node-1.example.local" ]; then
    guess="$(hostname -I 2>/dev/null | awk '{print $1}')"
    if [ -n "$guess" ]; then env_set PUBLIC_HOST "$guess"; say "PUBLIC_HOST не задан, взят адрес ноды: $guess"; fi
fi

check_bind_addresses
bash scripts/preflight.sh
DD="$(data_dir)"
mkdir -p "$DD"/{models,lora/form13,backups}
"${COMPOSE[@]}" config -q || fail "docker-compose.yml или .env не проходят проверку"

say "скачиваю образ vLLM"
"${COMPOSE[@]}" pull --ignore-buildable
if [ "${SKIP_MODEL_DOWNLOAD:-0}" != "1" ]; then
    bash scripts/download-model.sh qwen
else
    path="$(env_get QWEN_MODEL_PATH)"
    [ -d "$DD/models/${path:-$(env_get QWEN_MODEL_REPO)}" ] || fail "SKIP_MODEL_DOWNLOAD=1, но весов нет"
fi

say "запускаю модель (5–25 минут; ход: docker compose logs -f vllm-qwen)"
"${COMPOSE[@]}" up -d
wait_healthy vllm-qwen "${VLLM_START_TIMEOUT:-2400}" || fail "модель не запустилась"
kv="$("${COMPOSE[@]}" logs vllm-qwen 2>/dev/null | grep -iE 'GPU KV cache size|Maximum concurrency' | tail -2 || true)"
[ -z "$kv" ] || { say "ёмкость кэша контекста по данным vLLM:"; echo "$kv"; }
if [[ ",$(env_get COMPOSE_PROFILES)," == *",form13,"* ]]; then wait_healthy vllm-form13 1800 || fail "form13 не запустилась"; fi
if [ "${SKIP_SMOKE:-0}" != "1" ]; then bash scripts/smoke-test.sh; fi

cat <<MSG

== GPU-нода готова.
   Адрес для gateway GPU_NODES: http://$(env_get PUBLIC_HOST):$(env_get VLLM_PORT)/v1
   VLLM_API_KEY: скопируйте из $(pwd)/.env в gateway/.env (ключ должен совпадать).
   На шлюзе затем выполните: bash scripts/apply-nodes.sh
   Проверка со шлюза: bash scripts/nodes-check.sh
   Важно: разрешите доступ к порту $(env_get VLLM_PORT) только с адреса gateway.
MSG
