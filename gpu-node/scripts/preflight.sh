#!/bin/bash
# Проверка GPU-сервера до установки. Ничего не меняет.
# NO_GPU_CHECK=1 — пропустить проверки видеокарты и NVIDIA в Docker (стенд без GPU).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
errors=0
ok()   { echo "  [ok]  $*"; }
bad()  { echo "  [!!]  $*" >&2; errors=$((errors + 1)); }
note() { echo "  [?]   $*"; }

say "проверка GPU-ноды"
for bin in docker curl openssl python3; do
    command -v "$bin" >/dev/null 2>&1 && ok "$bin найден" || bad "не найден $bin — установите"
done
docker compose version >/dev/null 2>&1 && ok "docker compose: $(docker compose version --short)" || bad "нужен Docker Compose v2"
docker info >/dev/null 2>&1 && ok "Docker запущен" || bad "Docker не отвечает"

if [ "${NO_GPU_CHECK:-0}" != "1" ]; then
    if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1; then
        total="$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | head -1 | tr -d ' ')"
        used="$(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits | head -1 | tr -d ' ')"
        ok "видеокарта: $(nvidia-smi --query-gpu=name --format=csv,noheader | head -1), память ${total} МиБ"
        [ "${total:-0}" -ge 90000 ] || note "видеопамяти ${total} МиБ, расчёт сделан под 96 ГБ"
        [ "${used:-0}" -le 2000 ] || note "на видеокарте уже занято ${used} МиБ"
    else
        note "nvidia-smi недоступна, сведения о видеокарте пропущены"
    fi
    docker info 2>/dev/null | grep -qi 'nvidia' && ok "Docker видит среду NVIDIA" || \
        bad "в Docker не настроена среда NVIDIA: установите nvidia-container-toolkit"
fi

free_gb_of() {
    local p="$1" kb
    while [ ! -e "$p" ] && [ "$p" != "/" ]; do p="$(dirname "$p")"; done
    kb="$(df -Pk "$p" 2>/dev/null | awk 'NR==2 {print $4}')"
    echo $(( ${kb:-0} / 1048576 ))
}

dd="$(data_dir)"; mkdir -p "$dd" 2>/dev/null || true
free_gb="$(free_gb_of "$dd")"
need_gb="${MIN_DATA_FREE_GB:-150}"
[ "$free_gb" -ge "$need_gb" ] && ok "место для данных: свободно ${free_gb} ГБ (нужно ≥ ${need_gb})" || bad "в $dd свободно ${free_gb} ГБ, нужно ≥ ${need_gb}"
droot="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null | head -1)"; [ -n "$droot" ] || droot=/var/lib/docker
dfree="$(free_gb_of "$droot")"
[ "$dfree" -ge 40 ] && ok "место для образов Docker: свободно ${dfree} ГБ" || bad "в $droot свободно ${dfree} ГБ, нужно ≥ 40"

if [ -f .env ]; then
    key="$(env_get VLLM_API_KEY)"
    [ -n "$key" ] && [ "$key" != "GENERATE" ] && [ "$key" != "CHANGE_ME" ] && ok "VLLM_API_KEY задан" || bad "VLLM_API_KEY не задан"
    ports="$(env_get VLLM_PORT)"
    [[ ",$(env_get COMPOSE_PROFILES)," == *",form13,"* ]] && ports="$ports $(env_get FORM13_PORT)"
    for p in $ports; do
        [ -n "$p" ] || continue
        if ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${p}$"; then
            "${COMPOSE[@]}" ps -q 2>/dev/null | grep -q . && ok "порт $p используется контейнерами ноды" || bad "порт $p занят другой программой"
        else
            ok "порт $p свободен"
        fi
    done
else
    note ".env ещё нет — install.sh создаст его из .env.example"
fi
curl -sI -m 10 https://huggingface.co >/dev/null 2>&1 && ok "Hugging Face доступен" || note "HF недоступен: положите веса вручную и используйте SKIP_MODEL_DOWNLOAD=1"

[ "$errors" -eq 0 ] && { say "проверка пройдена"; exit 0; }
echo "" >&2; echo "Проблем: $errors. Исправьте и запустите снова." >&2; exit 1
