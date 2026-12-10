#!/bin/bash
# Запуск Open WebUI с четырьмя поправками:
#  1. приложение само дописывает к WEBUI_NAME « (Open WebUI)»: строка отключается, в заголовке только «DeltaChat»;
#  2. картинки чат загружает запросом ?process=false, и он обходит фильтр форматов: добавляется проверка,
#     что картинка имеет расширение из CHAT_IMAGE_EXTENSIONS (по умолчанию png, jpg, jpeg);
#  3. pdf при загрузке не разбираются (ни Tika, ни встроенным разбором): их страницы превращает в картинки
#     фильтр config/functions/pdf_pages.py, а загрузка сразу получает статус «готово».
#  4. отключено окно «Что нового» (администраторы видят его после каждого обновления) и убрана ссылка на манифест,
#     чтобы браузер не предлагал установить чат как приложение.
# Условие лицензии Open WebUI: замена названия и логотипа допустима, пока в системе не более 50 пользователей
# за любые 30 дней (иначе нужна лицензия правообладателя). См. README, раздел «Лицензия чата».
# Образ при этом не пересобирается: поправка накладывается при каждом старте контейнера.
set -eu
BACKEND="${OWUI_BACKEND_DIR:-/app/backend}"
ENV_PY="$BACKEND/open_webui/env.py"
python3 - "$ENV_PY" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
old = "    WEBUI_NAME += ' (Open WebUI)'"
if old in s:
    open(p, "w", encoding="utf-8").write(s.replace(old, "    pass"))
    print("[deltachat] приписка (Open WebUI) убрана из названия")
elif "    pass" in s and "WEBUI_NAME != 'Open WebUI'" in s:
    print("[deltachat] приписка уже убрана")
else:
    print("[deltachat] ВНИМАНИЕ: код приложения изменился, приписку убрать не удалось (название останется с припиской)", file=sys.stderr)
PY
FILES_PY="$BACKEND/open_webui/routers/files.py"
python3 - "$FILES_PY" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
anchor = "        file_extension = file_extension[1:].lower() if file_extension else ''\n"
marker = "# deltachat: image whitelist"
patch = anchor + (
    "        " + marker + "\n"
    "        if not process:\n"
    "            _img_ok = [e.strip().lower().lstrip('.') for e in os.environ.get('CHAT_IMAGE_EXTENSIONS', 'png,jpg,jpeg').split(',') if e.strip()]\n"
    "            if _img_ok and file_extension not in _img_ok:\n"
    "                raise HTTPException(\n"
    "                    status_code=status.HTTP_400_BAD_REQUEST,\n"
    "                    detail=ERROR_MESSAGES.DEFAULT(f'File type {file_extension} is not allowed'),\n"
    "                )\n"
)
if marker in s:
    print("[deltachat] фильтр картинок уже включён")
elif s.count(anchor) == 1 and "\nimport os" in s:
    open(p, "w", encoding="utf-8").write(s.replace(anchor, patch))
    print("[deltachat] фильтр картинок включён: только " + __import__("os").environ.get("CHAT_IMAGE_EXTENSIONS", "png,jpg,jpeg"))
else:
    sys.exit("[deltachat] Не удалось применить фильтр форматов изображений")
PY
python3 - "$FILES_PY" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
anchor = "            await Files.update_file_data_by_id(file_item.id, {'status': 'processing'}, db=db_session)\n"
marker = "# deltachat: pdf skip"
patch = (
    "            " + marker + "\n"
    "            if (file_item.filename or '').lower().endswith('.pdf'):\n"
    "                await Files.update_file_data_by_id(file_item.id, {'status': 'completed', 'error': None}, db=db_session)\n"
    "                return\n"
) + anchor
if marker in s:
    print("[deltachat] pdf при загрузке уже не разбираются")
elif s.count(anchor) == 1:
    open(p, "w", encoding="utf-8").write(s.replace(anchor, patch))
    print("[deltachat] pdf при загрузке не разбираются (их читает фильтр pdf_pages)")
else:
    print("[deltachat] ВНИМАНИЕ: код приложения изменился, поправку для pdf применить не удалось", file=sys.stderr)
PY
BUILD="${OWUI_BUILD_DIR:-/app/build}"
python3 - "$BUILD" <<'PY'
import glob, os, re, sys
b = sys.argv[1]
# окно «Что нового» после каждого обновления: по умолчанию выключено (администратор может включить в настройках)
patched = already = 0
for p in glob.glob(os.path.join(b, "_app", "immutable", "**", "*.js"), recursive=True):
    s = open(p, encoding="utf-8").read()
    if "showChangelog??!0" in s:
        open(p, "w", encoding="utf-8").write(s.replace("showChangelog??!0", "showChangelog??!1"))
        patched += 1
    elif "showChangelog??!1" in s:
        already += 1
if patched:
    print("[deltachat] окно «Что нового» отключено")
elif already:
    print("[deltachat] окно «Что нового» уже отключено")
else:
    print("[deltachat] ВНИМАНИЕ: код приложения изменился, окно «Что нового» отключить не удалось", file=sys.stderr)
# установка как приложения: без манифеста браузер не предлагает «Установить» в адресной строке
idx = os.path.join(b, "index.html")
s = open(idx, encoding="utf-8").read()
s2 = re.sub(r'<link rel="manifest"[^>]*>', "", s)
if s2 != s:
    open(idx, "w", encoding="utf-8").write(s2)
    print("[deltachat] ссылка на манифест приложения убрана")
elif 'rel="manifest"' in s:
    print("[deltachat] ВНИМАНИЕ: ссылку на манифест убрать не удалось", file=sys.stderr)
else:
    print("[deltachat] ссылка на манифест уже убрана")
PY
cd "$BACKEND"
# shellcheck disable=SC2086
exec ${OWUI_START:-bash start.sh}
