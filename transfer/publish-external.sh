#!/bin/bash
# Внешняя публикация: локальные образы → GHCR, проверенный комплект → GitHub Release.
set -euo pipefail
source "$(dirname "$0")/images.sh"
require_version
require_docker
python3 -c 'import sys; raise SystemExit(sys.version_info < (3, 10))' || {
    echo "ОШИБКА: для проверок и публикации нужен Python >= 3.10; не используйте Anaconda Python 3.8" >&2
    exit 1
}

if [ "${PREPARE_ONLY:-0}" != "1" ] && [ -z "${GHCR_TOKEN:-}" ]; then
    command -v gh >/dev/null || { echo "ОШИБКА: нужен gh или GHCR_TOKEN" >&2; exit 1; }
    gh auth status 2>&1 | grep -q 'write:packages' || {
        echo "ОШИБКА: выполните gh auth refresh -h github.com -s read:packages,write:packages или задайте GHCR_TOKEN" >&2
        exit 1
    }
fi

OUT="$PROJECT_ROOT/dist/$VERSION"
PREPARE_ONLY="${PREPARE_ONLY:-0}"
MIN_FREE_GB="${MIN_FREE_GB:-10}"

if [ "$PREPARE_ONLY" != "1" ]; then
    [ -z "$(git -C "$PROJECT_ROOT" status --porcelain)" ] || {
        echo "ОШИБКА: сначала зафиксируйте изменения; рабочее дерево должно быть чистым" >&2
        exit 1
    }
    git -C "$PROJECT_ROOT" rev-parse -q --verify "refs/tags/$VERSION" >/dev/null || {
        echo "ОШИБКА: создайте тег $VERSION на публикуемом коммите" >&2
        exit 1
    }
    [ "$(git -C "$PROJECT_ROOT" rev-parse HEAD)" = "$(git -C "$PROJECT_ROOT" rev-parse "$VERSION^{commit}")" ] || {
        echo "ОШИБКА: тег $VERSION указывает не на текущий HEAD" >&2
        exit 1
    }
fi

free_gb=$(( $(df -Pk "$PROJECT_ROOT" | awk 'NR==2 {print $4}') / 1048576 ))
[ "$free_gb" -ge "$MIN_FREE_GB" ] || {
    echo "ОШИБКА: свободно ${free_gb} ГБ, нужно не менее ${MIN_FREE_GB} ГБ" >&2
    exit 1
}

rm -rf "$OUT"
mkdir -p "$OUT/packages" "$OUT/stage"
COMMIT="$(git -C "$PROJECT_ROOT" rev-parse --verify HEAD 2>/dev/null || echo working-tree)"

say() { echo "== $*"; }

say "получение исходных образов и сборка Open WebUI"
cd "$PROJECT_ROOT/gateway"
docker compose --env-file .env.example pull --ignore-buildable
docker compose --env-file .env.example build open-webui

if [ "$PREPARE_ONLY" != "1" ]; then
    say "вход в GHCR"
    if [ -n "${GHCR_TOKEN:-}" ]; then
        printf '%s' "$GHCR_TOKEN" | docker login ghcr.io -u "${GHCR_USERNAME:-oleg-belyanin}" --password-stdin
    else
        command -v gh >/dev/null || { echo "ОШИБКА: нужен gh или GHCR_TOKEN" >&2; exit 1; }
        GHCR_USERNAME="${GHCR_USERNAME:-$(gh api user --jq .login)}"
        gh auth token | docker login ghcr.io -u "$GHCR_USERNAME" --password-stdin
    fi
fi

say "публикация образов с тегом $VERSION"
declare -A DIGESTS
for name in $(image_names); do
    source_image="$(upstream_image "$name")"
    target_image="$(external_image "$name")"
    docker image inspect "$source_image" >/dev/null
    [ "$(docker image inspect "$source_image" --format '{{.Architecture}}')" = "amd64" ] || {
        echo "ОШИБКА: $source_image не linux/amd64" >&2
        exit 1
    }
    docker tag "$source_image" "$target_image"
    if [ "$PREPARE_ONLY" = "1" ]; then
        DIGESTS[$name]="$(docker image inspect "$source_image" --format '{{.Id}}')"
    else
        push_log="$(mktemp)"
        docker push "$target_image" | tee "$push_log"
        DIGESTS[$name]="$(sed -n 's/.*digest: \(sha256:[0-9a-f]*\).*/\1/p' "$push_log" | tail -1)"
        rm -f "$push_log"
        [ -n "${DIGESTS[$name]}" ] || { echo "ОШИБКА: не получен digest $target_image" >&2; exit 1; }
    fi
