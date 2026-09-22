#!/usr/bin/env bash
# Shared helpers for Runtime host scripts.
# Strict dotenv parsing only — never `source` or `eval` host .env files.

# shellcheck shell=bash

# Keys permitted in host .env. Anything else (PATH, LD_*, etc.) is rejected.
RUNTIME_DOTENV_ALLOWLIST=(
  HOST_LABEL
  TG_CHAT_ID
  TG_TOPIC_ID
  TG_BOT_TOKEN
  ADMIN_TOKEN
  RESOURCE_WEBHOOK_TOKEN
  STATUS_WEBHOOK_TOKEN
  DOCKER_API_TOKEN
  LOG_WEBHOOK_TOKEN
  COMPOSE_PROFILES
  TZ
  RUNTIME_DATA_ROOT
  WEBHOOK_DATA_DIR
  STATUS_DATA_DIR
  LOG_INPUT_DIR
  VECTOR_DATA_DIR
  FLUENT_BIT_DATA_DIR
  # Deprecated compatibility alias; new deployments use adapter-specific dirs.
  LOG_ADAPTER_DATA_DIR
  WEBHOOK_UID
  WEBHOOK_GID
  RUNTIME_UID
  RUNTIME_GID
  DOCKER_GID
  CPU_WARN_PCT
  CPU_CRIT_PCT
  MEM_WARN_PCT
  MEM_CRIT_PCT
  LOAD_WARN_PER_CORE
  LOAD_CRIT_PER_CORE
  DISK_WARN_PCT
  DISK_CRIT_PCT
  CHECK_INTERVAL
  ALERT_COOLDOWN
  RESOURCE_RECOVERY_SAMPLES
  MONITOR_LABEL
  MONITOR_EXCLUDE
  HOST_NCPU
  WEBHOOK_CPU_LIMIT
  WEBHOOK_MEMORY_LIMIT
  WEBHOOK_MEMORY_SWAP_LIMIT
  WEBHOOK_MEMORY_RESERVATION
  WEBHOOK_PIDS_LIMIT
  WEBHOOK_GOMEMLIMIT
  WEBHOOK_GOGC
  PROXY_CPU_LIMIT
  PROXY_MEMORY_LIMIT
  PROXY_MEMORY_SWAP_LIMIT
  PROXY_MEMORY_RESERVATION
  PROXY_PIDS_LIMIT
  STATUS_CPU_LIMIT
  STATUS_MEMORY_LIMIT
  STATUS_MEMORY_SWAP_LIMIT
  STATUS_MEMORY_RESERVATION
  STATUS_PIDS_LIMIT
  VECTOR_CPU_LIMIT
  VECTOR_MEMORY_LIMIT
  VECTOR_MEMORY_SWAP_LIMIT
  VECTOR_MEMORY_RESERVATION
  VECTOR_PIDS_LIMIT
  FLUENT_BIT_CPU_LIMIT
  FLUENT_BIT_MEMORY_LIMIT
  FLUENT_BIT_MEMORY_SWAP_LIMIT
  FLUENT_BIT_MEMORY_RESERVATION
  FLUENT_BIT_PIDS_LIMIT
  RUNTIME_WAIT_TIMEOUT
  WEBHOOK_IMAGE
  DOCKER_API_PROXY_IMAGE
  STATUS_MONITOR_IMAGE
  VECTOR_IMAGE
  FLUENT_BIT_IMAGE
  RUNTIME_GIT_COMMIT
  GENERAL_WEBHOOK_GIT_COMMIT
  MIN_NCPU
  MIN_MEM_AVAILABLE_MB
  MAX_LOAD_PER_CORE
  MAX_DISK_USE_PCT
  MAX_INODE_USE_PCT
  RUNTIME_ALLOW_UNCERTIFIED_OS
  RUNTIME_ALLOW_UNPINNED_IMAGES
)

runtime_die() {
  echo "ERROR: $*" >&2
  exit 1
}

runtime_set_safe_path() {
  # Fixed PATH before any privileged work or dotenv load side effects.
  PATH="/usr/sbin:/usr/bin:/sbin:/bin"
  export PATH
  unset LD_PRELOAD LD_LIBRARY_PATH DYLD_INSERT_LIBRARIES || true
}

