#!/usr/bin/env python3
"""Validate the rendered Runtime Compose model using only the Python stdlib."""

from __future__ import annotations

import json
import posixpath
import re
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
ADAPTER_LIMITS = {
    "vector": {"cpus": 0.10, "mem_limit": 128 * 1024 * 1024, "pids_limit": 64},
    "fluent-bit": {"cpus": 0.05, "mem_limit": 64 * 1024 * 1024, "pids_limit": 32},
}
ADAPTER_VOLUME_TARGETS = {
    "vector": {
        "/var/lib/vector": False,
        "/var/log/runtime-inputs": True,
        "/etc/vector/vector.yaml": True,
    },
    "fluent-bit": {
        "/var/lib/fluent-bit": False,
        "/var/log/runtime-inputs": True,
        "/fluent-bit/etc/fluent-bit.conf": True,
        "/fluent-bit/etc/normalize.lua": True,
    },
}


def parse_memory(value: Any) -> int | None:
    if isinstance(value, (int, float)):
        return int(value)
    match = re.fullmatch(
        r"([0-9]+(?:[.][0-9]+)?)([kmgt]?)(?:i?b)?", str(value).strip().lower()
    )
    if not match:
        return None
    scale = {"": 1, "k": 1024, "m": 1024**2, "g": 1024**3, "t": 1024**4}[
        match.group(2)
    ]
    return int(float(match.group(1)) * scale)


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
    # Log adapters are optional, profile-gated services.  They are external
    # images and must remain on the internal event plane only.
    allowed = REQUIRED_SERVICES | {"vector", "fluent-bit"}
    unexpected = sorted(set(services) - allowed)
    if unexpected:
        errors.append("unexpected services: " + ", ".join(unexpected))

    optional_networks = {
        "vector": {"monitor-internal"},
        "fluent-bit": {"monitor-internal"},
    }
    optional_profiles = {
        "vector": "log-vector",
        "fluent-bit": "log-fluent-bit",
    }

    for name, service in services.items():
        image = str(service.get("image") or "")
        image_tail = image.rsplit("/", 1)[-1]
        if not image:
            errors.append(f"{name}: image is required")
        if image.endswith(":latest") or (
            image and "@" not in image and ":" not in image_tail
        ):
            errors.append(f"{name}: latest or implicit latest image is forbidden")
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
        if name in optional_networks:
            if not image:
                errors.append(f"{name}: external image is required")
            if actual_networks != optional_networks[name]:
                errors.append(
                    f"{name}: networks={sorted(actual_networks)} "
                    f"want={sorted(optional_networks[name])}"
                )
            profiles = service.get("profiles") or []
            if profiles != [optional_profiles[name]]:
                errors.append(
                    f"{name}: profiles={profiles!r} want={[optional_profiles[name]]!r}"
                )
            limits = ADAPTER_LIMITS[name]
            try:
                cpus = float(service.get("cpus"))
            except (TypeError, ValueError):
                cpus = None
            if cpus is None or cpus <= 0 or cpus > limits["cpus"]:
                errors.append(f"{name}: cpus must be > 0 and <= {limits['cpus']}")
            memory = parse_memory(service.get("mem_limit"))
            if memory is None or memory <= 0 or memory > limits["mem_limit"]:
                errors.append(f"{name}: mem_limit exceeds ADR maximum or is invalid")
            try:
                pids = int(service.get("pids_limit"))
            except (TypeError, ValueError):
                pids = None
            if pids is None or pids <= 0 or pids > limits["pids_limit"]:
                errors.append(
                    f"{name}: pids_limit must be > 0 and <= {limits['pids_limit']}"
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
            if source == "/var/log":
                errors.append(f"{name}: whole /var/log mount forbidden: {source_raw}")
            elif source.startswith("/var/log/"):
                # A host log directory is allowed only as the single, read-only
                # input mount of an optional adapter.  Core services and the
                # adapter state/config mounts must not expose host logs.
                if name not in optional_networks or target != "/var/log/runtime-inputs":
                    errors.append(f"{name}: host log mount forbidden: {source_raw}")
                elif not read_only:
                    errors.append(f"{name}: log input mount must be read_only")

            if name in optional_networks:
                allowed_targets = ADAPTER_VOLUME_TARGETS[name]
                if target not in allowed_targets:
                    errors.append(f"{name}: unexpected volume target: {target_raw}")
                elif not source.startswith("/"):
                    errors.append(f"{name}: volume source must be an absolute host path: {source_raw}")
                elif read_only != allowed_targets[target]:
                    access = "read_only" if allowed_targets[target] else "writable"
                    errors.append(f"{name}: {target} mount must be {access}")

    for name in ("vector", "fluent-bit"):
        if name not in services:
            continue
        # At most one adapter should be rendered by doctor, but the policy also
        # accepts a model containing both so profile-specific Compose checks can
        # report the mutual-exclusion error in the host doctor rather than
        # weakening the per-service security checks.
        service = services[name]
        if service.get("ports"):
            errors.append(f"{name}: host ports defined")
        targets = [normalize_path(volume_fields(v)[1]) for v in service.get("volumes") or []]
        for target in ADAPTER_VOLUME_TARGETS[name]:
            if targets.count(target) != 1:
                errors.append(f"{name}: exactly one {target} mount required")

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
