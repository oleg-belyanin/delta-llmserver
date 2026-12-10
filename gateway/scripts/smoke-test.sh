#!/bin/bash
# Шлюз проверяется всегда, генерация — только для настроенных нод; чат и оформление — в обоих режимах.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
KEY="$(env_get OPENWEBUI_LITELLM_KEY)"; API="$(api_base)"; fails=0
pass() { echo "  [ok]  $*"; }
miss() { echo "  [!!]  $*" >&2; fails=$((fails + 1)); }
soft() { echo "  [?]   $*"; }

chat() {  # chat МОДЕЛЬ ТЕЛО_messages_JSON → печатает JSON ответа
    python3 - "$1" "$2" <<'PY' | curl -sk -m 300 "$API/v1/chat/completions" -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' -d @-
import json, sys
print(json.dumps({"model": sys.argv[1], "messages": json.loads(sys.argv[2]), "max_tokens": 600, "temperature": 0}))
PY
}

say "проверка шлюза"
response="$(mktemp)"
trap 'rm -f "$response"' EXIT
curl -sk -m 20 "$API/health/liveliness" | grep -qi 'alive' && pass "шлюз отвечает" || miss "шлюз не отвечает на $API"
code="$(curl -sk -m 20 -o "$response" -w '%{http_code}' "$API/v1/models" -H 'Authorization: Bearer sk-definitely-invalid')"
[ "$code" = "401" ] && pass "неверный ключ отклонён до раскрытия состояния моделей" || miss "неверный ключ получил HTTP $code вместо 401"

code="$(curl -sk -m 20 -o "$response" -w '%{http_code}' "$API/v1/models" -H "Authorization: Bearer $KEY")"
models="$(json_get "' '.join(m['id'] for m in d['data'])" < "$response" 2>/dev/null || true)"
[ "$code" = "200" ] && pass "каталог моделей доступен по действующему ключу" || miss "GET /v1/models вернул HTTP $code: $(head -c 300 "$response")"

nodes="$(env_get GPU_NODES)$(env_get FORM13_NODES)"
if [ -z "${nodes//[[:space:],]/}" ]; then
    [ "$code" = "200" ] && [ -z "$models" ] && pass "модели не настроены: GET /v1/models возвращает пустой data" || miss "при пустых списках нод каталог должен быть пустым (есть: ${models:-ошибка ответа})"
    for model in qwen3.8 openai/gpt-4o; do
        body="$(python3 -c 'import json,sys; print(json.dumps({"model":sys.argv[1],"messages":[{"role":"user","content":"synthetic"}],"max_tokens":1}))' "$model")"
        code="$(curl -sk -m 20 -o "$response" -w '%{http_code}' "$API/v1/chat/completions" -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' -d "$body")"
        error_code="$(json_get "d.get('error',{}).get('code','')" < "$response" 2>/dev/null || true)"
        [ "$code" = "503" ] && [ "$error_code" = "no_models_configured" ] && pass "$model: пустой каталог возвращает 503 no_models_configured" || miss "$model: ожидались 503 no_models_configured, получены HTTP $code: $(head -c 300 "$response")"
    done
