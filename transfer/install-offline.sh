#!/bin/bash
# Установка одного распакованного релиза из Harbor и GitHub Release/SCP, без Artifact Keeper.
set -euo pipefail
SUITE_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET_ROOT="${INSTALL_ROOT:-/opt/llm-platform}"
PUBLIC_HOST="${PUBLIC_HOST:-10.77.95.88}"
HARBOR_LOGIN="${HARBOR_LOGIN:-1}"
HARBOR_LOGOUT="${HARBOR_LOGOUT:-1}"
HARBOR_REGISTRY="${HARBOR_REGISTRY:-reg.delta.local}"
USER_NAME="$(id -un)"
MANIFEST="$SUITE_ROOT/MANIFEST.json"

fail() { echo "ОШИБКА: $*" >&2; exit 1; }
[ "$(id -u)" != 0 ] || fail "запускайте от обычного пользователя; root-права запрашиваются через sudo"
[ "$(uname -m)" = x86_64 ] || fail "поддерживается только AMD64/x86_64"
. /etc/os-release
[ "${ID:-}:${VERSION_ID:-}" = "debian:13" ] || fail "нужен Debian 13, здесь ${PRETTY_NAME:-неизвестная ОС}"
[ -s "$MANIFEST" ] || fail "нет $MANIFEST"
command -v python3 >/dev/null || fail "нужен python3"
command -v openssl >/dev/null || fail "нужен openssl"
sudo -v

