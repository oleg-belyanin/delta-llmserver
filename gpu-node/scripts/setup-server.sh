#!/bin/bash
# Подготовка сервера к установке: Docker с Compose, драйвер NVIDIA, nvidia-container-toolkit.
# Систему скрипт не обновляет (apt upgrade не вызывается): ставит только перечисленные пакеты.
# Поддерживаются Debian 13 (trixie) и Ubuntu 24.04. Запускать от root, можно повторно — сделанное пропускается.
#
#   cd /opt/llm-platform && sudo bash scripts/setup-server.sh
#
# После установки драйвера нужна перезагрузка: скрипт скажет об этом. После перезагрузки запустите его ещё раз.
# Переменные: SKIP_DRIVER=1 — не ставить драйвер NVIDIA (уже поставлен другим способом);
#             ALLOW_KERNEL_UPDATE=1 — разрешить поставить свежее ядро, если для работающего нет заголовков;
#             ALLOW_SECURE_BOOT=1 — ставить драйвер при включённом Secure Boot (модуль придётся подписать вручную).
set -euo pipefail

say()  { echo "== $*"; }
warn() { echo "ВНИМАНИЕ: $*" >&2; }
fail() { echo "ОШИБКА: $*" >&2; exit 1; }

[ "$(id -u)" = "0" ] || fail "запустите от root: sudo bash scripts/setup-server.sh"
[ "$(uname -m)" = "x86_64" ] || fail "поддерживается только x86_64, здесь $(uname -m)"
. /etc/os-release
case "${ID:-}:${VERSION_ID:-}" in
    debian:13)    nv_repo="debian13" ;;
    ubuntu:24.04) nv_repo="ubuntu2404" ;;
    *) fail "поддерживаются Debian 13 и Ubuntu 24.04, здесь ${PRETTY_NAME:-неизвестная система}" ;;
esac
say "система: $PRETTY_NAME, ядро $(uname -r)"
export DEBIAN_FRONTEND=noninteractive
user="${SUDO_USER:-}"
bak=/var/backups/setup-server
# keep ФАЙЛ — сохранить исходный файл в $bak перед правкой (один раз)
keep() { mkdir -p "$bak"; [ -e "$bak/$(basename "$1")" ] || cp "$1" "$bak/"; }
need_reboot=0

