#!/usr/bin/env bash
# Fast, idempotent first-boot installer for a fresh Runtime host.
#
# It deliberately does not invent secrets: when .env is absent it creates a
# mode-0600 copy of .env.example (or an operator-supplied env file) and stops
# so the operator can fill Telegram/source credentials. Once .env is ready,
# the complete path is bootstrap -> doctor -> optional local build -> deploy.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/runtime-common.sh
source "${ROOT}/bin/lib/runtime-common.sh"

runtime_set_safe_path
cd "$ROOT"

env_file=""
force_build=0
no_build=0
for arg in "$@"; do
  case "$arg" in
    --env-file=*)
      env_file="${arg#*=}"
      [[ -n "$env_file" ]] || runtime_die "--env-file must not be empty"
      ;;
    --env-file)
      echo "ERROR: --env-file requires an argument (use --env-file=/path)" >&2
      exit 2
      ;;
    --build) force_build=1 ;;
    --no-build) no_build=1 ;;
    -h|--help)
      cat <<'USAGE'
usage: ./bin/runtime-install.sh [--env-file=/path] [--build|--no-build] (run as root)

The env file is copied once and never overwritten. If no .env exists and no
env file is supplied, .env.example is copied and the command exits so secrets
can be filled safely. External images are pulled by runtime-deploy.sh;
--build is only needed for deliberate local/* image overrides.
USAGE
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

if [[ "$force_build" -eq 1 && "$no_build" -eq 1 ]]; then
  runtime_die "--build and --no-build are mutually exclusive"
fi
runtime_require_root "runtime-install"
[[ ! -L .env ]] || runtime_die ".env must not be a symlink"

if [[ -n "$env_file" ]]; then
  [[ -f "$env_file" ]] || runtime_die "env file does not exist: $env_file"
  [[ ! -L "$env_file" ]] || runtime_die "env file must not be a symlink: $env_file"
  if [[ -e .env || -L .env ]]; then
    runtime_die ".env already exists; refusing to overwrite it (edit it or move it explicitly)"
  fi
  install -m 600 "$env_file" .env
  echo "created .env from $env_file (mode 0600)"
elif [[ ! -e .env ]]; then
  [[ ! -L .env ]] || runtime_die ".env must not be a symlink"
  install -m 600 .env.example .env
  echo "created .env from .env.example (mode 0600)"
  echo "Fill HOST_LABEL, Telegram credentials, and source tokens, then rerun this command."
  exit 2
fi

[[ -f .env && ! -L .env ]] || runtime_die ".env must be a regular file"
runtime_load_dotenv .env

echo "==> bootstrap"
bash "${ROOT}/bin/runtime-bootstrap.sh"

echo "==> doctor"
bash "${ROOT}/bin/runtime-doctor.sh"

needs_build=0
for image in "${DOCKER_API_PROXY_IMAGE:-}" "${STATUS_MONITOR_IMAGE:-}"; do
  [[ "$image" == local/* ]] && needs_build=1
done
if [[ "$force_build" -eq 1 ]]; then
  needs_build=1
fi
if [[ "$needs_build" -eq 1 ]]; then
  if [[ "$no_build" -eq 1 ]]; then
    echo "WARN: local/* image override detected but --no-build was requested" >&2
  else
    echo "==> build Runtime-owned local images"
    bash "${ROOT}/bin/runtime-build.sh" --pull
  fi
fi

echo "==> deploy"
bash "${ROOT}/bin/runtime-deploy.sh"
echo "Runtime installation complete. Add App labels and deploy App Compose files next."
