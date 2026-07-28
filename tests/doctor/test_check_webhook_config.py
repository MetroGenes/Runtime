#!/usr/bin/env python3
"""Negative / positive cases for bin/check-webhook-config.py (IMPROVEMENT_PLAN P1)."""

from __future__ import annotations

import pathlib
import subprocess
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
CHECKER = ROOT / "bin" / "check-webhook-config.py"
FIXTURES = pathlib.Path(__file__).resolve().parent / "fixtures"


def run_checker(fixture: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(CHECKER), str(FIXTURES / fixture)],
        check=False,
        capture_output=True,
        text=True,
    )


class CheckWebhookConfigTests(unittest.TestCase):
    def test_good_config_passes(self) -> None:
        proc = run_checker("good.yaml")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("sources=container-resource,container-status", proc.stdout)

    def test_key_order_container_log_fails(self) -> None:
        proc = run_checker("key_order_container_log.yaml")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("container-log", proc.stderr)

    def test_comment_retain_payload_fails(self) -> None:
        proc = run_checker("comment_retain_payload.yaml")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("retain_payload", proc.stderr)


if __name__ == "__main__":
    unittest.main()
