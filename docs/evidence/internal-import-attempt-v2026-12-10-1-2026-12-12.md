# Предварительная попытка внутреннего импорта v2026.12.10.1 — 2026-12-12

- Карточка: 3.002
- Взято в работу: 2026-12-11T20:58:56+03:00
- Завершено: —; работа возвращена в `план` и перенесена после 3.005 по решению владельца от 2026-12-12
- Время работы: 25m (оценочно)
- Тип: предварительный; не закрывает внутренний импорт, установку или CI-gate
- Код: `62cc73272750a2d2265b4be4b5a0509072f999bb8f077e5c7047935cc079827d`, ветка `main`; рабочее дерево содержит изменения плана и инструкций
- Среда: целевой `10.77.95.88`, Debian GNU/Linux 13 (trixie), x86_64, Docker 26.1.5+dfsg1, Git 2.47.3, OpenSSL 3.5.10; оператор `llm`

## Прогоны

| Команда/проверка | Exit status | Результат |
| --- | --- | --- |
| `git clone https://github.com/oleg-belyanin/delta-llmserver.git llmserver-transfer` | 0 | Внешний `main` получен; HEAD `62cc73272750a2d2265b4be4b5a0509072f999bb8f077e5c7047935cc079827d` |
| `git rev-parse 'v2026.12.10.1^{}'` | 0 | Тег указывает на `a9701890484606a14d239c88da6753c5d0d1acfcf24f034a8a45016deb8f5e53` |
| `git push -u origin main` в `https://glab.delta.local/ai_projects/llmserver.git` | не 0; точный код не зафиксирован | `remote: Bad Request`, HTTP 400 |
| `git rev-parse --show-object-format` | 0 | `sha256` |
| `git ls-remote origin` | 0 | GitLab доступен, учётные данные приняты, проект пуст |
| `VERSION=v2026.12.10.1 bash transfer/import-internal.sh` | не 0; точный код не зафиксирован | GHCR pull `litellm` успешен с digest из MANIFEST; Harbor push отклонён сохранённой сессией как `unauthorized` |
| Вход с Harbor publisher robot и `VERSION=v2026.12.10.1 SKIP_ARTIFACTS=1 bash transfer/import-internal.sh` | успех сообщён оператором; точный код не передан | Пять образов перенесены в Harbor; полная сверка digest и Trivy не выполнена |
| `docker pull reg.delta.local/ai/litellm:v2026.12.10.1` и `docker image inspect ... --format '{{json .RepoDigests}}'` | 0 | GHCR digest `sha256:7e0af19d330962904fcd3f808ebbe672672026fda9cff24e15056786b79d86e2`; Harbor digest `sha256:a6e8003a499e147627c1102133c8a408995517cd7a167441f0b181b011d56450` |
| `VERSION=v2026.12.10.1 SKIP_IMAGES=1 bash transfer/import-internal.sh` | не 0; точный код не зафиксирован | Семь файлов Release скачаны; записи `SHA256SUMS` успешно проверены; три малых файла загружены в Artifact Keeper |
| PUT `llmserver-offline-v2026.12.10.1.tar.gz` размером 10575315 байт в Artifact Keeper | не 0; HTTP 413 | nginx `repo.delta.local`: `413 Request Entity Too Large` |

## Идентификаторы и ограничения

- Первичный запуск 3.003 может использовать локально скачанный каталог `dist/v2026.12.10.1-import` и Harbor по тегам; этот результат не закрывает целевой внутренний CI.
- GitLab SHA-256, сохранение digest при копировании в Harbor и варианты загрузки Artifact Keeper исследуются отдельно в 3.008–3.010; сквозная реализация остаётся в 3.002.
- Подмена digest в неизменяемом `MANIFEST.json`, переписывание общей истории и force-push не применялись.
- Секреты, токены, закрытые ключи и содержимое пользовательских данных в evidence не включались.
- На скриншоте Harbor дополнительно видно предупреждение о заданиях, ожидающих более 24 часов; завершение Trivy не подтверждено.