done

say "пакеты curl для чистой Debian 13 AMD64"
docker run --rm --platform linux/amd64 \
    -v "$OUT/packages:/out" debian:13-slim bash -euo pipefail -c '
        apt-get update -qq
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --download-only curl
        cp /var/cache/apt/archives/*.deb /out/
    '
tar -C "$OUT" -czf "$OUT/packages-debian13-amd64.tar.gz" packages

say "архив исходников $COMMIT"
if [ "$PREPARE_ONLY" = "1" ] && [ -n "$(git -C "$PROJECT_ROOT" status --porcelain)" ]; then
    tar -C "$PROJECT_ROOT" --exclude=.git --exclude=dist --exclude=.env --exclude=data --exclude=certs \
        -czf "$OUT/llmserver-src-$VERSION.tar.gz" .
    tar -C "$PROJECT_ROOT" --exclude=.git --exclude=dist --exclude=.env --exclude=data --exclude=certs \
        -cf - . | tar -C "$OUT/stage" -xf -
else
    git -C "$PROJECT_ROOT" archive --format=tar.gz -o "$OUT/llmserver-src-$VERSION.tar.gz" HEAD
    git -C "$PROJECT_ROOT" archive HEAD | tar -C "$OUT/stage" -xf -
fi
mkdir -p "$OUT/stage/packages"
cp "$OUT/packages"/*.deb "$OUT/stage/packages/"

export VERSION COMMIT PREPARE_ONLY
export MANIFEST_PATH="$OUT/MANIFEST.json"
export GHCR_IMAGE_PREFIX HARBOR_IMAGE_PREFIX GITHUB_REPOSITORY
for name in $(image_names); do
    key="DIGEST_$(printf '%s' "$name" | tr 'a-z-' 'A-Z_')"
    export "$key=${DIGESTS[$name]}"
done
python3 - <<'PY'
import json
import os
from pathlib import Path

prefix = os.environ["GHCR_IMAGE_PREFIX"]
harbor = os.environ["HARBOR_IMAGE_PREFIX"]
version = os.environ["VERSION"]
images = []
for name in ("litellm", "open-webui", "postgres", "redis", "nginx"):
    images.append({
        "name": name,
        "external": f"{prefix}-{name}:{version}",
        "internal": f"{harbor}/{name}:{version}",
        "digest": os.environ.get(f"DIGEST_{name.upper().replace('-', '_')}", ""),
        "architecture": "amd64",
    })
manifest = {
    "version": version,
    "source_commit": os.environ["COMMIT"],
    "source_repository": os.environ["GITHUB_REPOSITORY"],
    "prepared_only": os.environ["PREPARE_ONLY"] == "1",
    "images": images,
}
Path(os.environ["MANIFEST_PATH"]).write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PY

cp "$OUT/MANIFEST.json" "$OUT/stage/MANIFEST.json"
cp "$PROJECT_ROOT/docs/INSTALL-OFFLINE.md" "$OUT/INSTALL-OFFLINE.md"
cp "$OUT/INSTALL-OFFLINE.md" "$OUT/stage/INSTALL-OFFLINE.md"
tar -C "$OUT/stage" -czf "$OUT/llmserver-offline-$VERSION.tar.gz" .

(
    cd "$OUT"
    sha256sum MANIFEST.json INSTALL-OFFLINE.md packages-debian13-amd64.tar.gz \
        "llmserver-src-$VERSION.tar.gz" "llmserver-offline-$VERSION.tar.gz" > SHA256SUMS
    sha256sum "llmserver-offline-$VERSION.tar.gz" > "llmserver-offline-$VERSION.tar.gz.sha256"
)

if [ "$PREPARE_ONLY" = "1" ]; then
    say "подготовка завершена без публикации: $OUT"
    exit 0
fi

say "GitHub Release $VERSION"
assets=()
for path in "$OUT"/*; do
    [ -f "$path" ] && assets+=("$path")
done
gh release create "$VERSION" "${assets[@]}" \
    --repo "$GITHUB_REPOSITORY" \
    --title "Delta LLM Server $VERSION" \
    --notes "Исходный коммит: $COMMIT. Образы опубликованы в GHCR с тем же тегом. Контрольные суммы — в SHA256SUMS."
say "готово: $OUT"
