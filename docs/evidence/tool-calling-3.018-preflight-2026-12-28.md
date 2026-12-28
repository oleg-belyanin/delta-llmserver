# Tool Calling 3.018 — обязательное обследование GPU-сервера — 2026-12-28

- Карточка: 3.018.
- Взято в работу: 2026-12-28T13:21:14+03:00.
- Завершено: —.
- Время работы: 8m.
- Тип: уточнение сценария; не закрывает стендовый gate.
- Код: `9ff5371f5d062aaab92f3fcee4e6dc835fb9bc8ca1aa93cc5ead0f88487b8f70`, ветка `main`, рабочее дерево содержит незакоммиченные изменения 3.018.
- Связанный документ: [локальная реализация](tool-calling-3.018-2026-12-28.md).

## Уточнение владельца

В LiteLLM сейчас настроена одна модель `qwen3.8` с `api_base=http://10.77.95.50:8000/v1` и `custom_llm_provider=custom_openai`. Это единственная подтверждённая GPU-нода для текущего сценария. Сведения о второй модели и дополнительных нодах отсутствуют.

Раздел «Сценарий оператора для стендового gate» в предыдущем evidence приостановлен: копировать репозиторный Compose поверх фактического и перезапускать vLLM до обследования нельзя. На целевом сервере команды из него не выполнялись.

## Обследование перед изменением

Оператор выполняет на `10.77.95.50` только read-only команды. Если установленный компонент находится не в `/opt/llm-platform/gpu-node`, сначала указывается фактический каталог.

```bash
cd /opt/llm-platform/gpu-node
hostname
date --iso-8601=seconds
sha256sum docker-compose.yml
docker compose ps
docker compose config --services
docker compose config --images
cid="$(docker compose ps -q vllm-qwen)"
docker inspect --format 'image={{.Image}} status={{.State.Status}} health={{if .State.Health}}{{.State.Health.Status}}{{end}}' "$cid"
docker inspect --format '{{json .Config.Cmd}}' "$cid"
cid=$(docker compose ps -q vllm-qwen)
image_id=$(docker inspect --format={{.Image}} "$cid")
printf 'image_id=%s\n' "$image_id"
docker image inspect "$image_id" --format={{.RepoTags}}
docker image inspect "$image_id" --format={{.RepoDigests}}
nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader
grep -nE -- 'vllm serve|--served-model-name|--reasoning-parser|--enable-auto-tool-choice|--tool-call-parser|--default-chat-template-kwargs|--max-model-len|--gpu-memory-utilization|--max-num-seqs|QWEN_EXTRA_ARGS' docker-compose.yml
```

Команды не выводят `.env`, переменные окружения контейнера, ключи, пользовательские запросы или содержимое `data/`. Для сопоставления конфигураций оператор дополнительно передаёт сам фактический `docker-compose.yml`, если в нём нет отступления от проектного правила хранения секретов только в `.env`; иначе достаточно очищенного фрагмента команды `vllm-qwen`.

## Последующий порядок

1. Сопоставить фактические образ, команду, путь к модели и параметры с репозиторным Compose.
2. В фактическую команду `vllm-qwen` добавить только `--enable-auto-tool-choice --tool-call-parser qwen3`, сохранив остальные параметры. На этой ноде `vllm-form13` не изменять, поскольку вторая модель не настроена.
3. До перезапуска проверить `docker compose config --quiet`, согласовать окно, вывести ноду из ротации и подтвердить отсутствие активных запросов штатным `check-idle.sh`.
4. Выполнить `docker compose up -d vllm-qwen`, дождаться healthy, затем провести локальный smoke-test ноды и проверки `tool-calling-check.sh` / `smoke-test.sh` через gateway.

Стендовые изменения и ответы модели ещё не проверены; карточка остаётся `в работе`.
