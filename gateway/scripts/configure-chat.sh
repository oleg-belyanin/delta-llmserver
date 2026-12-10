#!/bin/bash
# Настройка доступа в веб-чате через его API (идемпотентно):
#  • самостоятельная регистрация: по умолчанию закрыта (WEBUI_ALLOW_SIGNUP=false), пользователей заводит администратор;
#  • новые учётные записи получают роль «ожидает» и ничего не видят, пока администратор не откроет доступ;
#  • поле «Электронная почта» в интерфейсе называется «Логин»;
#  • подсказки под строкой чата — из config/prompt-suggestions.json (чат показывает случайные из списка);
#  • документы: форматы из CHAT_DOC_EXTENSIONS (pdf, docx, txt, md); текст docx/txt/md целиком идёт в запрос к модели,
#    а pdf превращает в картинки страниц фильтр config/functions/pdf_pages.py (без распознавания текста).
# Нужно потому, что Open WebUI сам меняет настройку регистрации после создания первого администратора.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
base="$(chat_base)"
allow="$(env_get WEBUI_ALLOW_SIGNUP)"; allow="${allow:-false}"

tok="$(chat_token)"
[ -n "$tok" ] || { warn "не удалось войти администратором в чат (пароль в .env изменён?). Настройте вручную: Панель администратора → Настройки → Основные"; exit 1; }

models_response="$(curl -fsSk -m 30 "$(api_base)/v1/models" -H "Authorization: Bearer $(env_get OPENWEBUI_LITELLM_KEY)")" || fail "не удалось получить список моделей со шлюза"
default_model="$(printf '%s' "$models_response" | python3 -c '
import json, sys
names = sorted(m.get("id", "") for m in json.load(sys.stdin).get("data", []) if m.get("id"))
print("qwen3.8" if "qwen3.8" in names else (names[0] if names else ""))')" || fail "шлюз вернул некорректный список моделей"

cfg="$(curl -sk -m 30 "$base/api/v1/auths/admin/config" -H "Authorization: Bearer $tok")"
new="$(echo "$cfg" | python3 -c '
import sys, json
d = json.load(sys.stdin)
d["ENABLE_SIGNUP"] = sys.argv[1] == "true"
d["DEFAULT_USER_ROLE"] = "pending"
# свои подписи полей: вход по логину (технически это поле почты — приложение требует вид имя@домен)
tr = d.get("I18N") or {}
for lang in ("ru-RU", "ru", "en-US", "en-GB", "en"):
    t = dict(tr.get(lang) or {})
    if lang.startswith("ru"):
        t.update({"Email": "Логин", "Enter Your Email": "Введите ваш логин",
                  "No models found": "Модели пока не подключены", "No models available": "Модели пока не подключены",
                  "No models accessible": "Модели пока не подключены"})
    else:
        t.update({"Email": "Login", "Enter Your Email": "Enter your login",
                  "No models found": "No models connected yet", "No models available": "No models connected yet",
                  "No models accessible": "No models connected yet"})
    tr[lang] = t
d["I18N"] = tr
print(json.dumps(d))' "$allow")"
code="$(curl -sk -m 30 -o /dev/null -w '%{http_code}' -X POST "$base/api/v1/auths/admin/config" -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' -d "$new")"
[ "$code" = "200" ] || fail "не удалось применить настройки доступа в чате (HTTP $code)"
if [ "$allow" = "true" ]; then say "самостоятельная регистрация открыта, новые пользователи получают роль «ожидает»"; else say "самостоятельная регистрация закрыта: пользователей заводит администратор (scripts/user-create.sh или Панель администратора → Пользователи)"; fi

# --- документы (настройки чата хранятся в его базе, поэтому применяем через API, а не только переменными) ---
rag="$(python3 -c '
import json, sys
exts = [e.strip().lower().lstrip(".") for e in sys.argv[1].split(",") if e.strip()]
print(json.dumps({"CONTENT_EXTRACTION_ENGINE": "", "BYPASS_EMBEDDING_AND_RETRIEVAL": True,
                  "ALLOWED_FILE_EXTENSIONS": exts, "FILE_MAX_SIZE": int(sys.argv[2]), "FILE_MAX_COUNT": int(sys.argv[3])}))' \
    "$(env_get CHAT_DOC_EXTENSIONS)" "$(env_get CHAT_DOC_MAX_MB)" "$(env_get CHAT_DOC_MAX_COUNT)")"
code="$(curl -sk -m 30 -o /dev/null -w '%{http_code}' -X POST "$base/api/v1/retrieval/config/update" -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' -d "$rag")"
[ "$code" = "200" ] || fail "не удалось применить настройки документов (HTTP $code)"
say "документы: $(env_get CHAT_DOC_EXTENSIONS), не больше $(env_get CHAT_DOC_MAX_MB) МБ и $(env_get CHAT_DOC_MAX_COUNT) файлов в сообщении"

