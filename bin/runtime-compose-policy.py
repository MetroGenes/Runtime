#!/usr/bin/env python3
"""Validate the rendered Runtime Compose model using only the Python stdlib."""

from __future__ import annotations

import json
import posixpath
import sys
from typing import Any


PROXY = "docker-api-proxy"
REQUIRED_SERVICES = {"general-webhook", PROXY, "docker-status-monitor"}
EXPECTED_NETWORKS = {
    "general-webhook": {"monitor-internal", "runtime-egress"},
    PROXY: {"docker-observe"},
    "docker-status-monitor": {"monitor-internal", "docker-observe"},
}
DOCKER_SOCKET = "/var/run/docker.sock"
# Empty-dir bind for DockerRootDir fsprobe (IMPROVEMENT_PLAN P4 / §5 matrix).
FSPROBE_DOCKER_DATA = "/var/lib/docker/.runtime-fsprobe"


def normalize_path(value: str) -> str:
    if not value:
        return ""
    normalized = posixpath.normpath(value)
    return normalized if normalized != "." else ""


def volume_fields(volume: Any) -> tuple[str, str, bool]:
    if isinstance(volume, str):
        parts = volume.split(":")
        source = parts[0] if parts else ""
        target = parts[1] if len(parts) > 1 else ""
        read_only = "ro" in parts[2:]
        return source, target, read_only
    if isinstance(volume, dict):
        return (
            str(volume.get("source") or ""),
            str(volume.get("target") or ""),
            bool(volume.get("read_only")),
        )
    return "", "", False


def validate(data: dict[str, Any]) -> list[str]:
    services = data.get("services") or {}
    errors: list[str] = []

    missing = sorted(REQUIRED_SERVICES - set(services))
    if missing:
        errors.append("missing services: " + ", ".join(missing))
    # P6: vector is optional, enabled via COMPOSE_PROFILES
    allowed = REQUIRED_SERVICES | {"vector"}
    unexpected = sorted(set(services) - allowed)
    if unexpected:
        errors.append("unexpected services: " + ", ".join(unexpected))

    forbidden_shippers = [
        name
        for name in services
        if "fluent" in name.lower() or name.endswith("-log")
    ]
    if forbidden_shippers:
        errors.append("unsupported log shipper services: " + ", ".join(forbidden_shippers))

    for name, service in services.items():
        if service.get("build") is not None:
            errors.append(f"{name}: build key forbidden in production compose (use docker-compose.build.yaml)")
        if service.get("ports"):
            errors.append(f"{name}: host ports defined")
        if (service.get("network_mode") or "") == "host":
            errors.append(f"{name}: network_mode host forbidden")
        if (service.get("pid") or "") == "host":
            errors.append(f"{name}: pid host forbidden")
        if (service.get("ipc") or "") == "host":
            errors.append(f"{name}: ipc host forbidden")
        if service.get("privileged") is True:
            errors.append(f"{name}: privileged mode forbidden")
        if service.get("read_only") is not True:
            errors.append(f"{name}: read_only must be true")
        if "ALL" not in set(service.get("cap_drop") or []):
            errors.append(f"{name}: cap_drop ALL missing")
        if "no-new-privileges:true" not in set(service.get("security_opt") or []):
            errors.append(f"{name}: no-new-privileges missing")
        user = str(service.get("user") or "")
        if not user or user.split(":", 1)[0] == "0":
            errors.append(f"{name}: explicit non-root user required")
        actual_networks = set(service.get("networks") or {})
        if name in EXPECTED_NETWORKS and actual_networks != EXPECTED_NETWORKS[name]:
            errors.append(
                f"{name}: networks={sorted(actual_networks)} "
                f"want={sorted(EXPECTED_NETWORKS[name])}"
            )

    socket_mounts: list[str] = []
    for name, service in services.items():
        for volume in service.get("volumes") or []:
            source_raw, target_raw, read_only = volume_fields(volume)
            source = normalize_path(source_raw)
            target = normalize_path(target_raw)

            exact_socket = source == DOCKER_SOCKET and target == DOCKER_SOCKET
            socket_like = source.endswith("docker.sock") or target.endswith("docker.sock")
            if exact_socket:
                socket_mounts.append(name)
                if name != PROXY:
                    errors.append(f"{name}: only docker-api-proxy may mount docker.sock")
                if not read_only:
                    errors.append(f"{name}: docker.sock mount must be read_only")
            elif socket_like:
                errors.append(
                    f"{name}: docker.sock mount must be exact {DOCKER_SOCKET}:{DOCKER_SOCKET}:ro"
                )

            if source == "/":
                errors.append(f"{name}: host root bind forbidden")
            if (source == "/run" or source.startswith("/run/")) and not exact_socket:
                errors.append(f"{name}: host /run bind forbidden: {source_raw}")
            if (source == "/var/run" or source.startswith("/var/run/")) and not exact_socket:
                errors.append(f"{name}: host /var/run bind forbidden: {source_raw}")
            if source == "/var/log":
                errors.append(f"{name}: whole /var/log mount forbidden")
            if source == "/var/lib/docker" or source.startswith("/var/lib/docker/"):
                if source != FSPROBE_DOCKER_DATA:
                    errors.append(f"{name}: Docker data mount forbidden: {source_raw}")
                elif name != "docker-status-monitor":
                    errors.append(f"{name}: fsprobe docker-data mount only allowed on docker-status-monitor")
                elif not read_only:
                    errors.append(f"{name}: fsprobe docker-data mount must be read_only")
            if source == "/var/log" or source.startswith("/var/log/"):
                errors.append(f"{name}: host log mount forbidden: {source_raw}")

    if socket_mounts.count(PROXY) != 1:
        errors.append("docker-api-proxy must mount exactly one read-only docker.sock")

    networks = data.get("networks") or {}
    if not (networks.get("monitor-internal") or {}).get("external"):
        errors.append("monitor-internal must be external")
    if not (networks.get("docker-observe") or {}).get("internal"):
        errors.append("docker-observe must be internal")
    if (networks.get("runtime-egress") or {}).get("internal"):
        errors.append("runtime-egress must permit egress")
    return errors


def main() -> int:
    try:
        data = json.load(sys.stdin)
    except (json.JSONDecodeError, OSError) as exc:
        print(f"ERR:invalid compose JSON: {exc}", file=sys.stderr)
        return 1
    services = data.get("services") or {}
    print("services=" + ",".join(sorted(services)))
    errors = validate(data)
    if errors:
        for error in errors:
            print("ERR:" + error, file=sys.stderr)
        return 1
    print("policy=ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
