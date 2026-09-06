#!/usr/bin/env bash
# Debian gate: VERSION_ID=13 without exemption → FAIL; with exemption → WARN.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../bin/lib/runtime-debian.sh
source "${ROOT}/bin/lib/runtime-debian.sh"

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

cat >"${tmp}/os-release-13" <<'EOF'
ID=debian
VERSION_ID="13"
VERSION_CODENAME=trixie
EOF

# No exemption → must fail
RUNTIME_OS_RELEASE="${tmp}/os-release-13"
result="$(runtime_debian_gate "$RUNTIME_OS_RELEASE" "")"
if [[ "${result%%|*}" != "fail" ]]; then
  echo "expected FAIL for Debian 13 without exemption" >&2
  exit 1
fi

# With exemption → warn path (fail stays 0)
result="$(runtime_debian_gate "$RUNTIME_OS_RELEASE" 1)"
if [[ "${result%%|*}" != "warn" ]]; then
  echo "expected WARN/ok for Debian 13 with exemption" >&2
  exit 1
fi
grep -q 'uncertified OS' <<<"$result"

echo "debian gate tests passed"

# Optional keys must not abort the helper under strict-shell execution.
printf 'ID=debian\nVERSION_ID="12"\n' >"${tmp}/os-release-minimal"
result="$(bash -euo pipefail -c 'source "$1"; runtime_debian_gate "$2" ""' _ \
  "${ROOT}/bin/lib/runtime-debian.sh" "${tmp}/os-release-minimal")"
[[ "${result%%|*}" == ok ]]
printf 'ID=debian\n' >"${tmp}/os-release-no-version"
result="$(bash -euo pipefail -c 'source "$1"; runtime_debian_gate "$2" ""' _ \
  "${ROOT}/bin/lib/runtime-debian.sh" "${tmp}/os-release-no-version")"
[[ "${result%%|*}" == fail ]]
echo 'strict-shell Debian parsing tests passed'
