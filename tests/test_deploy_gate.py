"""Exercise the real deploy entry point with a fake Doctor and Docker CLI."""

import hashlib
import json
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
        (self.root / "local").mkdir()
        (self.root / "local/general-webhook.yaml").write_text("test-config\n")
        shutil.copy(ROOT / "bin/runtime-deploy.sh", self.root / "bin/runtime-deploy.sh")
        common = (ROOT / "bin/lib/runtime-common.sh").read_text()
        # The fixture alone substitutes Docker; production keeps its fixed PATH.
        common += '\nruntime_set_safe_path() { export PATH=' + shlex.quote(str(self.root / "mockbin")) + ':"$PATH"; }\n'
        (self.root / "bin/lib/runtime-common.sh").write_text(common)
        # Pin every image override: adapter images may be present in the runner
        # environment (e.g. CI) and would otherwise change the pull command.
        (self.root / ".env").write_text(
            "WEBHOOK_IMAGE=example/webhook:1.0.0\n"
            "DOCKER_API_PROXY_IMAGE=local/proxy:test\n"
            "STATUS_MONITOR_IMAGE=local/monitor:test\n"
            "VECTOR_IMAGE=\n"
            "FLUENT_BIT_IMAGE=\n"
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
            "  python3 - <<'PY'\n"
            'import json, os\n'
            'model = json.load(open(".compose.json"))\n'
            'model["local_config_sha256"] = os.environ["RUNTIME_WEBHOOK_CONFIG_SHA256"]\n'
            'print(json.dumps(model, separators=(",", ":")))\n'
            'PY\n  exit 0\nfi\n'
            'printf "%s\\n" "$*" >> .docker-calls\n'
            'if [[ "$*" == compose\\ pull* && -f .mutate-config-during-pull ]]; then\n'
            '  printf "changed-during-pull\\n" >> local/general-webhook.yaml\nfi\n'
        )
        docker.chmod(0o755)

    def write_stamp_hash(self, model):
        # Doctor hashes the captured JSON, whose final newline is stripped by Bash.
        rendered = json.loads(model)
        rendered["local_config_sha256"] = hashlib.sha256(
            (self.root / "local/general-webhook.yaml").read_bytes()
        ).hexdigest()
        serialized = json.dumps(rendered, separators=(",", ":")).encode()
        (self.root / ".expected-hash").write_text(hashlib.sha256(serialized).hexdigest() + "\n")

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

    def test_local_config_change_after_doctor_blocks_pull_and_up(self):
        with (self.root / "bin/runtime-doctor.sh").open("a") as stream:
            stream.write('printf "changed-after-check\\n" >> local/general-webhook.yaml\n')
        result = self.deploy()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("compose fingerprint mismatch", result.stderr)
        self.assertFalse((self.root / ".docker-calls").exists())

    def test_local_config_change_during_pull_blocks_up(self):
        (self.root / ".mutate-config-during-pull").touch()
        result = self.deploy()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("compose fingerprint mismatch", result.stderr)
        calls = (self.root / ".docker-calls").read_text()
        self.assertIn("compose pull general-webhook", calls)
        self.assertNotIn("compose up", calls)
        self.assertNotIn("rm --stop", calls)

    def test_removes_only_inactive_adapters_before_up(self):
        for profile, removed in (("", "vector fluent-bit"),
                                 ("log-vector", "fluent-bit"),
                                 ("log-fluent-bit", "vector")):
            with self.subTest(profile=profile):
                for directory, names in (("vector", ("vector.yaml",)),
                                         ("fluent-bit", ("fluent-bit.conf", "normalize.lua"))):
                    (self.root / "local" / directory).mkdir(exist_ok=True)
                    for name in names:
                        (self.root / "local" / directory / name).write_text("fixture\n")
                with (self.root / ".env").open("a") as stream:
                    stream.write(f"COMPOSE_PROFILES={profile}\n")
                calls_file = self.root / ".docker-calls"
                calls_file.unlink(missing_ok=True)
                result = self.deploy()
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                calls = calls_file.read_text().splitlines()
                cleanup = f"compose --profile log-vector --profile log-fluent-bit rm --stop --force {removed}"
                self.assertIn(cleanup, calls)
                up = next(call for call in calls if call.startswith("compose up "))
                self.assertLess(calls.index("compose pull general-webhook"), calls.index(cleanup))
                self.assertLess(calls.index(cleanup), calls.index(up))

    def test_invalid_wait_timeout_blocks_adapter_cleanup(self):
        with (self.root / ".env").open("a") as stream:
            stream.write("RUNTIME_WAIT_TIMEOUT=0\n")
        result = self.deploy()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("RUNTIME_WAIT_TIMEOUT must be a positive integer", result.stderr)
        self.assertFalse((self.root / ".docker-calls").exists())


if __name__ == "__main__":
    unittest.main()
