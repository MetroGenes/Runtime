#!/usr/bin/env bash
# Pre-flight checks for Runtime deploy (NETWORK_TOPOLOGY §13 + Debian 12 capacity).
# Loads .env with a strict allowlisted KEY=VALUE parser — never `source`s it.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/runtime-common.sh
source "${ROOT}/bin/lib/runtime-common.sh"
# shellcheck source=lib/runtime-debian.sh
source "${ROOT}/bin/lib/runtime-debian.sh"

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
need_cmd sha256sum

if ! python3 -c 'import yaml' >/dev/null 2>&1; then
  die "python3-yaml required (Debian: apt install python3-yaml)"
else
  ok "python3-yaml available"
fi

if ! docker compose version >/dev/null 2>&1; then
  die "docker compose plugin required"
else
  ok "docker compose $(docker compose version --short 2>/dev/null || echo present)"
fi

LIVE_MODE=0
REPORT_MODE=0
for arg in "$@"; do
  case "$arg" in
    --live) LIVE_MODE=1 ;;
    --report) REPORT_MODE=1 ;;
    -h|--help)
      echo "usage: $0 [--live] [--report]"
      exit 0
      ;;
    *)
      die "unknown argument: $arg"
      echo "doctor failed" >&2
      exit 1
      ;;
  esac
done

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

# A log adapter is an explicit, mutually-exclusive extension of the core
# stack.  Compose accepts multiple profiles, but running both collectors would
# duplicate Telegram alerts and double-read every input, so Runtime rejects
# that state before any container is changed.
log_profile=""
case "${COMPOSE_PROFILES:-}" in
  "") log_profile="" ;;
  log-vector|log-fluent-bit)
    log_profile="${COMPOSE_PROFILES}"
    ok "COMPOSE_PROFILES=${COMPOSE_PROFILES}"
    ;;
  *)
    die "COMPOSE_PROFILES must be empty, log-vector, or log-fluent-bit (got ${COMPOSE_PROFILES})"
    ;;
esac

required_missing=0
for key in HOST_LABEL TG_CHAT_ID TG_TOPIC_ID TG_BOT_TOKEN ADMIN_TOKEN RESOURCE_WEBHOOK_TOKEN STATUS_WEBHOOK_TOKEN DOCKER_API_TOKEN \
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

for key in ADMIN_TOKEN RESOURCE_WEBHOOK_TOKEN STATUS_WEBHOOK_TOKEN; do
  value="${!key:-}"
  if [[ -n "$value" && "${#value}" -lt 16 ]]; then
    die "$key must be at least 16 bytes"
  fi
done

if [[ -n "${DOCKER_API_TOKEN:-}" && "${#DOCKER_API_TOKEN}" -lt 32 ]]; then
  die "DOCKER_API_TOKEN must be at least 32 bytes"
fi

if [[ -z "$log_profile" ]]; then
  ok "COMPOSE_PROFILES empty"
fi

: "${LOG_INPUT_DIR:=${RUNTIME_DATA_ROOT}/log-inputs}"
: "${VECTOR_DATA_DIR:=${RUNTIME_DATA_ROOT}/vector}"
: "${FLUENT_BIT_DATA_DIR:=${RUNTIME_DATA_ROOT}/fluent-bit}"

if [[ -n "$log_profile" ]]; then
  if [[ -z "${LOG_WEBHOOK_TOKEN:-}" ]]; then
    die "LOG_WEBHOOK_TOKEN is required when ${log_profile} is enabled"
  elif [[ "${#LOG_WEBHOOK_TOKEN}" -lt 16 ]]; then
    die "LOG_WEBHOOK_TOKEN must be at least 16 bytes"
  else
    ok "LOG_WEBHOOK_TOKEN present for ${log_profile}"
  fi
  if [[ "$log_profile" == "log-vector" ]]; then
    [[ -n "${VECTOR_IMAGE:-}" ]] || die "VECTOR_IMAGE is empty"
    [[ -n "${VECTOR_DATA_DIR:-}" ]] || die "VECTOR_DATA_DIR is empty"
  else
    [[ -n "${FLUENT_BIT_IMAGE:-}" ]] || die "FLUENT_BIT_IMAGE is empty"
    [[ -n "${FLUENT_BIT_DATA_DIR:-}" ]] || die "FLUENT_BIT_DATA_DIR is empty"
  fi
fi

