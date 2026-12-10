#!/bin/bash
# Запускается на 10.77.95.88: GHCR → Harbor, GitHub Release → Artifact Keeper.
set -euo pipefail
source "$(dirname "$0")/images.sh"
require_version
require_docker

WORK="${WORK:-$PROJECT_ROOT/dist/$VERSION-import}"
mkdir -p "$WORK"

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

if [ "${SKIP_ARTIFACTS:-0}" != "1" ]; then
    say "скачивание GitHub Release $VERSION"
    github_auth=()
    [ -z "${GITHUB_AUTH:-}" ] || github_auth+=(--auth)
    python3 "$TRANSFER_ROOT/artifact_transfer.py" github-release \
        --repository "$GITHUB_REPOSITORY" --tag "$VERSION" --output "$WORK" "${github_auth[@]}"
    python3 "$TRANSFER_ROOT/artifact_transfer.py" verify --directory "$WORK"
    say "загрузка артефактов во внутренний Artifact Keeper"
    python3 "$TRANSFER_ROOT/artifact_transfer.py" ak-upload \
        --remote-path "$VERSION" --input "$WORK"
fi

say "импорт $VERSION завершён"
