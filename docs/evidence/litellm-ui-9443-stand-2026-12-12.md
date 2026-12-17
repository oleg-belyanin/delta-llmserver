# LiteLLM UI HTTPS 9443 на целевом gateway — 2026-12-12

- Карточка: 3.011
- Взято в работу: 2026-12-12T01:37:56+03:00
- Завершено: 2026-12-12T02:59:19+03:00
- Время работы: 45m (оценочно)
- Тип: закрывающий для Docker и целевого Стенда; локальный Docker-прогон описан в [связанном evidence](litellm-ui-9443-docker-2026-12-12.md)
- Код: `aa84a42a8dc5e003c6471a40c2ca33368ff7f2de47db344ed44056b8f1aabe26`, ветка `main`; на момент стендового прогона рабочее дерево чистое
- Среда: `10.77.95.88`, Debian GNU/Linux 13 (trixie), x86_64, Docker 26.1.5+dfsg1, nginx из `reg.delta.local/ai/nginx:v2026.12.10.1`, LiteLLM 1.108.3
- Реализация: отдельный nginx listener 9443, `${HTTPS_UI_PORT:-9443}`, `public_url ui`; LiteLLM 4000 остаётся непубличным

## Прогоны

| Команда/проверка | Exit status | Результат |
| --- | --- | --- |
| `git fetch github main`, `git merge --ff-only github/main` в `/home/llm/llmserver-transfer` | 0 | Получен ожидаемый commit `aa84a42a…` |
| Резервное копирование шести изменяемых файлов в `/home/llm/backup-3.011-20261212T023027` | 0 | Исходная nginx/Compose-конфигурация сохранена без `.env` и секретов |
| `docker compose config -q` | 0 | Конфигурация валидна |
| `docker compose up -d --force-recreate nginx` | 0 | Пересоздан только nginx; PostgreSQL, Redis, LiteLLM и Open WebUI сохранили работу |
| `docker compose ps nginx` | 0 | nginx `healthy`; опубликованы 443, 8443, 9443 и loopback 80/8080 |
| `curl --cacert certs/fullchain.pem https://10.77.95.88:9443/ui/` | 0 | HTTP 200, HTML LiteLLM UI |
| `curl --cacert certs/fullchain.pem -X POST https://10.77.95.88:8443/key/generate` | 0 для curl | HTTP 404, admin API на публичном API-порту закрыт |
| `curl --cacert certs/fullchain.pem -X POST https://10.77.95.88:9443/v1/chat/completions` | 0 для curl | HTTP 404, генерация через UI-listener закрыта |
| `curl --cacert certs/fullchain.pem https://10.77.95.88/health` | 0 | HTTP 200, чат не деградировал |
| `curl --cacert certs/fullchain.pem https://10.77.95.88:8443/v1/models` без ключа | 0 для curl | HTTP 401, API доступен и требует ключ |
| Браузерный вход `https://10.77.95.88:9443/ui/` с `admin` / `LITELLM_UI_PASSWORD` | успешно | UI открыт без SSH-туннеля |
| Вход с заведомо неверным паролем | отказ подтверждён | UI показывает `Invalid credentials used to access UI`; пароль в evidence не включён |
| Восстановление резервных файлов и `docker compose up -d --force-recreate nginx` | 0 | Откат выполнен фактически |
| HTTPS-проверки после отката | 0 для curl к 443/8443 | Chat 443 → 200, API 8443 → 401; подключение к 9443 отклонено |
| Повторное применение commit `aa84a42a…`, пересоздание nginx и проверка UI | 0 | `Reapplied UI 9443: 200`, целевой режим восстановлен |

## Идентификаторы и ограничения

- Разделение ролей работает: администратор LiteLLM использует HTTPS 9443 и отдельный UI-пароль; системный администратор продолжает использовать SSH.
- Публичный 8443 ограничен `/v1`; порт LiteLLM 4000 не опубликован. Loopback 8080 сохранён для системных скриптов.
- Текущий сертификат self-signed, поэтому браузерное предупреждение о доверии устраняется отдельно в 3.007/3.005 и не входит в этот результат.
- Откат проверен на целевом стеке без пересоздания баз и удаления volumes. `docker compose down -v` не использовался.
- Секреты, содержимое `.env`, реальные ключи и пользовательские данные в evidence не включались.
