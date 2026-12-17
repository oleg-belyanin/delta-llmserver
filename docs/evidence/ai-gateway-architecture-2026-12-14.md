# Архитектура ИИ-шлюза Check Point — 2026-12-14

- Карточка: 6.001
- Взято в работу: 2026-12-14T16:25:00+03:00 (оценочно)
- Завершено: 2026-12-14T16:54:00+03:00
- Время работы: 30m (оценочно)
- Тип: закрывающий для документной архитектурной работы контура `—`
- Код: `aa84a42a8dc5e003c6471a40c2ca33368ff7f2de47db344ed44056b8f1aabe26`, ветка `main`, рабочее дерево содержит изменения карточки и предшествующие пользовательские изменения
- Среда: Linux 6.8.0-149-generic x86_64, внешняя машина, документный review; Docker, Check Point, GPU и внешние LLM не запускались

## Результат

В [ARCHITECTURE.md §3.2](../ARCHITECTURE.md#32-целевой-ии-шлюз-check-point-и-разделение-маршрутов) зафиксированы:

- LiteLLM как единая точка каталога, авторизации, лимитов, учёта и маршрутизации;
- внутренний маршрут к LLM Server без Check Point AI Security;
- внешний маршрут через AI Guardrails и Check Point Security Gateway с сетевым запретом прямого egress;
- роль Workforce AI Security на конечных устройствах и её отличие от защиты серверных вызовов;
- зоны доверия, внешний префикс `ext-`, запрет fallback между зонами и fail-closed для внешних проверок;
- первоначальный текстовый срез, ограничения modalities и требования к проверке потоковых ответов;
- проекты Check Point, сквозной `request_id`, права просмотра prompt, retention, SIEM и приёмка требований 152-ФЗ.

## Review источников

| Источник | Подтверждённое решение |
| --- | --- |
| [Workforce AI Security — Architecture and Key Concepts](https://sc1.checkpoint.com/documents/Workforce_AI_Security/Workforce_AI_Security/architecture/architecture_and_key_concepts.html) | Endpoint monitoring, browser extension, desktop proxy/client, IDE/MCP visibility, централизованные Access/DLP/Agent policies |
| [R82.20 — AI Agent Security](https://sc1.checkpoint.com/documents/R82.20/WebAdminGuides/EN/CP_R82.20_ThreatPrevention_AdminGuide/Content/Topics-TPG/Lakera_AI_Agent_Security.htm) | Threat Prevention blade для внутренних приложений, использующих внешние LLM API; список поддерживаемых провайдеров; текстовые prompt до 512 КБ; проекты и журналы |
| [Check Point AI Guardrails](https://docs.lakera.ai/guard) | Model-agnostic Guard API, проверка входов/выходов и agent steps, SaaS/self-hosted, Enforce mode, текстовые detectors |
| [Текущая архитектура LLM Server](../ARCHITECTURE.md) | Все клиентские запросы проходят nginx и LiteLLM; GPU-ноды недоступны пользователям напрямую; текущие журналы LiteLLM не хранят тексты запросов и ответов |

Review подтвердил, что Workforce AI Security не заменяет контроль серверного потока LiteLLM → внешний LLM, а Guard API не заменяет обязательный inline-маршрут при таком требовании. Проверка опасного потокового ответа требует подтверждённого streaming enforcement либо буферизации до выдачи пользователю.

## Прогоны

| Команда | Exit status | Результат |
| --- | --- | --- |
| `python3 -m unittest tests.test_plan_process -v` | 0 | 11 тестов пройдены; карточки, время, блокеры, контуры и относительные ссылки согласованы |
| `python3 -m unittest discover -s tests -v` | 0 | 29 тестов выполнены, результат `OK`; 23 пройдены и 6 Docker/stack-сценариев штатно пропущены без закрытия их gates |
| `git diff --check` | 0 | Ошибки whitespace отсутствуют |

## Идентификаторы и ограничения

Закрывается только целевая документная архитектура 6.001. Инфраструктура, реализация, реальные Check Point/Guard API, сетевой запрет обхода, streaming, обновление/откат и промышленная приёмка относятся к 6.002–6.005 и этим evidence не подтверждаются. Секреты, реальные prompt и пользовательские данные не использовались.
