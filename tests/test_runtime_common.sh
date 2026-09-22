#!/usr/bin/env bash

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../bin/lib/runtime-common.sh
source "${ROOT}/bin/lib/runtime-common.sh"

test_dir="$(mktemp -d)"
trap 'rm -rf -- "$test_dir"' EXIT
dotenv="${test_dir}/runtime.env"
printf 'DOCKER_GID=100\n' >"$dotenv"

runtime_dotenv_set_key "$dotenv" DOCKER_GID 101
grep -qx 'DOCKER_GID=101' "$dotenv"

if (runtime_dotenv_set_key "$dotenv" DOCKER_GID '\1') >/dev/null 2>&1; then
  echo "backslash replacement value was accepted" >&2
  exit 1
fi

if (runtime_dotenv_set_key "$dotenv" DOCKER_GID $'10\n2') >/dev/null 2>&1; then
  echo "newline replacement value was accepted" >&2
  exit 1
fi

# Changes to a mounted config must change only its consumer's fingerprint.
mkdir -p "$test_dir/local/vector" "$test_dir/local/fluent-bit"
printf 'core\n' >"$test_dir/local/general-webhook.yaml"
COMPOSE_PROFILES='' runtime_export_config_hashes "$test_dir"
webhook_hash=$RUNTIME_WEBHOOK_CONFIG_SHA256
[[ -n "$webhook_hash" && -z "$RUNTIME_VECTOR_CONFIG_SHA256" && -z "$RUNTIME_FLUENT_BIT_CONFIG_SHA256" ]]
printf 'vector\n' >"$test_dir/local/vector/vector.yaml"
COMPOSE_PROFILES=log-vector runtime_export_config_hashes "$test_dir"
vector_hash=$RUNTIME_VECTOR_CONFIG_SHA256
[[ "$RUNTIME_WEBHOOK_CONFIG_SHA256" == "$webhook_hash" && -n "$vector_hash" ]]
printf 'updated\n' >>"$test_dir/local/vector/vector.yaml"
COMPOSE_PROFILES=log-vector runtime_export_config_hashes "$test_dir"
[[ "$RUNTIME_VECTOR_CONFIG_SHA256" != "$vector_hash" && "$RUNTIME_WEBHOOK_CONFIG_SHA256" == "$webhook_hash" ]]
printf 'fluent-bit\n' >"$test_dir/local/fluent-bit/fluent-bit.conf"
printf 'lua\n' >"$test_dir/local/fluent-bit/normalize.lua"
COMPOSE_PROFILES=log-fluent-bit runtime_export_config_hashes "$test_dir"
fluent_hash=$RUNTIME_FLUENT_BIT_CONFIG_SHA256
[[ -z "$RUNTIME_VECTOR_CONFIG_SHA256" && -n "$fluent_hash" ]]
printf 'changed\n' >>"$test_dir/local/fluent-bit/normalize.lua"
COMPOSE_PROFILES=log-fluent-bit runtime_export_config_hashes "$test_dir"
[[ "$RUNTIME_FLUENT_BIT_CONFIG_SHA256" != "$fluent_hash" ]]
fluent_hash=$RUNTIME_FLUENT_BIT_CONFIG_SHA256
printf 'changed\n' >>"$test_dir/local/fluent-bit/fluent-bit.conf"
COMPOSE_PROFILES=log-fluent-bit runtime_export_config_hashes "$test_dir"
[[ "$RUNTIME_FLUENT_BIT_CONFIG_SHA256" != "$fluent_hash" ]]
printf 'log-enabled\n' >>"$test_dir/local/general-webhook.yaml"
COMPOSE_PROFILES='' runtime_export_config_hashes "$test_dir"
[[ "$RUNTIME_WEBHOOK_CONFIG_SHA256" != "$webhook_hash" && -z "$RUNTIME_VECTOR_CONFIG_SHA256" && -z "$RUNTIME_FLUENT_BIT_CONFIG_SHA256" ]]
