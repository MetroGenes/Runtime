#!/usr/bin/env bash
# Pre-flight checks for Runtime deploy (NETWORK_TOPOLOGY §13 + Debian 12 capacity).
# Loads .env with a strict allowlisted KEY=VALUE parser — never `source`s it.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/runtime-common.sh
source "${ROOT}/bin/lib/runtime-common.sh"

runtime_set_safe_path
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
need_cmd python3
need_cmd realpath
need_cmd awk
need_cmd df

if ! docker compose version >/dev/null 2>&1; then
  die "docker compose plugin required"
else
  ok "docker compose $(docker compose version --short 2>/dev/null || echo present)"
fi

if [[ ! -f .env ]]; then
  die "missing .env"
  echo "doctor failed" >&2
  exit 1
fi
if [[ -L .env ]]; then
  die ".env must not be a symlink"
  echo "doctor failed" >&2
  exit 1
fi

mode="$(stat -c '%a' .env)"
if [[ "$mode" != "600" && "$mode" != "400" ]]; then
  die ".env mode is $mode (want 600 or tighter)"
else
  ok ".env mode $mode"
fi

runtime_load_dotenv .env

required_missing=0
for key in HOST_LABEL TG_CHAT_ID TG_TOPIC_ID TG_BOT_TOKEN RESOURCE_WEBHOOK_TOKEN STATUS_WEBHOOK_TOKEN \
           RUNTIME_DATA_ROOT WEBHOOK_DATA_DIR STATUS_DATA_DIR \
           WEBHOOK_IMAGE DOCKER_API_PROXY_IMAGE STATUS_MONITOR_IMAGE \
           WEBHOOK_UID WEBHOOK_GID RUNTIME_UID RUNTIME_GID DOCKER_GID; do
  if [[ -z "${!key:-}" ]]; then
    die "$key is empty"
    required_missing=1
  fi
done
if [[ "$required_missing" -eq 0 ]]; then
  ok "required .env keys non-empty"
fi

: "${MIN_NCPU:=1}"
: "${MIN_MEM_AVAILABLE_MB:=512}"
: "${MAX_LOAD_PER_CORE:=4.0}"
: "${MAX_DISK_USE_PCT:=90}"
: "${MAX_INODE_USE_PCT:=90}"
: "${CHECK_INTERVAL:=30}"
: "${ALERT_COOLDOWN:=600}"
: "${CPU_WARN_PCT:=70}"
: "${CPU_CRIT_PCT:=90}"
: "${MEM_WARN_PCT:=80}"
: "${MEM_CRIT_PCT:=92}"
: "${DISK_WARN_PCT:=85}"
: "${DISK_CRIT_PCT:=95}"
: "${LOAD_WARN_PER_CORE:=2.0}"
: "${LOAD_CRIT_PER_CORE:=4.0}"

RUNTIME_NUMBER_RE='^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][+-]?[0-9]+)?$'

check_uint_range() {
  local name=$1 value=$2 min=$3 max=$4
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    die "$name must be an integer in [${min},${max}] (got ${value})"
    return
  fi
  if ! awk -v v="$value" -v lo="$min" -v hi="$max" 'BEGIN { exit !(v+0 >= lo+0 && v+0 <= hi+0) }'; then
    die "$name must be in [${min},${max}] (got ${value})"
  else
    ok "$name=${value}"
  fi
}

check_capacity_config() {
  check_uint_range "MIN_NCPU" "$MIN_NCPU" 1 1048576
  check_uint_range "MIN_MEM_AVAILABLE_MB" "$MIN_MEM_AVAILABLE_MB" 1 1125899906842624
  check_uint_range "MAX_DISK_USE_PCT" "$MAX_DISK_USE_PCT" 1 100
  check_uint_range "MAX_INODE_USE_PCT" "$MAX_INODE_USE_PCT" 1 100
  if [[ ! "$MAX_LOAD_PER_CORE" =~ $RUNTIME_NUMBER_RE ]] \
    || ! awk -v v="$MAX_LOAD_PER_CORE" 'BEGIN { exit !(v+0 > 0 && v+0 <= 1000) }'; then
    die "MAX_LOAD_PER_CORE must be a number in (0,1000] (got ${MAX_LOAD_PER_CORE})"
  else
    ok "MAX_LOAD_PER_CORE=${MAX_LOAD_PER_CORE}"
  fi
}

