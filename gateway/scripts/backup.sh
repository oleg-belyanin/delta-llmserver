#!/bin/bash
# Публикуем только целые наборы. Для согласованного снимка остановите запись на шлюзе.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
umask 077
dd="$(data_dir)"
dir="${BACKUP_DIR:-$dd/backups}"
keep="${BACKUP_KEEP:-14}"
[[ "$keep" =~ ^[1-9][0-9]*$ ]] || fail "BACKUP_KEEP должен быть положительным целым"
[ -d "$dd/openwebui" ] || fail "нет каталога Open WebUI"
mkdir -p "$dd/backups"
[ -d "$dir" ] || fail "проверьте подключение BACKUP_DIR"
stage="$(mktemp -d "$dd/backups/.stage.XXXXXXXX")"
partial=""
cleanup() {
    rm -rf -- "$stage"
    if [ -n "$partial" ]; then rm -f -- "$partial"; fi
}
trap cleanup EXIT
for db in litellm openwebui; do
    "${COMPOSE[@]}" exec -T postgres pg_dump -U llm -Fc "$db" > "$stage/$db.dump"
    "${COMPOSE[@]}" exec -T postgres pg_restore --list < "$stage/$db.dump" >/dev/null
done
cp .env "$stage/.env"
chmod 600 "$stage/.env"
# Файлы контейнера могут принадлежать root. Читаем том даже при остановленном чате.
"${COMPOSE[@]}" run --rm -T --no-deps --user 0:0 --entrypoint tar open-webui -C /app/backend/data -cf - . > "$stage/openwebui.tar"
tar -tf "$stage/openwebui.tar" >/dev/null
partial="$(mktemp "$dir/.partial.XXXXXXXX")"
name="gateway-$(date +%Y%m%d-%H%M%S)-${partial##*.}.tar"
if [ -n "${BACKUP_RECIPIENT:-}" ]; then
    tar -C "$stage" -cf - . | age -r "$BACKUP_RECIPIENT" > "$partial"
    name+=".age"
else
    tar -C "$stage" -cf "$partial" .
fi
mv "$partial" "$dir/$name"
partial=""
# Не затрагиваем старый формат и резервные копии для отката обновлений.
python3 - "$dir" "$keep" <<'PYROTATE'
import pathlib
import re
import sys

pattern = re.compile(r"gateway-[0-9]{8}-[0-9]{6}-[a-zA-Z0-9]{8}\.tar(?:\.age)?")
archives = sorted(
    (p for p in pathlib.Path(sys.argv[1]).iterdir() if pattern.fullmatch(p.name)),
    key=lambda p: p.stat().st_mtime_ns,
)
for archive in archives[:-int(sys.argv[2])]:
    archive.unlink()
PYROTATE
say "копия готова: $dir/$name"