: "${MIN_NCPU:=1}"
: "${MIN_MEM_AVAILABLE_MB:=512}"
: "${MAX_LOAD_PER_CORE:=4.0}"
: "${MAX_DISK_USE_PCT:=90}"
: "${MAX_INODE_USE_PCT:=90}"
: "${CHECK_INTERVAL:=30}"
: "${ALERT_COOLDOWN:=600}"
: "${RESOURCE_RECOVERY_SAMPLES:=3}"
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
  check_uint_range "RESOURCE_RECOVERY_SAMPLES" "$RESOURCE_RECOVERY_SAMPLES" 1 60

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
LOG_INPUT_DIR="$(runtime_assert_data_path "$RUNTIME_DATA_ROOT" "$LOG_INPUT_DIR" "LOG_INPUT_DIR")"
VECTOR_DATA_DIR="$(runtime_assert_data_path "$RUNTIME_DATA_ROOT" "$VECTOR_DATA_DIR" "VECTOR_DATA_DIR")"
FLUENT_BIT_DATA_DIR="$(runtime_assert_data_path "$RUNTIME_DATA_ROOT" "$FLUENT_BIT_DATA_DIR" "FLUENT_BIT_DATA_DIR")"
ok "data paths under RUNTIME_DATA_ROOT"

# --- Debian host capacity (Debian 12 certified; others via explicit exemption) ---
# Never source os-release — parse with grep (dotenv discipline).
DOCTOR_EXEMPTIONS=()
check_debian12() {
  local status message codename version
  IFS='|' read -r status message codename version <<<"$(runtime_debian_gate "${RUNTIME_OS_RELEASE:-/etc/os-release}" "${RUNTIME_ALLOW_UNCERTIFIED_OS:-}")"
  case "$status" in
    ok)
      ok "$message (${codename})"
      ;;
    warn)
      warn "$message"
      DOCTOR_EXEMPTIONS+=("uncertified_os=debian:${version}")
      ok "OS Debian ${version} (${codename}; uncertified exemption)"
      ;;
    *)
      die "$message"
      ;;
  esac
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

check_adapter_dirs() {
  local input_dir="$1" state_dir="$2" state_label="$3"
  local mode owner_uid owner_gid

  if [[ ! -d "$input_dir" ]]; then
    die "LOG_INPUT_DIR missing: $input_dir — run ./bin/runtime-bootstrap.sh"
  elif [[ -L "$input_dir" ]]; then
    die "LOG_INPUT_DIR is a symlink: $input_dir"
  else
    mode="$(stat -c '%a' "$input_dir")"
    owner_uid="$(stat -c '%u' "$input_dir")"
    owner_gid="$(stat -c '%g' "$input_dir")"
    if [[ "$mode" != "750" && "$mode" != "700" ]]; then
      die "LOG_INPUT_DIR mode is $mode (want 0750 or tighter)"
    fi
    if [[ "$owner_uid" != "0" || "$owner_gid" != "$RUNTIME_GID" ]]; then
      die "LOG_INPUT_DIR owner ${owner_uid}:${owner_gid} (want 0:${RUNTIME_GID})"
    fi
    ok "LOG_INPUT_DIR uid=${owner_uid} gid=${owner_gid} mode=${mode}"
  fi

  check_owned_dir "$state_dir" "$RUNTIME_UID" "$RUNTIME_GID" "$state_label"
}

if [[ "$log_profile" == "log-vector" ]]; then
  check_adapter_dirs "$LOG_INPUT_DIR" "$VECTOR_DATA_DIR" "VECTOR_DATA_DIR"
elif [[ "$log_profile" == "log-fluent-bit" ]]; then
  check_adapter_dirs "$LOG_INPUT_DIR" "$FLUENT_BIT_DATA_DIR" "FLUENT_BIT_DATA_DIR"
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
  routing_out=""
  checker_mode="--core-only"
  if [[ -n "$log_profile" ]]; then
    checker_mode="--require-log"
  fi
  if routing_out="$(python3 "${ROOT}/bin/check-webhook-config.py" "$checker_mode" local/general-webhook.yaml)"; then
    ok "local/general-webhook.yaml ${routing_out}"
  else
    die "local/general-webhook.yaml does not match ${log_profile:-core-only} source contract"
  fi
fi