# Monitor threshold / interval gates (must match docker-status-monitor validateConfig)
check_monitor_thresholds() {
  local interval cooldown
  interval="${CHECK_INTERVAL}"
  cooldown="${ALERT_COOLDOWN}"
  if [[ ! "$interval" =~ ^[0-9]+$ ]] || [[ "$interval" -lt 5 ]]; then
    die "CHECK_INTERVAL must be an integer >= 5 (got ${interval})"
  else
    ok "CHECK_INTERVAL=${interval}s"
  fi
  if [[ ! "$cooldown" =~ ^[0-9]+$ ]]; then
    die "ALERT_COOLDOWN must be a non-negative integer (got ${cooldown})"
  else
    ok "ALERT_COOLDOWN=${cooldown}s"
  fi

  awk_pair() {
    local name=$1 warn=$2 crit=$3 min=$4 max=$5
    if [[ ! "$warn" =~ $RUNTIME_NUMBER_RE || ! "$crit" =~ $RUNTIME_NUMBER_RE ]]; then
      die "${name}: warn and crit must be finite numbers (warn=${warn} crit=${crit})"
      return
    fi
    if ! awk -v w="$warn" -v c="$crit" -v lo="$min" -v hi="$max" 'BEGIN {
      if (w+0 < lo+0 || w+0 > hi+0) exit 1
      if (c+0 < lo+0 || c+0 > hi+0) exit 1
      if (!(w+0 < c+0)) exit 1
      exit 0
    }'; then
      die "${name}: require ${min} <= warn < crit <= ${max} (warn=${warn} crit=${crit})"
    else
      ok "${name}: warn=${warn} crit=${crit}"
    fi
  }
  awk_pair "CPU_*_PCT" "$CPU_WARN_PCT" "$CPU_CRIT_PCT" 1 100
  awk_pair "MEM_*_PCT" "$MEM_WARN_PCT" "$MEM_CRIT_PCT" 1 100
  awk_pair "DISK_*_PCT" "$DISK_WARN_PCT" "$DISK_CRIT_PCT" 1 100
  awk_pair "LOAD_*_PER_CORE" "$LOAD_WARN_PER_CORE" "$LOAD_CRIT_PER_CORE" 0.01 1000
}

check_capacity_config
check_monitor_thresholds

if [[ -n "${COMPOSE_PROFILES:-}" ]]; then
  die "COMPOSE_PROFILES must be empty; this release defines no optional profiles"
else
  ok "COMPOSE_PROFILES empty"
fi

if [[ -n "${HOST_NCPU:-}" ]]; then
  check_uint_range "HOST_NCPU" "$HOST_NCPU" 0 1048576
fi

if [[ ! "$HOST_LABEL" =~ ^[a-z0-9][a-z0-9._-]{0,63}$ ]]; then
  die "HOST_LABEL should be a short lowercase label (got: $HOST_LABEL)"
else
  ok "HOST_LABEL=$HOST_LABEL"
fi

[[ "$TG_CHAT_ID" =~ ^-?[0-9]+$ ]] || die "TG_CHAT_ID must be numeric"
[[ "$TG_TOPIC_ID" =~ ^[0-9]+$ ]] || die "TG_TOPIC_ID must be numeric"
if [[ ! "$DOCKER_GID" =~ ^[0-9]+$ ]]; then
  die "DOCKER_GID must be numeric — run ./bin/runtime-bootstrap.sh"
elif [[ "$DOCKER_GID" == "0" ]]; then
  die "DOCKER_GID=0 is invalid; run ./bin/runtime-bootstrap.sh"
else
  detected_gid=""
  if detected_gid="$(runtime_detect_docker_gid)"; then
    if [[ "$DOCKER_GID" != "$detected_gid" ]]; then
      die "DOCKER_GID=$DOCKER_GID does not match docker.sock/group docker GID=$detected_gid — run ./bin/runtime-bootstrap.sh"
    else
      ok "DOCKER_GID=$DOCKER_GID matches docker socket group"
    fi
  else
    die "cannot detect docker socket GID to verify DOCKER_GID=$DOCKER_GID"
  fi
fi
for id in WEBHOOK_UID WEBHOOK_GID RUNTIME_UID RUNTIME_GID; do
  if [[ ! "${!id}" =~ ^[0-9]+$ ]] || [[ "${!id}" == "0" ]]; then
    die "$id must be a non-zero integer"
  else
    ok "$id=${!id}"
  fi
done

if [[ "$fail" -ne 0 ]]; then
  echo "doctor failed during prerequisite/config validation" >&2
  exit 1
fi

