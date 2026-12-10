#!/bin/bash
# Проверяет доступность всех настроенных GPU-нод с машины gateway по VLLM_API_KEY.
# Пустой список — штатное состояние. При настроенных нодах код 0 только если отвечают все.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
nodes="$(env_get GPU_NODES)$(env_get FORM13_NODES)"
if [ -z "${nodes//[[:space:],]/}" ]; then
    say "модели не настроены; шлюз работает, обращения к GPU-нодам не выполняются"
    exit 0
fi
key="$(env_get VLLM_API_KEY)"
[ -n "$key" ] && [ "$key" != "CHANGE_ME" ] && [ "$key" != "GENERATE" ] || fail "при подключении нод задайте VLLM_API_KEY в gateway/.env (тот же, что на GPU-нодах)"
errors=0
available=0

check_group() {
    local variable="$1" expected="$2" urls url response
    urls="$(env_get "$variable")"
    [ -n "${urls//[[:space:],]/}" ] || { echo "== $variable: не задано, проверка пропущена"; return; }
    IFS=',' read -ra list <<< "$urls"
    for url in "${list[@]}"; do
        url="${url//[[:space:]]/}"; url="${url%/}"
        [[ "$url" =~ ^https?://[^/@[:space:]]+(/[^?#]*)?/v1$ ]] || fail "некорректный адрес ноды в $variable"
        if response="$(curl -gfsS -m 15 -H "Authorization: Bearer $key" "$url/models" 2>&1)" && \
            echo "$response" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(not any(m.get("id") == sys.argv[1] for m in d.get("data", [])))' "$expected" 2>/dev/null; then
            echo "  [ok]  $url — модель $expected доступна"
            available=$((available + 1))
        else
            echo "  [!!]  $url — нода или модель $expected недоступна" >&2
            errors=$((errors + 1))
        fi
    done
}

say "проверка GPU-нод со шлюза"
check_group GPU_NODES qwen3.8
check_group FORM13_NODES qwen3-vl-8b
[ "$errors" -eq 0 ] && { say "все заданные ноды доступны; доступна хотя бы одна модель"; exit 0; }
if [ "$available" -gt 0 ]; then
    echo "Доступна хотя бы одна модель, но недоступны ожидаемые ноды: $errors." >&2
else
    echo "Настроенные модели недоступны. Недоступных нод: $errors." >&2
fi
echo "Проверьте сеть, firewall, VLLM_API_KEY и состояние vLLM." >&2
exit 1
