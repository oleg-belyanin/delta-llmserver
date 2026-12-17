# HTTPS в ссылках-приглашениях LiteLLM UI — 2026-12-17

- Карточка: 3.013
- Тип: предварительный до подтверждения onboarding-ссылки на целевом стенде
- Кодовая база: `aa84a42a8dc5e003c6471a40c2ca33368ff7f2de47db344ed44056b8f1aabe26`, ветка `main`; рабочее дерево содержит эту и предыдущие незакоммиченные документные изменения
- Взято в работу: 2026-12-17T10:48:10+03:00
- Завершено: —
- Время работы: 8m на момент предварительного evidence
- Среда анализа: LiteLLM 1.108.3 из закреплённого образа, nginx HTTPS 9443

## Подтверждённая причина

Пользовательская onboarding-ссылка `/ui/onboarding/?invitation_id=...` пришла на HTTPS listener как plain HTTP и получила nginx 400. В исходниках LiteLLM `get_custom_url()` использует `PROXY_BASE_URL`, а при его отсутствии — внутренний `request.base_url`. Compose не передавал `PROXY_BASE_URL`; `/sso/get/ui_settings` возвращает это значение UI для формирования ссылок.

## Прогоны

| Команда/проверка | Exit status | Результат |
| --- | --- | --- |
| `python3 -m unittest discover -s tests -v` | 0 | 30 тестов: 24 успешно, 6 Docker-сценариев пропущены по precondition |
| `bash -n gateway/*.sh gateway/scripts/*.sh transfer/*.sh` | 0 | Синтаксис shell-сценариев успешен |
| `docker compose --env-file .env.example config` | 0 | `PROXY_BASE_URL` передаётся в LiteLLM; без TLS используется loopback |
| `RUN_DOCKER_TESTS=1 python3 -B -m unittest discover -s tests -p 'test_gateway_zero_models_docker.py' -v` | 0 | Два реальных LiteLLM-теста прошли за 62,55 с; `/sso/get/ui_settings` возвращает `https://llmgate.delta.local:9443` |
| `python3 -m unittest tests.test_plan_process -v` | 0 | 11 процессных проверок успешны |
| `git diff --check` | 0 | Ошибок форматирования нет |

## Ограничения и следующий gate

Локальные и Docker-проверки завершены. Карточка остаётся `в работе` до применения на целевом сервере, создания новой onboarding-ссылки и подтверждения входа по ней. Идентификатор приглашения, реальные секреты и содержимое `.env` не включаются.
