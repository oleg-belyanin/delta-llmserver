#!/bin/bash
# Запускается на 10.77.95.88: GHCR → Harbor. Release скачивается отдельно из GitHub.
set -euo pipefail
source "$(dirname "$0")/images.sh"
require_version
require_docker

say() { echo "== $*"; }

if [ "${SKIP_IMAGES:-0}" != "1" ]; then
    if [ "${SKIP_LOGIN:-0}" != "1" ]; then
        say "вход в GHCR (учётные данные только для чтения внешних пакетов)"
        docker login ghcr.io
        say "вход во внутренний Harbor"
        docker login "$HARBOR_REGISTRY"
    fi
    for name in $(image_names); do
        source_image="$(external_image "$name")"
        target_image="$(internal_image "$name")"
        say "импорт $source_image → $target_image"
        docker pull --platform linux/amd64 "$source_image"
        [ "$(docker image inspect "$source_image" --format '{{.Architecture}}')" = "amd64" ] || {
            echo "ОШИБКА: $source_image не AMD64" >&2
            exit 1
        }
        docker tag "$source_image" "$target_image"
        docker push "$target_image"
    done
    docker logout ghcr.io >/dev/null 2>&1 || true
fi

say "импорт $VERSION завершён"
