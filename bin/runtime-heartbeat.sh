#!/usr/bin/env bash
# Daily heartbeat: doctor --live --report, optional POST to runtime-heartbeat source.
# Intended for cron. Deadman push URL (HEALTHCHECKS_URL / UPTIME_KUMA_PUSH_URL) is optional.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/runtime-common.sh
source "${ROOT}/bin/lib/runtime-common.sh"

runtime_set_safe_path
cd "$ROOT"

if [[ ! -f .env ]]; then
  runtime_die "missing .env"
fi
runtime_load_dotenv .env

report="$(mktemp)"
trap 'rm -f -- "$report"' EXIT

set +e
bash "${ROOT}/bin/runtime-doctor.sh" --live --report >"$report" 2>&1
rc=$?
set -e

body="$(cat "$report")"
echo "$body"

# Optional deadman ping (healthchecks.io or uptime-kuma push).
push_url="${UPTIME_KUMA_PUSH_URL:-${HEALTHCHECKS_URL:-}}"
if [[ -n "$push_url" ]]; then
  if [[ "$rc" -eq 0 ]]; then
    wget -q -O /dev/null --timeout=10 "$push_url" || true
  else
    wget -q -O /dev/null --timeout=10 "${push_url}/fail" || \
      wget -q -O /dev/null --timeout=10 "${push_url}?status=down" || true
  fi
fi

# Optional Cloudflare Pages heartbeat (structured JSON with exit code).
if [[ -n "${CF_HEARTBEAT_URL:-}" && -n "${CF_HEARTBEAT_TOKEN:-}" ]]; then
  cf_payload="$(python3 -c '
import json, os, sys
from datetime import datetime, timezone
print(json.dumps({
  "host": os.environ.get("HOST_LABEL", "unknown"),
  "status": "pass" if sys.argv[1] == "0" else "fail",
  "exit_code": int(sys.argv[1]),
  "timestamp": datetime.now(timezone.utc).isoformat()
}))
' "$rc")"
  wget -q -O /dev/null --timeout=15 \
    --header="Content-Type: application/json" \
    --header="X-Heartbeat-Token: ${CF_HEARTBEAT_TOKEN}" \
    --post-data="$cf_payload" \
    "${CF_HEARTBEAT_URL}" || true
fi

# Optional Telegram via runtime-heartbeat source (enabled when token + URL set).
if [[ -n "${HEARTBEAT_WEBHOOK_URL:-}" && -n "${HEARTBEAT_WEBHOOK_TOKEN:-}" ]]; then
  summary="$(printf '%s' "$body" | awk '/^report:|^ok:|^FAIL:|^WARN:|^doctor / {print}' | head -n 40)"
  payload="$(python3 -c '
import json, os, sys
print(json.dumps({
  "category": "runtime-heartbeat",
  "severity": "info" if sys.argv[1] == "0" else "crit",
  "service": "runtime",
  "container": "runtime-doctor",
  "message": sys.argv[2][:3500],
  "observed_at": __import__("datetime").datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"),
  "dedupe_key": "runtime-heartbeat-" + os.environ.get("HOST_LABEL", "host"),
}))
' "$rc" "$summary")"
  wget -q -O /dev/null --timeout=15 \
    --header="Content-Type: application/json" \
    --header="X-Webhook-Token: ${HEARTBEAT_WEBHOOK_TOKEN}" \
    --post-data="$payload" \
    "$HEARTBEAT_WEBHOOK_URL" || true
fi

exit "$rc"
