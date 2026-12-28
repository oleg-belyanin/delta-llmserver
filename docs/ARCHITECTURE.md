# Архитектура DeltaChat и LLM Server

## 1. Назначение документа

Это основная архитектурная карта проекта. Она описывает систему в целом: gateway, пользовательский чат, API, GPU-ноды, хранимые данные, сетевые границы, инфраструктуру закрытого контура, разработку, выпуски, перенос изменений, установку и проверки.

Документ предназначен для разработчиков, агентов, администраторов инфраструктуры, ИБ, эксплуатации и приёмщиков. По нему должна быть понятна любая карточка [основного плана](implementation-plan.md) без обращения к истории чата.

Архитектура является картой решений и ссылок. Подробные команды и пошаговые процедуры находятся в действующих документах:

- [README.md](../README.md) — компоненты и эксплуатация;
- [INSTALL.md](../INSTALL.md) — точка входа установки и переноса;
- [TRANSFER.md](TRANSFER.md) — внешний выпуск и внутренний импорт;
- [INSTALL-OFFLINE.md](INSTALL-OFFLINE.md) — действия оператора на целевом сервере;
- [AGENTS.md](../AGENTS.md) — обязательные правила работы агентов;
- [plan-process.md](plan-process.md) и [plan-testing.md](plan-testing.md) — карточки, статусы, зависимости, проверки и evidence;
- [docs/evidence/](evidence/) — фактические результаты конкретных срезов кода и среды;
- [docs/archive/](archive/) — исторические сценарии, которые не отменяют действующие решения.

## 2. Границы и основные принципы

Система разделена на два независимо устанавливаемых типа серверов:

- **gateway** — единая точка доступа пользователей и приложений, чат, ключи, лимиты, учёт и маршрутизация. GPU на нём не требуется;
- **gpu-node / LLM Server** — один или несколько серверов с GPU, vLLM и локальными весами моделей.

Основные принципы:

1. Пользователи и приложения не обращаются напрямую к GPU-нодам.
2. Gateway можно установить и эксплуатировать без GPU: вход, история и управление ключами работают, каталог моделей пустой.
3. Пользовательский чат называется **DeltaChat** и построен на Open WebUI.
4. Все образы и зависимости поступают в закрытый контур через контролируемый импорт; рабочий gateway не ходит во внешний интернет.
5. Каждый переносимый выпуск связан с неизменяемым тегом `VERSION`, исходным коммитом, digest образов и SHA-256 артефактов.
6. Секреты не входят в исходники, образы, общие архивы, журналы и evidence.
7. Проверка одного уровня не заменяет другой: локальный тест не равен Docker-стеку, Docker-стек не равен установке на целевом сервере, а установка не равна GPU/нагрузочной приёмке.

## 3. Общая схема сервиса

```mermaid
%%{init: {"theme": "base", "themeVariables": {"fontFamily": "Arial, Helvetica, sans-serif", "fontSize": "16px", "lineColor": "#2d3748", "textColor": "#1a202c", "edgeLabelBackground": "#ffffff"}, "flowchart": {"nodeSpacing": 35, "rankSpacing": 60, "curve": "linear", "useMaxWidth": true, "htmlLabels": true}}}%%
flowchart LR
    subgraph WORK["Сеть рабочих мест"]
        direction TB
        OC["OpenCode<br/>рабочее место без выхода в интернет"]
        DCW["DeltaChat<br/>рабочее место, интернет есть или нет"]
        subgraph FW1["1 · AI-фаервол Check Point"]
            IDE["Cursor / Claude Code / Cowork<br/>рабочее место с интернетом"]
        end
    end

    subgraph SERVER["Серверный контур — без прямого выхода в интернет"]
        direction LR
        subgraph SOURCES["Системы разработки и клиенты LLM-платформы"]
            direction TB
            DEV["Системы разработки<br/><br/>Jira — задачи, постановка, отчёты<br/>Confluence — требования, документация<br/>GitLab — код, ветки задач"]
            CLIENTS["Клиенты LLM-платформы<br/><br/>n8n — автоматизация, в контуре<br/>AI-протокол — протоколирование<br/>OCR — распознавание документов<br/>OCR ↔ Стройбат — интеграция"]
        end

        subgraph PLATFORM["AI-агенты и LLM-платформа"]
            direction TB
            AP["Apprica<br/>платформа AI-агентов разработки<br/>этапы SDLC · итог подтверждает человек"]
            DCHAT["DeltaChat<br/>веб-чат; к модели только через шлюз"]
            GW["LLM-шлюз<br/>nginx (TLS) + LiteLLM<br/>API :8443/v1 · чат :443 · UI :9443<br/>ключи · доступ по ключу · лимиты<br/>журнал без тел запросов<br/>локальный или внешний маршрут"]
            AP -->|"HTTPS :8443/v1"| GW
            DCHAT -->|"OpenAI /v1"| GW
        end

        subgraph LLMS["LLM-серверы 1…N"]
            direction TB
            LLM["Целевой LLM-сервер<br/>GPU RTX PRO 6000 96 ГБ · 128 ГБ RAM<br/>Ubuntu 24.04 · Docker · vLLM :8000<br/><br/>qwen3.8 — Qwen3.8-27B FP8<br/>qwen3.8-opencode — целевой LoRA (код)<br/>qwen3.8-ocr — целевой LoRA (документы)"]
            LLMN["LLM-сервер 2…N<br/>совместимые модели и ревизии<br/>голосовой бот и другие сценарии"]
        end
        SOURCES ~~~ PLATFORM
        PLATFORM ~~~ LLMS
    end

    CP[["Check Point<br/>Security Gateway<br/>FIREWALL"]]

    subgraph DMZ["DMZ — выход наружу"]
        ANON["Целевой AI-анонимайзер<br/>AI Guardrails<br/>проверка и маскирование ПДн/секретов<br/>при сомнении блокирует<br/><b>единственный выход к внешним моделям</b>"]
    end

    NET["Интернет — провайдеры ИИ<br/><br/>Anthropic (Claude) · OpenAI · Cursor<br/>Яндекс · Сбер · OpenRouter<br/>другие LLM"]

    OC -->|"HTTPS 443"| AP
    DCW -->|"HTTPS 443"| DCHAT
    IDE -->|"HTTPS 443"| ANON
    DEV <-->|"API / SSH"| AP
    CLIENTS -->|"HTTPS :8443/v1"| GW
    GW -->|"все backend-соединения"| CP
    CP -->|"HTTP :8000<br/>Allow без AI"| LLM
    CP -->|"HTTP :8000<br/>Allow без AI"| LLMN
    CP -->|"HTTPS<br/>AI-инспекция"| ANON
    ANON -->|"HTTPS 443<br/>исходящий"| NET

    classDef client fill:#e3eefa,stroke:#2b6cb0,color:#1a202c,stroke-width:2px;
    classDef agent fill:#efe9fb,stroke:#6b46c1,color:#1a202c,stroke-width:2px;
    classDef gateway fill:#e4f3e8,stroke:#2f9e5f,color:#1a202c,stroke-width:3px;
    classDef model fill:#fdf0d5,stroke:#c77d0a,color:#1a202c,stroke-width:2px;
    classDef security fill:#fde2df,stroke:#cc2f2f,color:#1a202c,stroke-width:3px;
    classDef firewall fill:#fde2df,stroke:#cc2f2f,color:#9b2c2c,stroke-width:4px;
    classDef internet fill:#edf0f5,stroke:#7a8594,color:#1a202c,stroke-width:2px;
    class OC,DCW,IDE,DEV,CLIENTS client;
    class AP,DCHAT agent;
    class GW gateway;
    class LLM,LLMN model;
    class ANON security;
    class CP firewall;
    class NET internet;
    style WORK fill:#f7f8fa,stroke:#9aa5b1,stroke-width:2px,stroke-dasharray:8 5,color:#4a5568
    style SERVER fill:#f7f8fa,stroke:#9aa5b1,stroke-width:2px,color:#4a5568
    style SOURCES fill:#f7f8fa,stroke:#f7f8fa,color:#4a5568
    style PLATFORM fill:#f7f8fa,stroke:#f7f8fa,color:#4a5568
    style LLMS fill:#f7f8fa,stroke:#f7f8fa,color:#8a5300
    style FW1 fill:#fff1e6,stroke:#dd6b20,stroke-width:3px,color:#9c4221
    style DMZ fill:#fff6f5,stroke:#cc2f2f,stroke-width:2px,stroke-dasharray:8 5,color:#4a5568
```

