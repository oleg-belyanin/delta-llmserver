#!/bin/bash
# Локальная проверка GPU-ноды: API, основная модель, рассуждения и form13 (если включена).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
KEY="$(env_get VLLM_API_KEY)"; API="$(node_api_base)"; fails=0
pass() { echo "  [ok]  $*"; }
miss() { echo "  [!!]  $*" >&2; fails=$((fails + 1)); }

chat() {
    python3 - "$1" "$2" <<'PY' | curl -sk -m 300 "$API/chat/completions" -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' -d @-
import json, sys
print(json.dumps({"model": sys.argv[1], "messages": json.loads(sys.argv[2]), "max_tokens": 600, "temperature": 0}))
PY
}

say "проверка GPU-ноды"
models="$(curl -sk -m 20 "$API/models" -H "Authorization: Bearer $KEY" | json_get "' '.join(m['id'] for m in d['data'])" 2>/dev/null || true)"
[[ " $models " == *" qwen3.8 "* ]] && pass "API отдаёт qwen3.8" || miss "API не отдаёт qwen3.8 (есть: ${models:-пусто})"

r="$(chat qwen3.8 '[{"role":"user","content":"Сколько будет 17 умножить на 3? Ответь только числом."}]')"
content="$(echo "$r" | json_get "d['choices'][0]['message'].get('content') or ''" 2>/dev/null || true)"
reason="$(echo "$r" | json_get "d['choices'][0]['message'].get('reasoning_content') or d['choices'][0]['message'].get('reasoning') or ''" 2>/dev/null || true)"
[[ "$content" == *51* ]] && pass "qwen3.8 отвечает" || miss "неожиданный ответ qwen3.8: $(echo "$r" | head -c 300)"
[ -z "$reason" ] && pass "рассуждения по умолчанию выключены" || miss "у qwen3.8 включились рассуждения"

if [[ ",$(env_get COMPOSE_PROFILES)," == *",form13,"* ]]; then
    API="$(node_api_base FORM13)"
    r="$(chat form13 '[{"role":"user","content":"Ответь одним словом: привет"}]')"
    echo "$r" | json_get "d['choices'][0]['message']['content']" >/dev/null 2>&1 && pass "form13 отвечает" || miss "form13 не отвечает: $(echo "$r" | head -c 300)"
fi

[ "$fails" -eq 0 ] && { say "проверка пройдена"; exit 0; }
echo "Ошибок: $fails" >&2; exit 1
