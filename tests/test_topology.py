#!/usr/bin/env python3
"""Validate topology.yaml shape used by live checks."""

from __future__ import annotations

import pathlib
import unittest

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[1]
TOPOLOGY = ROOT / "topology.yaml"


class TopologyTests(unittest.TestCase):
    def test_required_networks_and_socket_allowlist(self) -> None:
        doc = yaml.safe_load(TOPOLOGY.read_text(encoding="utf-8"))
        self.assertIn("networks", doc)
        for name in ("monitor-internal", "docker-observe", "runtime-egress"):
            net = doc["networks"][name]
            self.assertIn("internal", net)
            self.assertIsInstance(net["members"], list)
            self.assertTrue(net["members"])
        self.assertEqual(doc["networks"]["monitor-internal"]["internal"], True)
        self.assertEqual(doc["networks"]["docker-observe"]["internal"], True)
        self.assertEqual(doc["networks"]["runtime-egress"]["internal"], False)
        self.assertEqual(doc["socket_allowlist"], ["runtime-docker-api-proxy"])
        self.assertIn("runtime-docker-api-proxy", doc["networks"]["docker-observe"]["members"])


if __name__ == "__main__":
    unittest.main()
