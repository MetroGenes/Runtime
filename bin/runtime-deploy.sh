#!/usr/bin/env bash
# Sole production deploy entry: doctor → stamp check → pull → up -d.
# Explicitly rejects --build (IMPROVEMENT_PLAN P5).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/runtime-common.sh
source "${ROOT}/bin/lib/runtime-common.sh"

runtime_set_safe_path
cd "$ROOT"

STAMP_MAX_AGE_SEC=900

for arg in "$@"; do
  case "$arg" in
    --build)
      echo "ERROR: runtime-deploy.sh refuses --build; use ./bin/runtime-build.sh then deploy" >&2
      exit 2
      ;;
    -h|--help)
      echo "usage: $0"
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

if [[ ! -f .env ]]; then
  runtime_die "missing .env"
fi

echo "==> doctor"
bash "${ROOT}/bin/runtime-doctor.sh"

stamp="${ROOT}/.doctor.stamp"
[[ -f "$stamp" ]] || runtime_die "missing .doctor.stamp after doctor"

hash_line="$(sed -n '1p' "$stamp")"
ts_line="$(sed -n '2p' "$stamp")"
[[ "$hash_line" =~ ^[0-9a-f]{64}$ ]] || runtime_die "invalid .doctor.stamp hash"
[[ "$ts_line" =~ ^[0-9]+$ ]] || runtime_die "invalid .doctor.stamp timestamp"

now="$(date +%s)"
age=$((now - ts_line))
if [[ "$age" -lt 0 || "$age" -gt "$STAMP_MAX_AGE_SEC" ]]; then
  runtime_die ".doctor.stamp age ${age}s exceeds ${STAMP_MAX_AGE_SEC}s — re-run doctor"
fi

current="$(docker compose config --format json | sha256sum | awk '{print $1}')"
if [[ "$current" != "$hash_line" ]]; then
  runtime_die "compose fingerprint mismatch (stamp=${hash_line:0:12}… current=${current:0:12}…) — re-run doctor"
fi
echo "ok: .doctor.stamp fresh and matches compose config"

echo "==> pull"
docker compose pull

echo "==> up -d"
docker compose up -d --remove-orphans

echo "deploy complete"
