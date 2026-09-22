#!/usr/bin/env bash
# Sole production deploy entry: doctor → stamp check → pull external images →
# up -d --wait. Local/* image overrides are assumed to have been built by the
# explicit runtime-build.sh step and are not sent to a registry.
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

runtime_load_dotenv .env

wait_timeout="${RUNTIME_WAIT_TIMEOUT:-120}"
if [[ ! "$wait_timeout" =~ ^[0-9]+$ ]] || [[ "$wait_timeout" -lt 1 ]]; then
  runtime_die "RUNTIME_WAIT_TIMEOUT must be a positive integer (got ${wait_timeout})"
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

check_compose_fingerprint() {
  # Include local config contents and match Doctor's trailing-newline handling.
  runtime_export_config_hashes "$ROOT"
  local compose_json current
  compose_json="$(docker compose config --format json)"
  current="$(printf '%s' "$compose_json" | sha256sum | awk '{print $1}')"
  if [[ "$current" != "$hash_line" ]]; then
    runtime_die "compose fingerprint mismatch (stamp=${hash_line:0:12}… current=${current:0:12}…) — re-run doctor"
  fi
}
check_compose_fingerprint
echo "ok: .doctor.stamp fresh and matches compose config"

echo "==> pull external images"
pull_services=()
declare -A image_by_service=(
  [general-webhook]="${WEBHOOK_IMAGE:-}"
  [docker-api-proxy]="${DOCKER_API_PROXY_IMAGE:-}"
  [docker-status-monitor]="${STATUS_MONITOR_IMAGE:-}"
  [vector]="${VECTOR_IMAGE:-}"
  [fluent-bit]="${FLUENT_BIT_IMAGE:-}"
)
for service in general-webhook docker-api-proxy docker-status-monitor vector fluent-bit; do
  image="${image_by_service[$service]:-}"
  [[ -n "$image" ]] || continue
  # Compose omits inactive profile services from the rendered model.  Avoid a
  # pull for them and avoid attempting to pull local development tags.
  case "$service" in
    vector) [[ "${COMPOSE_PROFILES:-}" == "log-vector" ]] || continue ;;
    fluent-bit) [[ "${COMPOSE_PROFILES:-}" == "log-fluent-bit" ]] || continue ;;
  esac
  [[ "$image" == local/* ]] || pull_services+=("$service")
done
if [[ "${#pull_services[@]}" -gt 0 ]]; then
  docker compose pull "${pull_services[@]}"
else
  echo "no external images selected for pull (all images are local or profile-disabled)"
fi

# A registry pull may take minutes. Reject config edits made during the pull.
check_compose_fingerprint

# Compose does not regard disabled-profile services as orphans. Remove only
# inactive Runtime adapters, after all checks/pulls and before starting a new
# one; otherwise switching profiles leaves both tailers running. Bind-mounted
# checkpoints and buffers remain on the host.
inactive_adapters=()
case "${COMPOSE_PROFILES:-}" in
  "") inactive_adapters=(vector fluent-bit) ;;
  log-vector) inactive_adapters=(fluent-bit) ;;
  log-fluent-bit) inactive_adapters=(vector) ;;
  *) runtime_die "unsupported COMPOSE_PROFILES for adapter cleanup" ;;
esac
echo "==> remove inactive log adapters"
docker compose --profile log-vector --profile log-fluent-bit rm --stop --force "${inactive_adapters[@]}"

echo "==> up -d"
docker compose up -d --remove-orphans --wait --wait-timeout "$wait_timeout"

echo "deploy complete"