Стрелки показывают разрешённые соединения от инициатора к цели. Обозначение **1** — защита рабочего места Check Point. Отдельный узел **Security Gateway** — единая security-граница backend-трафика, развёрнутая на сетевом appliance/ВМ/кластере Check Point, а не агент на сервере LiteLLM. Весь backend-трафик LiteLLM проходит через Security Gateway: внутренние модели — через stateful fast path без AI-инспекции, внешние — через AI-анонимайзер и AI Agent Security. Приложения используют HTTPS API `:8443/v1`, пользователи DeltaChat — HTTPS `:443`, администратор LiteLLM — HTTPS `:9443`; системный администратор подключается к gateway по SSH `:22`.

### 3.1. Контур интеграции со Стройбатом

Сервис OCR относится к проекту `act_processor` и является отдельным клиентом gateway, а не контейнером
`gateway/docker-compose.yml`. Стройбат передаёт ему заявку и фотографии; OCR обращается к модели только через
OpenAI-совместимый API шлюза. Gateway `llmgate.delta.local / 10.77.95.88` уже развёрнут. GPU-нода
`llm.delta.local` и LoRA `qwen3.8-ocr` являются целевыми компонентами и требуют подключения по карточке 4.005.

```mermaid
%%{init: {"flowchart": {"nodeSpacing": 45, "rankSpacing": 65, "curve": "linear", "useMaxWidth": true}}}%%
flowchart LR
    subgraph clients["Интеграция со Стройбатом"]
        direction TB
        SB["Стройбат"]
        OCR["Сервис OCR<br/>ocr.delta.local · 10.77.95.68<br/>8 vCPU · 32 ГБ RAM"]
    end

    subgraph gateway["LLM-шлюз (развёрнут)<br/>llmgate.delta.local · 10.77.95.88<br/>4 vCPU · 8 ГБ RAM · SSD 50 ГБ"]
        direction TB
        GWN["nginx 1.30<br/>HTTPS :443 · :8443 · :9443"]
        LLM["LiteLLM 1.108.3 · :4000<br/>2 workers · ключи · лимиты<br/>least-busy · health checks · журнал"]
        PG[("PostgreSQL 16<br/>БД litellm")]
        REDIS[("Redis 7.4<br/>состояние роутера")]
        GWN -- "HTTP :4000" --> LLM
    end

    CP[["Check Point<br/>Security Gateway<br/>FIREWALL<br/>destination-политики"]]

    subgraph llmhost["Целевой LLM-сервер · llm.delta.local<br/>RTX PRO 6000 96 ГБ · 24 CPU · 128 ГБ RAM"]
        direction TB
        V["vLLM 0.33.0 · :8000"]
        BASE["Qwen3.8-27B FP8<br/>базовая модель"]
        L1["LoRA qwen3.8-ocr<br/>целевой адаптер"]
        V --- BASE
        BASE --- L1
    end

    EXT["Внешние LLM API<br/>разрешённые внешние модели"]

    SB -- "заявка + фото" --> OCR
    OCR -- "HTTPS :8443/v1<br/>ключ OCR" --> GWN
    LLM -- "все backend-соединения<br/>api_base выбран LiteLLM" --> CP
    CP -- "llm.delta.local:8000<br/>Allow без AI · VLLM_API_KEY" --> V
    CP -- "approved FQDN:443<br/>HTTPS Inspection + AI Agent Security" --> EXT
    LLM -- "SQL :5432" --> PG
    LLM -- "TCP :6379" --> REDIS
    style CP fill:#fde2df,stroke:#cc2f2f,stroke-width:4px,color:#9b2c2c
    style EXT fill:#edf0f5,stroke:#7a8594,stroke-width:2px,color:#1a202c
```

Для OCR целевым остаётся внутренний маршрут к `qwen3.8-ocr` через Check Point stateful fast path без
AI-инспекции. Тот же OpenAI-совместимый API после завершения целевого этапа 6 позволяет публиковать разрешённые
внешние модели: LiteLLM выбирает их `api_base`, а Check Point применяет HTTPS Inspection и AI Agent Security.
Смена клиентского адреса и отдельный AI-роутер не требуются; доступ определяется ключом, каталогом LiteLLM и
политиками Check Point. Внешние модели не входят в стендовое подключение LoRA 4.005 и проверяются отдельно в 6.004.

### 3.2. Целевой ИИ-шлюз Check Point и разделение маршрутов

Карточка 6.001 зафиксировала целевой контур Check Point AI Security, карточка 6.008 приняла destination-based
классификацию, а карточка 6.009 устранила разделение security-ответственности между LiteLLM и Check Point. LiteLLM
является точкой каталога, виртуальных ключей, лимитов, учёта и выбора backend, но не принимает решение об
internal/external security-политике. Клиенты используют существующий API `https://llmgate.delta.local:8443/v1`.
**Все исходящие backend-соединения LiteLLM проходят через Check Point Security Gateway**: внутренние destination
разрешаются без AI-инспекции, внешние проходят требуемую AI-инспекцию, неизвестные запрещаются. Отдельный
самостоятельный AI-роутер между LiteLLM и Check Point не вводится.

