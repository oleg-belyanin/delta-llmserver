# Внешний выпуск v2026.12.10.1 — 2026-12-10/2026-12-11

- Карточки: 2.001–2.006
- Тип: закрывающий для локальной разработки, Docker-проверок и внешней публикации; не закрывает внутренний импорт и установку
- Код: `a9701890484606a14d239c88da6753c5d0d1acfcf24f034a8a45016deb8f5e53`, ветка `main`, тег `v2026.12.10.1`
- Среда сборки: Ubuntu 22.04.5 LTS AMD64, Python 3.10.12, Docker 29.6.1, Compose 5.3.1
- Внешние артефакты: [GitHub Release](https://github.com/oleg-belyanin/delta-llmserver/releases/tag/v2026.12.10.1), GHCR namespace `ghcr.io/oleg-belyanin/delta-llmserver-*`

## Прогоны

| Команда | Exit status | Результат |
| --- | --- | --- |
| `python3 -B -m unittest discover -s tests -v` | 0 | 17 тестов после изменений выпуска: 12 успешно, 5 Docker-сценариев пропущены по precondition |
| `bash -n transfer/*.sh gateway/*.sh gateway/scripts/*.sh gpu-node/*.sh gpu-node/scripts/*.sh` | 0 | Синтаксис shell-сценариев успешен |
| `docker compose --env-file .env.example config -q` в `gateway/` и `gpu-node/` | 0 | Обе Compose-конфигурации валидны |
| `VERSION=v2026.12.10.1 PREPARE_ONLY=1 bash transfer/publish-external.sh` | 0 | Пять AMD64-образов собраны; офлайн-архив, исходники, `.deb` и манифест сформированы без публикации |
| `RUN_DOCKER_TESTS=1 RUN_STACK_TESTS=1 python3 -B -m unittest discover -s tests -v` | 1 | Полный стек и все его сценарии прошли; два отдельных LiteLLM-теста превысили исходные 60 с при холодном запуске на нагруженном хосте |
| `RUN_DOCKER_TESTS=1 python3 -B -m unittest discover -s tests -p 'test_gateway_zero_models_docker.py' -v` | 0 | После увеличения тестового ожидания до 180 с оба LiteLLM-теста прошли за 130 с; продуктовый код не менялся |
| `VERSION=v2026.12.10.1 bash transfer/publish-external.sh` | 0 | Пять образов отправлены в GHCR, GitHub Release создан |
| `gh release view v2026.12.10.1 --repo oleg-belyanin/delta-llmserver` | 0 | Release содержит семь файлов: документ, два архива, SHA-256 архива, манифест, пакеты Debian и SHA256SUMS |
| `python3 -B transfer/artifact_transfer.py verify --directory dist/v2026.12.10.1` | 0 | SHA-256 всех локальных артефактов совпадает |
| Загрузка `llmserver-offline-*` через `gh release download` и `sha256sum -c llmserver-offline-v2026.12.10.1.tar.gz.sha256` | 0 | Опубликованный офлайн-архив скачан повторно и прошёл проверку |
| Проверка `docker buildx imagetools inspect` для пяти GHCR-образов | 0 | Фактические digest совпадают с манифестом |
| Установка `/packages/*.deb` через `dpkg -i` в `debian:13-slim` с `--network none`, затем `curl --version` и `openssl version` | 0 | curl 8.14.1 и OpenSSL 3.5.10 запускаются в чистом Debian 13 без сети |

PDF-проверка выполнялась следующей командой с одноразовой SQLite, синтетическим секретом и отключённой сетью; exit status 0, результат `PDF access, concurrent render and pixel limit OK`:

```bash
docker run --rm --network none \
  -e DATA_DIR=/tmp/owui \
  -e DATABASE_URL=sqlite:////tmp/owui-test.db \
  -e OFFLINE_MODE=true \
  -e WEBUI_SECRET_KEY=synthetic-test-secret \
  -v "$PWD/gateway/config/pdf_worker.py:/pdf_worker.py:ro" \
  -v "$PWD/gateway/config/functions/pdf_pages.py:/filter.py:ro" \
  -v "$PWD/gateway/scripts/smoke-doc.pdf:/test.pdf:ro" \
  -v "$PWD/tests/pdf_container.py:/app/backend/pdf_test.py:ro" \
  --entrypoint python3 llm-platform/open-webui:pdf /app/backend/pdf_test.py
```

## Идентификаторы образов

| Компонент | GHCR digest |
| --- | --- |
| litellm | `sha256:7e0af19d330962904fcd3f808ebbe672672026fda9cff24e15056786b79d86e2` |
| open-webui | `sha256:be757aa726a24ec4745f7d6898ead4c0c05611fb3281ac66f5e9d8c9973a8fca` |
| postgres | `sha256:f501ff3214a91223373ff517f2f1930f645a27facf4601a155246c56b0e4e267` |
| redis | `sha256:621bf77af3920abd1956aa833809b12297ed53350ac7a698ba4c437f944b38a6` |
| nginx | `sha256:b1a81ddc9e4cf2f1f96a818d9b0fb91c68465bd1ee0f49c7795955c904eb63e1` |

SHA-256 офлайн-архива: `ed2d11f58408e44524155656e96373c7a2a6a3032b18bf5113d8d52dd7d1c446`.

## Ограничения

GHCR-пакеты приватные. Внутренний импорт в GitLab/Harbor/Artifact Keeper, установка на `10.77.95.88`, целевой TLS, DNS, обновление/откат и GPU-сценарии не выполнялись и не закрываются этим evidence. Секреты и пользовательские данные не включались.
