# Повторяемый перенос выпуска в закрытый контур

Схема предназначена для первоначального импорта и последующих изменений, подготовленных вне контура. Каждый выпуск имеет неизменяемый тег `VERSION`; одинаковый тег используют Git, пять образов и архив артефактов. Не перезаписывайте уже установленный выпуск под прежним тегом.

## 1. Закреплённые адреса

| Назначение | Адрес |
|---|---|
| Внешний Git | `git@github.com:oleg-belyanin/delta-llmserver.git` |
| Внешние образы | `ghcr.io/oleg-belyanin/delta-llmserver-<компонент>:<VERSION>` |
| Машина импорта и шлюз | `10.77.95.88`, Debian 13 AMD64 |
| DNS шлюза | `llmgate.delta.local` (A-запись создана) |
| Внутренний Git | `https://glab.delta.local/ai_projects/llmserver` |
| Harbor | `reg.delta.local/ai/<компонент>:<VERSION>` |
| Artifact Keeper | `repo.delta.local`, Generic-репозиторий `llmserver` |
| Каталог установки | `/opt/llm-platform` |

Внешний GitHub-репозиторий на момент настройки является публичным. Не помещайте в него внутренние сертификаты, `.env`, данные, токены и другие секреты. Если содержимое не должно быть публичным, сначала измените видимость репозитория и используйте `GITHUB_AUTH=1` при внутреннем скачивании Release.

Для шлюза используется только `llmgate.delta.local`. Псевдоним `chat.delta.local` уже занят и в схему не входит. Доступ к GitHub подтверждён администраторами, файлы серверного сертификата доставлены в `/home/llm/`; SAN и GHCR login проверяются перед импортом.

## 2. Внешняя подготовительная машина

Текущая машина используется для сборки. Требуются:

- Linux AMD64, Docker с Compose v2 и Buildx;
- рекомендуется не менее 20 ГБ свободного места (жёсткий предварительный минимум скрипта — 10 ГБ, изменяется `MIN_FREE_GB`);
- Git и GitHub CLI `gh`;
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
python3 -B -m unittest discover -s tests -v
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

## 4. Первичная передача исходников в GitLab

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

## 5. Импорт образов и артефактов

На `10.77.95.88`, из каталога исходников:

```bash
VERSION=v2026.12.10.1
VERSION="$VERSION" bash transfer/import-internal.sh
```

Скрипт интерактивно запросит:

- вход в GHCR — внешние учётные данные только для чтения пакетов;
- вход в `reg.delta.local` — robot account с push/pull;
- publisher token Artifact Keeper.

Для каждого компонента выполняется:

```text
GHCR pull → проверка AMD64 → tag reg.delta.local/ai/... → Harbor push
```

Затем скачиваются файлы GitHub Release, проверяются все записи `SHA256SUMS`, и файлы загружаются в Artifact Keeper по пути `$VERSION/`.

Полезные варианты:

```bash
# Повторить только артефакты, если образы уже импортированы.
VERSION="$VERSION" SKIP_IMAGES=1 bash transfer/import-internal.sh

# Повторить только образы.
VERSION="$VERSION" SKIP_ARTIFACTS=1 bash transfer/import-internal.sh

# Использовать уже существующие docker-сессии реестров.
VERSION="$VERSION" SKIP_LOGIN=1 bash transfer/import-internal.sh

# Приватный GitHub Release: скрипт отдельно запросит GitHub token.
VERSION="$VERSION" GITHUB_AUTH=1 bash transfer/import-internal.sh
```

После импорта проверьте в Harbor наличие пяти репозиториев и завершение сканирования Trivy. Временный внешний доступ и внешние токены следует отозвать после завершения работ. GHCR logout скрипт выполняет автоматически; Harbor logout выполняется после установки.

## 6. Последующие выпуски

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
- `CERTIFICATE_VERIFY_FAILED` — проверить установку корневого `delta-AUS-CA` и `Verification: OK` через `openssl s_client`.
- Ошибка SHA-256 — файл удаляется или установка останавливается; не продолжать с непроверенным артефактом.
- Недостаток места — проверить `df -h /var/lib/docker`; чужие образы и тома не удалять автоматически.

Токены не передавайте аргументами командной строки, не сохраняйте в Git и не включайте в журналы. Очистка Bash-истории не заменяет отзыв раскрытого секрета.
