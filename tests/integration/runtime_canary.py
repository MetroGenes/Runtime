#!/usr/bin/env python3
"""Isolated Docker release canary. No production config or credentials are read.

Build the two Runtime images first and set PROXY_IMAGE / MONITOR_IMAGE if their
tags differ from local/runtime-*:audit-1.0.0. Requires Docker and python3-yaml.
The only outbound action destination is a receiver on this test's own bridge.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
import uuid

import yaml


ROOT = Path(__file__).resolve().parents[2]
WEBHOOK = "ghcr.io/metrogenes/general_webhook@sha256:46c63624501c190760ed82f04b1f2a84e2e6bd014467106b45101e587d40db17"
VECTOR = "timberio/vector@sha256:ca248fb6b6839d8a02b487a3abe3f612c8f97fe164b7a7ccbf8f795eda0d935d"
FLUENT = "fluent/fluent-bit@sha256:d6dec000c4929a439562525728c708f6e99800d7ddc82efd6aa4f45f3a20b562"
PROXY = os.environ.get("PROXY_IMAGE", "local/runtime-docker-api-proxy:audit-1.0.0")
MONITOR = os.environ.get("MONITOR_IMAGE", "local/runtime-docker-status-monitor:audit-1.0.0")
TOKEN = "audit-only-docker-token-0123456789abcdef"
MONITOR_LABEL = "io.metrogenes.runtime.audit-monitor"
ENV = {
    "HOST_LABEL": "release-canary",
    "TG_CHAT_ID": "-100123456789",
    "TG_TOPIC_ID": "361",
    "TG_BOT_TOKEN": "123456789:CANARY_NOT_A_REAL_TOKEN",
    "ADMIN_TOKEN": "canary-admin-token-0123456789",
    "RESOURCE_WEBHOOK_TOKEN": "canary-resource-token-0123456789",
    "STATUS_WEBHOOK_TOKEN": "canary-status-token-0123456789",
    "LOG_WEBHOOK_TOKEN": "canary-log-token-0123456789",
    "DOCKER_API_TOKEN": TOKEN,
}
HTTP = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def docker(*args: str, check: bool = True) -> str:
    result = subprocess.run(["docker", *args], text=True, capture_output=True, timeout=180)
    if check and result.returncode:
        raise RuntimeError(f"docker {args[0]} failed: {(result.stdout + result.stderr).strip()}")
    return (result.stdout + (result.stderr if args[0] == "logs" else "")).strip()


def wait_for(label, condition, timeout=90):
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        try:
            if condition():
                print("PASS:", label, flush=True)
                return
        except (OSError, urllib.error.URLError, ValueError) as exc:
            last = exc
        time.sleep(1)
    raise AssertionError(f"timed out: {label}; last error={last}")


class Canary:
    def __init__(self):
        self.name = "runtime-audit-" + uuid.uuid4().hex[:10]
        self.directory = Path(tempfile.mkdtemp(prefix=self.name + "-"))
        self.containers = []
        self.networks = []
        self.received_dir = self.state_dir("received")

    @property
    def received(self):
        return [json.loads(path.read_text()) for path in sorted(self.received_dir.glob("*.json"))]

    def network(self, suffix, internal=True):
        name = self.name + "-" + suffix
        docker("network", "create", *(["--internal"] if internal else []), name)
        self.networks.append(name)
        return name

    def run(self, suffix, image, options=(), command=()):
        name = self.name + "-" + suffix
        self.containers.append(name)
        docker("run", "-d", "--name", name, "--read-only", "--cap-drop", "ALL",
               "--security-opt", "no-new-privileges:true", "--pids-limit", "64",
               "--tmpfs", "/tmp:rw,noexec,nosuid,nodev,size=16m", *options, image, *command)
        return name

    def ip(self, name, network):
        return json.loads(docker("inspect", name))[0]["NetworkSettings"]["Networks"][network]["IPAddress"]

    def request(self, container, network, path, token=None, method="GET"):
        port = 2375 if container.endswith("-proxy") else 8080
        request = urllib.request.Request(f"http://{self.ip(container, network)}:{port}{path}", method=method)
        if token:
            request.add_header("Authorization", "Bearer " + token)
        try:
            with HTTP.open(request, timeout=5) as response:
                return response.status, response.read()
        except urllib.error.HTTPError as exc:
            return exc.code, exc.read()

    def state_dir(self, name):
        path = self.directory / name
        path.mkdir()
        # Disposable test state only; production ownership is checked by Doctor.
        path.chmod(0o777)
        return path

    def setup(self):
        self.events = self.network("events")
        self.observe = self.network("observe")
        receiver_binary = self.directory / "receiver"
        subprocess.run(["go", "build", "-trimpath", "-o", str(receiver_binary),
                        str(ROOT / "tests/integration/receiver.go")],
                       env={**os.environ, "CGO_ENABLED": "0"}, check=True, timeout=180)
        self.run("receiver", PROXY, ["--network", self.events, "--network-alias", "receiver",
                 "--user", "10002:10002", "--entrypoint", "/receiver",
                 "-v", f"{receiver_binary}:/receiver:ro", "-v", f"{self.received_dir}:/data"])
        self.webhook_env = [item for key, value in ENV.items() for item in ("-e", f"{key}={value}")]
        for template in ("general-webhook.yaml", "general-webhook.with-log.yaml"):
            docker("run", "--rm", "--network", "none", "--entrypoint", "/app/webhook",
                   "-v", f"{ROOT / 'local.example' / template}:/cfg.yaml:ro",
                   *self.webhook_env, WEBHOOK, "-check-config", "-config", "/cfg.yaml")
        print("PASS: both production Webhook templates validate in pinned upstream image", flush=True)
        config = yaml.safe_load((ROOT / "local.example/general-webhook.with-log.yaml").read_text())
        for source in config["sources"]:
            for action in source["actions"]:
                action.update(url="http://receiver:8080/capture", url_allowlist=["receiver:8080"], allow_private=True)
        config_file = self.directory / "webhook.yaml"
        config_file.write_text(yaml.safe_dump(config, allow_unicode=True))
        self.webhook = self.run("webhook", WEBHOOK, [
            "--network", self.events, "--network-alias", "general-webhook",
            "--user", "10001:10001",
            "--memory", "256m", "--memory-swap", "256m",
            "-v", f"{self.state_dir('webhook')}:/app/data",
            "-v", f"{config_file}:/app/configs/webhooks.yaml:ro", *self.webhook_env,
        ])
        wait_for("Webhook ready", lambda: self.request(self.webhook, self.events, "/readyz")[0] == 200)
        self.proxy = self.run("proxy", PROXY, [
            "--network", self.observe, "--network-alias", "docker-api-proxy",
            "--user", "65534:65534", "--group-add", str(os.stat("/var/run/docker.sock").st_gid),
            "--memory", "64m", "--memory-swap", "64m", "-e", "DOCKER_API_TOKEN=" + TOKEN,
            "-e", "MONITOR_LABEL=" + MONITOR_LABEL,
            "-v", "/var/run/docker.sock:/var/run/docker.sock:ro",
        ])
        wait_for("Proxy ready", lambda: self.request(self.proxy, self.observe, "/_ping", TOKEN)[0] == 200)

    def proxy_canary(self):
        for method, path, token, status in [
            ("GET", "/_ping", None, 401), ("GET", "/_ping", "wrong", 401),
            ("GET", "/containers/json?all=1", TOKEN, 200),
            ("POST", "/containers/create", TOKEN, 403),
            ("GET", "/images/json", TOKEN, 403),
            ("GET", f"/containers/{self.webhook}/json", TOKEN, 403),
            ("GET", f"/containers/{self.webhook}/stats?stream=0", TOKEN, 403),
            ("GET", "/containers/anything/stats?stream=1", TOKEN, 403),
        ]:
            actual, _ = self.request(self.proxy, self.observe, path, token, method)
            assert actual == status, (method, path, actual, status)
        info = json.loads(self.request(self.proxy, self.observe, "/info", TOKEN)[1])
        assert not {"Name", "DockerRootDir", "RegistryConfig"} & info.keys()
        print("PASS: live proxy authentication, allowlist, opt-in and info projection", flush=True)

        fixture = self.run("fixture", PROXY, [
            "--network", "none", "--entrypoint", "sleep", "--user", "65534:65534",
            "--label", MONITOR_LABEL + "=true",
            "--label", "io.metrogenes.runtime.service=canary-app",
            "--label", "private=must-not-leak", "-e", "PRIVATE=must-not-leak",
        ], ["600"])
        for path in (f"/containers/{fixture}/json", f"/containers/{fixture}/stats?stream=0", "/containers/json?all=1"):
            status, body = self.request(self.proxy, self.observe, path, TOKEN)
            assert status == 200, (path, status)
            assert b"must-not-leak" not in body and b'"Env"' not in body and b'"Mounts"' not in body

        self.monitor = self.run("monitor", MONITOR, [
            "--network", self.events, "--user", "10002:10002",
            "--memory", "128m", "--memory-swap", "128m",
            "-v", f"{self.state_dir('monitor')}:/var/lib/runtime-status",
            "-v", "/proc/stat:/host/proc/stat:ro", "-v", "/proc/meminfo:/host/proc/meminfo:ro",
            "-v", "/proc/loadavg:/host/proc/loadavg:ro",
            "-v", f"{self.directory}:/host/runtime-data:ro",
            "-e", "CHECK_INTERVAL=5", "-e", "HOST_PROC=/host/proc",
            "-e", "MONITOR_LABEL=" + MONITOR_LABEL,
            "-e", "HOST_DATA_PATH=/host/runtime-data", "-e", "DISK_PROBE_PATHS=",
            "-e", "DOCKER_API=http://docker-api-proxy:2375",
            "-e", "RESOURCE_WEBHOOK_URL=http://general-webhook:8080/webhook/container-resource",
            "-e", "STATUS_WEBHOOK_URL=http://general-webhook:8080/webhook/container-status",
            *self.webhook_env,
        ])
        docker("network", "connect", self.observe, self.monitor)
        wait_for("Monitor healthy with an idle event stream", lambda: subprocess.run(
            ["docker", "exec", self.monitor, "wget", "-q", "--spider", "http://127.0.0.1:8081/healthz"],
            capture_output=True, timeout=10).returncode == 0)
        docker("stop", "-t", "1", fixture)
        docker("rm", fixture)
        wait_for("destroy event delivered through proxy, monitor and durable Webhook", lambda: any(
            "canary-app" in row.get("text", "") and "destroy" in row["text"] for row in self.received))

    def adapter_canary(self, adapter):
        inputs = self.state_dir(adapter + "-inputs")
        for service in ("canary", "burst", "outage", "runtime-vector", "unicode", "json"):
            (inputs / service).mkdir()
            (inputs / service / "check.log").touch()
        options = ["--network", self.events, "--user", "10002:10002",
                   "-e", "LOG_WEBHOOK_TOKEN=" + ENV["LOG_WEBHOOK_TOKEN"],
                   "-v", f"{inputs}:/var/log/runtime-inputs:ro"]
        # Exercise literal Compose settings too: VECTOR_CONFIG_DIR plus --config
        # once made the real deployment load its config twice, while this canary
        # passed. Secret references still use the isolated fixture values above.
        service = yaml.safe_load((ROOT / "docker-compose.yaml").read_text())["services"][adapter]
        for key, value in service.get("environment", {}).items():
            if "${" not in str(value):
                options += ["-e", f"{key}={value}"]
        if adapter == "vector":
            options += ["--memory", "128m", "--memory-swap", "128m", "--cpus", "0.10",
                        "-v", f"{self.state_dir(adapter)}:/var/lib/vector",
                        "-v", f"{ROOT / 'local.example/vector.yaml'}:/etc/vector/vector.yaml:ro"]
            name = self.run(adapter, VECTOR, options, ["--config", "/etc/vector/vector.yaml"])
        else:
            options += ["--memory", "64m", "--memory-swap", "64m", "--cpus", "0.05", "--pids-limit", "32",
                        "-v", f"{self.state_dir(adapter)}:/var/lib/fluent-bit",
                        "-v", f"{ROOT / 'local.example/fluent-bit/fluent-bit.conf'}:/fluent-bit/etc/fluent-bit.conf:ro",
                        "-v", f"{ROOT / 'local.example/fluent-bit/normalize.lua'}:/fluent-bit/etc/normalize.lua:ro"]
            name = self.run(adapter, FLUENT, options, ["-c", "/fluent-bit/etc/fluent-bit.conf"])
        time.sleep(15)  # Let tailers discover empty files before appending.
        assert json.loads(docker("inspect", name))[0]["State"]["Running"], docker("logs", name)
        if adapter == "vector":
            docker("exec", name, "wget", "-q", "--spider", "http://127.0.0.1:8686/health")
        else:
            docker("exec", name, "/fluent-bit/bin/fluent-bit", "--dry-run", "-c", "/fluent-bit/etc/fluent-bit.conf")
        before = len(self.received)

        def write(service, lines):
            with (inputs / service / "check.log").open("a") as stream:
                stream.write("\n".join(lines) + "\n")

        write("canary", [f"INFO {adapter} should-not-alert", f"ERROR {adapter} Authorization: Bearer do-not-send", f"CRITICAL {adapter} Token=do-not-send"])
        write("json", [f'ERROR {adapter} {{"token":"do-not-send with spaces"}}'])
        write("unicode", [f"ERROR {adapter} " + "日志" * 500])
        write("runtime-vector", [f"ERROR {adapter} recursion-should-not-alert"])
        write("burst", [f"ERROR {adapter} burst-{i}" for i in range(6)])
        wait_for(adapter + " single-event delivery", lambda: len(self.received) >= before + 7)
        time.sleep(8)
        texts = [row["text"] for row in self.received[before:] if "[log]" in row.get("text", "")]
        assert len(texts) == 7, self.received[before:]
        assert not any("do-not-send" in text or "should-not-alert" in text for text in texts), texts
        assert sum("burst-" in text for text in texts) == 3, texts
        assert any("[critical] canary" in text for text in texts), texts
        unicode_text = next(text for text in texts if "日志" in text)
        message = unicode_text.split("\n", 2)[2].split("\nobserved_at:")[0]
        assert len(message.encode()) <= 800, len(message.encode())
        assert "\ufffd" not in message, message
        print("PASS:", adapter, "filtering, JSON redaction, UTF-8 truncation, recursion exclusion, per-service rate limit", flush=True)

        docker("stop", "-t", "5", self.webhook)
        write("outage", [f"ERROR {adapter} outage-{i}" for i in range(3)])
        time.sleep(8)
        docker("start", self.webhook)
        wait_for(adapter + " buffered events delivered after Webhook outage", lambda: sum(
            f"{adapter} outage-" in row.get("text", "") for row in self.received[before:]) == 3, timeout=120)
        docker("stop", "-t", "5", name)
        docker("rm", name)

    def network_canary(self):
        egress = self.network("egress", internal=False)
        for suffix, network, expected in (("event-probe", self.events, False),
                                          ("observe-probe", self.observe, False),
                                          ("egress-probe", egress, True)):
            name = self.name + "-" + suffix
            self.containers.append(name)
            result = subprocess.run(["docker", "run", "--rm", "--name", name,
                "--network", network, "--entrypoint", "wget", WEBHOOK,
                "-q", "--spider", "--timeout=4", "--tries=1", "https://api.telegram.org"],
                capture_output=True, text=True, timeout=20)
            assert (result.returncode == 0) == expected, (network, result.stderr)
            print("PASS:", suffix, "external HTTPS", "allowed" if expected else "blocked", flush=True)

    def close(self):
        for name in reversed(self.containers):
            docker("rm", "-f", name, check=False)
        for network in reversed(self.networks):
            docker("network", "rm", network, check=False)
        shutil.rmtree(self.directory, ignore_errors=True)


def main():
    canary = Canary()
    print("Canary:", canary.name, "artifacts:", canary.directory, flush=True)
    try:
        canary.setup()
        canary.proxy_canary()
        canary.network_canary()
        for adapter in ("vector", "fluent-bit"):
            canary.adapter_canary(adapter)
        print("PASS: Runtime release canary", flush=True)
    except BaseException:
        print("Received test notifications:", json.dumps(canary.received, ensure_ascii=False), flush=True)
        for name in canary.containers:
            print(name, docker("logs", "--tail", "40", name, check=False), flush=True)
        raise
    finally:
        canary.close()


if __name__ == "__main__":
    main()