runtime_key_allowed() {
  local key=$1 k
  for k in "${RUNTIME_DOTENV_ALLOWLIST[@]}"; do
    if [[ "$k" == "$key" ]]; then
      return 0
    fi
  done
  return 1
}

# Load KEY=VALUE pairs from a dotenv file into the current shell.
# Only allowlisted keys; rejects shell syntax and command substitution.
runtime_load_dotenv() {
  local file=$1
  local line key value lineno=0

  [[ -f "$file" ]] || runtime_die "missing dotenv file: $file"
  [[ -L "$file" ]] && runtime_die "dotenv file must not be a symlink: $file"

  while IFS= read -r line || [[ -n "$line" ]]; do
    lineno=$((lineno + 1))
    line=${line%$'\r'}

    [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue

    line="${line#"${line%%[![:space:]]*}"}"
    if [[ "$line" == export[[:space:]]* ]]; then
      line="${line#export}"
      line="${line#"${line%%[![:space:]]*}"}"
    fi

    if [[ ! "$line" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
      runtime_die "dotenv ${file}:${lineno}: expected KEY=VALUE (got: ${line})"
    fi

    key=${line%%=*}
    value=${line#*=}

    if ! runtime_key_allowed "$key"; then
      runtime_die "dotenv ${file}:${lineno}: key ${key} is not in the Runtime allowlist"
    fi

    if [[ "$value" =~ [\$\`\;\|\&\<\>\(\)\{\}] ]]; then
      runtime_die "dotenv ${file}:${lineno}: value for ${key} contains forbidden shell metacharacters"
    fi

    if [[ "$value" =~ ^\".*\"$ ]]; then
      value=${value:1:${#value}-2}
      if [[ "$value" == *\"* ]]; then
        runtime_die "dotenv ${file}:${lineno}: embedded double quote in ${key}"
      fi
    elif [[ "$value" =~ ^\'.*\'$ ]]; then
      value=${value:1:${#value}-2}
      if [[ "$value" == *\'* ]]; then
        runtime_die "dotenv ${file}:${lineno}: embedded single quote in ${key}"
      fi
    elif [[ "$value" == *[\"\']* ]]; then
      runtime_die "dotenv ${file}:${lineno}: unquoted value for ${key} must not contain quotes"
    fi

    printf -v "$key" '%s' "$value"
  done <"$file"
}

runtime_require_root() {
  if [[ "$(id -u)" -ne 0 ]]; then
    runtime_die "$1 must run as root (sudo) so it can create Docker networks and own data directories; it never executes .env as a shell script"
  fi
}

# Bind-mounted file contents are not part of Compose's service hash. Export
# content fingerprints so an accepted config change recreates its consumer.
# These values are derived, never accepted as host .env settings.
runtime_export_config_hashes() {
  local root=$1 file
  local -a files=("$root/local/general-webhook.yaml")
  case "${COMPOSE_PROFILES:-}" in
    "") ;;
    log-vector) files+=("$root/local/vector/vector.yaml") ;;
    log-fluent-bit) files+=("$root/local/fluent-bit/fluent-bit.conf" "$root/local/fluent-bit/normalize.lua") ;;
    *) runtime_die "unsupported COMPOSE_PROFILES for config fingerprints" ;;
  esac
  for file in "${files[@]}"; do
    [[ -f "$file" && ! -L "$file" ]] || runtime_die "config must be a regular file, not a symlink: $file"
  done
  RUNTIME_WEBHOOK_CONFIG_SHA256="$(sha256sum -- "${files[0]}" | awk '{print $1}')"
  RUNTIME_VECTOR_CONFIG_SHA256=""
  RUNTIME_FLUENT_BIT_CONFIG_SHA256=""
  if [[ "${COMPOSE_PROFILES:-}" == "log-vector" ]]; then
    RUNTIME_VECTOR_CONFIG_SHA256="$(sha256sum -- "${files[1]}" | awk '{print $1}')"
  elif [[ "${COMPOSE_PROFILES:-}" == "log-fluent-bit" ]]; then
    RUNTIME_FLUENT_BIT_CONFIG_SHA256="$(sha256sum -- "${files[1]}" "${files[2]}" | sha256sum | awk '{print $1}')"
  fi
  export RUNTIME_WEBHOOK_CONFIG_SHA256 RUNTIME_VECTOR_CONFIG_SHA256 RUNTIME_FLUENT_BIT_CONFIG_SHA256
}

runtime_abspath() {
  local path=$1

  [[ -n "$path" ]] || runtime_die "empty path"
  if [[ "$path" != /* ]]; then
    path="$(pwd)/$path"
  fi

  if command -v realpath >/dev/null 2>&1; then
    realpath -sm "$path"
    return 0
  fi

  runtime_die "need realpath (coreutils) to normalize paths"
}

runtime_assert_data_path() {
  local root=$1
  local candidate=$2
  local label=$3
  local root_n cand_n prefix

  root_n="$(runtime_abspath "$root")"
  cand_n="$(runtime_abspath "$candidate")"

  if [[ "$root_n" == "/" ]]; then
    runtime_die "RUNTIME_DATA_ROOT must not be /"
  fi
  if [[ "$cand_n" == "/" ]]; then
    runtime_die "${label} must not be /"
  fi
  if [[ "$cand_n" == "$root_n" ]]; then
    runtime_die "${label}=${cand_n} must be a subdirectory of RUNTIME_DATA_ROOT=${root_n}, not the root itself"
  fi

  prefix="${root_n}/"
  if [[ "$cand_n" != "$prefix"* ]]; then
    runtime_die "${label}=${cand_n} is outside RUNTIME_DATA_ROOT=${root_n}"
  fi

  runtime_reject_symlink_components "$cand_n" "$label"
  runtime_reject_symlink_components "$root_n" "RUNTIME_DATA_ROOT"

  printf '%s\n' "$cand_n"
}

runtime_reject_symlink_components() {
  local path=$1
  local label=$2
  local cur="" part

  if [[ -L "$path" ]]; then
    runtime_die "${label} path is a symlink: $path"
  fi

  IFS=/ read -r -a parts <<<"${path#/}"
  cur=""
  for part in "${parts[@]}"; do
    [[ -z "$part" ]] && continue
    cur="${cur}/${part}"
    if [[ -L "$cur" ]]; then
      runtime_die "${label} path contains symlink component: $cur"
    fi
  done
}

runtime_detect_docker_gid() {
  local sock=${DOCKER_SOCK:-/var/run/docker.sock}
  local gid

  if [[ -S "$sock" ]]; then
    gid="$(stat -c '%g' "$sock" 2>/dev/null || true)"
    if [[ -n "$gid" && "$gid" =~ ^[0-9]+$ ]]; then
      printf '%s\n' "$gid"
      return 0
    fi
  fi

  if getent group docker >/dev/null 2>&1; then
    getent group docker | cut -d: -f3
    return 0
  fi

  return 1
}

# Replace or append KEY=VALUE in a dotenv file using only sed/awk (no python).
runtime_dotenv_set_key() {
  local file=$1
  local key=$2
  local value=$3
  local tmp

  [[ -f "$file" ]] || runtime_die "missing dotenv file: $file"
  if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    runtime_die "invalid dotenv key: $key"
  fi
  if [[ "$value" =~ [\$\`\;\|\&\<\>\(\)\{\}\"\'] ]]; then
    runtime_die "refusing to write unsafe value for $key"
  fi
  if [[ "$value" == *\\* || "$value" == *$'\n'* || "$value" == *$'\r'* ]]; then
    runtime_die "refusing to write unsafe value for $key"
  fi

  tmp="$(mktemp)"
  if grep -Eq "^[[:space:]]*${key}=" "$file"; then
    sed -E "s|^([ \\t]*${key}=).*$|\\1${value}|" "$file" >"$tmp"
  else
    cat "$file" >"$tmp"
    printf '\n# Written by runtime-bootstrap\n%s=%s\n' "$key" "$value" >>"$tmp"
  fi
  cat "$tmp" >"$file"
  rm -f "$tmp"
}