if ! command -v curl >/dev/null 2>&1; then
    echo "== установка curl и зависимостей из локальных пакетов"
    compgen -G "$SUITE_ROOT/packages/*.deb" >/dev/null || fail "нет $SUITE_ROOT/packages/*.deb"
    sudo dpkg -i "$SUITE_ROOT"/packages/*.deb
fi
curl --version >/dev/null || fail "curl не установлен"
systemctl is-active --quiet docker || fail "Docker не активен"
docker compose version >/dev/null 2>&1 || fail "нужен Docker Compose v2"

if ! docker info >/dev/null 2>&1; then
    if ! id -nG "$USER_NAME" | tr ' ' '\n' | grep -qx docker; then
        sudo usermod -aG docker "$USER_NAME"
        echo "== пользователь $USER_NAME добавлен в группу docker"
    fi
    echo "== завершите SSH-сессию, подключитесь заново и повторите команду установки"
    exit 10
fi

mapfile -t IMAGES < <(python3 - "$MANIFEST" <<'PY'
import json
import sys
m = json.load(open(sys.argv[1], encoding="utf-8"))
if m.get("prepared_only"):
    raise SystemExit("ОШИБКА: это подготовительный, ещё не опубликованный манифест")
expected = {"litellm", "open-webui", "postgres", "redis", "nginx"}
images = m.get("images") or []
if len(images) != 5 or {image.get("name") for image in images} != expected:
    raise SystemExit("ОШИБКА: манифест должен содержать пять уникальных образов")
for image in images:
    if image.get("architecture") != "amd64" or not image.get("internal"):
        raise SystemExit("ОШИБКА: неверная запись образа в манифесте")
    if not str(image.get("digest", "")).startswith("sha256:"):
        raise SystemExit("ОШИБКА: нет SHA-256 digest образа в манифесте")
    print(image["name"] + "\t" + image["internal"])
PY
)
[ "${#IMAGES[@]}" -eq 5 ] || fail "в манифесте должно быть пять образов"

logged_in=0
previous_env=""
cleanup() {
    [ -z "$previous_env" ] || rm -f "$previous_env"
    if [ "$logged_in" = 1 ] && [ "$HARBOR_LOGOUT" = 1 ]; then
        docker logout "$HARBOR_REGISTRY" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

if [ "$HARBOR_LOGIN" = 1 ]; then
    echo "== вход в Harbor; используйте robot account только для pull"
    docker login "$HARBOR_REGISTRY"
    logged_in=1
fi

declare -A IMAGE_BY_NAME
for row in "${IMAGES[@]}"; do
    name="${row%%$'\t'*}"
    image="${row#*$'\t'}"
    IMAGE_BY_NAME[$name]="$image"
    echo "== загрузка $image"
    docker pull --platform linux/amd64 "$image"
    [ "$(docker image inspect "$image" --format '{{.Architecture}}')" = amd64 ] || fail "$image не AMD64"
done

echo "== файлы проекта → $TARGET_ROOT"
sudo mkdir -p "$TARGET_ROOT"
sudo chown "$USER_NAME:$(id -gn)" "$TARGET_ROOT"
mkdir -p "$TARGET_ROOT"
if [ "$SUITE_ROOT" != "$TARGET_ROOT" ]; then
    cp -a "$SUITE_ROOT/gateway" "$TARGET_ROOT/"
    cp -a "$SUITE_ROOT/transfer" "$TARGET_ROOT/"
    [ ! -d "$SUITE_ROOT/docs" ] || cp -a "$SUITE_ROOT/docs" "$TARGET_ROOT/"
    cp "$SUITE_ROOT/MANIFEST.json" "$TARGET_ROOT/MANIFEST.json"
fi

if [ "$SUITE_ROOT" != "$TARGET_ROOT" ] && [ -f "$SUITE_ROOT/gateway/certs/fullchain.pem" ]; then
    mkdir -p "$TARGET_ROOT/gateway/certs"
    cp "$SUITE_ROOT/gateway/certs/fullchain.pem" "$TARGET_ROOT/gateway/certs/fullchain.pem"
    cp "$SUITE_ROOT/gateway/certs/privkey.pem" "$TARGET_ROOT/gateway/certs/privkey.pem"
fi

cd "$TARGET_ROOT/gateway"
[ -s certs/fullchain.pem ] || fail "положите сертификат в $TARGET_ROOT/gateway/certs/fullchain.pem"
[ -s certs/privkey.pem ] || fail "положите закрытый ключ в $TARGET_ROOT/gateway/certs/privkey.pem"
chmod 600 certs/privkey.pem
if [[ "$PUBLIC_HOST" =~ ^[0-9.]+$ ]]; then
    openssl x509 -in certs/fullchain.pem -noout -checkip "$PUBLIC_HOST" >/dev/null || fail "сертификат не содержит IP $PUBLIC_HOST в SAN"
else
    openssl x509 -in certs/fullchain.pem -noout -checkhost "$PUBLIC_HOST" >/dev/null || fail "сертификат не содержит DNS $PUBLIC_HOST в SAN"
fi

[ -f .env ] || { cp .env.example .env; chmod 600 .env; }
source scripts/lib.sh
previous_chat_image="$(env_get OPENWEBUI_CUSTOM_IMAGE)"
previous_chat_image="${previous_chat_image:-llm-platform/open-webui:pdf}"
previous_env="$(mktemp)"
cp .env "$previous_env"
env_set PUBLIC_HOST "$PUBLIC_HOST"
env_set TLS_ENABLED true
env_set LITELLM_IMAGE "${IMAGE_BY_NAME[litellm]}"
env_set OPENWEBUI_CUSTOM_IMAGE "${IMAGE_BY_NAME[open-webui]}"
env_set POSTGRES_IMAGE "${IMAGE_BY_NAME[postgres]}"
env_set REDIS_IMAGE "${IMAGE_BY_NAME[redis]}"
env_set NGINX_IMAGE "${IMAGE_BY_NAME[nginx]}"

if [ -d "$(data_dir)/pg" ]; then
    echo "== обновление существующего шлюза"
    OFFLINE_INSTALL=1 ALLOW_DIRTY=1 PREVIOUS_CHAT_IMAGE="$previous_chat_image" PREVIOUS_ENV_FILE="$previous_env" bash upgrade.sh
else
    echo "== первая установка шлюза"
    OFFLINE_INSTALL=1 bash install.sh
fi
