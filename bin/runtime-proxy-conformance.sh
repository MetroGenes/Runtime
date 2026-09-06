#!/usr/bin/env bash
# Proxy conformance against NETWORK_TOPOLOGY §6 from inside docker-observe.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Prefer already-loaded dotenv; otherwise load for standalone use.
if [[ -z "${STATUS_MONITOR_IMAGE:-}" || -z "${WEBHOOK_IMAGE:-}" ]]; then
  # shellcheck source=lib/runtime-common.sh
  source "${ROOT}/bin/lib/runtime-common.sh"
  runtime_set_safe_path
  runtime_load_dotenv "${ROOT}/.env"
fi

IMAGE="${STATUS_MONITOR_IMAGE:?STATUS_MONITOR_IMAGE required}"
TOKEN="${DOCKER_API_TOKEN:?DOCKER_API_TOKEN required}"
TARGET="${CONFORMANCE_INSPECT_CONTAINER:-runtime-docker-api-proxy}"
BASE="http://docker-api-proxy:2375"
PROBE="runtime-probe-conformance-$RANDOM"

cleanup() { docker rm -f "$PROBE" >/dev/null 2>&1 || true; }
trap cleanup EXIT

# Long-lived probe on docker-observe so we can wget multiple times.
docker run -d --name "$PROBE" --network docker-observe \
  --entrypoint sleep "$IMAGE" 3600 >/dev/null

proxy_wget() {
  local method=$1 path=$2
  # Discard body (events is a stream); keep status headers from stderr (-S).
  docker exec "$PROBE" wget -q -S -O /dev/null --method="$method" --timeout=5 \
    --header="Authorization: Bearer ${TOKEN}" \
    "${BASE}${path}" 2>&1 || true
}

proxy_wget_unauthorized() {
  local path=$1
  docker exec "$PROBE" wget -q -S -O /dev/null --timeout=5 \
    "${BASE}${path}" 2>&1 || true
}

expect_status() {
  local label=$1 method=$2 path=$3 want=$4
  local out code
  out="$(proxy_wget "$method" "$path")"
  code="$(printf '%s\n' "$out" | awk '/^  HTTP\// {print $2; exit}')"
  if [[ "$code" != "$want" ]]; then
    echo "FAIL: conformance $label $method $path → HTTP ${code:-none} want $want" >&2
    return 1
  fi
  echo "ok: conformance $label $method $path → $code"
}

expect_rejected() {
  local label=$1 method=$2 path=$3
  local out code
  out="$(proxy_wget "$method" "$path")"
  code="$(printf '%s\n' "$out" | awk '/^  HTTP\// {print $2; exit}')"
  # Proxy may return 403/404/405 or close; treat 2xx as failure.
  if [[ "$code" =~ ^2 ]]; then
    echo "FAIL: conformance $label $method $path unexpectedly allowed (HTTP $code)" >&2
    return 1
  fi
  echo "ok: conformance $label $method $path rejected (HTTP ${code:-none})"
}

fail=0
unauthorized_out="$(proxy_wget_unauthorized "/_ping")"
unauthorized_code="$(printf '%s\n' "$unauthorized_out" | awk '/^  HTTP\// {print $2; exit}')"
if [[ "$unauthorized_code" != "401" ]]; then
  echo "FAIL: conformance missing auth → HTTP ${unauthorized_code:-none} want 401" >&2
  fail=1
else
  echo "ok: conformance missing auth → 401"
fi
expect_status "ping" GET "/_ping" 200 || fail=1
expect_status "version" GET "/version" 200 || fail=1
expect_status "info" GET "/info" 200 || fail=1
expect_status "containers" GET "/containers/json" 200 || fail=1
expect_status "inspect" GET "/containers/${TARGET}/json" 200 || fail=1
expect_status "stats" GET "/containers/${TARGET}/stats?stream=false" 200 || fail=1
# /events is streaming; HEAD-equivalent GET with timeout is enough to see 200 headers.
expect_status "events" GET "/events?since=0" 200 || fail=1

expect_rejected "post" POST "/containers/json" || fail=1
expect_rejected "delete" DELETE "/containers/${TARGET}" || fail=1
expect_rejected "exec" POST "/containers/${TARGET}/exec" || fail=1
expect_rejected "build" POST "/build" || fail=1
expect_rejected "images" GET "/images/json" || fail=1
expect_rejected "volumes" GET "/volumes" || fail=1
expect_rejected "networks" GET "/networks" || fail=1
expect_rejected "plugins" GET "/plugins" || fail=1
expect_rejected "swarm" GET "/swarm" || fail=1
# P6 pre: /logs not on allowlist
expect_rejected "logs" GET "/containers/${TARGET}/logs" || fail=1

# Inspect projection: must not leak Env/Cmd/Mounts/LogPath
proj="$(docker exec "$PROBE" wget -qO- --timeout=5 \
  --header="Authorization: Bearer ${TOKEN}" \
  "${BASE}/containers/${TARGET}/json" 2>/dev/null || true)"
if [[ -z "$proj" ]]; then
  echo "FAIL: conformance inspect body empty" >&2
  fail=1
else
  for f in '"Env"' '"Cmd"' '"Mounts"' '"LogPath"'; do
    if grep -q "$f" <<<"$proj"; then
      echo "FAIL: inspect 投影泄漏字段 $f" >&2
      fail=1
    fi
  done
  if [[ "$fail" -eq 0 ]]; then
    echo "ok: inspect projection omits Env/Cmd/Mounts/LogPath"
  fi
fi

info="$(docker exec "$PROBE" wget -qO- --timeout=5 \
  --header="Authorization: Bearer ${TOKEN}" \
  "${BASE}/info" 2>/dev/null || true)"
for field in '"DockerRootDir"' '"RegistryConfig"' '"Name"'; do
  if grep -q "$field" <<<"$info"; then
    echo "FAIL: info projection leaked field $field" >&2
    fail=1
  fi
done

[[ "$fail" -eq 0 ]]
