#!/bin/bash
# Запускается в контуре после импорта: Artifact Keeper → проверенный каталог релиза.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:?задайте VERSION, например VERSION=v2026.12.10.1}"
ARCHIVE="llmserver-offline-$VERSION.tar.gz"
WORK="${WORK:-$HOME/llmserver-release-$VERSION}"

mkdir -p "$WORK/download" "$WORK/unpacked"
python3 "$ROOT/transfer/artifact_transfer.py" ak-download \
    --remote-path "$VERSION" --archive "$ARCHIVE" --output "$WORK/download" --auth
rm -rf "$WORK/unpacked"/*
tar -xzf "$WORK/download/$ARCHIVE" -C "$WORK/unpacked"
python3 - "$WORK/unpacked/MANIFEST.json" "$VERSION" <<'PY'
import json
import sys
manifest = json.load(open(sys.argv[1], encoding="utf-8"))
if manifest.get("version") != sys.argv[2]:
    raise SystemExit("ОШИБКА: версия MANIFEST.json не совпадает с запрошенной")
PY

echo "== релиз распакован: $WORK/unpacked"
echo "== следующий шаг: cd $WORK/unpacked && PUBLIC_HOST=${PUBLIC_HOST:-10.77.95.88} bash transfer/install-offline.sh"
