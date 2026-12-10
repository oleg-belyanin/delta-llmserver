#!/bin/bash
# Проверка машины шлюза до установки. Ничего не меняет.
# Пустые списки нод штатны. SKIP_NODE_CHECK=1 пропускает доступность настроенных нод.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
errors=0
ok()   { echo "  [ok]  $*"; }
bad()  { echo "  [!!]  $*" >&2; errors=$((errors + 1)); }
note() { echo "  [?]   $*"; }

say "проверка шлюза доступа"
for bin in docker curl openssl python3; do
    command -v "$bin" >/dev/null 2>&1 && ok "$bin найден" || bad "не найден $bin — установите"
done
docker compose version >/dev/null 2>&1 && ok "docker compose: $(docker compose version --short)" || bad "нужен Docker Compose v2"
docker info >/dev/null 2>&1 && ok "Docker запущен" || bad "Docker не отвечает"

free_gb_of() {
    local p="$1" kb
    while [ ! -e "$p" ] && [ "$p" != "/" ]; do p="$(dirname "$p")"; done
    kb="$(df -Pk "$p" 2>/dev/null | awk 'NR==2 {print $4}')"
    echo $(( ${kb:-0} / 1048576 ))
}
dd="$(data_dir)"; mkdir -p "$dd" 2>/dev/null || true
free_gb="$(free_gb_of "$dd")"
[ "$free_gb" -ge 20 ] && ok "место для баз и копий: ${free_gb} ГБ (нужно ≥ 20)" || bad "в $dd свободно ${free_gb} ГБ, нужно ≥ 20"
droot="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null | head -1)"; [ -n "$droot" ] || droot=/var/lib/docker
dfree="$(free_gb_of "$droot")"
[ "$dfree" -ge 20 ] && ok "место для образов Docker: ${dfree} ГБ (нужно ≥ 20)" || bad "в $droot свободно ${dfree} ГБ, нужно ≥ 20"

if [ -f .env ]; then
    if [ "$(env_get TLS_ENABLED)" = true ]; then
        openssl x509 -in certs/fullchain.pem -checkend 0 -noout >/dev/null 2>&1 || bad "проверьте certs/fullchain.pem"
        [ -s certs/privkey.pem ] || bad "нет certs/privkey.pem"
    fi
    for p in "$(env_get CHAT_PORT)" "$(env_get API_PORT)" "$(env_get HTTPS_PORT)" "$(env_get HTTPS_API_PORT)"; do
        [ -n "$p" ] || continue
        if ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${p}$"; then
            "${COMPOSE[@]}" ps -q nginx 2>/dev/null | grep -q . && ok "порт $p занят нашим nginx" || bad "порт $p уже занят другой программой"
        else
            ok "порт $p свободен"
        fi
    done
    key="$(env_get VLLM_API_KEY)"
    nodes="$(env_get GPU_NODES)$(env_get FORM13_NODES)"
    if [ -n "${nodes//[[:space:],]/}" ]; then
        [ -n "$key" ] && [ "$key" != "CHANGE_ME" ] && [ "$key" != "GENERATE" ] && ok "VLLM_API_KEY задан" || bad "при подключении нод скопируйте VLLM_API_KEY из gpu-node/.env"
        if [ "${SKIP_NODE_CHECK:-0}" != "1" ] && [ -n "$key" ] && [ "$key" != "CHANGE_ME" ] && [ "$key" != "GENERATE" ]; then
            bash scripts/nodes-check.sh || bad "не все GPU-ноды доступны со шлюза"
        else
            note "проверка доступности GPU-нод пропущена"
        fi
    else
        ok "модели не настроены: штатный запуск без GPU-нод, обращения к ним не выполняются"
    fi
else
    note ".env ещё нет — install.sh создаст его из .env.example"
fi

[ "$errors" -eq 0 ] && { say "проверка пройдена"; exit 0; }
echo "" >&2; echo "Проблем: $errors. Исправьте и запустите снова." >&2; exit 1
