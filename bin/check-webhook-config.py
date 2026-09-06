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

# Core always requires resource/status; one selected log adapter adds container-log.
CORE_SOURCES = frozenset({"container-resource", "container-status"})
OPTIONAL_SOURCES = frozenset({"container-log"})
ALLOWED_SOURCES = CORE_SOURCES | OPTIONAL_SOURCES


def die(msg: str) -> None:
    print(msg, file=sys.stderr)
    raise SystemExit(1)


def check(
    doc: dict[str, Any], *, require_log: bool = False, core_only: bool = False
) -> str:
    sources = doc.get("sources") or []
    if not isinstance(sources, list):
        die("sources must be a list")

    names: list[Any] = []
    for src in sources:
        if not isinstance(src, dict):
            die("each source must be a mapping")

        if "type" in src:
            die(f"{src.get('name', '<unnamed>')}: unexpected source-level type")

        names.append(src.get("name"))

    if None in names or len(names) != len(set(names)):
        die(f"sources={names}: contains duplicates or None")

    names_set = set(names)
    if not CORE_SOURCES.issubset(names_set):
        die(f"sources={names}: missing required core sources {CORE_SOURCES}")
    if not names_set.issubset(ALLOWED_SOURCES):
        die(f"sources={names}: contains disallowed sources (allowed={ALLOWED_SOURCES})")
    if require_log and names_set != ALLOWED_SOURCES:
        die(
            "log profile requires exactly core + container-log sources "
            f"(got={sorted(str(n) for n in names)})"
        )
    if core_only and names_set != CORE_SOURCES:
        die(
            "core-only profile must not define container-log "
            f"(got={sorted(str(n) for n in names)})"
        )

    store = doc.get("store") or {}
    if not isinstance(store, dict) or store.get("retain_payload") is not False:
        die("retain_payload 必须为布尔 false")

    admin = doc.get("admin") or {}
    if not isinstance(admin, dict) or "ADMIN_TOKEN" not in str(admin.get("token") or ""):
        die("missing hardened config: admin token")

    telegram_ref_ok = False
    event_ref_ok = False

    expected_tokens = {
        "container-resource": "RESOURCE_WEBHOOK_TOKEN",
        "container-status": "STATUS_WEBHOOK_TOKEN",
        "container-log": "LOG_WEBHOOK_TOKEN",
    }
    required_extract = {
        "category",
        "severity",
        "service",
        "container",
        "message",
        "observed_at",
        "dedupe_key",
    }

    for src in sources:
        assert isinstance(src, dict)
        name = str(src.get("name"))
        auth = src.get("auth")
        if not isinstance(auth, dict):
            die(f"{name}: auth must be a mapping")
        if auth.get("type") != "token" or auth.get("header") != "X-Webhook-Token":
            die(f"{name}: auth must use X-Webhook-Token token auth")
        expected_secret = "${" + expected_tokens[name] + "}"
        if auth.get("secret") != expected_secret:
            die(f"{name}: auth secret must be {expected_secret}")
        extract = src.get("extract")
        if not isinstance(extract, dict) or not required_extract.issubset(extract):
            die(f"{name}: extract must contain {sorted(required_extract)}")

        actions = src.get("actions")
        if not isinstance(actions, list) or not actions:
            die(f"{name}: at least one action is required")
        for action in actions:
            if not isinstance(action, dict):
                die("each action must be a mapping")
            if action.get("type") != "http":
                die(f"{name}: only HTTP actions are allowed")
            ua = action.get("url_allowlist") or []
            if not isinstance(ua, list) or not ua:
                die("url_allowlist 必须非空且仅 Telegram")
            for entry in ua:
                if entry != "api.telegram.org":
                    die("url_allowlist 必须非空且仅 Telegram")
            url = str(action.get("url") or "")
            body = str(action.get("body") or "")
            if url != "https://api.telegram.org/bot${secret:TG_BOT_TOKEN}/sendMessage":
                die(f"{name}: HTTP action must target Telegram sendMessage")
            if "${secret:TG_BOT_TOKEN}" in url or "${secret:TG_BOT_TOKEN}" in body:
                telegram_ref_ok = True
            if "${event:category}" in body:
                event_ref_ok = True

    if not telegram_ref_ok:
        die("missing hardened config: durable Telegram secret reference")
    if not event_ref_ok:
        die("missing hardened config: explicit event reference")

    # Filtering is adapter-owned. If a host adds Webhook log_policy as a second
    # layer, keep it in strict allowlist mode.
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
    if len(argv) < 2 or len(argv) > 3:
        print(
            f"usage: {argv[0]} [--require-log|--core-only] <config.yaml>",
            file=sys.stderr,
        )
        return 2
    mode = ""
    if len(argv) == 3:
        mode, path = argv[1], argv[2]
        if mode not in {"--require-log", "--core-only"}:
            print(f"unknown option: {mode}", file=sys.stderr)
            return 2
    else:
        path = argv[1]
    try:
        with open(path, encoding="utf-8") as fh:
            doc = yaml.safe_load(fh) or {}
    except (OSError, yaml.YAMLError) as exc:
        print(f"cannot parse {path}: {exc}", file=sys.stderr)
        return 1
    if not isinstance(doc, dict):
        die("config root must be a mapping")
    print(check(doc, require_log=mode == "--require-log", core_only=mode == "--core-only"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
