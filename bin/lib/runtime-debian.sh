#!/usr/bin/env bash
# Shared Debian release gate. It emits a stable status record so doctor and
# tests use exactly the same OS parsing and exemption semantics.

# shellcheck shell=bash

runtime_debian_gate() {
  local os_release=${1:-/etc/os-release}
  local allow=${2:-}
  local id version_id version_codename

  if [[ ! -f "$os_release" ]]; then
    printf 'fail|missing %s\n' "$os_release"
    return 0
  fi
  id="$(sed -n 's/^ID=//p' "$os_release" | head -n1 | tr -d '\"\047')"
  version_id="$(sed -n 's/^VERSION_ID=//p' "$os_release" | head -n1 | tr -d '\"\047')"
  version_codename="$(sed -n 's/^VERSION_CODENAME=//p' "$os_release" | head -n1 | tr -d '\"\047')"
  if [[ "$id" != "debian" ]]; then
    printf 'fail|unsupported OS ID=%s; this Runtime release supports Debian only\n' "${id:-unknown}"
    return 0
  fi
  if [[ "$version_id" != "12" ]]; then
    if [[ "$allow" == "1" ]]; then
      printf 'warn|uncertified OS Debian %s; RUNTIME_ALLOW_UNCERTIFIED_OS=1|%s|%s\n' "${version_id:-unknown}" "${version_codename:-unknown}" "${version_id:-unknown}"
    else
      printf 'fail|unsupported Debian VERSION_ID=%s; set RUNTIME_ALLOW_UNCERTIFIED_OS=1 to proceed with warn|%s|%s\n' "${version_id:-unknown}" "${version_codename:-unknown}" "${version_id:-unknown}"
    fi
    return 0
  fi
  printf 'ok|OS Debian %s|%s\n' "$version_id" "${version_codename:-bookworm}"
}
