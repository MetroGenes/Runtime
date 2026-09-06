#!/usr/bin/env python3
"""Negative and positive cases for bin/check-webhook-config.py."""

from __future__ import annotations

import pathlib
import subprocess
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
CHECKER = ROOT / "bin" / "check-webhook-config.py"
FIXTURES = pathlib.Path(__file__).resolve().parent / "fixtures"
CORE_TEMPLATE = ROOT / "local.example" / "general-webhook.yaml"
LOG_TEMPLATE = ROOT / "local.example" / "general-webhook.with-log.yaml"


def run_config(path: pathlib.Path, *options: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(CHECKER), *options, str(path)],
        check=False,
        capture_output=True,
        text=True,
    )


def run_checker(fixture: str, *options: str) -> subprocess.CompletedProcess[str]:
    return run_config(FIXTURES / fixture, *options)


class CheckWebhookConfigTests(unittest.TestCase):
    def test_good_config_passes(self) -> None:
        proc = run_checker("good.yaml")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("sources=container-resource,container-status", proc.stdout)

    def test_source_level_type_fails(self) -> None:
        proc = run_checker("key_order_container_log.yaml")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("container-log", proc.stderr)

    def test_comment_retain_payload_fails(self) -> None:
        proc = run_checker("comment_retain_payload.yaml")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("retain_payload", proc.stderr)

    def test_core_only_rejects_log_source(self) -> None:
        proc = run_config(LOG_TEMPLATE, "--core-only")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("core-only", proc.stderr)

    def test_core_only_accepts_core_template(self) -> None:
        proc = run_config(CORE_TEMPLATE, "--core-only")
        self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_require_log_requires_log_source(self) -> None:
        proc = run_checker("good.yaml", "--require-log")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("log profile", proc.stderr)

    def test_require_log_accepts_log_template(self) -> None:
        proc = run_config(LOG_TEMPLATE, "--require-log")
        self.assertEqual(proc.returncode, 0, proc.stderr)


if __name__ == "__main__":
    unittest.main()
