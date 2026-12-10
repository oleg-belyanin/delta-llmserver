#!/bin/bash
set -euo pipefail

TRANSFER_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$TRANSFER_ROOT/.." && pwd)"
GITHUB_REPOSITORY="${GITHUB_REPOSITORY:-oleg-belyanin/delta-llmserver}"
GHCR_IMAGE_PREFIX="${GHCR_IMAGE_PREFIX:-ghcr.io/oleg-belyanin/delta-llmserver}"
HARBOR_IMAGE_PREFIX="${HARBOR_IMAGE_PREFIX:-reg.delta.local/ai}"
HARBOR_REGISTRY="${HARBOR_IMAGE_PREFIX%%/*}"

image_env() {
    grep -E "^$1=" "$PROJECT_ROOT/gateway/.env.example" | tail -1 | cut -d= -f2-
}

external_image() {
    echo "${GHCR_IMAGE_PREFIX}-$1:$VERSION"
}

internal_image() {
    echo "${HARBOR_IMAGE_PREFIX}/$1:$VERSION"
}

upstream_image() {
    case "$1" in
        litellm) image_env LITELLM_IMAGE ;;
        open-webui) echo "llm-platform/open-webui:pdf" ;;
        postgres) image_env POSTGRES_IMAGE ;;
        redis) image_env REDIS_IMAGE ;;
        nginx) image_env NGINX_IMAGE ;;
        *) echo "неизвестный образ: $1" >&2; return 1 ;;
    esac
}

image_names() {
    printf '%s\n' litellm open-webui postgres redis nginx
}

require_version() {
    [[ "${VERSION:-}" =~ ^v[0-9A-Za-z.-]+$ ]] || {
        echo "ОШИБКА: задайте VERSION, например VERSION=v2026.12.10.1" >&2
        exit 1
    }
}

require_docker() {
    docker info >/dev/null 2>&1 || {
        echo "ОШИБКА: Docker недоступен текущему пользователю" >&2
        exit 1
    }
    docker compose version >/dev/null 2>&1 || {
        echo "ОШИБКА: нужен Docker Compose v2" >&2
        exit 1
    }
}
