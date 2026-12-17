# Установка выпуска на gateway

Инструкция выполняется на Debian 13 AMD64. Текущий перенос использует GitHub Release на целевом сервере и внутренний Harbor по [TRANSFER.md](TRANSFER.md), без Artifact Keeper. При закрытом внешнем канале архив и его сумма переносятся через согласованный SCP. Во время самой установки внешний интернет не используется.

## 1. Подготовить TLS

Первоначальный адрес шлюза — `https://10.77.95.88`; зарегистрированное основное DNS-имя — `llmgate.delta.local`. Занятый `chat.delta.local` не используется. Нужны PEM-файлы:

- `fullchain.pem` — сертификат сервера и промежуточная цепочка;
- `privkey.pem` — отдельный закрытый ключ без парольной фразы.

SAN сертификата должен содержать `iPAddress:10.77.95.88` и `DNS:llmgate.delta.local`. Администраторы передали файлы в `/home/llm/`; перед копированием проверьте их фактические имена, соответствие ключа и SAN. Корневой `delta-AUS-CA` должен быть установлен в системном хранилище; это отдельный сертификат доверия, а не серверный сертификат шлюза.

## 2. Получить и проверить выпуск

### 2.1. Скачивание непосредственно из GitHub Release

На `10.77.95.88`, из каталога исходников:

```bash
cd /home/llm/llmserver-transfer
VERSION=v2026.12.10.1
VERSION="$VERSION" bash transfer/download-internal.sh
```

Скрипт скачивает все файлы выбранного Release, проверяет каждую запись `SHA256SUMS`, распаковывает офлайн-архив и сверяет версию `MANIFEST.json`. Токен Artifact Keeper не запрашивается. Для приватного GitHub-репозитория используйте `GITHUB_AUTH=1`: GitHub token будет запрошен скрытым вводом.

Результат распаковывается в `$HOME/llmserver-release-<VERSION>/unpacked`.

### 2.2. Перенос через SCP без внешнего канала

Если GitHub с внутреннего сервера недоступен, передайте через согласованный SCP два файла из Release:

```text
llmserver-offline-<VERSION>.tar.gz
llmserver-offline-<VERSION>.tar.gz.sha256
```

Поместите их в отдельный каталог и выполните на Debian:

```bash
VERSION=v2026.12.10.1
WORK="$HOME/llmserver-release-$VERSION"
mkdir -p "$WORK/download" "$WORK/unpacked"
cd "$WORK/download"
sha256sum -c "llmserver-offline-$VERSION.tar.gz.sha256"
tar -xzf "llmserver-offline-$VERSION.tar.gz" -C "$WORK/unpacked"
```

После проверки перейдите к разделу 3. Не распаковывайте архив при ошибке контрольной суммы.

## 3. Установить сертификат шлюза

```bash
cd "$HOME/llmserver-release-$VERSION/unpacked"
mkdir -p gateway/certs
```

Задайте фактические пути к серверному сертификату и ключу, затем установите их с владельцем текущего пользователя. Команда подходит и для root-owned исходных файлов:

```bash
CERT_SOURCE=/home/llm/fullchain.pem
KEY_SOURCE=/home/llm/privkey.pem
sudo install -m 600 -o "$(id -un)" -g "$(id -gn)" "$CERT_SOURCE" gateway/certs/fullchain.pem
sudo install -m 600 -o "$(id -un)" -g "$(id -gn)" "$KEY_SOURCE" gateway/certs/privkey.pem
```

Для текущего первичного запуска фактические значения: `CERT_SOURCE=/home/llm/llmgate.pem` и `KEY_SOURCE=/home/llm/keyllm.pem`. Если выданы согласованные `fullchain.pem` и `privkey.pem`, используйте их. Корневой `ca.crt` и непроверенный `callm.pem` как серверный сертификат не применяются.

Скопируйте полученные файлы в:

```text
gateway/certs/fullchain.pem
gateway/certs/privkey.pem
```

Например, с Windows Server можно использовать `scp.exe` во временный домашний каталог, затем переместить файлы в указанные пути. Закрытый ключ не помещайте в Git или общий архив.

