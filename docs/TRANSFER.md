# Повторяемый перенос выпуска в закрытый контур

Схема предназначена для целевого повторяемого переноса выпусков через GitLab CI и последующих изменений, подготовленных вне контура. Первичный запуск gateway по карточке 3.003 не ждёт завершения CI и использует локально проверенный Release по [INSTALL-OFFLINE.md](INSTALL-OFFLINE.md#21-первичный-запуск-из-уже-скачанного-release). Каждый выпуск имеет неизменяемый тег `VERSION`; одинаковый тег используют Git, пять образов и архив артефактов. Не перезаписывайте уже установленный выпуск под прежним тегом.

## 1. Закреплённые адреса

| Назначение | Адрес |
|---|---|
| Внешний Git | `git@github.com:oleg-belyanin/delta-llmserver.git` |
| Внешние образы | `ghcr.io/oleg-belyanin/delta-llmserver-<компонент>:<VERSION>` |
| Машина импорта и шлюз | `10.77.95.88`, Debian 13 AMD64 |
| DNS шлюза | `llmgate.delta.local` (A-запись создана) |
| Внутренний Git | `https://glab.delta.local/ai_projects/llmserver` |
| Harbor | `reg.delta.local/ai/<компонент>:<VERSION>` |
| Artifact Keeper | Исключён из текущего переноса; повторное включение — карточка 7.001 |
| Каталог установки | `/opt/llm-platform` |

Внешний GitHub-репозиторий на момент настройки является публичным. Не помещайте в него внутренние сертификаты, `.env`, данные, токены и другие секреты. Если содержимое не должно быть публичным, сначала измените видимость репозитория и используйте `GITHUB_AUTH=1` при внутреннем скачивании Release.

Для шлюза используется только `llmgate.delta.local`. Псевдоним `chat.delta.local` уже занят и в схему не входит. Доступ к GitHub подтверждён администраторами, файлы серверного сертификата доставлены в `/home/llm/`; DNS, SAN, соответствие ключа и GHCR login проверяются перед импортом. Доверенная цепочка сертификата не блокирует импорт, установку и проверки жизненного цикла, но должна быть подтверждена перед переходом на DNS и пользовательской приёмкой.

## 2. Внешняя подготовительная машина

Текущая машина используется для сборки. Требуются:

- Linux AMD64, Docker с Compose v2 и Buildx;
- рекомендуется не менее 20 ГБ свободного места (жёсткий предварительный минимум скрипта — 10 ГБ, изменяется `MIN_FREE_GB`);
- Git и GitHub CLI `gh`;
- Python >= 3.10 для тестов и публикации; Anaconda Python 3.8 не поддерживается;
- доступ к исходным реестрам и PyPI во время сборки;
- доступ к GitHub Contents/Releases и GHCR.

Проверка:

```bash
git ls-remote git@github.com:oleg-belyanin/delta-llmserver.git
gh auth status
docker info
docker compose version
df -h .
```

Для публикации GHCR GitHub-токену нужны права `read:packages` и `write:packages`. При использовании `gh` их можно запросить командой:

```bash
gh auth refresh -h github.com -s read:packages,write:packages
```

Альтернатива — отдельный временный PAT. Он задаётся скрытым вводом непосредственно перед публикацией:

```bash
read -r -s -p 'GHCR token: ' GHCR_TOKEN; echo
export GHCR_TOKEN
# После публикации: unset GHCR_TOKEN
```

## 3. Внешняя публикация

### 3.1. Проверки и Git

```bash
# Если активирована Anaconda со старым Python, сначала выйдите из её окружения.
conda deactivate 2>/dev/null || true
python3 --version
python3 -m unittest discover -s tests -v
bash -n transfer/*.sh gateway/*.sh gateway/scripts/*.sh

git add .
git commit -m "Подготовка выпуска"
```

Создайте новый тег на проверенном коммите:

```bash
VERSION=v2026.12.10.1
git tag -a "$VERSION" -m "Delta LLM Server $VERSION"
git push origin main
git push origin "$VERSION"
```

### 3.2. Образы и Release

```bash
VERSION="$VERSION" bash transfer/publish-external.sh
```

Скрипт:

1. Проверяет чистое дерево и соответствие тега текущему коммиту.
2. Получает четыре исходных образа и собирает Open WebUI с `pypdfium2`.
3. Проверяет архитектуру AMD64.
4. Публикует пять образов в GHCR с тегом `$VERSION`.
5. Получает `curl` и зависимости в чистом контейнере Debian 13 AMD64.
6. Создаёт архив исходников и самодостаточный офлайн-архив.
7. Записывает образы и их digest в `MANIFEST.json`.
8. Формирует `SHA256SUMS` и отдельную сумму офлайн-архива.
9. Создаёт GitHub Release с тем же тегом и прикладывает файлы.

Файлы появляются в `dist/$VERSION/`; этот каталог исключён из Git.

Для локальной проверки сборки без публикации:

```bash
VERSION="$VERSION" PREPARE_ONLY=1 bash transfer/publish-external.sh
```

Такой манифест имеет `prepared_only=true` и намеренно не принимается внутренним установщиком.

## 4. Техническая проверка перед импортом

Проверка карточек 3.006 и 3.007 выполняется на `10.77.95.88` под пользователем `llm`. Она не запускает импорт или установку. Перед первичным запуском обязательны DNS, соответствие ключа, SAN и доступ к Harbor; GHCR login нужен для временного ручного импорта. Проверка системной цепочки доверия по карточке 3.007 может быть отложена, но обязательна перед 3.005. Если доставленные PEM-файлы имеют другие имена, измените только значения `CERT` и `KEY`; корневой `ca.crt` использовать как серверный сертификат нельзя.

Проверьте, что DNS с целевого сервера возвращает только адрес шлюза:

```bash
python3 - <<'PY'
import socket

expected = "10.77.95.88"
addresses = sorted({
    item[4][0]
    for item in socket.getaddrinfo("llmgate.delta.local", 443, socket.AF_INET, socket.SOCK_STREAM)
})
print("DNS A:", ", ".join(addresses))
if addresses != [expected]:
    raise SystemExit(f"ОШИБКА: ожидался только {expected}")
print("DNS: OK")
PY
```

Задайте фактические пути и проверьте наличие файлов, срок действия, цепочку доверия, соответствие ключа и оба SAN. Команды выводят только результат проверок, но не содержимое сертификата или закрытого ключа:

```bash
CERT=/home/llm/fullchain.pem
KEY=/home/llm/privkey.pem
ls -l -- "$CERT" "$KEY"
sudo -v
(
    set -euo pipefail
    sudo test -s "$CERT"
    sudo test -s "$KEY"
    sudo openssl x509 -in "$CERT" -noout -checkend 0
    sudo openssl pkey -in "$KEY" -noout -check >/dev/null
    cert_public="$(sudo openssl x509 -in "$CERT" -pubkey -noout | openssl pkey -pubin -outform DER 2>/dev/null | openssl sha256)"
    key_public="$(sudo openssl pkey -in "$KEY" -pubout -outform DER 2>/dev/null | openssl sha256)"
    test "$cert_public" = "$key_public"
    echo "TLS key match: OK"
    sudo openssl x509 -in "$CERT" -noout -checkhost llmgate.delta.local
    sudo openssl x509 -in "$CERT" -noout -checkip 10.77.95.88
    sudo openssl verify -CAfile /etc/ssl/certs/ca-certificates.crt -untrusted "$CERT" "$CERT"
    echo "TLS preflight: OK"
)
echo "TLS exit=$?"
```

Войдите в GHCR с учётной записью GitHub и временным PAT, имеющим только `read:packages`. Docker запросит пароль скрытым вводом; в качестве пароля вставьте PAT, не передавая его аргументом команды:

```bash
docker login ghcr.io
echo "GHCR login exit=$?"
```

Ожидаемые результаты: `DNS: OK`, `TLS key match: OK`, совпадение hostname и IP, `TLS preflight: OK`, `TLS exit=0`, `Login Succeeded` и `GHCR login exit=0`. Для evidence дополнительно зафиксируйте среду без секретов:

```bash
date --iso-8601=seconds
. /etc/os-release
printf 'OS: %s; arch: %s\n' "$PRETTY_NAME" "$(uname -m)"
docker --version
openssl version
```

Передайте исполнителю карточки перечисленные результаты и exit status. PAT, закрытый ключ и содержимое PEM-файлов не передавайте. Не выполняйте `docker logout ghcr.io` перед следующей карточкой, если импорт будет использовать текущую сессию с `SKIP_LOGIN=1`; штатный сценарий импорта также может выполнить вход повторно.

## 5. Первичная передача исходников в GitLab

Выполняется на `10.77.95.88`. Git и Python уже установлены. Для Docker-команд пользователь должен получить членство в группе заранее:

```bash
sudo usermod -aG docker llm
exit
```

После нового SSH-сеанса:

```bash
git clone https://github.com/oleg-belyanin/delta-llmserver.git llmserver-transfer
cd llmserver-transfer
git remote rename origin github
git remote add origin https://glab.delta.local/ai_projects/llmserver.git
git push -u origin main
git push origin --tags
```

GitLab запросит свои учётные данные. Первоначальный внутренний проект должен быть пустым; force-push и `push --mirror` не требуются.

## 6. Импорт образов без Artifact Keeper

Это временный ручной сценарий. Он уже подготовил образы для первичного запуска, но до решений 3.008–3.009 не является целевым GitLab CI и не подтверждает сохранение digest. Повторять его для установки 3.003 не требуется.

На `10.77.95.88`, из каталога исходников:

```bash
VERSION=v2026.12.10.1
VERSION="$VERSION" bash transfer/import-internal.sh
```

Скрипт интерактивно запросит вход в `reg.delta.local` с robot account push/pull. Для GHCR можно либо использовать обычный интерактивный вход, либо заранее задать `GH_USER` и `GH_PAT`. Переменные задаются непосредственно в Bash на Debian; переменные окружения PowerShell по SSH автоматически не переносятся:

```bash
read -r -p 'GitHub user: ' GH_USER
read -r -s -p 'GitHub PAT: ' GH_PAT; echo
export GH_USER GH_PAT
VERSION="$VERSION" bash transfer/import-internal.sh
unset GH_USER GH_PAT
```

PAT передаётся Docker через stdin и не попадает в аргументы процесса. Не задавайте `GH_PAT` непосредственно в команде `export GH_PAT=...`, чтобы не записать его в историю Bash. При заполнении только одной переменной импорт останавливается с понятной ошибкой.

Для каждого компонента выполняется:

```mermaid
%%{init: {"flowchart": {"nodeSpacing": 35, "rankSpacing": 45, "curve": "linear", "useMaxWidth": true}}}%%
flowchart LR
    P["GHCR pull"] --> A["Проверка AMD64"]
    A --> T["tag<br/>reg.delta.local/ai/..."]
    T --> H["Harbor push"]
```

Artifact Keeper не используется. После переноса образов оператор скачивает Release непосредственно из GitHub через `transfer/download-internal.sh`; при закрытом канале архив и `.sha256` переносятся через SCP по [INSTALL-OFFLINE.md](INSTALL-OFFLINE.md#22-перенос-через-scp-без-внешнего-канала).

Полезные варианты:

```bash
# Использовать уже существующие docker-сессии реестров.
VERSION="$VERSION" SKIP_LOGIN=1 bash transfer/import-internal.sh
```

Для скачивания приватного GitHub Release при последующей установке используется `GITHUB_AUTH=1` с `download-internal.sh`, а не с импортом образов.

После импорта проверьте в Harbor наличие пяти репозиториев и завершение сканирования Trivy. Временный внешний доступ и внешние токены следует отозвать после завершения работ. GHCR logout скрипт выполняет автоматически; Harbor logout выполняется после установки.

## 7. Последующие выпуски

На внешней машине повторяются проверки, коммит, новый тег и `publish-external.sh`. На внутренней машине:

```bash
cd llmserver-transfer
git fetch github main --tags
git merge --ff-only github/main
git push origin main
git push origin --tags

VERSION=<новый-тег> bash transfer/import-internal.sh
```

Затем оператор выполняет установку по [INSTALL-OFFLINE.md](INSTALL-OFFLINE.md). Существующие `.env`, базы, вложения и сертификаты сохраняются; при обнаружении существующей базы вызывается `gateway/upgrade.sh` с предварительными копиями.

## 7. Объём и диагностика

Образы через GHCR не требуют места под tar-архивы. На машине импорта одновременно хранятся внешние и внутренние теги одних и тех же слоёв, а не две копии данных.

- `denied` при push в GHCR — проверить `write:packages` и имя пакета.
- `unauthorized` при pull внутри — проверить `read:packages`, Harbor robot account и срок его действия.
- `asyncio.to_thread` отсутствует — тесты запущены на Python < 3.9; выйти из Anaconda и использовать системный Python ≥ 3.10. Публикационный скрипт останавливается на такой версии заранее.
- Временный HTTP 503 в локальном HTTP-тесте — loopback-запросы `localhost`/`127.0.0.1`/`::1` выполняются напрямую, без proxy. Обновить код и повторить полный прогон на системном Python; при сохранении ошибки проверить прокси-окружение и журнал локального сервера, не раскрывая credentials.
- `CERTIFICATE_VERIFY_FAILED` — проверить установку корневого `delta-AUS-CA` и `Verification: OK` через `openssl s_client`.
- Ошибка SHA-256 — файл удаляется или установка останавливается; не продолжать с непроверенным артефактом.
- nginx 400 на onboarding-ссылке — проверить, что `PROXY_BASE_URL` начинается с `https://` и соответствует публичному LiteLLM UI; применить `env_set PROXY_BASE_URL "$(public_url ui)"` через `scripts/lib.sh` и пересоздать только LiteLLM.
- Недостаток места — проверить `df -h /var/lib/docker`; чужие образы и тома не удалять автоматически.

Токены не передавайте аргументами командной строки, не сохраняйте в Git и не включайте в журналы. Очистка Bash-истории не заменяет отзыв раскрытого секрета.
