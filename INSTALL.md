# Установка и перенос DeltaChat в закрытый контур

Проект использует повторяемый выпуск одной версии:

```mermaid
%%{init: {"flowchart": {"nodeSpacing": 40, "rankSpacing": 55, "curve": "linear", "useMaxWidth": true}}}%%
flowchart LR
    subgraph EXT["Внешняя Linux-машина"]
        G["Git commit/tag<br/>github.com/oleg-belyanin/delta-llmserver"]
        C["Пять образов<br/>GHCR"]
        R["Офлайн-архив + SHA-256<br/>GitHub Release"]
    end
    I["Импорт на<br/>10.77.95.88"]
    GL["GitLab<br/>glab.delta.local/ai_projects/llmserver"]
    H["Harbor<br/>reg.delta.local/ai"]
    G --> I
    C --> I
    R --> I
    I --> GL
    I --> H
```

Во время установки не требуются внешние Docker Hub, GHCR, PyPI или APT. Debian 13 скачивает проверенный Release непосредственно из GitHub либо получает архив через SCP, образы — из Harbor. Artifact Keeper исключён из текущего переноса и обновления. Основное DNS-имя шлюза — `llmgate.delta.local`; занятый `chat.delta.local` не используется.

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
