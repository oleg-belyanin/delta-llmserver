#!/bin/bash
# Выдать личный ключ API.
#   bash scripts/key-create.sh ivanov@company.ru [--days 90] [--rpm 30] [--tpm 100000] [--parallel 2] [--models qwen3.8,form13]
# Без --models ключ работает со всеми моделями. Ключ показывается один раз — передайте его владельцу.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
owner="${1:-}"; [ -n "$owner" ] && [ "${owner#--}" = "$owner" ] || fail "использование: key-create.sh имя@компания.ru [--days N] [--rpm N] [--tpm N] [--parallel N] [--models a,b]"
shift
days=90; rpm=30; tpm=100000; parallel=2; models=""
while [ $# -gt 0 ]; do
    case "$1" in
        --days) days="$2" ;; --rpm) rpm="$2" ;; --tpm) tpm="$2" ;; --parallel) parallel="$2" ;; --models) models="$2" ;;
        *) fail "неизвестный параметр $1" ;;
    esac
    shift 2 || fail "у параметра нет значения"
done
for v in "$days" "$rpm" "$tpm" "$parallel"; do [[ "$v" =~ ^[0-9]+$ ]] || fail "числовые параметры должны быть целыми числами"; done

body="$(python3 -c '
import json, sys
owner, days, rpm, tpm, par, models = sys.argv[1:7]
b = {"key_alias": owner, "user_id": owner, "duration": days + "d", "rpm_limit": int(rpm), "tpm_limit": int(tpm),
     "max_parallel_requests": int(par), "metadata": {"owner": owner}}
if models: b["models"] = [m.strip() for m in models.split(",") if m.strip()]
print(json.dumps(b))' "$owner" "$days" "$rpm" "$tpm" "$parallel" "$models")"
resp="$(litellm_call POST /key/generate "$body")" || fail "шлюз отказал: $resp"
key="$(echo "$resp" | json_get "d['key']")"
cat <<MSG
== Ключ для $owner (срок $days дн., $rpm запросов/мин, $tpm токенов/мин, одновременно $parallel)
   Ключ:   $key
   Адрес:  $(public_url api)/v1
   Модели: ${models:-все}
   Пример: curl $(public_url api)/v1/chat/completions -H "Authorization: Bearer $key" -H 'Content-Type: application/json' -d '{"model":"qwen3.8","messages":[{"role":"user","content":"Привет"}]}'
   Ключ больше нигде не показывается. Отозвать: bash scripts/key-revoke.sh $owner
MSG
