# Проверка DNS, TLS и GHCR перед импортом — 2026-12-11

- Карточки: 3.006 и 3.007
- Взято в работу: 2026-12-11T17:58:14+03:00
- Завершено для 3.006: 2026-12-11T19:19:33+03:00
- Время работы: 20m (оценочно)
- Тип: закрывающий для 3.006 в объёме DNS, SAN/ключа и GHCR; предварительный отказ цепочки доверия для 3.007
- Код: `9707871af20b88191c030e22fd0bd4451b1c1a50e003acf704fff90c9bb4bed1`, ветка `main`; рабочее дерево содержит изменения карточек и инструкции
- Среда: целевой `10.77.95.88`, Debian GNU/Linux 13 (trixie), x86_64, Docker 26.1.5+dfsg1, OpenSSL 3.5.10; оператор `llm`, время фиксации среды `2026-12-11T18:39:37+03:00`

## Прогоны

Общие точные команды находятся в [TRANSFER.md §4](../TRANSFER.md#4-техническая-проверка-перед-импортом). Фактически использованы `CERT=/home/llm/llmgate.pem` и `KEY=/home/llm/keyllm.pem`; из-за владельца `root:root` и прав `600` чтение OpenSSL выполнялось через `sudo`.

| Команда/проверка | Exit status | Результат |
| --- | --- | --- |
| Блок `python3` с `socket.getaddrinfo("llmgate.delta.local", 443, ...)` из TRANSFER §4 | 0 | `DNS A: 10.77.95.88`, `DNS: OK` |
| `sudo openssl pkey -in "$KEY" -noout -check` и сравнение SHA-256 публичных ключей из сертификата и закрытого ключа | 0 | `TLS key match: OK`; значения ключей и хешей в отчёт не включены |
| `sudo openssl x509 -in "$CERT" -noout -checkhost llmgate.delta.local` | 0 | `Hostname llmgate.delta.local does match certificate` |
| `sudo openssl x509 -in "$CERT" -noout -checkip 10.77.95.88` | 0 | `IP 10.77.95.88 does match certificate` |
| `docker login ghcr.io` через скрытый ввод PAT | 0 | `Login Succeeded`; PAT в вывод и evidence не попал |
| `sudo openssl verify -CAfile /etc/ssl/certs/ca-certificates.crt -untrusted "$CERT" "$CERT"` | не 0; точный код не передан | `error 18 at 0 depth lookup: self-signed certificate`; цепочка не подтверждена |
| `sudo openssl x509 -noout -subject -issuer -serial -dates -fingerprint -sha256` для трёх доставленных файлов | 0 для цикла метаданных | `llmgate.pem`: subject и issuer `CN=llmgate.delta.local`; `ca.crt`: subject и issuer `CN=delta-AUS-CA`; `callm.pem` не распознан как X.509-сертификат |
| `date --iso-8601=seconds`, `/etc/os-release`, `uname -m`, `docker --version`, `openssl version` | 0 | Среда зафиксирована выше |

## Идентификаторы и ограничения

- Закрытый срез 3.006: DNS возвращает строго `10.77.95.88`; ключ соответствует сертификату; оба SAN присутствуют; GHCR login успешен.
- Сертификат `llmgate.pem` действует по датам, но самоподписан и не выдан `delta-AUS-CA`. Он не принят как доверенный `fullchain.pem`.
- Для 3.007 требуется новый серверный сертификат и fullchain от администраторов PKI. Проверка SAN и соответствия ключа должна быть повторена на новых файлах.
- Содержимое PEM, закрытый ключ, PAT и публичные хеши ключа в evidence не включались. Отпечатки сертификатов не нужны для идентификаторов выпуска и здесь не сохраняются.
- Импорт, установка и обновление не запускались. Данный прогон не закрывает цепочку доверия или последующие карточки.
