#!/bin/bash
# Сквозная проверка OpenAI tools через публичный API gateway без вывода ключа.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

[ -n "$(env_get GPU_NODES)" ] || fail "GPU_NODES не настроены"
KEY="$(env_get OPENWEBUI_LITELLM_KEY)"
[ -n "$KEY" ] || fail "OPENWEBUI_LITELLM_KEY не задан"
API="$(public_url api)"
export API KEY

python3 - <<'PY'
import json
import os
import ssl
import urllib.request

body = {
    "model": "qwen3.8",
    "messages": [{
        "role": "user",
        "content": "Вызови инструмент get_current_weather для Москвы. Не отвечай текстом.",
    }],
    "tools": [{
        "type": "function",
        "function": {
            "name": "get_current_weather",
            "description": "Получить текущую погоду в указанном городе",
            "parameters": {
                "type": "object",
                "properties": {"location": {"type": "string", "description": "Город"}},
                "required": ["location"],
            },
        },
    }],
    "tool_choice": "auto",
    "temperature": 0,
    "max_tokens": 200,
    "stream": False,
}
url = os.environ["API"] + "/v1/chat/completions"
context = ssl.create_default_context(cafile="certs/fullchain.pem") if url.startswith("https:") else None
request = urllib.request.Request(
    url,
    data=json.dumps(body).encode(),
    headers={
        "Authorization": "Bearer " + os.environ["KEY"],
        "Content-Type": "application/json",
    },
)
with urllib.request.urlopen(request, timeout=300, context=context) as response:
    result = json.load(response)
message = result["choices"][0]["message"]
calls = message.get("tool_calls") or []
assert calls, "модель не вернула tool_calls"
call = calls[0]["function"]
assert call.get("name") == "get_current_weather", "неожиданное имя инструмента"
arguments = json.loads(call.get("arguments") or "{}")
assert arguments.get("location"), "в arguments отсутствует location"
say = "== проверка Tool Calling пройдена: gateway вернул tool_calls для get_current_weather"
print(say)
PY
