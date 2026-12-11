# Установка выпуска из внутренних Harbor и Artifact Keeper

Инструкция выполняется на Debian 13 AMD64 после того, как выпуск импортирован по [TRANSFER.md](TRANSFER.md). Внешний интернет на этом этапе не используется.

## 1. Подготовить TLS

Первоначальный адрес шлюза — `https://10.77.95.88`; зарегистрированное основное DNS-имя — `llmgate.delta.local`. Занятый `chat.delta.local` не используется. Нужны PEM-файлы:

- `fullchain.pem` — сертификат сервера и промежуточная цепочка;
- `privkey.pem` — отдельный закрытый ключ без парольной фразы.

SAN сертификата должен содержать `iPAddress:10.77.95.88` и `DNS:llmgate.delta.local`. Администраторы передали файлы в `/home/llm/`; перед копированием проверьте их фактические имена, соответствие ключа и SAN. Корневой `delta-AUS-CA` должен быть установлен в системном хранилище; это отдельный сертификат доверия, а не серверный сертификат шлюза.

## 2. Скачать и проверить выпуск

Из каталога внутреннего Git-клона:

```bash
VERSION=v2026.12.10.1
VERSION="$VERSION" bash transfer/download-internal.sh
```

Скрипт запросит **read-only token Artifact Keeper**, скачает архив и `.sha256` из:

```text
https://repo.delta.local/api/v1/repositories/llmserver/download/<VERSION>/
```

Затем он проверит SHA-256 и распакует выпуск:

```text
$HOME/llmserver-release-<VERSION>/unpacked
```

Несовпадение суммы приводит к удалению скачанного архива и остановке.

## 3. Установить сертификат шлюза

```bash
cd "$HOME/llmserver-release-$VERSION/unpacked"
mkdir -p gateway/certs
```

Если выданные файлы имеют согласованные имена, скопируйте их из `/home/llm/`:

```bash
cp /home/llm/fullchain.pem gateway/certs/fullchain.pem
cp /home/llm/privkey.pem gateway/certs/privkey.pem
chmod 600 gateway/certs/privkey.pem
```

Если имена отличаются, используйте фактические файлы сервера, а не корневой `ca.crt`.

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
- администрирование LiteLLM: SSH-туннель на `127.0.0.1:8080`.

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