check_log_adapter_config() {
  local file=$1 label=$2
  if [[ ! -f "$file" ]]; then
    die "${label} missing: ${file} — run ./bin/runtime-bootstrap.sh"
    return
  fi
  if [[ -L "$file" ]]; then
    die "${label} must not be a symlink: ${file}"
    return
  fi
  # Config files may reference LOG_WEBHOOK_TOKEN only at the validated output
  # header below. They must never reference core credentials or carry the
  # current log token as plaintext.
  if grep -Eq 'ADMIN_TOKEN|TG_BOT_TOKEN|RESOURCE_WEBHOOK_TOKEN|STATUS_WEBHOOK_TOKEN|DOCKER_API_TOKEN' "$file"; then
    die "${label} references a credential outside the log adapter boundary"
  fi
  if [[ -n "${LOG_WEBHOOK_TOKEN:-}" ]] && grep -Fq -- "$LOG_WEBHOOK_TOKEN" "$file"; then
    die "${label} contains the plaintext LOG_WEBHOOK_TOKEN"
  fi
  # The dollar sign is a literal part of the reference-detection regex.
  # shellcheck disable=SC2016
  if grep -Eni '(^|[^A-Za-z])(TG_BOT_TOKEN|RESOURCE_WEBHOOK_TOKEN|STATUS_WEBHOOK_TOKEN|LOG_WEBHOOK_TOKEN)[[:space:]]*[:=][[:space:]]*[^${[:space:]]' "$file" >/dev/null; then
    die "${label} appears to contain a plaintext token"
  fi
  ok "${label} present"
}

check_vector_log_token_reference() {
  local file=$1 count
  count="$(grep -Ec '^[[:space:]]*X-Webhook-Token[[:space:]]*:' "$file" || true)"
  [[ "$count" == "1" ]] || return 1
  python3 - "$file" <<'PY'
import sys
import yaml

try:
    doc = yaml.safe_load(open(sys.argv[1], encoding="utf-8")) or {}
    token = doc["sinks"]["webhook_container_log"]["request"]["headers"]["X-Webhook-Token"]
except (KeyError, OSError, TypeError, yaml.YAMLError):
    raise SystemExit(1)
raise SystemExit(0 if token == "${LOG_WEBHOOK_TOKEN}" else 1)
PY
}

check_fluent_bit_log_token_reference() {
  local file=$1 expected='$'
  expected+='{LOG_WEBHOOK_TOKEN}'
  awk -v expected="$expected" '
    tolower($1) == "header" && tolower($2) == "x-webhook-token" {
      count++
      if ($3 == expected && NF == 3) valid++
    }
    END { exit !(count == 1 && valid == 1) }
  ' "$file"
}

if [[ "$log_profile" == "log-vector" ]]; then
  check_log_adapter_config local/vector/vector.yaml "Vector config"
  check_vector_log_token_reference local/vector/vector.yaml \
    || die "Vector config must define exactly one X-Webhook-Token header using \${LOG_WEBHOOK_TOKEN}"
  for needle in '/var/log/runtime-inputs' 'webhook_container_log' 'X-Webhook-Token' 'type: disk' 'max_size:'; do
    grep -Fq "$needle" local/vector/vector.yaml || die "Vector config missing required setting: ${needle}"
  done
elif [[ "$log_profile" == "log-fluent-bit" ]]; then
  check_log_adapter_config local/fluent-bit/fluent-bit.conf "Fluent Bit config"
  check_log_adapter_config local/fluent-bit/normalize.lua "Fluent Bit normalizer"
  check_fluent_bit_log_token_reference local/fluent-bit/fluent-bit.conf \
    || die "Fluent Bit config must define exactly one X-Webhook-Token header using \${LOG_WEBHOOK_TOKEN}"
  for needle in '/var/log/runtime-inputs' 'Name' 'http' 'X-Webhook-Token' 'DB' '/var/lib/fluent-bit'; do
    grep -Fq "$needle" local/fluent-bit/fluent-bit.conf || die "Fluent Bit config missing required setting: ${needle}"
  done
  for needle in 'rate_limit = 3' 'rate_window = 60' 'contains_error_signal' 'redact'; do
    grep -Fq "$needle" local/fluent-bit/normalize.lua || die "Fluent Bit normalizer missing required setting: ${needle}"
  done
fi

check_compose_json_policy() {
  local label=$1
  local json=$2
  local policy_out

  policy_out="$(printf '%s' "$json" | python3 "${ROOT}/bin/runtime-compose-policy.py")" || {
    die "compose JSON policy checks failed (${label})"
    return
  }

  if [[ "$policy_out" == *policy=ok* ]]; then
    ok "compose JSON policy (${label})"
  fi
}

