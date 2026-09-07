"""Exercise the real deploy entry point with a fake Doctor and Docker CLI."""

import hashlib
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class DeployGateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="runtime-deploy-test-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / "bin/lib").mkdir(parents=True)
        (self.root / "mockbin").mkdir()
        shutil.copy(ROOT / "bin/runtime-deploy.sh", self.root / "bin/runtime-deploy.sh")
        common = (ROOT / "bin/lib/runtime-common.sh").read_text()
        # The fixture alone substitutes Docker; production keeps its fixed PATH.
        common += '\nruntime_set_safe_path() { export PATH=' + shlex.quote(str(self.root / "mockbin")) + ':"$PATH"; }\n'
        (self.root / "bin/lib/runtime-common.sh").write_text(common)
        (self.root / ".env").write_text(
            "WEBHOOK_IMAGE=example/webhook:1.0.0\n"
            "DOCKER_API_PROXY_IMAGE=local/proxy:test\n"
            "STATUS_MONITOR_IMAGE=local/monitor:test\n"
            "COMPOSE_PROFILES=\n"
        )
        self.model = b'{"services":{}}'
        (self.root / ".compose.json").write_bytes(self.model + b"\n")
        self.write_stamp_hash(self.model)
        (self.root / "bin/runtime-doctor.sh").write_text(
            '#!/usr/bin/env bash\nset -euo pipefail\n'
            'cat .expected-hash > .doctor.stamp\ndate +%s >> .doctor.stamp\n'
        )
        docker = self.root / "mockbin/docker"
        docker.write_text(
            '#!/usr/bin/env bash\nset -euo pipefail\n'
            'if [[ "$*" == "compose config --format json" ]]; then\n'
            '  cat .compose.json\n  exit 0\nfi\n'
            'printf "%s\\n" "$*" >> .docker-calls\n'
        )
        docker.chmod(0o755)

    def write_stamp_hash(self, model):
        # Doctor hashes the captured JSON, whose final newline is stripped by Bash.
        (self.root / ".expected-hash").write_text(hashlib.sha256(model).hexdigest() + "\n")

    def deploy(self):
        return subprocess.run(
            ["bash", str(self.root / "bin/runtime-deploy.sh")],
            cwd=self.root, env=os.environ.copy(), text=True, capture_output=True,
            timeout=10,
        )

    def test_compose_trailing_newline_matches_doctor_stamp(self):
        result = self.deploy()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = (self.root / ".docker-calls").read_text()
        self.assertIn("compose pull general-webhook", calls)
        self.assertIn("compose up -d --remove-orphans --wait", calls)

    def test_changed_compose_model_still_blocks_pull_and_up(self):
        self.write_stamp_hash(b'{"services":{"changed":{}}}')
        result = self.deploy()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("compose fingerprint mismatch", result.stderr)
        self.assertFalse((self.root / ".docker-calls").exists())


if __name__ == "__main__":
    unittest.main()