```mermaid
%%{init: {"flowchart": {"nodeSpacing": 40, "rankSpacing": 55, "curve": "linear", "useMaxWidth": true}}}%%
flowchart LR
    C["DeltaChat / приложения<br/>единый /v1 API"]
    N["nginx"]
    L["LiteLLM<br/>model → настроенный api_base<br/>ключи · права · лимиты · маршруты"]
    G["AI Guardrails<br/>Guard API; не проксирует трафик"]
    N --> L
    L -. "при необходимости<br/>проверка входа/выхода" .-> G
    C --> N
    L -->|"все backend-соединения<br/>api_base уже выбран LiteLLM"| CP[["Check Point<br/>Security Gateway<br/>FIREWALL<br/>destination-политики"]]
    CP -->|"llm.delta.local:8000<br/>Allow без AI-инспекции"| IR["Внутренний fast path<br/>stateful firewall"]
    IR --> V["LLM Server / vLLM"]
    CP -->|"approved-ai-provider:443<br/>HTTPS Inspection + AI Agent Security"| E["Внешние LLM API"]
    CP -->|"другое назначение"| X["Deny по умолчанию"]
    E -->|"ответ в том же соединении"| CP
    W["Workforce AI Security<br/>на рабочих местах"] -. "контроль прямого доступа<br/>к внешним AI-сервисам" .-> E
    style CP fill:#fde2df,stroke:#cc2f2f,stroke-width:4px,color:#9b2c2c
```

Check Point изображён отдельным узлом **Security Gateway** на пути backend-трафика. Это сетевой appliance, ВМ или
кластер Check Point; установка агента на сервер LiteLLM не предполагается. Внутренние модели проходят только stateful
firewall fast path без AI-инспекции; внешние запросы и ответы проходят обязательный inline AI-контроль. Ответы обеих
зон возвращаются к LiteLLM по тем же stateful-сессиям. Двойной контур и подпись `FIREWALL` используются как переносимое
Mermaid-обозначение межсетевого экрана без внешних иконок или изображений.

Роли компонентов разделены:

- **LiteLLM** сопоставляет публичный псевдоним модели с заранее настроенным `api_base`, проверяет виртуальные ключи
  и права, применяет квоты и бюджеты, выполняет балансировку, повторы и учёт. Клиент не задаёт `api_base`, адрес
  провайдера, DNS, прокси или собственный внешний ключ. Например, `qwen3.8` ведёт на
  `http://llm.delta.local:8000/v1`, а одобренный `ext-openai-*` — на `https://api.openai.com/v1`.
- **Check Point Security Gateway** принадлежит вся сетевая и AI security-политика. Он получает все backend-соединения
  после выбора `api_base`, разрешает внутренние destination без AI-инспекции, применяет HTTPS Inspection и AI Agent
  Security к поддерживаемым внешним API и запрещает прочие назначения.
- **AI Guardrails / Guard API** дополняет inline-контроль для неподдерживаемых или custom API, проверки ответа и
  применимых agent steps. Guard API не является DNS/IP-роутером и не заменяет прохождение внешнего соединения через
  Security Gateway.
- **Workforce AI Security** контролирует Shadow AI и прямое использование внешних сервисов на конечных устройствах:
  браузер, desktop, IDE и MCP. Его endpoint-компоненты не заменяют защиту серверного потока LiteLLM → внешний LLM.

Решение принимается в следующем порядке:

| Фактическое назначение после LiteLLM | Маршрут и защита |
| --- | --- |
| Внутренняя группа LLM Server, TCP 8000/8001 | Через Security Gateway: приоритетный Allow, stateful fast path без AI Agent Security и HTTPS Inspection |
| Согласованный внешний FQDN из поддерживаемых AI-приложений Check Point, TCP 443 | Security Gateway + HTTPS Inspection + AI Agent Security |
| Согласованный custom/неподдерживаемый внешний API | Security Gateway; дополнительно Guard API, если он обеспечивает требуемую проверку; иначе запрет |
| Любой другой внешний адрес или попытка обхода | Deny по умолчанию |

Для внутренних backend допустимы стабильные IP-группы и FQDN. Для внешних провайдеров нельзя полагаться только на
IP из-за CDN, anycast, shared и динамических адресов: используются поддерживаемые Check Point приложения/FQDN, SNI
и HTTPS Inspection. LiteLLM работает только через контролируемые внутренние DNS; произвольные DNS и DoH не
используются. Внутреннее правило имеет приоритет над внешним, чтобы OpenAI-совместимый vLLM не классифицировался
как внешний сервис по формату payload.

Для минимальной добавленной задержки внутренний fast path использует статические IP/порты, высокий приоритет правила,
обычную stateful-маршрутизацию без AI Agent Security, HTTPS Inspection, контентных проверок, проксирования и NAT,
если NAT не требуется топологией. Журналируются сетевые метаданные без prompt. Аппаратное/программное ускорение
SecureXL применяется, если конкретный appliance, версия, интерфейсы и правило подтверждают eligibility. Пороговая
задержка не предполагается по названию функции: на стенде сравниваются прямой baseline и путь через Check Point,
измеряются сетевая добавка p50/p95/p99 и TTFT реальной модели под нагрузкой. Доступность внутреннего пути при отказе
Security Gateway обеспечивается согласованной HA-схемой, а не обходным маршрутом вне политики.

Префикс `ext-` сохраняется для понятного каталога и прав виртуальных ключей, но не является security-классификатором.
Права ключей, квоты и бюджеты остаются прикладными функциями LiteLLM и не дублируют AI-политики Check Point. Fallback
настраивается только между совместимыми deployment; каждое новое назначение независимо проверяется Check Point.
LiteLLM не содержит собственной таблицы «разрешить внутрь / применить защиту наружу».

Весь backend-трафик LiteLLM проходит через Check Point; обходные маршруты к внутренним и внешним backend запрещены.
Прямые обращения приложений и пользователей к внешним LLM API запрещаются. Внешние ключи хранятся только на стороне
LiteLLM. Ошибка классификации, недоступность обязательной AI-инспекции или таймаут используемого Guard API означают
fail-closed для внешнего запроса; отказ AI-blade или Guard API не должен останавливать внутренний fast path, пока
сам Security Gateway исправен. Полный отказ Security Gateway затрагивает обе зоны и закрывается HA-требованиями.
Health checks используют синтетические данные. Для Check Point создаются отдельные проекты приложений и сред, а
`request_id` связывает события LiteLLM, Guardrails и Security Gateway без обязательной записи текстов в LiteLLM.

Первый внешний срез ограничивается текстовыми запросами. PDF, изображения, audio, tools и MCP для внешних моделей
блокируются до отдельной проверки поддерживаемых механизмов защиты. По документации R82.20 AI Agent Security
инспектирует текстовые prompt длиной до 512 КБ и содержит список поддерживаемых приложений; AI Guardrails проверяет
текст и поддерживает model-agnostic Guard API. Для блокировки опасного ответа потоковая передача не должна отдавать
пользователю непроверенные фрагменты: реализация обязана подтвердить потоковый enforcement либо использовать
буферизацию с измеренной задержкой.

