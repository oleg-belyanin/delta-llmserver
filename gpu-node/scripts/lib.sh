#!/bin/bash
# Общие функции скриптов GPU-ноды. Подключается через `source scripts/lib.sh`.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
COMPOSE=(docker compose)

say()  { echo "== $*"; }
warn() { echo "ВНИМАНИЕ: $*" >&2; }
fail() { echo "ОШИБКА: $*" >&2; exit 1; }

env_get() { grep -E "^$1=" .env 2>/dev/null | tail -1 | cut -d= -f2- | sed -E -e '/^"/!s/[[:space:]]+#.*$//' -e 's/[[:space:]]+$//' -e 's/^"//' -e 's/"$//' || true; }

env_set() {
    local key="$1" val="$2"
    case "$val" in *'|'*|*$'\n'*) fail "недопустимое значение для $key" ;; esac
    if grep -qE "^$key=" .env 2>/dev/null; then
        sed -i "s|^$key=.*|$key=$val|" .env
    else
        printf '%s=%s\n' "$key" "$val" >> .env
    fi
}

env_unset() { sed -i "/^$1=/d" .env; }

data_dir() {
    local d; d="$(env_get DATA_DIR)"; d="${d:-./data}"
    case "$d" in /*) echo "$d" ;; *) echo "$ROOT/${d#./}" ;; esac
}

wait_healthy() {
    local svc="$1" timeout="${2:-300}" id state end
    end=$(( $(date +%s) + timeout ))
    while :; do
        id="$("${COMPOSE[@]}" ps -q "$svc" 2>/dev/null || true)"
        state="none"
        [ -n "$id" ] && state="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$id" 2>/dev/null || echo none)"
        [ "$state" = "healthy" ] && return 0
        if [ "$state" = "exited" ] || [ "$state" = "dead" ]; then
            echo "Служба $svc остановилась. Журнал:" >&2
            "${COMPOSE[@]}" logs --tail 60 "$svc" >&2 || true
            return 1
        fi
        if [ "$(date +%s)" -ge "$end" ]; then
            echo "Служба $svc не стала готовой за $timeout с (состояние: $state). Журнал:" >&2
            "${COMPOSE[@]}" logs --tail 60 "$svc" >&2 || true
            return 1
        fi
        sleep 5
    done
}

node_api_base() {
    local prefix="${1:-VLLM}" bind
    bind="$(env_get "${prefix}_BIND_IP")"
    case "$bind" in ""|0.0.0.0) bind=127.0.0.1 ;; esac
    echo "http://$bind:$(env_get "${prefix}_PORT")/v1"
}

json_get() { python3 -c "import sys,json; d=json.load(sys.stdin); print($1)"; }

check_bind_addresses() {
    local prefix address
    for prefix in VLLM FORM13; do
        address="$(env_get "${prefix}_BIND_IP")"
        case "$address" in
            0.0.0.0|::|'[::]') fail "Задайте ${prefix}_BIND_IP адресом VPN-интерфейса или 127.0.0.1" ;;
        esac
    done
}
