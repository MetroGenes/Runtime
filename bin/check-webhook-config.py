#!/usr/bin/env python3
"""Validate Runtime local/general-webhook.yaml against the fixed source set.

Uses real YAML parsing (not regex) so key order cannot hide sources.
Schema paths match components/general-webhook (store.retain_payload,
per-action url_allowlist).
"""

from __future__ import annotations

import sys
from typing import Any

try:
    import yaml
except ImportError:
    print("python3-yaml required (apt install python3-yaml)", file=sys.stderr)
    sys.exit(2)

# Allowed source names evolve with the release.
# Core sources (always required): container-resource, container-status
# Phase 6 sources (optional): container-log (requires log_policy support in general-webhook)
CORE_SOURCES = frozenset({"container-resource", "container-status"})
OPTIONAL_SOURCES = frozenset({"container-log"})
ALLOWED_SOURCES = CORE_SOURCES | OPTIONAL_SOURCES


def die(msg: str) -> None:
    print(msg, file=sys.stderr)
    raise SystemExit(1)


def check(doc: dict[str, Any]) -> str:
    sources = doc.get("sources") or []
    if not isinstance(sources, list):
        die("sources must be a list")

    names: list[Any] = []
    for src in sources:
        if not isinstance(src, dict):
            die("each source must be a mapping")
        names.append(src.get("name"))

    if None in names or len(names) != len(set(names)):
        die(f"sources={names}: contains duplicates or None")

    names_set = set(names)
    if not CORE_SOURCES.issubset(names_set):
        die(f"sources={names}: missing required core sources {CORE_SOURCES}")
    if not names_set.issubset(ALLOWED_SOURCES):
        die(f"sources={names}: contains disallowed sources (allowed={ALLOWED_SOURCES})")

    store = doc.get("store") or {}
    if not isinstance(store, dict) or store.get("retain_payload") is not False:
        die("retain_payload 必须为布尔 false")

    admin = doc.get("admin") or {}
    if not isinstance(admin, dict) or "ADMIN_TOKEN" not in str(admin.get("token") or ""):
        die("missing hardened config: admin token")

    telegram_ref_ok = False
    event_ref_ok = False

    for src in sources:
        assert isinstance(src, dict)
        for action in src.get("actions") or []:
            if not isinstance(action, dict):
                die("each action must be a mapping")
            if action.get("type") != "http":
                continue
            ua = action.get("url_allowlist") or []
            if not isinstance(ua, list) or not ua:
                die("url_allowlist 必须非空且仅 Telegram")
            for entry in ua:
                if not isinstance(entry, str) or "api.telegram.org" not in entry:
                    die("url_allowlist 必须非空且仅 Telegram")
            url = str(action.get("url") or "")
            body = str(action.get("body") or "")
            if "${secret:TG_BOT_TOKEN}" in url or "${secret:TG_BOT_TOKEN}" in body:
                telegram_ref_ok = True
            if "${event:category}" in body:
                event_ref_ok = True

    if not telegram_ref_ok:
        die("missing hardened config: durable Telegram secret reference")
    if not event_ref_ok:
        die("missing hardened config: explicit event reference")

    # P3 / P6 linkage: container-log filtering can be done in Vector config
    # (via include_labels) or in general-webhook (via log_policy.mode=allowlist).
    # If log_policy is present, validate it; otherwise assume Vector-side filtering.
    for src in sources:
        if not isinstance(src, dict) or src.get("name") != "container-log":
            continue
        lp = src.get("log_policy") or doc.get("log_policy")
        if lp is not None:
            if not isinstance(lp, dict) or lp.get("mode") != "allowlist":
                die("container-log log_policy 存在但 mode 不是 allowlist")
            if "services" not in lp:
                die("container-log log_policy 存在但 services 未定义")

    return "sources=" + ",".join(sorted(str(n) for n in names))


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print(f"usage: {argv[0]} <config.yaml>", file=sys.stderr)
        return 2
    path = argv[1]
    try:
        with open(path, encoding="utf-8") as fh:
            doc = yaml.safe_load(fh) or {}
    except (OSError, yaml.YAMLError) as exc:
        print(f"cannot parse {path}: {exc}", file=sys.stderr)
        return 1
    if not isinstance(doc, dict):
        die("config root must be a mapping")
    print(check(doc))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
