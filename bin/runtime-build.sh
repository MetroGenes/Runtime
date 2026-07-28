#!/usr/bin/env bash
# Explicit image build overlay. Deploy path must never pass --build.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/runtime-common.sh
source "${ROOT}/bin/lib/runtime-common.sh"

runtime_set_safe_path
cd "$ROOT"

if [[ ! -f .env ]]; then
  runtime_die "missing .env"
fi
runtime_load_dotenv .env

docker compose -f docker-compose.yaml -f docker-compose.build.yaml build "$@"
echo "build complete"
