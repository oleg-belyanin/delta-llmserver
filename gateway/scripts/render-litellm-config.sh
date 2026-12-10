#!/bin/bash
# Собирает ${DATA_DIR}/litellm.yaml: по qwen3.8 и qwen3.8-thinking на каждую ноду
# из GPU_NODES, а при заполненном FORM13_NODES — ещё form13 и qwen3-vl-8b.
# Пустые списки дают штатный model_list: []. Формат адресов: http://10.20.0.11:8000/v1.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
out="$(data_dir)/litellm.yaml"
nodes="$(env_get GPU_NODES)$(env_get FORM13_NODES)"
if [ -n "${nodes//[[:space:],]/}" ]; then
    key="$(env_get VLLM_API_KEY)"
    [ -n "$key" ] && [ "$key" != "CHANGE_ME" ] && [ "$key" != "GENERATE" ] || fail "при подключении нод задайте VLLM_API_KEY в защищённом gateway/.env"
fi
mkdir -p "$(dirname "$out")"
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
python3 - config/litellm.base.yaml "$tmp" "$(env_get GPU_NODES)" "$(env_get FORM13_NODES)" <<'PY'
import json
import sys
from urllib.parse import urlsplit

base_path, out_path, qwen_raw, form13_raw = sys.argv[1:5]


def parse_nodes(raw, variable):
    nodes = []
    for value in raw.split(","):
        value = value.strip().rstrip("/")
        if not value:
            continue
        url = urlsplit(value)
        if url.scheme not in ("http", "https") or not url.netloc or url.query or url.fragment:
            sys.exit(f"ОШИБКА: {variable}: неверный адрес «{value}» (нужен http(s)://адрес:порт/v1)")
        if not url.path.endswith("/v1"):
            sys.exit(f"ОШИБКА: {variable}: адрес «{value}» должен заканчиваться на /v1")
        nodes.append(value)
    if len(set(nodes)) != len(nodes):
        sys.exit(f"ОШИБКА: {variable}: адреса нод повторяются")
    return nodes


qwen = parse_nodes(qwen_raw, "GPU_NODES")
form13 = parse_nodes(form13_raw, "FORM13_NODES")

base = open(base_path, encoding="utf-8").read().rstrip() + "\n"
if qwen or form13:
    marker = "\nmodel_list: []\n"
    if base.count(marker) != 1:
        sys.exit("ОШИБКА: в базовой конфигурации должен быть один model_list: []")
    base = base.replace(marker, "\nmodel_list:\n")
parts = [base]
for number, url in enumerate(qwen, 1):
    for public_name, thinking in (("qwen3.8", "false"), ("qwen3.8-thinking", "true")):
        parts.append(f"""  - model_name: {public_name}
    litellm_params:
      model: openai/qwen3.8
      api_base: {json.dumps(url)}
      api_key: os.environ/VLLM_API_KEY
      extra_body:
        chat_template_kwargs: {{ enable_thinking: {thinking} }}
    model_info:
      id: {public_name}-node-{number}
""")
for number, url in enumerate(form13, 1):
    for public_name, served_name in (("form13", "form13"), ("qwen3-vl-8b", "qwen3-vl-8b")):
        parts.append(f"""  - model_name: {public_name}
    litellm_params:
      model: openai/{served_name}
      api_base: {json.dumps(url)}
      api_key: os.environ/VLLM_API_KEY
    model_info:
      id: {public_name}-node-{number}
""")
open(out_path, "w", encoding="utf-8").write("".join(parts))
if not qwen and not form13:
    print("модели не настроены: model_list пустой")
else:
    print(f"GPU-нод qwen3.8: {len(qwen)}; нод form13: {len(form13)}")
PY
chmod 644 "$tmp"
mv "$tmp" "$out"
trap - EXIT
say "настройки шлюза: $out"
