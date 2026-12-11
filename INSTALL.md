# Установка и перенос DeltaChat в закрытый контур

Проект использует повторяемый выпуск одной версии:

```text
Внешняя Linux-машина
  ├─ Git commit/tag → github.com/oleg-belyanin/delta-llmserver
  ├─ пять образов → GHCR
  └─ офлайн-архив + SHA-256 → GitHub Release
                                      │
                         импорт на 10.77.95.88
                                      │
  ┌───────────────────────────────────┼──────────────────────────┐
  ▼                                   ▼                          ▼
GitLab                              Harbor                  Artifact Keeper
glab.delta.local/ai_projects/llmserver  reg.delta.local/ai   repo.delta.local/llmserver
```

На целевом шлюзе не требуются внешние Docker Hub, GHCR, PyPI или APT. В целевом маршруте Debian 13 скачивает проверенный архив из Artifact Keeper, образы — из Harbor. Для первичного запуска 3.003 допускается локальная распаковка уже скачанного и проверенного GitHub Release по [INSTALL-OFFLINE.md](docs/INSTALL-OFFLINE.md#21-первичный-запуск-из-уже-скачанного-release); GitLab CI и Artifact Keeper настраиваются после пользовательской приёмки. Основное DNS-имя шлюза — `llmgate.delta.local`; занятый `chat.delta.local` не используется.

## Документы

- [Архитектура](docs/ARCHITECTURE.md) — основная карта сервиса, GPU-нод, инфраструктуры и процессов.
- [Повторяемый перенос выпуска](docs/TRANSFER.md) — внешняя публикация и внутренний импорт.
- [Установка оператором](docs/INSTALL-OFFLINE.md) — скачивание выпуска, TLS, установка и обновление.
- [Общее описание](README.md) — компоненты, эксплуатация, пользователи и ключи.
- [Прежние online-инструкции](docs/archive/) — архив, не использовать для внутреннего импорта.

## Короткий цикл нового выпуска

Внешне, после коммита:

```bash
VERSION=v2026.12.10.1
git tag -a "$VERSION" -m "Delta LLM Server $VERSION"
git push origin main
git push origin "$VERSION"
VERSION="$VERSION" bash transfer/publish-external.sh
```

Внутри, на `10.77.95.88`, в целевом CI-маршруте после его настройки:

```bash
VERSION=v2026.12.10.1
VERSION="$VERSION" bash transfer/import-internal.sh
VERSION="$VERSION" bash transfer/download-internal.sh
cd "$HOME/llmserver-release-$VERSION/unpacked"
# Установить gateway/certs/fullchain.pem и gateway/certs/privkey.pem.
PUBLIC_HOST=10.77.95.88 bash transfer/install-offline.sh
```

Подробности, первичная настройка GitLab и повторные обновления — в документах по ссылкам выше.
