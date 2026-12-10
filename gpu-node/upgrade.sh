#!/bin/bash
# Обновление GPU-ноды: копия .env → новые образы/веса → запуск → проверка.
# На время пересоздания vLLM нода недоступна; LiteLLM временно выведет её из ротации.
# Перед обновлением единственной ноды пользователи останутся без модели на 5–25 минут.
# Переменные: PLAN_ONLY=1, ALLOW_DIRTY=1, ALLOW_ACTIVE_REQUESTS=1, MIN_FREE_GB=30, SETTLE_SECONDS=45.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source scripts/lib.sh

SETTLE_SECONDS="${SETTLE_SECONDS:-45}"
MIN_FREE_GB="${MIN_FREE_GB:-30}"
stamp="$(date +%Y%m%d-%H%M%S)"

[ -f .env ] || fail "нет .env — первая установка: bash install.sh"
DD="$(data_dir)"
"${COMPOSE[@]}" config -q || fail "docker-compose.yml или .env не проходят проверку"


rollback_help() {
    cat >&2 <<MSG
Откат: cp $DD/backups/pre-$stamp.env .env && docker compose up -d --remove-orphans
Прежние образы остаются на сервере до очистки Docker.
MSG
}

if [ "${PLAN_ONLY:-0}" = "1" ]; then
    echo "== предварительная проверка Compose с текущим .env"
    "${COMPOSE[@]}" --dry-run pull --ignore-buildable
    "${COMPOSE[@]}" --dry-run up -d
    exit 0
fi

check_bind_addresses
if git rev-parse --git-dir >/dev/null 2>&1; then
    echo "== версия проекта: $(git log -1 --format='%h %s' 2>/dev/null)"
    if [ -n "$(git status --porcelain --untracked-files=no -- . 2>/dev/null)" ] && [ "${ALLOW_DIRTY:-0}" != "1" ]; then
        git status --short --untracked-files=no -- . >&2
        fail "есть правки поверх коммита. Верните их или ALLOW_DIRTY=1"
    fi
fi

if [ "${ALLOW_ACTIVE_REQUESTS:-0}" != 1 ]; then
    bash scripts/check-idle.sh
fi
mkdir -p "$DD/backups"
cp .env "$DD/backups/pre-$stamp.env"; chmod 600 "$DD/backups/pre-$stamp.env"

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
    elif [[ "$key" == *_IMAGE ]] && [ "$cur" != "$val" ]; then
        env_changes+=("$key: $cur → $val")
        env_set "$key" "$val"
    fi
done < .env.example
if [ "${#env_changes[@]}" -eq 0 ]; then echo "== настройки .env: без изменений"; else printf '== %s\n' "${env_changes[@]}"; fi


free_gb=$(( $(df -Pk "$DD" | awk 'NR==2 {print $4}') / 1048576 ))
[ "$free_gb" -ge "$MIN_FREE_GB" ] || fail "мало места: ${free_gb} ГБ в $DD, нужно ≥ $MIN_FREE_GB"
droot="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || echo /var/lib/docker)"
dfree=$(( $(df -Pk "$droot" | awk 'NR==2 {print $4}') / 1048576 ))
[ "$dfree" -ge "$MIN_FREE_GB" ] || fail "мало места для образов: ${dfree} ГБ, нужно ≥ $MIN_FREE_GB"

"${COMPOSE[@]}" pull --ignore-buildable || { cp "$DD/backups/pre-$stamp.env" .env; fail "не удалось скачать образ, .env возвращён"; }
ensure_model() {
    local model="$1" repo="$2" rev="$3" path="$4"
    if [ "${VERIFY_MODEL:-0}" != 1 ] && python3 - "$DD/models/${path:-$repo}/.verified.json" "$repo" "$rev" <<'PYMODEL'
import json, sys
try:
    with open(sys.argv[1]) as fp:
        marker = json.load(fp)
    sys.exit(0 if marker["repo"] == sys.argv[2] and marker["revision"] == sys.argv[3] else 1)
except (OSError, KeyError, ValueError):
    sys.exit(1)
PYMODEL
    then
        return 0
    fi
    bash scripts/download-model.sh "$model"
}
ensure_model qwen "$(env_get QWEN_MODEL_REPO)" "$(env_get QWEN_MODEL_REVISION)" "$(env_get QWEN_MODEL_PATH)"
if [[ ",$(env_get COMPOSE_PROFILES)," == *",form13,"* ]]; then
    ensure_model form13 "$(env_get FORM13_BASE_REPO)" "$(env_get FORM13_BASE_REVISION)" "$(env_get FORM13_MODEL_PATH)"
fi

before="$("${COMPOSE[@]}" ps -q | xargs -r docker inspect --format '{{index .Config.Labels "com.docker.compose.service"}} {{.RestartCount}}' | sort)"
if [ "${ALLOW_ACTIVE_REQUESTS:-0}" != 1 ]; then
    bash scripts/check-idle.sh
fi
"${COMPOSE[@]}" up -d --remove-orphans
wait_healthy vllm-qwen "${VLLM_START_TIMEOUT:-2400}" || { rollback_help; exit 1; }
if [[ ",$(env_get COMPOSE_PROFILES)," == *",form13,"* ]]; then wait_healthy vllm-form13 1800 || { rollback_help; exit 1; }; fi

echo "== службы готовы; слежу за ними ${SETTLE_SECONDS} с"
sleep "$SETTLE_SECONDS"
bad=()
while read -r name status count; do
    [ -n "$name" ] || continue
    was="$(echo "$before" | awk -v n="$name" '$1 == n {print $2}')"
    if [ "$status" != "running" ] || [ "$count" != "${was:-$count}" ]; then bad+=("$name ($status)"); fi
done <<< "$("${COMPOSE[@]}" ps -q | xargs -r docker inspect --format '{{index .Config.Labels "com.docker.compose.service"}} {{.State.Status}} {{.RestartCount}}')"
if [ "${#bad[@]}" -gt 0 ]; then echo "Не работают или перезапускаются: ${bad[*]}" >&2; rollback_help; exit 1; fi

bash scripts/smoke-test.sh || { rollback_help; exit 1; }
[ "${KEEP_OLD_IMAGES:-0}" = "1" ] || docker image prune -f >/dev/null
say "GPU-нода обновлена"
"${COMPOSE[@]}" ps