WEBHOOK_DATA_DIR="$(runtime_assert_data_path "$RUNTIME_DATA_ROOT" "$WEBHOOK_DATA_DIR" "WEBHOOK_DATA_DIR")"
STATUS_DATA_DIR="$(runtime_assert_data_path "$RUNTIME_DATA_ROOT" "$STATUS_DATA_DIR" "STATUS_DATA_DIR")"
ok "data paths under RUNTIME_DATA_ROOT"

# --- Debian 12 host capacity (this release only validates Debian 12) ---
check_debian12() {
  if [[ ! -f /etc/os-release ]]; then
    die "missing /etc/os-release"
    return
  fi
  # shellcheck disable=SC1091
  source /etc/os-release
  if [[ "${ID:-}" != "debian" ]]; then
    die "unsupported OS ID=${ID:-unknown}; this Runtime release supports Debian 12 only"
    return
  fi
  if [[ "${VERSION_ID:-}" != "12" ]]; then
    die "unsupported Debian VERSION_ID=${VERSION_ID:-unknown}; this release is validated for Debian 12 only (13 not yet certified)"
    return
  fi
  ok "OS Debian ${VERSION_ID} (${VERSION_CODENAME:-bookworm})"
}

check_cgroup_v2() {
  if [[ ! -f /sys/fs/cgroup/cgroup.controllers ]]; then
    die "cgroup v2 not detected (missing /sys/fs/cgroup/cgroup.controllers)"
  else
    ok "cgroup v2 present"
  fi
}

check_cpu_mem_load() {
  local ncpu mem_avail_kb load1 load_per_core
  ncpu="$(nproc)"
  if [[ "$ncpu" -lt "$MIN_NCPU" ]]; then
    die "ncpu=$ncpu < MIN_NCPU=$MIN_NCPU"
  else
    ok "CPU ncpu=$ncpu"
  fi

  mem_avail_kb="$(awk '/MemAvailable:/ {print $2}' /proc/meminfo)"
  if [[ -z "$mem_avail_kb" ]]; then
    die "cannot read MemAvailable from /proc/meminfo"
  elif [[ $((mem_avail_kb / 1024)) -lt "$MIN_MEM_AVAILABLE_MB" ]]; then
    die "MemAvailable=$((mem_avail_kb / 1024))MiB < MIN_MEM_AVAILABLE_MB=$MIN_MEM_AVAILABLE_MB"
  else
    ok "MemAvailable=$((mem_avail_kb / 1024))MiB"
  fi

  load1="$(awk '{print $1}' /proc/loadavg)"
  load_per_core="$(awk -v l="$load1" -v n="$ncpu" 'BEGIN { printf "%.3f", l/n }')"
  if awk -v v="$load_per_core" -v m="$MAX_LOAD_PER_CORE" 'BEGIN { exit !(v+0 > m+0) }'; then
    die "load1/core=$load_per_core > MAX_LOAD_PER_CORE=$MAX_LOAD_PER_CORE (load1=$load1 ncpu=$ncpu)"
  else
    ok "load1=$load1 (${load_per_core}/core)"
  fi

  if [[ -f /proc/swaps ]] && awk 'NR>1 {found=1} END {exit !found}' /proc/swaps; then
    ok "swap present"
  else
    ok "swap none (acceptable)"
  fi
}

check_disk() {
  local path=$1 label=$2
  local use inode_use
  if [[ ! -e "$path" ]]; then
    die "${label} path missing: $path"
    return
  fi
  use="$(df -P "$path" | awk 'NR==2 {gsub(/%/,"",$5); print $5}')"
  inode_use="$(df -Pi "$path" | awk 'NR==2 {gsub(/%/,"",$5); print $5}')"
  if [[ -z "$use" || -z "$inode_use" ]]; then
    die "cannot df ${label} ($path)"
    return
  fi
  if [[ "$use" -gt "$MAX_DISK_USE_PCT" ]]; then
    die "${label} disk use ${use}% > MAX_DISK_USE_PCT=$MAX_DISK_USE_PCT ($path)"
  else
    ok "${label} disk use ${use}%"
  fi
  if [[ "$inode_use" -gt "$MAX_INODE_USE_PCT" ]]; then
    die "${label} inode use ${inode_use}% > MAX_INODE_USE_PCT=$MAX_INODE_USE_PCT ($path)"
  else
    ok "${label} inode use ${inode_use}%"
  fi
}

check_docker_engine() {
  local ver root
  if ! docker info >/dev/null 2>&1; then
    die "docker info failed — is the daemon running and are you in the docker group?"
    return
  fi
  ver="$(docker version --format '{{.Server.Version}}' 2>/dev/null || true)"
  root="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || true)"
  if [[ -z "$ver" ]]; then
    die "cannot read Docker server version"
  else
    ok "Docker Engine $ver"
  fi
  if [[ -z "$root" ]]; then
    die "cannot read DockerRootDir"
  else
    ok "DockerRootDir=$root"
    check_disk "$root" "docker-data"
  fi
}