# --- фильтр «pdf в картинки страниц» (устанавливается или обновляется, включается для всех моделей) ---
fn_id="pdf_pages"
fn_body="$(python3 -c '
import json, sys
code = open(sys.argv[1], encoding="utf-8").read()
print(json.dumps({"id": sys.argv[2], "name": "PDF в картинки страниц", "content": code,
                  "meta": {"description": "Страницы pdf передаются модели картинками вместе с текстовым слоем"}}))' config/functions/pdf_pages.py "$fn_id")"
exists="$(curl -sk -m 30 -o /dev/null -w '%{http_code}' "$base/api/v1/functions/id/$fn_id" -H "Authorization: Bearer $tok")"
if [ "$exists" = "200" ]; then fn_path="/api/v1/functions/id/$fn_id/update"; else fn_path="/api/v1/functions/create"; fi
code="$(curl -sk -m 60 -o /dev/null -w '%{http_code}' -X POST "$base$fn_path" -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' -d "$fn_body")"
[ "$code" = "200" ] || fail "не удалось установить фильтр pdf_pages (HTTP $code)"
state="$(curl -sk -m 30 "$base/api/v1/functions/id/$fn_id" -H "Authorization: Bearer $tok" | json_get "str(d.get('is_active')) + ' ' + str(d.get('is_global'))")"
[[ "$state" == "True "* ]] || curl -sk -m 30 -o /dev/null -X POST "$base/api/v1/functions/id/$fn_id/toggle" -H "Authorization: Bearer $tok"
[[ "$state" == *" True" ]] || curl -sk -m 30 -o /dev/null -X POST "$base/api/v1/functions/id/$fn_id/toggle/global" -H "Authorization: Bearer $tok"
state="$(curl -sk -m 30 "$base/api/v1/functions/id/$fn_id" -H "Authorization: Bearer $tok" | json_get "str(d.get('is_active')) + ' ' + str(d.get('is_global'))")"
[ "$state" = "True True" ] || fail "фильтр pdf_pages установлен, но не включён для всех моделей (состояние: $state)"
say "фильтр pdf_pages включён: страницы pdf передаются модели картинками"

# --- режим «текст документа прямо в запросе» для всех моделей (без вызова инструментов чата моделью) ---
models_cfg="$(curl -sk -m 30 "$base/api/v1/configs/models" -H "Authorization: Bearer $tok" | python3 -c '
import sys, json
d = json.load(sys.stdin)
p = d.get("DEFAULT_MODEL_PARAMS") or {}
p["function_calling"] = "legacy"
d["DEFAULT_MODEL_PARAMS"] = p
d["DEFAULT_MODELS"] = sys.argv[1]
print(json.dumps(d))' "$default_model")"
code="$(curl -sk -m 30 -o /dev/null -w '%{http_code}' -X POST "$base/api/v1/configs/models" -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' -d "$models_cfg")"
[ "$code" = "200" ] || fail "не удалось применить параметры моделей в чате (HTTP $code)"
say "документы и картинки передаются модели прямо в запросе"

# --- модель служебных задач (заголовки чатов): чат хранит её в базе, после смены модели переменная окружения не действует ---
task_cfg="$(curl -sk -m 30 "$base/api/v1/tasks/config" -H "Authorization: Bearer $tok" | python3 -c '
import sys, json
d = json.load(sys.stdin)
d["TASK_MODEL_EXTERNAL"] = sys.argv[1] or None
d["ENABLE_TITLE_GENERATION"] = bool(sys.argv[1])
for key in ("ENABLE_AUTOCOMPLETE_GENERATION", "ENABLE_FOLLOW_UP_GENERATION", "ENABLE_TAGS_GENERATION",
            "ENABLE_SEARCH_QUERY_GENERATION", "ENABLE_RETRIEVAL_QUERY_GENERATION"):
    d[key] = False
print(json.dumps(d))' "$default_model" 2>/dev/null || true)"
code="000"
[ -n "$task_cfg" ] && code="$(curl -sk -m 30 -o /dev/null -w '%{http_code}' -X POST "$base/api/v1/tasks/config/update" -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' -d "$task_cfg")"
if [ "$code" != "200" ]; then
    warn "не удалось настроить служебные задачи чата (HTTP $code). Проверьте вручную: Панель администратора → Настройки → Интерфейс"
elif [ -n "$default_model" ]; then
    say "модель по умолчанию и служебных задач чата: $default_model"
else
    say "модели пока не подключены; фоновая генерация отключена, история и управление доступны"
fi

# --- подсказки под строкой чата: задачи охранной организации (чат при каждом открытии берёт случайные из списка) ---
if [ -f config/prompt-suggestions.json ]; then
    body="$(python3 -c 'import json,sys; print(json.dumps({"suggestions": json.load(open(sys.argv[1], encoding="utf-8")), "i18n": {}}))' config/prompt-suggestions.json)"
    code="$(curl -sk -m 30 -o /dev/null -w '%{http_code}' -X POST "$base/api/v1/configs/suggestions" -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' -d "$body")"
    [ "$code" = "200" ] || fail "не удалось загрузить подсказки чата (HTTP $code)"
    say "подсказки под строкой чата: $(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1], encoding="utf-8"))))' config/prompt-suggestions.json) шт."
fi