# 1. Неверные записи apt (сайт debian.org вместо зеркала deb.debian.org) ломают apt update — отключаем их
if [ "$ID" = "debian" ]; then
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list; do
        [ -f "$f" ] || continue
        if grep -qE '^[[:space:]]*deb(-src)?[[:space:]].*https?://(www\.)?debian\.org([/[:space:]]|$)' "$f"; then
            keep "$f"
            sed -i -E '/^[[:space:]]*deb(-src)?[[:space:]].*https?:\/\/(www\.)?debian\.org([\/[:space:]]|$)/ s/^/# отключено setup-server.sh (неверный адрес): /' "$f"
            say "в $f отключены записи с адресом debian.org (копия: $bak)"
        fi
    done
    # то же в файлах нового формата (*.sources): неверный адрес убирается из строки URIs, а если других адресов
    # в записи нет, запись выключается целиком (Enabled: no)
    for f in /etc/apt/sources.list.d/*.sources; do
        [ -f "$f" ] || continue
        if grep -qE '^URIs:.*[[:space:]]https?://(www\.)?debian\.org/?([[:space:]]|$)' "$f"; then
            keep "$f"; before="$(cksum < "$f")"
            perl -00 -i -pe 'if (/^URIs:/m) { my $o = $_; s{^(URIs:.*?)[ \t]+https?://(?:www\.)?debian\.org/?(?=[ \t]|$)}{$1}gm while /^URIs:.*[ \t]https?:\/\/(?:www\.)?debian\.org\/?(?:[ \t]|$)/m; if (/^URIs:[ \t]*$/m) { $_ = $o; s/^Enabled:.*\n//m; $_ = "Enabled: no\n" . $_; } }' "$f"
            [ "$before" = "$(cksum < "$f")" ] || say "в $f отключены записи с адресом debian.org (копия: $bak)"
        fi
    done
    # пакеты драйвера NVIDIA зависят от раздела contrib
    if ! grep -rqsE '^[[:space:]]*(deb[[:space:]].*deb\.debian\.org.*[[:space:]]contrib|Components:.*contrib)' /etc/apt/sources.list /etc/apt/sources.list.d/; then
        if grep -qsE '^[[:space:]]*deb[[:space:]].*deb\.debian\.org/debian/?[[:space:]]+trixie[[:space:]]' /etc/apt/sources.list; then
            keep /etc/apt/sources.list
            sed -i -E '/^[[:space:]]*deb[[:space:]].*deb\.debian\.org\/debian\/?[[:space:]]+trixie[[:space:]]/ s/$/ contrib/' /etc/apt/sources.list
            say "в /etc/apt/sources.list добавлен раздел contrib"
        elif grep -qs 'deb\.debian\.org' /etc/apt/sources.list.d/debian.sources; then
            keep /etc/apt/sources.list.d/debian.sources
            sed -i -E '/^Components:/ { /contrib/! s/$/ contrib/ }' /etc/apt/sources.list.d/debian.sources
            say "в /etc/apt/sources.list.d/debian.sources добавлен раздел contrib"
        else
            warn "раздел contrib не найден в настройках apt: если установка драйвера не пройдёт, включите contrib вручную"
        fi
    fi
fi

# 2. Базовые пакеты
say "обновляю списки пакетов"
# это только обновление списков пакетов: сама система и её версия не обновляются
if ! apt-get update -qq; then
    echo "Записи apt с адресами debian.org (неверные — без «deb.» или «security.» в начале):" >&2
    grep -rnE 'https?://(www\.)?debian\.org' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null | grep -v 'отключено setup-server' >&2 || true
    fail "apt-get update завершился с ошибкой (см. выше): пришлите этот вывод разработчику"
fi
say "ставлю базовые пакеты"
apt-get install -y -qq ca-certificates curl git openssl python3 pciutils mokutil iproute2 >/dev/null

# 3. Docker с Compose v2 из официального репозитория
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
if [ -n "$user" ] && [ "$user" != "root" ] && ! id -nG "$user" | tr ' ' '\n' | grep -qx docker; then
    usermod -aG docker "$user"
    say "пользователь $user добавлен в группу docker (нужно выйти из сеанса и войти снова)"
    relogin=1
fi

# 4. Репозиторий NVIDIA (драйвер и nvidia-container-toolkit)
if ! dpkg -s cuda-keyring >/dev/null 2>&1; then
    say "подключаю репозиторий NVIDIA ($nv_repo)"
    tmp="$(mktemp --suffix=.deb)"
    curl -fsSL "https://developer.download.nvidia.com/compute/cuda/repos/$nv_repo/x86_64/cuda-keyring_1.1-1_all.deb" -o "$tmp"
    dpkg -i "$tmp" >/dev/null; rm -f "$tmp"
    apt-get update -qq
fi

# 5. Драйвер NVIDIA (открытые модули ядра: для карт Blackwell нужны именно они)
if [ -e /proc/driver/nvidia/version ] || nvidia-smi -L >/dev/null 2>&1; then
    say "драйвер NVIDIA работает: $(nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv,noheader 2>/dev/null | head -1)"
elif [ "${SKIP_DRIVER:-0}" = "1" ]; then
    warn "SKIP_DRIVER=1: драйвер NVIDIA не ставлю, хотя драйвер не загружен"
elif dpkg -s nvidia-kernel-open-dkms >/dev/null 2>&1; then
    warn "драйвер NVIDIA установлен, но не загружен: перезагрузите сервер (sudo reboot). Если после перезагрузки то же самое, пришлите вывод: sudo dkms status; sudo dmesg | grep -iE 'nvidia|nouveau' | tail -20"
    need_reboot=1
else
    lspci | grep -qi nvidia || fail "видеокарта NVIDIA не найдена (lspci). Если драйвер не нужен, запустите с SKIP_DRIVER=1"
    if mokutil --sb-state 2>/dev/null | grep -qi 'enabled' && [ "${ALLOW_SECURE_BOOT:-0}" != "1" ]; then
        fail "включён Secure Boot: неподписанный модуль драйвера не загрузится. Отключите Secure Boot в BIOS (проще всего) и запустите скрипт снова, либо ALLOW_SECURE_BOOT=1 и подпись модуля вручную"
    fi
    say "ставлю заголовки ядра и драйвер NVIDIA (сборка модуля занимает несколько минут)"
    if ! apt-get install -y -qq "linux-headers-$(uname -r)" >/dev/null 2>&1; then
        # заголовков для работающего ядра в репозитории уже нет. Без них модуль драйвера не собрать; обновление ядра
        # делается только с явного разрешения (ALLOW_KERNEL_UPDATE=1), версия Debian при этом не меняется
        [ "$ID" = "debian" ] || fail "не удалось поставить заголовки ядра linux-headers-$(uname -r)"
        [ "${ALLOW_KERNEL_UPDATE:-0}" = "1" ] || fail "в репозитории нет заголовков для работающего ядра $(uname -r), без них драйвер не собрать. Разрешите поставить свежее ядро той же версии Debian: sudo ALLOW_KERNEL_UPDATE=1 bash scripts/setup-server.sh"
        say "ставлю свежее ядро и его заголовки (версия Debian не меняется)"
        apt-get install -y -qq linux-image-amd64 linux-headers-amd64 >/dev/null || fail "не удалось поставить ядро и заголовки (linux-image-amd64, linux-headers-amd64)"
    fi
    apt-get install -y -qq dkms >/dev/null
    apt-get install -y nvidia-driver-cuda nvidia-kernel-open-dkms 2>&1 | tail -5
    dkms status 2>/dev/null | grep -i nvidia || warn "dkms не показывает модуль nvidia: проверьте вывод выше"
    say "драйвер NVIDIA установлен"
    need_reboot=1
fi

# 6. nvidia-container-toolkit: доступ контейнеров к видеокарте
if ! dpkg -s nvidia-container-toolkit >/dev/null 2>&1; then
    say "ставлю nvidia-container-toolkit"
    apt-get install -y -qq nvidia-container-toolkit >/dev/null
fi
if ! docker info 2>/dev/null | grep -qi nvidia; then
    nvidia-ctk runtime configure --runtime=docker >/dev/null
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then systemctl restart docker; fi
    say "среда NVIDIA подключена к Docker"
else
    say "среда NVIDIA уже подключена к Docker"
fi

# 7. Итог
echo
if [ "$need_reboot" = "1" ]; then
    cat <<MSG
== Почти готово. Перезагрузите сервер, чтобы загрузился драйвер NVIDIA:
     sudo reboot
   После перезагрузки проверьте видеокарту и сервер:
     nvidia-smi    # необязательно: показывает карту и драйвер
     cd $(cd "$(dirname "$0")/.." && pwd) && bash scripts/preflight.sh
MSG
else
    cat <<MSG
== Сервер подготовлен.${relogin:+ Выйдите из сеанса и войдите снова (группа docker).}
   Проверка:   cd $(cd "$(dirname "$0")/.." && pwd) && bash scripts/preflight.sh
   Установка:  bash install.sh
MSG
fi
