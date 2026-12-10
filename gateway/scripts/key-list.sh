#!/bin/bash
# Список выданных ключей: владелец, срок, лимиты, модели. Сами ключи не показываются. Расход токенов: scripts/usage.sh
set -euo pipefail
source "$(dirname "$0")/lib.sh"
litellm_call GET "/key/list?return_full_object=true&size=100" | python3 -c '
import sys, json
d = json.load(sys.stdin)
rows = d.get("keys", [])
print("%-34s %-20s %-16s %s" % ("владелец", "действует до", "лимит/мин", "модели"))
for k in rows:
    if not isinstance(k, dict): continue
    lim = "%s запр." % k["rpm_limit"] if k.get("rpm_limit") else "без лимита"
    print("%-34s %-20s %-16s %s" % ((k.get("key_alias") or "-")[:34], str(k.get("expires") or "без срока")[:19], lim, ",".join(k.get("models") or []) or "все"))
print("всего:", len(rows))'