Workforce AI Security настраивается на исключение внутренних обращений к `llmgate.delta.local`, сохраняя контроль
прямых внешних AI-сервисов. Выбор внешней модели внутри DeltaChat защищается серверным контуром. Подробные события
Check Point могут содержать prompt, поэтому сроки хранения, права просмотра, выгрузка в SIEM и требования 152-ФЗ
принимаются ответственными лицами до промышленной приёмки.

Нормативные сведения о возможностях продукта: [Workforce AI Security Architecture](https://sc1.checkpoint.com/documents/Workforce_AI_Security/Workforce_AI_Security/architecture/architecture_and_key_concepts.html),
[R82.20 AI Agent Security](https://sc1.checkpoint.com/documents/R82.20/WebAdminGuides/EN/CP_R82.20_ThreatPrevention_AdminGuide/Content/Topics-TPG/Lakera_AI_Agent_Security.htm)
и [AI Guardrails / Guard API](https://docs.lakera.ai/guard). Инфраструктурная подготовка, реализация и целевые проверки
выполняются по карточкам 6.002–6.005; до их закрытия эта схема является целевой. Поддержка каждого выбранного
провайдера, streaming и destination-based классификация подтверждаются на стенде 6.004, а не предполагаются по
одному формату OpenAI-совместимого API.

Внешние GitHub/GHCR и внутренние GitLab/Harbor относятся к поставке и обновлению, а не к обработке пользовательского запроса. Artifact Keeper временно исключён и рассматривается только в карточке 7.001 после устранения лимитов. См. раздел 9.

## 4. Компоненты gateway

Фактический состав определяется [gateway/docker-compose.yml](../gateway/docker-compose.yml).

| Компонент | Закреплённая версия | Ответственность | Состояние и данные |
| --- | --- | --- | --- |
| nginx | 1.30-alpine | TLS, вход чата/API, ограничение публичных путей, оформление, безопасная 503 при недоступности LiteLLM | `certs/`, `branding/`, `config/nginx.conf` |
| DeltaChat / Open WebUI | 0.13.3 + pypdfium2 5.15.1 | Пользователи, история, вложения, чат с LiteLLM, PDF и изображения | БД `openwebui`, файлы `data/openwebui` |
| LiteLLM | 1.108.3, два workers | Мастер/личные/служебные ключи, лимиты, расход, каталог, маршрутизация и повторные попытки | БД `litellm`, `data/litellm.yaml` |
| PostgreSQL | 16-alpine | Две логические БД: `litellm` и `openwebui` | `data/pg`, резервные дампы |
| Redis | 7.4-alpine | Общее состояние workers: занятость и cooldown | Без постоянного хранения; порт наружу не публикуется |

Дополнительные локальные компоненты:

- `config/litellm_callbacks.py` — безопасные и понятные ошибки пустого каталога, неизвестной модели, таймаута и недоступности;
- `scripts/render-litellm-config.sh` — атомарная генерация маршрутов из `GPU_NODES` и `FORM13_NODES`;
- `scripts/apply-nodes.sh` — проверка и применение нод без переустановки чата;
- `scripts/user-create.sh`, `key-create.sh`, `key-revoke.sh`, `usage.sh` — пользователи, ключи и расход;
- `scripts/backup.sh` — копии двух БД, файлов чата и `.env`;
- `scripts/smoke-test.sh`, `nodes-check.sh` и `tool-calling-check.sh` — эксплуатационные проверки, включая `tool_calls` через HTTPS API.

## 5. Потоки запросов

### 5.1. Веб-чат

1. Браузер обращается к nginx по HTTPS 443.
2. nginx передаёт запрос Open WebUI на внутренний порт 8080.
3. Open WebUI аутентифицирует пользователя и читает/записывает историю в PostgreSQL.
4. Для генерации Open WebUI обращается к `http://litellm:4000/v1` со служебным ключом.
5. LiteLLM проверяет ключ, права и лимиты, выбирает совместимый deployment и передаёт запрос одной GPU-ноде.
6. Ответ возвращается потоком через Open WebUI и nginx.

Самостоятельная регистрация выключена. Логины чата имеют домен `delta.local`, но не требуют реального почтового ящика.

### 5.2. API приложений

1. Приложение использует личный ключ и `https://llmgate.delta.local:8443/v1`.
2. nginx разрешает только предусмотренные OpenAI-пути: models, chat/completions, completions, responses и embeddings.
3. Административные пути через внешний API 8443 закрыты. LiteLLM UI доступен администратору LiteLLM по HTTPS 9443 с входом `admin` / `LITELLM_UI_PASSWORD`, без обязательного SSH; loopback 8080 сохранён для системных скриптов. `PROXY_BASE_URL` фиксирует публичный HTTPS-origin UI и используется LiteLLM для ссылок-приглашений, предотвращая редирект onboarding на plain HTTP.
4. LiteLLM выполняет авторизацию, лимиты, учёт и маршрутизацию.

Для сервиса OCR используется тот же внешний API `https://llmgate.delta.local:8443/v1` с отдельным ключом OCR.
Прямой маршрут OCR → GPU-нода запрещён: доступ к `llm.delta.local:8000` имеет только gateway. Ключ, лимиты и
публичный маршрут к целевому адаптеру `qwen3.8-ocr` создаются при стендовом подключении 4.005.

### 5.3. Пустой каталог моделей

Пустые `GPU_NODES` и `FORM13_NODES` — штатное состояние:

- `GET /v1/models` с действующим ключом возвращает HTTP 200 и `data: []`;
- генерация возвращает 503 `no_models_configured`;
- неверный/отозванный ключ получает 401;
- вход, история и управление ключами продолжают работать;
- фиктивные адреса и обращения к моделям не создаются.

### 5.4. PDF и изображения

Поток PDF:

```mermaid
%%{init: {"flowchart": {"nodeSpacing": 35, "rankSpacing": 45, "curve": "linear", "useMaxWidth": true}}}%%
flowchart LR
    U["Загрузка PDF"] --> A["Проверка владельца / доступа"]
    A --> S["Локальное хранение<br/>Open WebUI"]
    S --> F["pdf_pages.py"]
    F --> W["Изолированный<br/>pdf_worker.py"]
    W --> P["PNG страниц<br/>+ текстовый слой"]
    P --> M["Выбранная модель<br/>с поддержкой изображений"]
    M --> R["Ответ"]
```

Действующие пределы описаны в [README.md](../README.md): до 10 страниц, 150 DPI, до 10 изображений суммарно, до 8 млн пикселей на страницу, до 25 МБ на файл и до 5 файлов в сообщении. Внутри DeltaChat отдельный OCR-сервис для PDF не используется; скан читает модель с поддержкой изображений. Внешний сервис OCR `act_processor` относится к отдельной интеграции со Стройбатом (раздел 3.1) и не участвует в обработке PDF чата.

Обработка выполняется на gateway без внешней сети. Проверяются права доступа, изолированный Python, лимит памяти 768 МБ, CPU 20 с, внешний таймаут 30 с и не более двух параллельных рендеров. Реализация: [pdf_pages.py](../gateway/config/functions/pdf_pages.py), [pdf_worker.py](../gateway/config/pdf_worker.py), [Dockerfile](../gateway/docker/openwebui/Dockerfile).

## 6. LLM Server / GPU-ноды

Каждая нода запускает [gpu-node/docker-compose.yml](../gpu-node/docker-compose.yml) и хранит собственные веса. Основной образ — vLLM `v0.33.0`.

### Основная модель

- Qwen3.8-27B FP8;
- внутренний API ноды `:8000`;
- публичные через gateway имена `qwen3.8` и `qwen3.8-thinking`;
- это одна модель с разными режимами рассуждений, а не две копии весов;
- максимальный контекст по текущей конфигурации — 65536 токенов;
- ожидаемый класс оборудования — RTX PRO 6000 96 ГБ или совместимая GPU.

Целевая первая нода имеет DNS-имя `llm.delta.local`. Для интеграции со Стройбатом на основной модели должен быть
подключён LoRA-адаптер `qwen3.8-ocr`. Текущий [gpu-node Compose](../gpu-node/docker-compose.yml) запускает основную
Qwen3.8 без LoRA: включение адаптера, его маршрут через LiteLLM и сквозной OCR-запрос относятся к целевой карточке
4.005, а не к уже развёрнутому gateway.

### Дополнительная модель

- Qwen3-VL-8B + LoRA `form13`;
- включается только на выбранных нодах через `enable-form13.sh`;
- внутренний API ноды `:8001`;
- через gateway появляются `form13` и `qwen3-vl-8b`.

### Правила группы нод

- Ноды одной группы должны иметь одинаковые модель, ревизию, ключ и совместимые параметры.
- Это горизонтальное масштабирование: каждый запрос целиком обслуживает одна нода. Контекст и видеопамять нод не объединяются.
- `VLLM_BIND_IP` и `FORM13_BIND_IP` должны ограничивать интерфейс; сеть разрешает доступ к 8000/8001 только с gateway.
- `apply-nodes.sh` перезапускает LiteLLM, поэтому активные ответы могут оборваться; подключение и удаление выполняются в окно обслуживания.
- Реальные GPU, ревизии, генерация, failover и производительность ещё не подтверждены целевым стендом.

## 7. Данные, секреты и жизненный цикл

| Объект | Расположение/владелец | Правила |
| --- | --- | --- |
| Пользователи, история, настройки чата | PostgreSQL `openwebui` | Не выводить содержимое в тесты и отчёты |
| Файлы и вложения чата | `data/openwebui` | Сохранять при обновлении, включать в резервные копии |
| Ключи, лимиты, расход | PostgreSQL `litellm` | Логируются учётные данные операций, но не тексты запросов/ответов |
| Состояние балансировки | Redis | Непостоянное, восстанавливается по работающим нодам |
| Секреты gateway | `gateway/.env`, права 600 | Не копировать в Git, Release или evidence |
| TLS шлюза | `certs/fullchain.pem`, `certs/privkey.pem` | Ключ без парольной фразы, права 600, передача отдельно |
| Ключ нод | `VLLM_API_KEY` | Одинаковый для совместимой группы, скрытый ввод |
| Модели и LoRA | `data/models`, `data/lora` на каждой ноде | Не включаются в gateway-выпуск |
| Копии | `data/backups` или согласованный `BACKUP_DIR` | Проверять восстановление; не удалять `data/` или volumes |

Членство в группе `docker` фактически даёт административный контроль хоста. После `usermod -aG docker llm` требуется новый SSH-сеанс. Для установки используется `/opt/llm-platform`; повторный запуск и обновление не должны удалять существующие `.env`, `data/` и `certs/`.

По решению владельца роли разделены операционно: SSH предназначен системному администратору, а администратор LiteLLM работает через HTTPS 9443 с отдельным `LITELLM_UI_PASSWORD`. Это не является защитой LiteLLM от администратора хоста, который сохраняет технический доступ к `.env` и контейнерам.

`docker compose down -v` запрещён. Обновление выполняет копии БД и `.env`; для чата сохраняется прежний образ. Фактические обновление и откат на целевом сервере являются отдельным gate, а не следствием успешной сборки.

## 8. Сеть, DNS и TLS

### Сеть

| Поток | Порт | Назначение |
| --- | --- | --- |
| Пользователи → gateway | TCP 443 | DeltaChat по HTTPS |
| Приложения → gateway | TCP 8443 | OpenAI-совместимый API |
| Сервис OCR `10.77.95.68` → gateway `10.77.95.88` | TCP 8443 | HTTPS `/v1`, отдельный ключ OCR; целевой маршрут |
| Gateway → `llm.delta.local` | TCP 8000 | Целевая основная GPU-нода, доступ только с gateway |
| Администратор LiteLLM → gateway | TCP 9443 | LiteLLM UI по HTTPS без SSH |
| Администратор → gateway | TCP 22 | SSH и SSH-туннель администрирования |
| Gateway → GPU-нода | TCP 8000 | Основная модель |
| Gateway → выбранная GPU-нода | TCP 8001 | form13, если включена |
| Импортёр → GitLab/Harbor | TCP 443 | Внутренняя поставка |
| Импортёр → GitHub/GHCR | TCP 443 | Только временный внешний импорт |
| Host → nginx | 80 и 8080 на loopback | Локальные проверки и администрирование |

Прямой доступ пользователей к GPU-портам запрещён. Опубликованные Docker-порты могут обходить отдельные правила UFW, поэтому ограничение проверяется фактически с клиентской машины.

### DNS

- `llmgate.delta.local` — единственное действующее DNS-имя шлюза; A-запись создана на `10.77.95.88`.
- `ocr.delta.local` / `10.77.95.68` — адрес внешнего сервиса OCR из проекта `act_processor`; он является клиентом gateway и не размещается в его Compose-стеке.
- `llm.delta.local` — целевое DNS-имя первой GPU-ноды; IP-адрес и фактическую DNS/сетевую доступность подтверждает карточка 4.005.
- `chat.delta.local` уже занято и полностью исключено из решения.
- Первоначально допускается доступ по `https://10.77.95.88`; затем `PUBLIC_HOST` переводится на `llmgate.delta.local`.

### TLS

Существуют две разные роли:

1. Корневой `delta-AUS-CA` устанавливает доверие клиентов и серверов к внутренним сервисам. Он не является серверным сертификатом и его закрытый ключ на gateway не размещается.
2. Отдельный серверный сертификат шлюза подтверждает его адрес. SAN: `iPAddress:10.77.95.88` и `DNS:llmgate.delta.local`. Общий wildcard `*.delta.local` не подтверждает IP.

На текущем сервере CA уже установлен, файлы сертификата доставлены в `/home/llm/`. Перед установкой оператор проверяет имена файлов, соответствие ключа, SAN и срок действия, не включая содержимое в evidence. При смене DNS/TLS применяется [процедура из INSTALL-OFFLINE.md](INSTALL-OFFLINE.md#6-переход-с-ip-на-dns).

Отключение TLS-проверки и `insecure-registries` не используются.

## 9. Инфраструктура разработки и закрытого контура

| Среда | Назначение и принятые параметры |
| --- | --- |
| Внешняя Linux-машина | Изменения кода, тесты, сборка пяти AMD64-образов, Git commit/tag, GHCR и GitHub Release. Для тестов и публикации требуется Python ≥ 3.10; Anaconda Python 3.8 не поддерживается |
| Внешний Git | `git@github.com:oleg-belyanin/delta-llmserver.git`; на момент решения репозиторий публичный |
| Внешние образы | `ghcr.io/oleg-belyanin/delta-llmserver-<компонент>:<VERSION>`; пакеты приватные |
| Внутренний импортёр | `10.77.95.88`, он же целевой gateway |
| Внутренний GitLab | `https://glab.delta.local/ai_projects/llmserver`; первоначально пустой проект |
| Внутренний Harbor | `reg.delta.local/ai`; здоровые Registry и Trivy; publisher и pull-only robot-аккаунты |
| Artifact Keeper | В текущий перенос не входит; существующий Generic Local Private `llmserver` зарезервирован до карточки 7.001 |
| Windows Server через VDI | Только SSH/SCP-диагностика и перенос отдельных файлов; не среда запуска Docker |

PowerShell-автоматизация не выбрана: на Windows Server PowerShell 5.1, политика `AllSigned`, нет Posh-SSH и выданного Code Signing-сертификата. Установка выполняется локальным Bash-сценарием на Debian. Это не мешает использовать `scp.exe` для передачи сертификата.

Целевой сервер проверен: Debian 13.8 AMD64, 4 CPU, 7,8 ГиБ RAM, 86 ГБ свободно, Docker 26.1.5, Compose 2.26.1, NTP и свободные порты. Из проверенных утилит отсутствовал curl, поэтому первичная загрузка использует Python, а curl ставится из локальных `.deb`. Подробности — [internal-preflight evidence](evidence/internal-preflight-2026-12-10.md).

## 10. Разработка по карточкам

Работа регулируется [AGENTS.md](../AGENTS.md), [порядком](plan-process.md) и [основным планом](implementation-plan.md).

Для любой задачи:

1. Проверяется точный checkout и `git status`; чужие изменения сохраняются.
2. Читаются AGENTS, процесс, методика тестирования, применимая карточка и этот архитектурный документ.
3. Карточка имеет постоянный номер, один статус (`план`, `в работе`, `выполнено`), контур, результат, оба поля блокеров и поля времени `Взято в работу`, `Завершено`, `Время работы`.
4. В плане не более одной карточки `в работе`; активной является первая незакрытая карточка линейного потока.
5. Результат и обязательные проверки определяются до реализации. Недоступный обязательный контур записывается блокером, а не заменяется более слабой проверкой.
6. Evidence содержит commit, ветку, состояние дерева, среду, версии/digest, команды без секретов, exit status, дату и ограничения.
7. Коммит, push, тег, публикация, импорт и установка выполняются только по явному запросу владельца. Направление интеграции обозначается `target ← source`; force-push не применяется.
8. Изменение установки, обновления, отката, сети, данных или формата выпуска сопровождается обновлением действующих инструкций и применимой проверкой отката.

Оценка свыше 250 тысяч токенов или результат, который нельзя закрыть целиком, требует расщепления карточки по [process §7](plan-process.md#7-расщепление).

## 11. Повторяемый выпуск и перенос изменений

### 11.1. Схема

Первичный запуск 3.003 выполняется до настройки внутреннего CI из уже скачанного GitHub Release. Каталог `dist/<VERSION>-import` повторно проверяется по `SHA256SUMS`, офлайн-архив распаковывается локально, затем `install-offline.sh` получает пять образов из Harbor и устанавливает gateway без внешних pull/build/APT/PyPI. GitLab и Artifact Keeper не участвуют в этом запуске.

Целевой повторяемый маршрут после пользовательской приёмки настраивается отдельными карточками 3.008–3.009 и интеграционной 3.002. Artifact Keeper в него не входит; его возможное включение отложено в 7.001:

```mermaid
%%{init: {"flowchart": {"nodeSpacing": 40, "rankSpacing": 55, "curve": "linear", "useMaxWidth": true}}}%%
flowchart TB
    D["Внешняя разработка<br/>checkout / карточка / проверки<br/>commit и новый VERSION"]
    P["transfer/publish-external.sh"]
    G["GitHub main + tag"]
    I["Пять приватных<br/>GHCR-образов"]
    R["GitHub Release<br/>исходники · офлайн-архив · Debian packages<br/>MANIFEST.json · SHA256SUMS"]
    M["10.77.95.88<br/>transfer/import-internal.sh"]
    GL["GitLab<br/>ai_projects/llmserver"]
    H["Harbor ai<br/>проверка AMD64/digest и Trivy"]
    W["transfer/download-internal.sh<br/>GitHub Release или SCP"]
    C["Проверка SHA-256<br/>и версии манифеста"]
    O["transfer/install-offline.sh"]
    T["Harbor pull + /opt/llm-platform<br/>install.sh или upgrade.sh<br/>OFFLINE_INSTALL=1"]

    D --> P
    P --> G
    P --> I
    P --> R
    G --> M
    I --> M
    M --> GL
    M --> H
    R --> W
    W --> C
    C --> O
    H --> O
    O --> T
```

Подробные команды находятся в [TRANSFER.md](TRANSFER.md); операторский сценарий — в [INSTALL-OFFLINE.md](INSTALL-OFFLINE.md).

### 11.2. Правила доступа

- Внешняя публикация требует `write:packages` только на внешней машине.
- Внутренний GHCR импорт использует временный PAT только с `read:packages`. При неинтерактивном входе он задаётся через `GH_USER`/`GH_PAT` и передаётся Docker через stdin; после импорта переменные удаляются через `unset`.
- Harbor publisher использует Repository Pull + Push; целевой puller — только Pull.
- Artifact Keeper не используется, его publisher/reader tokens в текущем переносе не запрашиваются.
- Токены запрашиваются скрытым вводом и не передаются в argv. GitHub и Harbor имеют раздельные учётные данные.
- После завершения временного окна внешний доступ и PAT отзываются; logout выполняется согласно инструкциям.
- Очистка Bash-истории не заменяет отзыв раскрытого секрета.

### 11.3. Повторные изменения

Каждое изменение проходит новый тег, проверки, внешний выпуск и установку; после настройки CI внутренний импорт выполняется через GitLab CI. Уже установленный выпуск под прежним тегом не перезаписывается. Образы повторно импортируются только при необходимости; до выбора решения 3.009 ручной повтор не закрывает digest gate. Офлайн-архив скачивается напрямую из GitHub Release либо переносится через SCP. Исследование Artifact Keeper 3.010 и его повторное включение 7.001 находятся в конце плана и не блокируют обновления.

Внешний GitHub-репозиторий использует `object-format=sha256`. Совместимость внутреннего GitLab проверяется при первом переносе; ошибку нельзя обходить перезаписью общей истории.

## 12. Проверки и evidence

[Методика](plan-testing.md) определяет обязательный набор по фактически изменённому поведению.

| Контур | Типовые проверки | Граница |
| --- | --- | --- |
| Локально | unittest, shell-синтаксис, имитатор Artifact Keeper, безопасные пути и SHA-256 | Не подтверждает контейнеры или целевой сервер |
| Docker | Compose config, LiteLLM API, полный стек без моделей, PDF с `--network none`, чистый Debian для `.deb` | Не подтверждает TLS/DNS/GPU/нагрузку контура |
| Стенд | Импорт, установка, перезапуск, обновление/откат, ноды, failover и нагрузка | Не заменяет протокол ответственного приёмщика |
| Протокол | Решения администраторов, пользовательская и промышленная приёмка | Не заменяет автоматические регрессии |
| — | Review документов, ссылки, карточки и процесс | Не подтверждает работу реализации |

Текущие результаты:

- [offline-release-v2026-12-10.md](evidence/offline-release-v2026-12-10.md) — сборка, пять digest, полный Docker-стек, PDF, `.deb`, внешний Release;
- [internal-preflight-2026-12-10.md](evidence/internal-preflight-2026-12-10.md) — целевой сервер, внутренние сервисы и CA;
- [internal-resources-2026-12-11.md](evidence/internal-resources-2026-12-11.md) — подтверждение DNS, доставленного сертификата и GitHub-доступа администраторами;
- [plan-rewrite-2026-12-11.md](evidence/plan-rewrite-2026-12-11.md) — реконструкция плана;
- [architecture-document-2026-12-11.md](evidence/architecture-document-2026-12-11.md) — этот документ и его ссылки.
- [dns-tls-ghcr-preflight-2026-12-11.md](evidence/dns-tls-ghcr-preflight-2026-12-11.md) — DNS, SAN/ключ и GHCR подтверждены; self-signed сертификат не прошёл цепочку доверия.
- [internal-import-attempt-v2026-12-10-1-2026-12-12.md](evidence/internal-import-attempt-v2026-12-10-1-2026-12-12.md) — предварительный ручной перенос: образы доступны в Harbor, выявлены GitLab SHA-256, digest и Artifact Keeper 413.
- [gateway-first-install-v2026-12-10-1-2026-12-12.md](evidence/gateway-first-install-v2026-12-10-1-2026-12-12.md) — первая установка, пять healthy-сервисов, HTTPS, пустой каталог, ключи и история.
- [litellm-ui-9443-docker-2026-12-12.md](evidence/litellm-ui-9443-docker-2026-12-12.md) и [стендовый прогон](evidence/litellm-ui-9443-stand-2026-12-12.md) — отдельный LiteLLM UI HTTPS 9443, разграничение портов и откат.
- [stroybat-ocr-architecture-2026-12-14.md](evidence/stroybat-ocr-architecture-2026-12-14.md) — согласованный контур Стройбат/OCR, адреса, Mermaid-схема и граница целевого подключения 4.005.
- [ai-gateway-architecture-2026-12-14.md](evidence/ai-gateway-architecture-2026-12-14.md) — целевой ИИ-шлюз Check Point, разделение внутренних и внешних маршрутов и review официальных источников.
- [mermaid-diagrams-2026-12-14.md](evidence/mermaid-diagrams-2026-12-14.md) — перевод действующих текстовых схем в Mermaid и отрисовка восьми блоков.
- [architecture-main-mermaid-redesign-2026-12-14.md](evidence/architecture-main-mermaid-redesign-2026-12-14.md) — редизайн общей схемы по эталонному инфраструктурному SVG и визуальный review.
- [ai-gateway-destination-routing-architecture-2026-12-14.md](evidence/ai-gateway-destination-routing-architecture-2026-12-14.md) — принятая destination-based классификация backend, единый клиентский API и Check Point-граница вокруг LiteLLM.
- [checkpoint-unified-backend-security-2026-12-14.md](evidence/checkpoint-unified-backend-security-2026-12-14.md) — весь backend-трафик через Check Point, внутренний fast path и критерии измерения задержки.
- [stroybat-checkpoint-external-models-2026-12-14.md](evidence/stroybat-checkpoint-external-models-2026-12-14.md) — Check Point и целевые внешние модели в контуре Стройбат/OCR.
- [checkpoint-separate-gateway-diagrams-2026-12-14.md](evidence/checkpoint-separate-gateway-diagrams-2026-12-14.md) — отдельный Security Gateway на схемах без рамок вокруг LiteLLM и без обозначения агента на хосте.

Не закрыты фактические CI-импорт, обновление/откат, DNS-переход, GPU-ноды, качество ответов и промышленная нагрузка. Для них существуют отдельные карточки.

## 13. Связь карточек плана с архитектурой

| Карточки/этап | Предмет | Основные разделы и документы |
| --- | --- | --- |
| 0.001–0.003 | Процесс, время и план | Разделы 10, 12; AGENTS, process, testing |
| 1.001 | Состав и зависимости | Разделы 3–7; README и Compose |
| 1.002 | Целевая инфраструктура | Разделы 8–9; internal-preflight evidence |
| 1.003 | Маршрут переноса | Разделы 9, 11; TRANSFER |
| 1.004 | DNS, TLS, GitHub-доступ | Разделы 8, 9, 11; REQUEST-ADMINS |
| 2.001 | Скрипты публикации/импорта | Раздел 11; `transfer/` и tests.test_transfer |
| 2.002 | Offline install/update | Разделы 7, 11; INSTALL-OFFLINE |
| 2.003–2.004 | Образы, стек, PDF, Debian | Разделы 4, 5, 12; offline-release evidence |
| 2.005 | GitHub/GHCR/Release | Разделы 9–11; манифест и offline-release evidence |
| 2.006 | Инструкции и архив | Разделы 1, 13; карта документов |
| 2.007 | Архитектурная карта | Весь документ, review и ссылки |
| 3.001 | Протокол ресурсов | Разделы 8–9; internal-resources evidence |
| 3.006 | DNS/SAN/ключа/GHCR-проверка | Разделы 8, 9, 11 |
| 3.003 | Первичная установка из локального Release | Разделы 3–8, 11; INSTALL-OFFLINE |
| 3.011 | Отдельный HTTPS-доступ к LiteLLM UI | Разделы 5, 7–8; Compose/nginx |
| 3.012 | Контур Стройбата и сервиса OCR | Разделы 3, 5.2, 6, 8; README; целевое подключение 4.005 |
| 3.015 | Перенос и обновление без Artifact Keeper | Раздел 11; GitHub Release/SCP, Harbor и SHA-256 |
| 3.016 | GHCR credentials через GH_USER/GH_PAT | Раздел 11; `docker login --password-stdin`, отсутствие PAT в argv и журналах |
| 3.017 | Прямое соединение loopback в тестах переноса | Раздел 11; `ProxyHandler({})` только для localhost/127.0.0.1/::1 |
| 3.018 | Tool Calling для Qwen3 | Разделы 5–6; флаги vLLM, `tool_calls` через HTTPS API, неизменный режим Open WebUI `legacy` |
| 3.019 | HTTP API для доверенной внутренней сети | Разделы 5, 8; только `/v1/*` с обязательным ключом, сохранение HTTPS 443/8443 |
| 3.013 | HTTPS в ссылках-приглашениях LiteLLM UI | Разделы 5, 7–8; `PROXY_BASE_URL`; Docker и целевой UI |
| 3.014 | Базовый URL LiteLLM UI вместо Swagger | Разделы 5, 8; корень 9443 → окно входа; API 8443 |
| 3.004 | Повтор, обновление, откат | Разделы 7, 11–12; фактический стенд |
| 3.007 | Доверенная цепочка сертификата | Раздел 8; TRANSFER |
| 3.005 | DNS и пользовательская приёмка | Раздел 8; INSTALL-OFFLINE |
| 3.008 | GitLab CI: исходники и теги | Разделы 9, 11; TRANSFER |
| 3.009 | Варианты обновления Harbor | Раздел 11; TRANSFER |
| 3.010 | Варианты обновления Artifact Keeper | Раздел 11; TRANSFER |
| 3.002 | Сквозная поставка через GitLab CI | Раздел 11; TRANSFER |
| 4.001–4.003 | GPU, документы, failover, нагрузка | Разделы 5–6 и 12 |
| 4.005 | Сервис OCR и LoRA `qwen3.8-ocr` | Разделы 3, 5.2, 6, 8; act_processor |
| 4.004 | Промышленная приёмка | Разделы 7–12; протокол владельца |
| 5.001–5.004 | Опциональное развитие | Разделы 5–8 и [архивный план](archive/PLAN-GATEWAY.md) |
| 6.001 | Целевой ИИ-шлюз Check Point | Раздел 3.2; зоны доверия, Guardrails, Workforce и сетевые границы |
| 6.002–6.005 | Инфраструктура, реализация и приёмка ИИ-шлюза | Разделы 3.2, 5, 7–8, 12; целевые стендовые и протокольные проверки |
| 6.006–6.007 | Mermaid-схемы и редизайн общей архитектуры | Разделы 3, 5.4, 11.1; README, INSTALL, TRANSFER и визуальная отрисовка |
| 6.008 | Destination-based архитектура ИИ-шлюза | Раздел 3.2; единый `/v1`, LiteLLM `api_base`, Check Point destination-политики и граница вокруг LiteLLM |
| 6.009 | Единая Check Point security-граница | Раздел 3.2; весь backend-трафик через Security Gateway, внутренний fast path, HA и измерение задержки |
| 6.010 | Check Point и внешние модели в Стройбат/OCR | Раздел 3.1; единый API, внутренний LoRA fast path и целевой внешний маршрут |
| 6.011 | Отдельный Security Gateway на схемах | Разделы 3, 3.1, 3.2; отсутствие рамок/агента на LiteLLM и переносимое обозначение firewall |
| 7.001 | Возврат Artifact Keeper после приёмки лимитов | Раздел 11; отдельный профиль без изменения рабочего пути GitHub Release/SCP |

## 14. Текущая позиция и ближайший gate

Внешний выпуск `v2026.12.10.1` опубликован: исходный коммит `a9701890484606a14d239c88da6753c5d0d1acfcf24f034a8a45016deb8f5e53`, пять приватных GHCR-образов и GitHub Release с проверенными суммами. Исправление ссылок-приглашений дополнительно опубликовано как `v2026.12.17.1` из commit `33f0114d040d7c696504fdad7ef69ed9e4ed752216abfadbffcc87f565e429ca`; архив нового Release также прошёл проверку SHA-256.

Администраторы подтвердили A-запись `llmgate.delta.local`, GitHub-доступ и доставку сертификата в `/home/llm/`. Пять образов перенесены в Harbor, а GitHub Release скачан и проверен локально. Первая установка **3.003 завершена**: пять сервисов `healthy`, HTTPS, пустой каталог, безопасная 503, вход/история и жизненный цикл личного ключа подтверждены. Карточка **3.011 завершена**: LiteLLM UI работает по HTTPS 9443 без SSH, неверный пароль отклоняется, 443/8443 сохранены, откат проверен. Карточка **3.015 завершена**: текущий перенос и обновление не используют Artifact Keeper, Release скачивается напрямую из GitHub или переносится через SCP. Карточка **3.016 завершена**: GHCR импорт поддерживает `GH_USER`/`GH_PAT` с безопасной передачей PAT через stdin. По решению владельца от 2026-12-28 следующие gates — **3.018**, Tool Calling через gateway на всех GPU-нодах, затем **3.019**, HTTP API только для доверенной внутренней сети; после них поток продолжается карточкой **3.013**, HTTPS-origin ссылок-приглашений LiteLLM UI, и **3.004**, повторная установка, перезагрузка, обновление и откат. Доставленный `llmgate.pem` self-signed, поэтому доверенная цепочка 3.007 обязательна перед пользовательской приёмкой 3.005. Настройка GitLab CI и сквозной поставки 3.002 перенесена после 3.005 с отдельными проработками 3.008–3.009; Artifact Keeper отложен в 7.001.

Актуальный статус всегда определяется по [implementation-plan.md](implementation-plan.md), а не по историческому описанию в этом разделе.

## 15. Карта документов по ролям

- **Разработчик/агент:** [AGENTS.md](../AGENTS.md) → [план](implementation-plan.md) → карточка → [process](plan-process.md) → [testing](plan-testing.md) → профильные исходники.
- **Внешний издатель:** [TRANSFER.md](TRANSFER.md) → проверки → commit/tag → `publish-external.sh` → Release/GHCR.
- **Администратор внутреннего импорта:** [TRANSFER.md](TRANSFER.md) → GitLab/Harbor → `import-internal.sh` → evidence.
- **Оператор gateway:** [INSTALL-OFFLINE.md](INSTALL-OFFLINE.md) → сертификат → `download-internal.sh` из GitHub Release либо SCP → `install-offline.sh` → smoke-test.
- **Администратор GPU:** [README.md](../README.md) → [gpu-node Compose](../gpu-node/docker-compose.yml) → ревизия/ключ → `apply-nodes.sh` → стендовые проверки.
- **ИБ:** разделы 7–11, [AGENTS.md](../AGENTS.md), [REQUEST-ADMINS.txt](REQUEST-ADMINS.txt), evidence без секретов.
- **Приёмщик:** [план](implementation-plan.md), раздел 12, [методика](plan-testing.md), протокольные карточки и фактические измерения.
