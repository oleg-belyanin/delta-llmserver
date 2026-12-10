#!/bin/bash
# Завести пользователя веб-чата: логин и пароль выдаёт администратор.
#   bash scripts/user-create.sh ivanov [--name "Иван Петров"] [--role user|admin] [--password ПАРОЛЬ]
# Короткий логин дополняется доменом LOGIN_DOMAIN из .env (приложение требует вид имя@домен; почтовый ящик не нужен).
# Без --password пароль создаётся случайный и показывается один раз. То же можно сделать в чате:
# Панель администратора → Пользователи → «+».
set -euo pipefail
source "$(dirname "$0")/lib.sh"
login="${1:-}"; [ -n "$login" ] && [ "${login#--}" = "$login" ] || fail "использование: user-create.sh ivanov [--name \"Иван Петров\"] [--role user|admin] [--password ПАРОЛЬ]"
shift
name=""; role="user"; password=""
while [ $# -gt 0 ]; do
    case "$1" in
        --name) name="$2" ;; --role) role="$2" ;; --password) password="$2" ;;
        *) fail "неизвестный параметр $1" ;;
    esac
    shift 2 || fail "у параметра нет значения"
done
case "$role" in user|admin) ;; *) fail "роль: user или admin" ;; esac
login="$(echo "$login" | tr '[:upper:]' '[:lower:]')"
[[ "$login" == *@* ]] || login="$login@$(env_get LOGIN_DOMAIN)"
[ -n "$name" ] || name="${login%@*}"
[ -n "$password" ] || password="$(python3 -c "import secrets; a='ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789'; print(''.join(secrets.choice(a) for _ in range(12)))")"
[ "${#password}" -ge 8 ] || fail "пароль короче 8 знаков"

tok="$(chat_token)"; [ -n "$tok" ] || fail "не удалось войти администратором в чат (проверьте WEBUI_ADMIN_EMAIL и WEBUI_ADMIN_PASSWORD в .env)"
body="$(python3 -c 'import json,sys; print(json.dumps({"name": sys.argv[1], "email": sys.argv[2], "password": sys.argv[3], "role": sys.argv[4]}))' "$name" "$login" "$password" "$role")"
out="$(mktemp)"
code="$(curl -sk -m 30 -o "$out" -w '%{http_code}' -X POST "$(chat_base)/api/v1/auths/add" -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' -d "$body")"
if [ "$code" != "200" ]; then
    detail="$(json_get "d.get('detail','')" < "$out" 2>/dev/null || cat "$out")"; rm -f "$out"
    fail "чат отказал (HTTP $code): $detail"
fi
rm -f "$out"
cat <<MSG
== Пользователь создан
   Адрес чата: $(public_url chat)
   Логин:      $login
   Пароль:     $password
   Имя:        $name   Роль: $role
   Пароль показан один раз. Пользователь может сменить его сам: Настройки → Учётная запись.
MSG