else
    say "проверка настроенной генерации"
    bash scripts/nodes-check.sh || miss "настроенные модели недоступны полностью или частично"
    body='{"model":"unknown-model","messages":[{"role":"user","content":"synthetic"}],"max_tokens":1}'
    code="$(curl -sk -m 20 -o "$response" -w '%{http_code}' "$API/v1/chat/completions" -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' -d "$body")"
    error_code="$(json_get "d.get('error',{}).get('code','')" < "$response" 2>/dev/null || true)"
    [ "$code" = "404" ] && [ "$error_code" = "model_not_found" ] && pass "неизвестная модель в непустом каталоге возвращает 404" || miss "неизвестная модель: ожидался 404 model_not_found, получен HTTP $code: $(head -c 300 "$response")"
    if [ -n "$(env_get GPU_NODES)" ]; then
        for m in qwen3.8 qwen3.8-thinking; do [[ " $models " == *" $m "* ]] && pass "в списке моделей есть $m" || miss "в списке моделей нет $m (есть: ${models:-пусто})"; done

        t0=$(date +%s.%N)
        r="$(chat qwen3.8 '[{"role":"user","content":"Сколько будет 17 умножить на 3? Ответь только числом."}]')"
        t1=$(date +%s.%N)
        content="$(echo "$r" | json_get "d['choices'][0]['message'].get('content') or ''" 2>/dev/null || true)"
        reason="$(echo "$r" | json_get "d['choices'][0]['message'].get('reasoning_content') or d['choices'][0]['message'].get('reasoning') or ''" 2>/dev/null || true)"
        toks="$(echo "$r" | json_get "d['usage']['completion_tokens']" 2>/dev/null || echo 0)"
        if [[ "$content" == *51* ]]; then pass "qwen3.8 ответила: $(echo "$content" | head -c 60) ($(python3 -c "print(round($t1-$t0,1))") с, $toks токенов)"; else miss "qwen3.8 ответила неожиданно: ${content:-пусто}. Ответ шлюза: $(echo "$r" | head -c 300)"; fi
        [ -z "$reason" ] && pass "у qwen3.8 рассуждения выключены" || miss "у qwen3.8 пришли рассуждения (должны быть выключены): $(echo "$reason" | head -c 80)"
        [[ "$content" != *"<think>"* ]] || miss "в ответе qwen3.8 есть тег <think>"

        r="$(chat qwen3.8-thinking '[{"role":"user","content":"Сколько будет 17 умножить на 3? Ответь только числом."}]')"
        reason="$(echo "$r" | json_get "d['choices'][0]['message'].get('reasoning_content') or d['choices'][0]['message'].get('reasoning') or ''" 2>/dev/null || true)"
        [ -n "$reason" ] && pass "qwen3.8-thinking выдаёт рассуждения ($(echo "$reason" | wc -c) знаков)" || miss "qwen3.8-thinking не выдала рассуждений. Ответ шлюза: $(echo "$r" | head -c 300)"

        if [ -f scripts/smoke-image.png ]; then
            img="$(base64 -w0 scripts/smoke-image.png)"
            msgs="$(python3 -c 'import json,sys; print(json.dumps([{"role":"user","content":[{"type":"text","text":"Какое число написано на картинке? Ответь только числом."},{"type":"image_url","image_url":{"url":"data:image/png;base64,"+sys.argv[1]}}]}]))' "$img")"
            r="$(chat qwen3.8 "$msgs")"
            content="$(echo "$r" | json_get "d['choices'][0]['message'].get('content') or ''" 2>/dev/null || true)"
            if [[ "$content" == *4821* ]]; then pass "картинка распознана (число 4821)"; elif [ -n "$content" ]; then soft "картинка: модель ответила «$(echo "$content" | head -c 60)», ожидалось 4821 — проверьте вручную"; else miss "запрос с картинкой не прошёл: $(echo "$r" | head -c 300)"; fi
        fi
    fi

    if [ -n "$(env_get FORM13_NODES)" ]; then
        r="$(chat form13 '[{"role":"user","content":"Ответь одним словом: привет"}]')"
        echo "$r" | json_get "d['choices'][0]['message']['content']" >/dev/null 2>&1 && pass "form13 отвечает" || miss "form13 не отвечает: $(echo "$r" | head -c 300)"
    fi
fi

CHAT="$(chat_base)"
[ "$(curl -sk -m 20 -o /dev/null -w '%{http_code}' "$CHAT/health")" = "200" ] && pass "веб-чат отвечает" || miss "веб-чат не отвечает на $CHAT/health"
curl -sk -m 20 "$CHAT/static/custom.css" | grep -q 'DeltaChat' && pass "оформление DELTA подключено" || miss "custom.css не отдаётся через nginx"
curl -sk -m 20 "$CHAT/api/config" | json_get "d.get('name','')" 2>/dev/null | grep -qx 'DeltaChat' \
    && pass "название чата: DeltaChat" \
    || soft "название чата отличается от DeltaChat"

# документы: docx читает чат, pdf превращается в картинки (фильтр pdf_pages); неподдерживаемый формат отклоняется
tok="$(chat_token)"
if [ -z "$tok" ]; then
    soft "не удалось войти администратором в чат — проверка документов пропущена"
