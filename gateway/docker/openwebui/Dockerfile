# Open WebUI с библиотекой pypdfium2: ей фильтр config/functions/pdf_pages.py превращает страницы pdf в картинки.
# Версия закреплена. Online install.sh / upgrade.sh собирают образ на сервере (нужен PyPI).
# OFFLINE_INSTALL=1 пропускает сборку и использует готовый OPENWEBUI_CUSTOM_IMAGE.
ARG OPENWEBUI_IMAGE=ghcr.io/open-webui/open-webui:v0.13.3
FROM ${OPENWEBUI_IMAGE}
RUN pip install --no-cache-dir pypdfium2==5.15.1

# Разрешаем стартовые поправки только в затронутых файлах образа.
RUN groupadd -g 10001 deltachat && useradd -m -u 10001 -g 10001 deltachat \
    && chown 10001:10001 /app/backend/open_webui/env.py /app/backend/open_webui/routers/files.py /app/build/index.html \
    && chown -R 10001:10001 /app/backend/open_webui/static /app/backend/data
RUN find /app/build/_app/immutable -name '*.js' -exec grep -lF 'showChangelog??!0' {} + | xargs -r chown 10001:10001
ENV HOME=/home/deltachat
USER 10001:10001