if [[ "$fail" -ne 0 ]]; then
  echo "doctor failed" >&2
  exit 1
fi
runtime_export_config_hashes "$ROOT"
compose_json=""
if ! compose_json="$(docker compose config --format json 2>/dev/null)"; then
  die "docker compose config failed — fix .env / compose first"
else
  ok "docker compose config --format json"
  check_compose_json_policy "default" "$compose_json"
fi

runtime_rev="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
documented_webhook_digest="$(
  grep -Eo '@sha256:[0-9a-f]{64}' docs/COMPATIBILITY.md 2>/dev/null \
    | head -1 | tr -d '@' || true
)"
ok "RUNTIME_GIT_COMMIT=$runtime_rev"

# Image supply-chain gate: production requires immutable manifest digests.
case "${RUNTIME_ALLOW_UNPINNED_IMAGES:-}" in
  ""|0) allow_unpinned=0 ;;
  1)
    allow_unpinned=1
    DOCTOR_EXEMPTIONS+=("unpinned_images=development")
    ;;
  *)
    die "RUNTIME_ALLOW_UNPINNED_IMAGES must be empty, 0, or 1"
    allow_unpinned=0
    ;;
esac

active_image_keys=(WEBHOOK_IMAGE DOCKER_API_PROXY_IMAGE STATUS_MONITOR_IMAGE)
if [[ "$log_profile" == "log-vector" ]]; then
  active_image_keys+=(VECTOR_IMAGE)
elif [[ "$log_profile" == "log-fluent-bit" ]]; then
  active_image_keys+=(FLUENT_BIT_IMAGE)
fi

for img_key in "${active_image_keys[@]}"; do
  img_val="${!img_key:-}"
  image_tail="${img_val##*/}"
  if [[ "$img_val" == *:latest || ( "$img_val" != *@* && "$image_tail" != *:* ) ]]; then
    die "$img_key uses latest or an implicit latest tag ($img_val)"
  elif [[ "$img_val" =~ @sha256:[0-9a-f]{64}$ ]]; then
    if [[ "$img_key" == "WEBHOOK_IMAGE" && -n "$documented_webhook_digest" && "${img_val##*@}" != "$documented_webhook_digest" ]]; then
      die "$img_key digest ${img_val##*@} differs from docs/COMPATIBILITY.md ${documented_webhook_digest}"
      continue
    fi
    ok "$img_key digest-pinned"
  elif [[ "$allow_unpinned" -eq 1 && -n "$img_val" ]]; then
    warn "$img_key is unpinned under development exemption ($img_val)"
  else
    die "$img_key must use an immutable @sha256 digest (current: ${img_val:-unset}); set RUNTIME_ALLOW_UNPINNED_IMAGES=1 only for development"
  fi
done

write_doctor_stamp() {
  local json=$1
  local stamp="${ROOT}/.doctor.stamp"
  {
    printf '%s\n' "$(printf '%s' "$json" | sha256sum | awk '{print $1}')"
    date +%s
  } >"$stamp"
  ok "wrote .doctor.stamp"
}

# --- live canary (IMPROVEMENT_PLAN P2 / NETWORK_TOPOLOGY §13) ---
run_live_checks() {
  local live_script="${ROOT}/bin/runtime-live-checks.sh"
  if [[ ! -f "$live_script" ]]; then
    die "live mode requested but ${live_script} is missing"
    return
  fi
  # shellcheck source=runtime-live-checks.sh
  source "$live_script"
  runtime_live_checks || die "live checks failed"
}

if [[ "$fail" -ne 0 ]]; then
  echo "doctor failed" >&2
  exit 1
fi

if [[ -n "${compose_json:-}" ]]; then
  write_doctor_stamp "$compose_json"
fi

if [[ "$LIVE_MODE" -eq 1 ]]; then
  run_live_checks
fi

if [[ "$fail" -ne 0 ]]; then
  echo "doctor failed" >&2
  exit 1
fi

if [[ "$REPORT_MODE" -eq 1 ]]; then
  echo "report: result=pass"
  if [[ "${#DOCTOR_EXEMPTIONS[@]}" -gt 0 ]]; then
    echo "report: exemptions=${DOCTOR_EXEMPTIONS[*]}"
  else
    echo "report: exemptions=none"
  fi
fi

echo "doctor passed"
