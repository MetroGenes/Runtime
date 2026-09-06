#!/usr/bin/env bash
# Live canary checks for Runtime (IMPROVEMENT_PLAN P2 / NETWORK_TOPOLOGY §13).
# Sourced from runtime-doctor.sh --live. Expects die/ok/warn/ROOT and dotenv loaded.

# shellcheck shell=bash

runtime_live_checks() {
  local topology="${ROOT}/topology.yaml"
  local start_fail=${fail:-0}
  if [[ ! -f "$topology" ]]; then
    die "missing topology.yaml"
    return 1
  fi

  _live_members() {
    docker network inspect "$1" \
      -f '{{range .Containers}}{{.Name}}{{"\n"}}{{end}}' 2>/dev/null \
      | grep -v '^runtime-probe-' | sort -u
  }

  _spec_members() {
    python3 -c "
import yaml, sys
doc = yaml.safe_load(open(sys.argv[1], encoding='utf-8'))
net = sys.argv[2]
profiles = [p for p in sys.argv[3].split(',') if p]
members = list(doc['networks'][net]['members'])
for profile, spec in (doc.get('adapter_profiles') or {}).items():
    if profile in profiles and net in (spec.get('networks') or []):
        members.append(spec['service'])
for m in members:
    print(m)
" "$topology" "$1" "${COMPOSE_PROFILES:-}" | sort -u
  }

  _spec_internal() {
    python3 -c "
import yaml, sys
doc = yaml.safe_load(open(sys.argv[1], encoding='utf-8'))
print(str(doc['networks'][sys.argv[2]]['internal']).lower())
" "$topology" "$1"
  }

  local net got want miss extra
  for net in monitor-internal docker-observe runtime-egress; do
    if ! docker network inspect "$net" >/dev/null 2>&1; then
      die "network missing: $net"
      continue
    fi
    got="$(docker network inspect -f '{{.Internal}}' "$net" 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    want="$(_spec_internal "$net")"
    [[ "$got" == "$want" ]] || die "$net Internal=$got want=$want"

    miss="$(comm -23 <(_spec_members "$net") <(_live_members "$net") || true)"
    extra="$(comm -13 <(_spec_members "$net") <(_live_members "$net") || true)"
    [[ -z "$miss" ]] || die "$net 缺少成员: $miss"
    [[ -z "$extra" ]] || die "$net 多出成员: $extra"
    ok "$net members match topology"
  done

  # docker.sock holders (cover §13.9 /run bypass)
  local -a holders=()
  local c
  while read -r c; do
    [[ -n "$c" ]] || continue
    if docker inspect "$c" -f '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' \
      | grep -Eq '/(var/)?run/docker\.sock$'; then
      holders+=("$c")
    fi
  done < <(docker ps --format '{{.Names}}')
  extra="$(printf '%s\n' "${holders[@]}" | grep -vx 'runtime-docker-api-proxy' || true)"
  [[ -z "${extra// }" ]] || die "docker.sock 越权持有:$extra"
  ok "docker.sock holder is only runtime-docker-api-proxy"

  # Egress probes: internal planes must fail; egress must pass.
  _probe_egress() {
    local network=$1 expect=$2
    local name="runtime-probe-$RANDOM" got=fail
    local image="${WEBHOOK_IMAGE:?WEBHOOK_IMAGE required for egress probe}"
    if docker run --rm --name "$name" --network "$network" \
      --entrypoint wget "$image" \
      -q --spider --timeout=4 https://api.telegram.org >/dev/null 2>&1; then
      got=pass
    fi
    [[ "$got" == "$expect" ]] || die "egress probe $network: got=$got want=$expect"
    ok "egress probe $network=$got"
  }
  _probe_egress monitor-internal fail
  _probe_egress docker-observe fail
  _probe_egress runtime-egress pass

  # DOCKER-USER chain (root / sudo -n); degrade to WARN if unavailable.
  if [[ "$(id -u)" -eq 0 ]]; then
    if iptables -L DOCKER-USER -n >/dev/null 2>&1 || nft list chain ip filter DOCKER-USER >/dev/null 2>&1; then
      ok "DOCKER-USER chain present"
    else
      warn "DOCKER-USER chain not found (host firewall not yet configured)"
    fi
  elif sudo -n true >/dev/null 2>&1; then
    if sudo -n iptables -L DOCKER-USER -n >/dev/null 2>&1 || sudo -n nft list chain ip filter DOCKER-USER >/dev/null 2>&1; then
      ok "DOCKER-USER chain present"
    else
      warn "DOCKER-USER chain not found (host firewall not yet configured)"
    fi
  else
    warn "DOCKER-USER assertion skipped (need root or passwordless sudo)"
  fi

  # Proxy conformance matrix (§6)
  if ! bash "${ROOT}/bin/runtime-proxy-conformance.sh"; then
    die "proxy conformance failed"
  else
    ok "proxy conformance"
  fi

  [[ "${fail:-0}" -eq "$start_fail" ]]
}
