#!/usr/bin/env bash
# Exercise first-boot guards in a disposable copy, with root checking stubbed.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
test_dir="$(mktemp -d)"
trap 'rm -rf -- "$test_dir"' EXIT
mkdir -p "$test_dir/bin/lib"
cp "$ROOT/bin/runtime-install.sh" "$test_dir/bin/"
cp "$ROOT/bin/lib/runtime-common.sh" "$test_dir/bin/lib/"
printf '\nruntime_require_root() { :; }\n' >>"$test_dir/bin/lib/runtime-common.sh"
printf 'HOST_LABEL=canary\n' >"$test_dir/.env.example"
printf 'HOST_LABEL=provided\n' >"$test_dir/provided.env"

expect_failure() {
  local message=$1 output
  shift
  if output="$(bash "$test_dir/bin/runtime-install.sh" "$@" 2>&1)"; then
    echo "expected installer rejection: $message" >&2
    exit 1
  fi
  if ! grep -Fq -- "$message" <<<"$output"; then
    printf 'missing diagnostic %s in: %s\n' "$message" "$output" >&2
    exit 1
  fi
}

bash "$test_dir/bin/runtime-install.sh" --help >/dev/null
expect_failure 'mutually exclusive' --build --no-build
expect_failure 'must not be empty' --env-file=
[[ ! -e "$test_dir/.env" ]]

ln -s "$test_dir/missing-target" "$test_dir/.env"
expect_failure 'must not be a symlink' --env-file="$test_dir/provided.env"
[[ ! -e "$test_dir/missing-target" && -L "$test_dir/.env" ]]
rm "$test_dir/.env"

expect_failure 'Fill HOST_LABEL'
cmp "$test_dir/.env.example" "$test_dir/.env"
[[ "$(stat -c '%a' "$test_dir/.env")" == 600 ]]
expect_failure 'already exists' --env-file="$test_dir/provided.env"
cmp "$test_dir/.env.example" "$test_dir/.env"
echo 'installer guard tests passed'
