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
