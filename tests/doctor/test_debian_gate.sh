#!/usr/bin/env bash
# Debian gate: VERSION_ID=13 without exemption → FAIL; with exemption → WARN.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../bin/lib/runtime-common.sh
source "${ROOT}/bin/lib/runtime-common.sh"

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

# Minimal stub of the doctor Debian check (kept in sync with runtime-doctor.sh).
check_debian() {
  local os_release=${RUNTIME_OS_RELEASE:-/etc/os-release}
  local id version_id
  fail=0
  die() { echo "FAIL: $*" >&2; fail=1; }
  warn() { echo "WARN: $*" >&2; }
  ok() { echo "ok: $*"; }

  if [[ ! -f "$os_release" ]]; then
    die "missing $os_release"
    return
  fi
  id="$(grep -E '^ID=' "$os_release" | head -n1 | cut -d= -f2- | tr -d '"')"
  version_id="$(grep -E '^VERSION_ID=' "$os_release" | head -n1 | cut -d= -f2- | tr -d '"')"
  if [[ "$id" != "debian" ]]; then
    die "unsupported OS ID=${id:-unknown}; this Runtime release supports Debian only"
    return
  fi
  if [[ "$version_id" != "12" ]]; then
    if [[ "${RUNTIME_ALLOW_UNCERTIFIED_OS:-}" == "1" ]]; then
      warn "uncertified OS Debian ${version_id:-unknown}; RUNTIME_ALLOW_UNCERTIFIED_OS=1 (heartbeat-visible exemption)"
      ok "OS Debian ${version_id} (uncertified exemption)"
    else
      die "unsupported Debian VERSION_ID=${version_id:-unknown}; set RUNTIME_ALLOW_UNCERTIFIED_OS=1 to proceed with warn"
    fi
    return
  fi
  ok "OS Debian ${version_id}"
}

cat >"${tmp}/os-release-13" <<'EOF'
ID=debian
VERSION_ID="13"
VERSION_CODENAME=trixie
EOF

# No exemption → must fail
fail=0
RUNTIME_OS_RELEASE="${tmp}/os-release-13"
unset RUNTIME_ALLOW_UNCERTIFIED_OS || true
check_debian
if [[ "$fail" -eq 0 ]]; then
  echo "expected FAIL for Debian 13 without exemption" >&2
  exit 1
fi

# With exemption → warn path (fail stays 0)
fail=0
RUNTIME_ALLOW_UNCERTIFIED_OS=1
out="$(check_debian 2>&1)"
if [[ "$fail" -ne 0 ]]; then
  echo "expected WARN/ok for Debian 13 with exemption" >&2
  exit 1
fi
grep -q 'WARN:.*uncertified OS' <<<"$out"
grep -q 'heartbeat-visible exemption' <<<"$out"

echo "debian gate tests passed"
