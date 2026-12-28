# Tool Calling 3.018 — локальная реализация и подготовка стенда — 2026-12-28

- Карточка: 3.018.
- Взято в работу: 2026-12-28T13:21:14+03:00.
- Завершено: —.
- Время работы: 6m.
- Тип: предварительный; локальный контур пройден, стендовый gate не закрыт.
- Код: `9ff5371f5d062aaab92f3fcee4e6dc835fb9bc8ca1aa93cc5ead0f88487b8f70`, ветка `main`, рабочее дерево содержит изменения 3.018 и предшествующую постановку 3.018–3.019.
- Среда: Linux, Python 3.10.12, Docker Compose 5.3.1; целевой vLLM `v0.33.0` указан в `.env.example`, локальный образ отсутствует.

## Реализация

- В `gpu-node/docker-compose.yml` добавлены `--enable-auto-tool-choice --tool-call-parser qwen3` в команды `vllm-qwen` и `vllm-form13`.
- В `gateway/docker-compose.yml` сохранено `DEFAULT_MODEL_PARAMS={"function_calling":"legacy"}`.
- Добавлен `gateway/scripts/tool-calling-check.sh`: синтетический вызов `get_current_weather` через публичный HTTPS API, обязательная TLS-проверка с `certs/fullchain.pem`, проверка `tool_calls`, имени функции и JSON-аргумента `location`. Ключ читается штатной `env_get`, передаётся Python через окружение и не попадает в argv или вывод.
- Добавлена офлайн-регрессия `test_tool_calling_enabled_for_vllm_services`; README и архитектурная карта содержат новую проверку.

## Прогоны

| Команда | Exit status | Результат |
| --- | --- | --- |
| `python3 -m unittest tests.test_hardening -v` | 0 | 11 тестов успешно, включая новую регрессию Tool Calling. |
| `python3 -m unittest discover -s tests -v` | 0 | 33 теста, OK; 6 неприменимых Docker-сценариев штатно пропущены. |
| `docker compose --env-file gpu-node/.env.example -f gpu-node/docker-compose.yml config --quiet` | 0 | Обе команды vLLM проходят рендеринг Compose с синтетической конфигурацией. |
| `bash -n gateway/scripts/tool-calling-check.sh` | 0 | Синтаксис сценария корректен. |
| `git diff --check` | 0 | Ошибки форматирования diff отсутствуют. |
| `getent hosts llm.delta.local llmgate.delta.local` | 2 | Gateway разрешается в `10.77.95.88`; `llm.delta.local` не разрешается. |
| `ssh -o BatchMode=yes -o ConnectTimeout=10 llmgate.delta.local 'hostname'` | 255 | Таймаут подключения к TCP 22. |
| `curl --connect-timeout 10 --max-time 15 -o /dev/null -w '%{http_code}\n' https://llmgate.delta.local:8443/v1/models` | 28 | Таймаут подключения; HTTP-запрос не выполнялся, ключ не использовался. |
| `docker image inspect vllm/vllm-openai:v0.33.0 --format '{{.Id}}'` | 1 | Локального образа нет; загрузка и запуск не выполнялись. |

## Сценарий оператора для стендового gate

Владелец выбрал выполнение целевых команд оператором. Из обновлённого checkout перенести `gpu-node/docker-compose.yml` на каждую GPU-ноду и `gateway/scripts/tool-calling-check.sh` на gateway. Ниже `<user>@<node>` — административный SSH каждой ноды; секреты в команды не вставляются.

```bash
scp gpu-node/docker-compose.yml <user>@<node>:/tmp/docker-compose.yml.3.018
ssh <user>@<node> '
  cd /opt/llm-platform/gpu-node &&
  cp docker-compose.yml docker-compose.yml.pre-3.018 &&
  install -m 0644 /tmp/docker-compose.yml.3.018 docker-compose.yml &&
  rm /tmp/docker-compose.yml.3.018 &&
  docker compose up -d vllm-qwen &&
  source scripts/lib.sh &&
  wait_healthy vllm-qwen 3600 &&
  bash scripts/smoke-test.sh
'
```

После успешного сценария на **каждой** ноде установить проверку на gateway и выполнить оба сквозных теста:

```bash
scp gateway/scripts/tool-calling-check.sh <user>@llmgate.delta.local:/tmp/tool-calling-check.sh
ssh <user>@llmgate.delta.local '
  install -m 0755 /tmp/tool-calling-check.sh /opt/llm-platform/gateway/scripts/tool-calling-check.sh &&
  rm /tmp/tool-calling-check.sh &&
  cd /opt/llm-platform/gateway &&
  bash scripts/tool-calling-check.sh &&
  bash scripts/smoke-test.sh
'
```

Для evidence вернуть дату, адреса нод, версии/дайджесты vLLM и моделей, exit status каждой команды и строку `проверка Tool Calling пройдена`. Ответы API с ключами, реальные `.env` и пользовательские данные не включать.

## Открытые ограничения

Перезапуск нод, healthy-состояние, фактические `tool_calls` через `https://llmgate.delta.local:8443/v1/chat/completions` и обычная генерация на целевом стенде ещё не подтверждены. Карточка остаётся `в работе`; локальные результаты не закрывают стендовый gate.