check_debian12
check_cgroup_v2
check_cpu_mem_load
check_disk "/" "rootfs"
check_disk "$RUNTIME_DATA_ROOT" "runtime-data"
check_docker_engine

check_owned_dir() {
  local path=$1 want_uid=$2 want_gid=$3 label=$4
  local mode owner_uid owner_gid

  if [[ ! -d "$path" ]]; then
    die "${label} missing: $path — run ./bin/runtime-bootstrap.sh"
    return
  fi
  if [[ -L "$path" ]]; then
    die "${label} is a symlink: $path"
    return
  fi
  mode="$(stat -c '%a' "$path")"
  owner_uid="$(stat -c '%u' "$path")"
  owner_gid="$(stat -c '%g' "$path")"
  if [[ "$mode" != "700" && "$mode" != "0700" ]]; then
    die "${label} mode is $mode (want 0700)"
  fi
  if [[ "$owner_uid" != "$want_uid" || "$owner_gid" != "$want_gid" ]]; then
    die "${label} owner ${owner_uid}:${owner_gid} (want ${want_uid}:${want_gid})"
  fi
  ok "${label} uid=${owner_uid} gid=${owner_gid} mode=${mode}"
}

check_owned_dir "$WEBHOOK_DATA_DIR" "$WEBHOOK_UID" "$WEBHOOK_GID" "WEBHOOK_DATA_DIR"
check_owned_dir "$STATUS_DATA_DIR" "$RUNTIME_UID" "$RUNTIME_GID" "STATUS_DATA_DIR"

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

if [[ ! -f local/general-webhook.yaml ]]; then
  die "missing local/general-webhook.yaml"
elif [[ -L local/general-webhook.yaml ]]; then
  die "local/general-webhook.yaml must not be a symlink"
else
  if grep -Eni '^[[:space:]]*secret:' local/general-webhook.yaml \
    | grep -Ev '\$\{[A-Za-z_][A-Za-z0-9_]*\}' >/dev/null; then
    die "local/general-webhook.yaml has a secret: value that is not \${ENV}"
  fi
  if grep -Eqi 'api\.telegram\.org/bot[0-9]+:[A-Za-z0-9_-]+' local/general-webhook.yaml; then
    die "local/general-webhook.yaml embeds a Telegram bot token in a URL"
  fi
  if grep -Eq 'name:[[:space:]]*container-log' local/general-webhook.yaml; then
    die "local/general-webhook.yaml defines container-log; log shipping is out of scope — remove it"
  fi
  routing_out="$(python3 -c '
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
values = re.findall(r"(?m)^[ \t]*-[ \t]+name:[ \t]*([^#\r\n]+)", text)
names = [value.strip().strip("\"").strip(chr(39)) for value in values]
expected = ["container-resource", "container-status"]
if sorted(names) != sorted(expected) or len(names) != len(expected):
    print("sources=" + ",".join(names), file=sys.stderr)
    sys.exit(1)
print("sources=" + ",".join(sorted(names)))
' local/general-webhook.yaml)" || {
    die "local/general-webhook.yaml must define exactly container-resource and container-status sources"
    routing_out=""
  }
  if [[ "$routing_out" == sources=* ]]; then
    ok "local/general-webhook.yaml ${routing_out}"
  fi
fi

