#!/bin/bash
# Запускать после вывода ноды из ротации, перед пересозданием контейнеров.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
running="$("${COMPOSE[@]}" --profile form13 ps --services --status running)"
for svc in $running; do
    case "$svc" in vllm-qwen|vllm-form13) ;; *) continue ;; esac
    [ "${NODE_DRAINED:-0}" = 1 ] || fail "Сначала выведите ноду из ротации и подтвердите NODE_DRAINED=1"
    "${COMPOSE[@]}" --profile form13 exec -T "$svc" python3 - <<'PYMETRICS' || fail "Нода занята или метрики $svc недоступны"
import math
import re
import urllib.request

with urllib.request.urlopen("http://127.0.0.1:8000/metrics", timeout=5) as response:
    lines = response.read().decode().splitlines()
for name in ("vllm:num_requests_running", "vllm:num_requests_waiting"):
    metric = re.compile(re.escape(name) + r"(?:\{.*\})?\s+(\S+)")
    values = [float(match[1]) for line in lines if (match := metric.match(line))]
    if not values or any(not math.isfinite(value) or value != 0 for value in values):
        raise SystemExit(f"{name}: {values}")
PYMETRICS
done
