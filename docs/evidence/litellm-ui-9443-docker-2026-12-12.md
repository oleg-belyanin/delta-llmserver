# Отдельный LiteLLM UI на HTTPS 9443 — Docker-проверка 2026-12-12

- Карточка: 3.011
- Взято в работу: 2026-12-12T01:37:56+03:00
- Завершено: —; стендовая приёмка ожидается
- Время работы: 25m (оценочно)
- Тип: закрывающий для локальной реализации и Docker-контура; не закрывает целевой Стенд
- Код: `62cc73272750a2d2265b4be4b5a0509072f999bb8f077e5c7047935cc079827d`, ветка `main`; рабочее дерево содержит изменения 3.011 и ранее незакоммиченные документы/evidence
- Среда: Linux AMD64, Docker 29.6.1, Compose 5.3.1; закреплённые nginx 1.30-alpine и LiteLLM 1.108.3; синтетические TLS/credentials

## Прогоны

| Команда | Exit status | Результат |
| --- | --- | --- |
| `bash -n gateway/config/start-nginx.sh gateway/scripts/lib.sh gateway/install.sh` | 0 | Shell-синтаксис успешен |
| `docker compose --env-file gateway/.env.example -f gateway/docker-compose.yml config -q` | 0 | Compose валиден; nginx публикует 9443, LiteLLM 4000 не публикуется |
| `python3 -m unittest discover -s tests -v` | 0 | 29 тестов, 6 Docker/stack-сценариев штатно пропущены до профильного прогона |
| `RUN_STACK_TESTS=1 python3 -m unittest discover -s tests -v` | 0 | 29 тестов, только 2 отдельных Docker-сценария пропущены; полный стек и новый HTTPS-тест прошли |
| `git diff --check` | 0 | Ошибок форматирования diff нет |

## Подтверждённое поведение

- `GET https://<nginx>:9443/ui/` возвращает HTML UI по TLS с синтетическим сертификатом.
- Выпуск и отзыв синтетического ключа через admin API на 9443 успешны с master key; неверный ключ получает HTTP 401.
- `POST /key/generate` на 8443 возвращает HTTP 404 даже с master key.
- `GET /v1/models` на 8443 с действующим сервисным ключом возвращает HTTP 200 и пустой каталог.
- `POST /v1/chat/completions` на 9443 возвращает HTTP 404: генерация через UI-listener не открыта.
- Прежние проверки пустого каталога, чата, документов, smoke-test и безопасной 503 проходят.
- Тестовый PostgreSQL readiness дополнительно ждёт фактический `SELECT 1` в БД `litellm`, устраняя гонку initdb; это изменение только тестового setup.

## Ограничения

Целевой вход с `admin` / `LITELLM_UI_PASSWORD` на `10.77.95.88:9443`, правило брандмауэра, отсутствие деградации 443/8443 и откат на прежнюю nginx-конфигурацию ещё не проверены. Секреты и реальные пользовательские данные в evidence не включались.
