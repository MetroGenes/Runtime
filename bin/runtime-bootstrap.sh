#!/usr/bin/env bash
# Idempotent host bootstrap for Runtime networks and data directories.
# Does not start containers and does not touch production app data.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [[ ! -f .env ]]; then
  echo "missing .env — copy .env.example and fill required values" >&2
  exit 1
fi

# shellcheck disable=SC1091
set -a
source .env
set +a

: "${WEBHOOK_DATA_DIR:?WEBHOOK_DATA_DIR required}"
: "${STATUS_DATA_DIR:?STATUS_DATA_DIR required}"
: "${FLUENT_BIT_DATA_DIR:?FLUENT_BIT_DATA_DIR required}"
: "${WEBHOOK_UID:=10001}"
: "${WEBHOOK_GID:=10001}"
: "${RUNTIME_UID:=10002}"
: "${RUNTIME_GID:=10002}"

ensure_internal_network() {
  local network_name=$1
  if docker network inspect "$network_name" >/dev/null 2>&1; then
    local internal
    internal="$(docker network inspect --format '{{.Internal}}' "$network_name")"
    if [[ "$internal" != "true" ]]; then
      echo "network $network_name exists but Internal=$internal (want true)" >&2
      echo "Docker cannot flip Internal in place; rebuild the network during a maintenance window." >&2
      exit 1
    fi
    echo "ok: $network_name (Internal=true)"
  else
    docker network create --driver bridge --internal "$network_name" >/dev/null
    echo "created: $network_name (Internal=true)"
  fi
}

ensure_dir() {
  local path=$1 uid=$2 gid=$3 mode=$4
  if [[ ! -d "$path" ]]; then
    install -d -o "$uid" -g "$gid" -m "$mode" "$path"
    echo "created: $path (uid=$uid gid=$gid mode=$mode)"
  else
    chown "$uid:$gid" "$path"
    chmod "$mode" "$path"
    echo "ok: $path"
  fi
}

ensure_internal_network monitor-internal

ensure_dir "$WEBHOOK_DATA_DIR" "$WEBHOOK_UID" "$WEBHOOK_GID" 0700
ensure_dir "$STATUS_DATA_DIR" "$RUNTIME_UID" "$RUNTIME_GID" 0700
ensure_dir "$FLUENT_BIT_DATA_DIR" "$RUNTIME_UID" "$RUNTIME_GID" 0700

if [[ ! -f local/general-webhook.yaml ]]; then
  mkdir -p local
  cp config/general-webhook.yaml.example local/general-webhook.yaml
  echo "created: local/general-webhook.yaml from example"
fi

chmod 600 .env || true

echo "bootstrap complete. Next: ./bin/runtime-doctor.sh && docker compose config -q"
