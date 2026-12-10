#!/bin/bash
# Отозвать ключи владельца (по почте-алиасу) или конкретный ключ: key-revoke.sh ivanov@company.ru | sk-...
set -euo pipefail
source "$(dirname "$0")/lib.sh"
who="${1:-}"; [ -n "$who" ] || fail "использование: key-revoke.sh имя@компания.ru | sk-ключ"
[ "$who" != "$(env_get OPENWEBUI_LITELLM_KEY)" ] && [ "$who" != "$(env_get LITELLM_MASTER_KEY)" ] || fail "служебные ключи платформы не отзываются этим скриптом"
if [[ "$who" == sk-* ]]; then field=keys; else field=key_aliases; fi
body="$(python3 -c 'import json,sys; print(json.dumps({sys.argv[1]: [sys.argv[2]]}))' "$field" "$who")"
resp="$(litellm_call POST /key/delete "$body")" || fail "шлюз отказал: $resp"
say "ключи отозваны: $who"
echo "$resp"