## 4. Установить или обновить шлюз

```bash
PUBLIC_HOST=10.77.95.88 bash transfer/install-offline.sh
```

Скрипт:

1. Проверяет Debian 13 AMD64 и обязательные утилиты.
2. При отсутствии `curl` ставит его и зависимости из локальных `.deb`.
3. Проверяет Docker и при необходимости добавляет пользователя в группу `docker`.
4. Если группа изменилась, завершает работу с кодом 10: нужно переподключиться по SSH и повторить команду.
5. Запрашивает Harbor robot account только для pull.
6. Получает пять образов `reg.delta.local/ai/...:<VERSION>` и проверяет AMD64.
7. Копирует файлы в `/opt/llm-platform`, не удаляя существующие `.env`, `data/` и `certs/`.
8. Проверяет соответствие сертификата значению `PUBLIC_HOST`.
9. Устанавливает внутренние имена образов в `gateway/.env`.
10. При первой установке вызывает `install.sh`, при обновлении — `upgrade.sh` с копиями баз.
11. Запускает обязательный smoke-test и после успеха завершает Harbor-сессию.

Никакие внешние `docker pull`, Docker build, PyPI и APT не выполняются. Open WebUI получает `OFFLINE_MODE=true`, `HF_HUB_OFFLINE=1` и `TRANSFORMERS_OFFLINE=1`.

Если Harbor-сессия уже настроена и не должна завершаться:

```bash
PUBLIC_HOST=10.77.95.88 HARBOR_LOGIN=0 HARBOR_LOGOUT=0 \
  bash transfer/install-offline.sh
```

## 5. Проверить результат

```bash
cd /opt/llm-platform/gateway
docker compose ps
bash scripts/smoke-test.sh
```

Адреса:

- чат: `https://10.77.95.88/`;
- API: `https://10.77.95.88:8443/v1`;
- администрирование LiteLLM: `https://10.77.95.88:9443/ui/` либо `https://llmgate.delta.local:9443/ui/`, логин `admin`, отдельный пароль `LITELLM_UI_PASSWORD`; SSH-туннель не требуется.

`PROXY_BASE_URL` автоматически задаётся равным публичному HTTPS-origin LiteLLM UI, чтобы ссылки-приглашения не формировались с `http://`. Для уже работающего стека после установки обновлённых файлов примените:

```bash
cd /opt/llm-platform/gateway
bash -c 'source scripts/lib.sh; env_set PROXY_BASE_URL "$(public_url ui)"'
docker compose up -d --force-recreate litellm
```

Пересоздание LiteLLM может прервать активные ответы моделей. После входа создайте новую тестовую ссылку-приглашение и убедитесь, что она начинается с `https://`.

Пароль администратора чата находится в защищённом `/opt/llm-platform/gateway/.env`. Не выводите этот файл в общий терминал или переписку.

Без GPU-нод штатно работают вход, история и управление ключами. `GET /v1/models` возвращает пустой `data`, генерация — `503 no_models_configured`.

## 6. Переход с IP на DNS

Если исходный сертификат уже содержит `DNS:llmgate.delta.local`, измените `PUBLIC_HOST` в `/opt/llm-platform/gateway/.env` на `llmgate.delta.local` и выполните:

```bash
cd /opt/llm-platform/gateway
docker compose up -d --force-recreate nginx
```

Если DNS `llmgate.delta.local` в сертификате отсутствует, сначала установите новый `fullchain.pem` и `privkey.pem`. Для сохранения доступа по старым ссылкам в переходный период включите в новый сертификат и `iPAddress:10.77.95.88`, и `DNS:llmgate.delta.local`.

## 7. Повторное обновление

Импортируйте новый тег, скачайте его отдельным каталогом и повторите команду установки с новым `VERSION`. Не используйте `docker compose down -v` и не удаляйте `data/`.

Перед обновлением `upgrade.sh` сохраняет дампы баз и `.env` в `data/backups/` и выводит команды отката при ошибке. Активные запросы могут быть прерваны при пересоздании LiteLLM; обновление выполняйте в окно обслуживания.
