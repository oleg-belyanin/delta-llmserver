#!/bin/bash
# Подготовка машины шлюза: Docker с Compose v2. GPU и драйвер NVIDIA здесь не нужны.
# Поддерживаются Debian 13 и Ubuntu 24.04 (x86_64). Запускать от root, повтор безопасен.
set -euo pipefail
say()  { echo "== $*"; }
fail() { echo "ОШИБКА: $*" >&2; exit 1; }

[ "$(id -u)" = "0" ] || fail "запустите от root: sudo bash scripts/setup-server.sh"
[ "$(uname -m)" = "x86_64" ] || fail "поддерживается только x86_64"
. /etc/os-release
case "${ID:-}:${VERSION_ID:-}" in
    debian:13|ubuntu:24.04) ;;
    *) fail "поддерживаются Debian 13 и Ubuntu 24.04, здесь ${PRETTY_NAME:-неизвестная система}" ;;
esac
say "система: $PRETTY_NAME"
export DEBIAN_FRONTEND=noninteractive
user="${SUDO_USER:-}"

apt-get update -qq
apt-get install -y -qq ca-certificates curl git openssl python3 iproute2 >/dev/null

if docker compose version >/dev/null 2>&1; then
    say "Docker уже установлен: $(docker --version)"
else
    say "ставлю Docker"
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL "https://download.docker.com/linux/$ID/gpg" -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    printf 'Types: deb\nURIs: https://download.docker.com/linux/%s\nSuites: %s\nComponents: stable\nSigned-By: /etc/apt/keyrings/docker.asc\n' \
        "$ID" "$VERSION_CODENAME" > /etc/apt/sources.list.d/docker.sources
    apt-get update -qq
    apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin >/dev/null
    say "Docker установлен: $(docker --version)"
fi
if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then systemctl enable --now docker >/dev/null 2>&1 || true; fi
relogin=""
if [ -n "$user" ] && [ "$user" != "root" ] && ! id -nG "$user" | tr ' ' '\n' | grep -qx docker; then
    usermod -aG docker "$user"
    say "пользователь $user добавлен в группу docker"
    relogin=1
fi

cat <<MSG

== Машина шлюза подготовлена.${relogin:+ Выйдите из сеанса и войдите снова (группа docker).}
   Проверка:   cd $(cd "$(dirname "$0")/.." && pwd) && bash scripts/preflight.sh
   Установка:  bash install.sh
MSG
