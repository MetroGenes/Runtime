#!/usr/bin/env bash
# Idempotent host bootstrap for Runtime networks and data directories.
#
# Privilege model:
#   Must run as root (or sudo). Creates Docker networks and chown/chmod under
#   RUNTIME_DATA_ROOT only. Never executes .env as a shell script — values are
#   loaded with a strict allowlisted KEY=VALUE parser.
#
# Prerequisites: bash, coreutils (realpath, install, sed), docker CLI.
# Does not require python3.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/runtime-common.sh
source "${ROOT}/bin/lib/runtime-common.sh"

runtime_set_safe_path
cd "$ROOT"
runtime_require_root "runtime-bootstrap"

if [[ ! -f .env ]]; then
  runtime_die "missing .env — copy .env.example and fill required values"
fi

runtime_load_dotenv .env

: "${RUNTIME_DATA_ROOT:?RUNTIME_DATA_ROOT required}"
: "${WEBHOOK_DATA_DIR:?WEBHOOK_DATA_DIR required}"
: "${STATUS_DATA_DIR:?STATUS_DATA_DIR required}"
: "${WEBHOOK_UID:=10001}"
: "${WEBHOOK_GID:=10001}"
: "${RUNTIME_UID:=10002}"
: "${RUNTIME_GID:=10002}"

for id in WEBHOOK_UID WEBHOOK_GID RUNTIME_UID RUNTIME_GID; do
  if [[ ! "${!id}" =~ ^[0-9]+$ ]] || [[ "${!id}" == "0" ]]; then
    runtime_die "$id must be a non-zero integer"
  fi
done

RUNTIME_DATA_ROOT="$(runtime_abspath "$RUNTIME_DATA_ROOT")"
if [[ "$RUNTIME_DATA_ROOT" == "/" ]]; then
  runtime_die "RUNTIME_DATA_ROOT must not be /"
fi
runtime_reject_symlink_components "$RUNTIME_DATA_ROOT" "RUNTIME_DATA_ROOT"

WEBHOOK_DATA_DIR="$(runtime_assert_data_path "$RUNTIME_DATA_ROOT" "$WEBHOOK_DATA_DIR" "WEBHOOK_DATA_DIR")"
STATUS_DATA_DIR="$(runtime_assert_data_path "$RUNTIME_DATA_ROOT" "$STATUS_DATA_DIR" "STATUS_DATA_DIR")"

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
  runtime_assert_data_path "$RUNTIME_DATA_ROOT" "$path" "ensure_dir" >/dev/null
  if [[ -e "$path" && ! -d "$path" ]]; then
    runtime_die "path exists and is not a directory: $path"
  fi
  if [[ -L "$path" ]]; then
    runtime_die "refusing to chown symlink: $path"
  fi
  if [[ ! -d "$path" ]]; then
    install -d -o "$uid" -g "$gid" -m "$mode" "$path"
    echo "created: $path (uid=$uid gid=$gid mode=$mode)"
  else
    chown -h "$uid:$gid" "$path"
    chmod "$mode" "$path"
    echo "ok: $path (uid=$uid gid=$gid mode=$mode)"
  fi
}

write_docker_gid() {
  local gid
  if ! gid="$(runtime_detect_docker_gid)"; then
    runtime_die "could not detect DOCKER_GID from docker.sock or group docker"
  fi
  if [[ "$gid" == "0" ]]; then
    runtime_die "detected Docker socket GID 0; refusing to grant the proxy supplementary root-group access"
  fi
  local current="${DOCKER_GID:-}"
  if [[ -z "$current" ]]; then
    runtime_dotenv_set_key .env DOCKER_GID "$gid"
    DOCKER_GID=$gid
    echo "wrote DOCKER_GID=$gid into .env"
  elif [[ "$current" != "$gid" ]]; then
    runtime_dotenv_set_key .env DOCKER_GID "$gid"
    DOCKER_GID=$gid
    echo "corrected DOCKER_GID ${current} -> ${gid} (matched docker.sock / group docker)"
  else
    echo "ok: DOCKER_GID=$gid"
  fi
}

ensure_internal_network monitor-internal

if [[ ! -d "$RUNTIME_DATA_ROOT" ]]; then
  install -d -o root -g root -m 0751 "$RUNTIME_DATA_ROOT"
  echo "created: $RUNTIME_DATA_ROOT"
else
  runtime_reject_symlink_components "$RUNTIME_DATA_ROOT" "RUNTIME_DATA_ROOT"
  echo "ok: $RUNTIME_DATA_ROOT"
fi

ensure_dir "$WEBHOOK_DATA_DIR" "$WEBHOOK_UID" "$WEBHOOK_GID" 0700
ensure_dir "$STATUS_DATA_DIR" "$RUNTIME_UID" "$RUNTIME_GID" 0700

# Vector data directory (Phase 6 - optional)
if [[ -n "${VECTOR_DATA_DIR:-}" ]]; then
  ensure_dir "$VECTOR_DATA_DIR" "$RUNTIME_UID" "$RUNTIME_GID" 0700
fi

# Empty marker dir for DockerRootDir fsprobe (zero content exposure).
fsprobe_dir="/var/lib/docker/.runtime-fsprobe"
if [[ ! -d "$fsprobe_dir" ]]; then
  install -d -o root -g root -m 0700 "$fsprobe_dir"
  echo "created: $fsprobe_dir"
else
  echo "ok: $fsprobe_dir"
fi

if [[ ! -f local/general-webhook.yaml ]]; then
  mkdir -p local
  cp config/general-webhook.yaml.example local/general-webhook.yaml
  echo "created: local/general-webhook.yaml from example"
fi

write_docker_gid
chmod 600 .env

echo "bootstrap complete. Next: ./bin/runtime-doctor.sh && ./bin/runtime-deploy.sh"
