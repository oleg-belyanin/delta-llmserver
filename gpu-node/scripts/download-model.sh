#!/bin/bash
# download-model.sh qwen|form13 — скачать веса и проверить контрольные суммы. Запоминает ревизию в .env.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
which_model="${1:-qwen}"
case "$which_model" in
    qwen)   repo="$(env_get QWEN_MODEL_REPO)";   path_key=QWEN_MODEL_PATH; rev_key=QWEN_MODEL_REVISION ;;
    form13) repo="$(env_get FORM13_BASE_REPO)";  path_key=FORM13_MODEL_PATH; rev_key=FORM13_BASE_REVISION ;;
    *) fail "использование: download-model.sh qwen|form13" ;;
esac
[ -n "$repo" ] || fail "в .env не задан репозиторий модели"
rev="$(env_get "$rev_key")"
models="$(data_dir)/models"; mkdir -p "$models"
image="$(env_get VLLM_IMAGE)"

say "загрузка $repo (ревизия: ${rev:-последняя})"
# образ vLLM нужен как готовое окружение с huggingface_hub
docker image inspect "$image" >/dev/null 2>&1 || docker pull "$image"
proxy_args=()
for v in HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy; do
    [ -n "${!v:-}" ] && proxy_args+=(-e "$v=${!v}")
done
out="$(docker run --rm "${proxy_args[@]}" \
    -e HF_TOKEN="$(env_get HF_TOKEN)" -e VERIFY_MODEL="${VERIFY_MODEL:-0}" \
    -v "$models:/models" -v "$ROOT/scripts/download_model.py:/download_model.py:ro" \
    --entrypoint python3 "$image" /download_model.py "$repo" "${rev:--}" /models | tee /dev/stderr)"
actual="$(echo "$out" | sed -n 's/^REVISION=//p' | tail -1)"
[ -n "$actual" ] || fail "не удалось определить ревизию модели"
env_set "$rev_key" "$actual"
env_set "$path_key" "revisions/$repo/$actual"
say "модель $repo готова, ревизия $actual записана в .env"