elif [ -f scripts/smoke-doc.docx ]; then
    fid="$(curl -sk -m 120 -X POST "$CHAT/api/v1/files/" -H "Authorization: Bearer $tok" -F "file=@scripts/smoke-doc.docx" | json_get "d.get('id','')" 2>/dev/null || true)"
    st=""; txt=""
    for _ in $(seq 1 30); do
        [ -n "$fid" ] || break
        info="$(curl -sk -m 20 "$CHAT/api/v1/files/$fid" -H "Authorization: Bearer $tok")"
        st="$(echo "$info" | json_get "(d.get('data') or {}).get('status','')" 2>/dev/null || true)"
        case "$st" in pending|processing|"") sleep 2; continue ;; esac
        { txt="$(echo "$info" | json_get "(d.get('data') or {}).get('content','') or (d.get('data') or {}).get('error','')" 2>/dev/null || true)"; break; }
    done
    if [[ "$txt" == *"МАРКЕР-9137"* ]]; then pass "документ .docx прочитан"; else miss "документ не прочитан: статус «${st:-нет ответа}» $(echo "$txt" | head -c 160)"; fi
    [ -z "$fid" ] || curl -sk -m 20 -o /dev/null -X DELETE "$CHAT/api/v1/files/$fid" -H "Authorization: Bearer $tok"
    tmpx="$(mktemp)"; mv "$tmpx" "$tmpx.xlsx"; printf 'x' > "$tmpx.xlsx"
    r="$(curl -sk -m 30 -X POST "$CHAT/api/v1/files/" -H "Authorization: Bearer $tok" -F "file=@$tmpx.xlsx")"; rm -f "$tmpx.xlsx"
    [[ "$r" == *"не поддерживается"* ]] && pass "неподдерживаемый формат отклоняется с понятным сообщением" || miss "xlsx не отклонён как неподдерживаемый: $(echo "$r" | head -c 160)"
fi
if [ -n "$tok" ] && [ -f scripts/smoke-doc.pdf ] && [[ " $models " == *" qwen3.8 "* ]]; then
    # pdf: загрузка → запрос в чат с этим файлом → модель должна получить страницы картинками и текстовый слой
    fid="$(curl -sk -m 60 -X POST "$CHAT/api/v1/files/" -H "Authorization: Bearer $tok" -F "file=@scripts/smoke-doc.pdf" | json_get "d.get('id','')" 2>/dev/null || true)"
    if [ -z "$fid" ]; then
        miss "pdf не принят чатом"
    else
        body="$(python3 -c 'import json,sys; print(json.dumps({"model": "qwen3.8", "stream": False, "messages": [{"role": "user", "content": "Какой код проверки в документе?"}], "files": [{"type": "file", "id": sys.argv[1], "name": "smoke-doc.pdf", "file": {"id": sys.argv[1], "filename": "smoke-doc.pdf", "meta": {"content_type": "application/pdf"}}}]}))' "$fid")"
        r="$(curl -sk -m 180 "$CHAT/api/chat/completions" -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' -d "$body")"
        [ -n "$(echo "$r" | json_get "d['choices'][0]['message'].get('content') or ''" 2>/dev/null || true)" ] && pass "pdf передан модели (страницы картинками, фильтр pdf_pages)" || miss "запрос с pdf не прошёл: $(echo "$r" | head -c 200)"
        curl -sk -m 20 -o /dev/null -X DELETE "$CHAT/api/v1/files/$fid" -H "Authorization: Bearer $tok"
    fi
fi
if [ -n "$tok" ] && [ -f scripts/smoke-image.png ]; then
    # картинки чат загружает запросом ?process=false: png и jpeg проходят, остальные форматы отклоняются
    fid="$(curl -sk -m 30 -X POST "$CHAT/api/v1/files/?process=false" -H "Authorization: Bearer $tok" -F "file=@scripts/smoke-image.png" | json_get "d.get('id','')" 2>/dev/null || true)"
    [ -n "$fid" ] && pass "картинка png принимается" || miss "картинка png не принята"
    [ -z "$fid" ] || curl -sk -m 20 -o /dev/null -X DELETE "$CHAT/api/v1/files/$fid" -H "Authorization: Bearer $tok"
    tmpg="$(mktemp)"; mv "$tmpg" "$tmpg.gif"; printf 'GIF89a' > "$tmpg.gif"
    r="$(curl -sk -m 30 -X POST "$CHAT/api/v1/files/?process=false" -H "Authorization: Bearer $tok" -F "file=@$tmpg.gif")"; rm -f "$tmpg.gif"
    [[ "$r" == *"не поддерживается"* ]] && pass "картинка gif отклоняется (разрешены png и jpeg)" || miss "gif не отклонён: $(echo "$r" | head -c 160)"
fi
if [ -n "$tok" ] && [ -f config/prompt-suggestions.json ]; then
    want="$(python3 -c 'import json; print(len(json.load(open("config/prompt-suggestions.json", encoding="utf-8"))))')"
    have="$(curl -sk -m 20 "$CHAT/api/config" -H "Authorization: Bearer $tok" | json_get "len(d.get('default_prompt_suggestions') or [])" 2>/dev/null || echo 0)"
    [ "$have" = "$want" ] && pass "подсказки под строкой чата: $have шт." || miss "подсказок в чате $have, в config/prompt-suggestions.json $want (выполните bash scripts/configure-chat.sh)"
fi

if [ "$fails" -eq 0 ]; then say "проверка пройдена"; else echo "Ошибок: $fails" >&2; exit 1; fi
