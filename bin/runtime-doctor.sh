#!/usr/bin/env bash
# Pre-flight checks for Runtime deploy (NETWORK_TOPOLOGY §13).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

fail=0
warn() { echo "WARN: $*" >&2; }
die() { echo "FAIL: $*" >&2; fail=1; }
ok() { echo "ok: $*"; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "missing command: $1"
}

need_cmd docker
need_cmd git

if ! docker compose version >/dev/null 2>&1; then
  die "docker compose plugin required"
else
  ok "docker compose $(docker compose version --short 2>/dev/null || echo present)"
fi

if [[ ! -f .env ]]; then
  die "missing .env"
else
  mode="$(stat -c '%a' .env 2>/dev/null || stat -f '%OLp' .env)"
  if [[ "$mode" != "600" && "$mode" != "400" ]]; then
    die ".env mode is $mode (want 600 or tighter)"
  else
    ok ".env mode $mode"
  fi
fi

# shellcheck disable=SC1091
set -a
source .env
set +a

for key in HOST_LABEL TG_CHAT_ID TG_TOPIC_ID TG_BOT_TOKEN RESOURCE_WEBHOOK_TOKEN STATUS_WEBHOOK_TOKEN \
           WEBHOOK_DATA_DIR STATUS_DATA_DIR WEBHOOK_IMAGE DOCKER_API_PROXY_IMAGE STATUS_MONITOR_IMAGE; do
  if [[ -z "${!key:-}" ]]; then
    die "$key is empty"
  fi
done
ok "required .env keys non-empty"

if [[ ! "$HOST_LABEL" =~ ^[a-z0-9][a-z0-9._-]{0,63}$ ]]; then
  die "HOST_LABEL should be a short lowercase label (got: $HOST_LABEL)"
else
  ok "HOST_LABEL=$HOST_LABEL"
fi

if [[ ! "$TG_CHAT_ID" =~ ^-?[0-9]+$ ]]; then
  die "TG_CHAT_ID must be numeric"
else
  ok "TG_CHAT_ID format"
fi

if [[ ! "$TG_TOPIC_ID" =~ ^[0-9]+$ ]]; then
  die "TG_TOPIC_ID must be numeric"
else
  ok "TG_TOPIC_ID format"
fi

if docker network inspect monitor-internal >/dev/null 2>&1; then
  internal="$(docker network inspect --format '{{.Internal}}' monitor-internal)"
  if [[ "$internal" != "true" ]]; then
    die "monitor-internal exists but Internal=$internal"
  else
    ok "monitor-internal Internal=true"
  fi
else
  die "monitor-internal missing — run ./bin/runtime-bootstrap.sh"
fi

for dir in "$WEBHOOK_DATA_DIR" "$STATUS_DATA_DIR"; do
  if [[ ! -d "$dir" ]]; then
    die "data dir missing: $dir"
  else
    ok "data dir $dir"
  fi
done

if [[ ! -f local/general-webhook.yaml ]]; then
  die "missing local/general-webhook.yaml"
else
  if grep -Eqi '(BOT_TOKEN|WEBHOOK_TOKEN)=[A-Za-z0-9_:-]{8,}' local/general-webhook.yaml; then
    die "local/general-webhook.yaml appears to embed a secret literal"
  fi
  ok "local/general-webhook.yaml present"
fi

# Compose contract: no host ports, no host network mode, only proxy mounts docker.sock
compose_config="$(docker compose config 2>/dev/null)" || {
  die "docker compose config failed — fix .env / compose first"
  compose_config=""
}

if [[ -n "$compose_config" ]]; then
  if printf '%s\n' "$compose_config" | grep -E '^[[:space:]]*ports:' >/dev/null; then
    die "compose defines host ports (forbidden)"
  else
    ok "no host ports in rendered compose"
  fi

  if printf '%s\n' "$compose_config" | grep -E 'network_mode:[[:space:]]*host' >/dev/null; then
    die "compose uses network_mode: host (forbidden)"
  else
    ok "no host network mode"
  fi

  sock_hits="$(printf '%s\n' "$compose_config" | grep -c 'docker.sock' || true)"
  if [[ "$sock_hits" -eq 0 ]]; then
    die "no docker.sock mount found for docker-api-proxy"
  elif [[ "$sock_hits" -gt 2 ]]; then
    # path appears under source and target — one service => typically 2 lines
    warn "unexpected docker.sock mention count=$sock_hits — verify only docker-api-proxy mounts it"
  else
    ok "docker.sock mount limited (mentions=$sock_hits)"
  fi

  if printf '%s\n' "$compose_config" | grep -E 'container_name:[[:space:]]*runtime-fluent-bit' >/dev/null; then
    if [[ "${COMPOSE_PROFILES:-}" == *logs* ]]; then
      ok "fluent-bit present under logs profile"
    else
      die "fluent-bit rendered without logs profile"
    fi
  else
    ok "default profile omits fluent-bit"
  fi
fi

runtime_rev="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
webhook_rev="missing"
if [[ -d components/general-webhook/.git ]] || [[ -f .gitmodules ]]; then
  webhook_rev="$(git -C components/general-webhook rev-parse --short HEAD 2>/dev/null || echo missing)"
fi
ok "RUNTIME_GIT_COMMIT=$runtime_rev GENERAL_WEBHOOK_GIT_COMMIT=$webhook_rev"

if [[ "$fail" -ne 0 ]]; then
  echo "doctor failed" >&2
  exit 1
fi
echo "doctor passed"
