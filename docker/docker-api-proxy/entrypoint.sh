#!/bin/sh
set -eu
echo "runtime-docker-api-proxy: P1 skeleton only; observe-API allowlist lands in P3." >&2
echo "Refusing to start an unrestricted Docker socket proxy." >&2
exit 1
