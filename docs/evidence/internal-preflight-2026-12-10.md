# Обследование внутренней инфраструктуры — 2026-12-10

- Карточки: 1.001–1.004
- Тип: закрывающий для обследования и инфраструктурных решений; не закрывает импорт или установку
- Код: `a9701890484606a14d239c88da6753c5d0d1acfcf24f034a8a45016deb8f5e53`, ветка `main`; результаты операторских команд зафиксированы из терминального вывода без секретов
- Среда: целевой `10.77.95.88`, Debian 13.8 AMD64; Windows Server с PowerShell 5.1 использовался только для SSH/SCP-диагностики

## Проверенные параметры

| Область | Команда/способ | Результат |
| --- | --- | --- |
| Целевая ОС | `cat /etc/os-release`, `uname -m` | Debian 13.8 (trixie), x86_64; поддерживается проектом |
| Ресурсы | `nproc`, `free -h`, `df -h /`, `df -h /var/lib/docker` | 4 CPU, 7,8 ГиБ RAM, 86 ГБ свободно на общем разделе |
| Права | `id`, `sudo -v` | пользователь `llm` имеет sudo; первоначально не входил в группу `docker` |
| Docker | `docker --version`, `docker compose version`, `sudo docker info` | Docker 26.1.5, Compose 2.26.1, overlay2, `/var/lib/docker`; сервис `active` |
| Порты | `sudo ss -ltnp` | 80, 443, 8080 и 8443 свободны; внешне слушался SSH 22 |
| Время | `timedatectl` | Europe/Moscow, часы синхронизированы, NTP active |
| Системные утилиты | `command -v`, `dpkg-query` | python3, git, openssl, iproute2 и ca-certificates присутствуют; curl отсутствует и включён в офлайн-комплект |
| DNS внутренних сервисов | `getent ahostsv4` для glab/repo/reg | glab → 10.77.241.120, repo → 10.77.241.50, reg → 10.77.241.24 |
| Windows → Debian | `Test-NetConnection 10.77.95.88 -Port 22` | `TcpTestSucceeded: True` |
| SSH-аутентификация | `ssh -o BatchMode=yes ...` | ключ не настроен; сервер предлагает `publickey,password`; выбран локальный Bash-сценарий вместо PowerShell-автоматизации |

## TLS и внутренние сервисы

Первоначальная HTTPS-проверка Python для всех внутренних адресов завершалась `CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate`. Публичные сведения серверного сертификата показали общего издателя `DC=local, DC=delta, CN=delta-AUS-CA` и SAN `*.delta.local`.

После получения и установки корневого CA оператором `openssl s_client -brief -verify_return_error` для `glab.delta.local`, `repo.delta.local` и `reg.delta.local` завершился с `Verification: OK` и TLS 1.3.

Последующая HTTP-проверка:

- GitLab project: HTTP 200 с переходом на `/users/sign_in`;
- GitLab API: ожидаемый HTTP 401;
- Artifact Keeper: HTTP 200;
- Harbor Web: HTTP 200;
- Harbor `/api/v2.0/health`: HTTP 200, общий статус `healthy`; core, database, jobservice, portal, redis, registry, registryctl и trivy healthy;
- Harbor `/v2/`: ожидаемый HTTP 401 с `WWW-Authenticate` и `Docker-Distribution-Api-Version: registry/2.0`.

## Принятые решения и ограничения

- Источники переносятся GitHub → GitLab `glab.delta.local/ai_projects/llmserver`.
- Пять образов переносятся GHCR → Harbor `reg.delta.local/ai` через `10.77.95.88`.
- Артефакты переносятся GitHub Release → Artifact Keeper Generic `llmserver`.
- Для Harbor созданы раздельные robot-аккаунты: publisher с Repository Pull/Push и puller только с Repository Pull; `docker login reg.delta.local` выполнен оператором.
- Для Artifact Keeper создан Generic Local Private репозиторий `llmserver` и токены публикации/чтения; подтверждены endpoint'ы PUT `/artifacts/` и GET `/download/`.
- Сформирован [запрос администраторам](../REQUEST-ADMINS.txt) на A-запись `llmgate.delta.local → 10.77.95.88`, CNAME `chat.delta.local → llmgate.delta.local`, серверный сертификат с SAN для IP и обоих DNS-имён и временный доступ к GitHub/GHCR.

Сам запрос ещё не означает регистрацию DNS, выдачу сертификата или открытие канала. Внутренний импорт, установка и работа моделей не проверялись.