check_compose_json_policy() {
  local label=$1
  local json=$2
  local policy_out

  policy_out="$(printf '%s' "$json" | python3 -c '
import json, sys
data = json.load(sys.stdin)
services = data.get("services") or {}
errors = []
proxy = "docker-api-proxy"
required = {"general-webhook", "docker-api-proxy", "docker-status-monitor"}

missing = sorted(required - set(services))
if missing:
    errors.append("missing services: " + ", ".join(missing))
unexpected = sorted(set(services) - required)
if unexpected:
    errors.append("unexpected services: " + ", ".join(unexpected))

extra_logs = [n for n in services if "fluent" in n.lower() or n.endswith("-log")]
if extra_logs:
    errors.append("log shipper services must not be present: " + ", ".join(extra_logs))

expected_networks = {
    "general-webhook": {"monitor-internal", "runtime-egress"},
    "docker-api-proxy": {"docker-observe"},
    "docker-status-monitor": {"monitor-internal", "docker-observe"},
}
for name, svc in services.items():
    if svc.get("ports"):
        errors.append(f"{name}: host ports defined")
    if (svc.get("network_mode") or "") == "host":
        errors.append(f"{name}: network_mode host forbidden")
    if svc.get("read_only") is not True:
        errors.append(f"{name}: read_only must be true")
    if "ALL" not in set(svc.get("cap_drop") or []):
        errors.append(f"{name}: cap_drop ALL missing")
    if "no-new-privileges:true" not in set(svc.get("security_opt") or []):
        errors.append(f"{name}: no-new-privileges missing")
    user = str(svc.get("user") or "")
    if not user or user.split(":", 1)[0] == "0":
        errors.append(f"{name}: explicit non-root user required")
    actual_networks = set(svc.get("networks") or {})
    if name in expected_networks and actual_networks != expected_networks[name]:
        errors.append(
            f"{name}: networks={sorted(actual_networks)} want={sorted(expected_networks[name])}"
        )

sock_services = []
for name, svc in services.items():
    for vol in svc.get("volumes") or []:
        source = ""
        if isinstance(vol, str):
            source = vol.split(":", 1)[0]
        elif isinstance(vol, dict):
            source = vol.get("source") or ""
        if source.rstrip("/").endswith("docker.sock"):
            sock_services.append(name)
            if isinstance(vol, dict) and not vol.get("read_only"):
                errors.append(f"{name}: docker.sock mount must be read_only")
        normalized = source.rstrip("/")
        if normalized == "/var/log" or normalized.startswith("/var/log/"):
            errors.append(f"{name}: host log mount forbidden: {source}")
        if normalized == "/var/lib/docker/containers" or normalized.startswith("/var/lib/docker/containers/"):
            errors.append(f"{name}: Docker container log mount forbidden: {source}")

if proxy not in sock_services:
    errors.append("docker-api-proxy does not mount docker.sock")
extras = sorted({s for s in sock_services if s != proxy})
if extras:
    errors.append("non-proxy services mount docker.sock: " + ", ".join(extras))

networks = data.get("networks") or {}
if not (networks.get("monitor-internal") or {}).get("external"):
    errors.append("monitor-internal must be external")
if not (networks.get("docker-observe") or {}).get("internal"):
    errors.append("docker-observe must be internal")
if (networks.get("runtime-egress") or {}).get("internal"):
    errors.append("runtime-egress must permit egress")

print("services=" + ",".join(sorted(services)))
if errors:
    for e in errors:
        print("ERR:" + e, file=sys.stderr)
    sys.exit(1)
print("policy=ok")
')" || {
    die "compose JSON policy checks failed (${label})"
    return
  }

  if [[ "$policy_out" == *policy=ok* ]]; then
    ok "compose JSON policy (${label})"
  fi
}

compose_json=""
if ! compose_json="$(docker compose config --format json 2>/dev/null)"; then
  die "docker compose config failed — fix .env / compose first"
else
  ok "docker compose config --format json"
  check_compose_json_policy "default" "$compose_json"
fi

runtime_rev="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
expected_webhook_rev="$(git ls-tree HEAD -- components/general-webhook 2>/dev/null | awk 'NR == 1 {print $3}')"
documented_webhook_rev="$(
  awk '/General Webhook/ {print}' docs/COMPATIBILITY.md 2>/dev/null \
    | grep -Eo '[0-9a-f]{40}' \
    | awk 'NR == 1 {print; exit}' \
    || true
)"
webhook_rev="missing"
if [[ -e components/general-webhook/.git ]]; then
  webhook_rev="$(git -C components/general-webhook rev-parse HEAD 2>/dev/null || echo missing)"
fi
if [[ -z "$expected_webhook_rev" || "$webhook_rev" == "missing" ]]; then
  die "General Webhook submodule is missing or not initialized"
elif [[ "$webhook_rev" != "$expected_webhook_rev" ]]; then
  die "General Webhook worktree revision $webhook_rev differs from Runtime gitlink $expected_webhook_rev"
elif [[ "$documented_webhook_rev" != "$expected_webhook_rev" ]]; then
  die "docs/COMPATIBILITY.md revision ${documented_webhook_rev:-missing} differs from Runtime gitlink $expected_webhook_rev"
else
  ok "General Webhook revision pinned: $webhook_rev"
fi
ok "RUNTIME_GIT_COMMIT=$runtime_rev GENERAL_WEBHOOK_GIT_COMMIT=$webhook_rev"

if [[ "$fail" -ne 0 ]]; then
  echo "doctor failed" >&2
  exit 1
fi
echo "doctor passed"
