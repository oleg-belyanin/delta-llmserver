#!/bin/bash
# Включить/выключить вторую модель form13 на этой GPU-ноде.
# Перед включением положите adapter_config.json и adapter_model.safetensors в data/lora/form13/.
# После изменения обновите FORM13_NODES на каждом шлюзе вручную.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

if [ "${1:-}" = "--off" ]; then
    "${COMPOSE[@]}" --profile form13 stop vllm-form13 || true
    "${COMPOSE[@]}" --profile form13 rm -f vllm-form13 || true
    profiles=",$(env_get COMPOSE_PROFILES),"; profiles="${profiles//,form13,/,}"; profiles="${profiles#,}"; profiles="${profiles%,}"
    if [ -n "$profiles" ]; then env_set COMPOSE_PROFILES "$profiles"; else env_unset COMPOSE_PROFILES; fi
    say "form13 выключена на этой ноде"
    warn "уберите адрес этой ноды из FORM13_NODES в gateway/.env, пересоберите конфиг и перезапустите LiteLLM"
    exit 0
fi

check_bind_addresses
dir="$(data_dir)/lora/form13"
[ -f "$dir/adapter_config.json" ] || fail "нет $dir/adapter_config.json — положите туда адаптер"
ls "$dir"/adapter_model.* >/dev/null 2>&1 || fail "нет файла весов адаптера ($dir/adapter_model.safetensors)"

python3 - "$dir/adapter_config.json" "$(env_get FORM13_MAX_LORA_RANK)" "$(env_get FORM13_BASE_REPO)" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1])); max_rank = int(sys.argv[2]); base = sys.argv[3]
r = cfg.get("r"); name = cfg.get("base_model_name_or_path", "")
print(f"адаптер: ранг r={r}, база={name}, целевые слои={cfg.get('target_modules')}")
if r and int(r) > max_rank:
    sys.exit(f"ОШИБКА: ранг адаптера {r} больше FORM13_MAX_LORA_RANK={max_rank}")
if name and name.split('/')[-1].lower() != base.split('/')[-1].lower():
    print(f"ВНИМАНИЕ: адаптер обучен на «{name}», а в .env база «{base}»", file=sys.stderr)
PY

bash scripts/download-model.sh form13
profiles="$(env_get COMPOSE_PROFILES)"
[[ ",$profiles," == *",form13,"* ]] || env_set COMPOSE_PROFILES "${profiles:+$profiles,}form13"
"${COMPOSE[@]}" up -d vllm-form13
wait_healthy vllm-form13 1800 || fail "form13 не запустилась. Проверьте QWEN_GPU_UTIL + FORM13_GPU_UTIL ≤ 0.93"
bash scripts/smoke-test.sh

cat <<MSG

== form13 включена на этой ноде.
   Добавьте на шлюзе в FORM13_NODES: http://$(env_get PUBLIC_HOST):$(env_get FORM13_PORT)/v1
   Затем на шлюзе: bash scripts/apply-nodes.sh
MSG
