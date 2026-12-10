#!/bin/bash
# Расход токенов за последние N дней (по умолчанию 30): по ключам (веб-чат = ключ open-webui, остальные — личные
# ключи API) и по пользователям веб-чата. Данные — из журналов шлюза LiteLLM; тексты запросов не хранятся.
#   bash scripts/usage.sh [--days 30]
set -euo pipefail
source "$(dirname "$0")/lib.sh"
days=30
[ "${1:-}" = "--days" ] && days="${2:-30}"
[[ "$days" =~ ^[0-9]+$ ]] || fail "--days: целое число"
since="$(date -d "-$days days" +%F 2>/dev/null || date -v-"${days}"d +%F)"
q() { "${COMPOSE[@]}" exec -T postgres psql -U llm -d litellm -P pager=off -c "$1"; }

say "расход по ключам с $since (open-webui — веб-чат; остальные — личные ключи API)"
q "SELECT coalesce(v.key_alias, '(отозванный ключ)') AS ключ, d.model_group AS модель,
          sum(d.api_requests) AS запросов, sum(d.failed_requests) AS ошибок,
          sum(d.prompt_tokens) AS токенов_вход, sum(d.completion_tokens) AS токенов_выход,
          sum(d.prompt_tokens + d.completion_tokens) AS токенов_всего
     FROM \"LiteLLM_DailyUserSpend\" d
     LEFT JOIN \"LiteLLM_VerificationToken\" v ON v.token = d.api_key
    WHERE d.date >= '$since'
    GROUP BY 1, 2 ORDER BY токенов_всего DESC NULLS LAST;"

say "расход пользователей веб-чата с $since (логин из чата)"
q "SELECT end_user_id AS пользователь, model_group AS модель, sum(api_requests) AS запросов,
          sum(prompt_tokens) AS токенов_вход, sum(completion_tokens) AS токенов_выход,
          sum(prompt_tokens + completion_tokens) AS токенов_всего
     FROM \"LiteLLM_DailyEndUserSpend\"
    WHERE date >= '$since'
    GROUP BY 1, 2 ORDER BY токенов_всего DESC NULLS LAST;"
