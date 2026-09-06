import importlib.util
import pathlib
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "runtime_compose_policy", ROOT / "bin" / "runtime-compose-policy.py"
)
assert SPEC and SPEC.loader
POLICY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(POLICY)


def secured_service(networks):
    return {
        "read_only": True,
        "cap_drop": ["ALL"],
        "security_opt": ["no-new-privileges:true"],
        "user": "10002:10002",
        "networks": {name: {} for name in networks},
        "volumes": [],
    }


def valid_model():
    services = {
        "general-webhook": secured_service(["monitor-internal", "runtime-egress"]),
        "docker-api-proxy": secured_service(["docker-observe"]),
        "docker-status-monitor": secured_service(["monitor-internal", "docker-observe"]),
    }
    services["general-webhook"]["image"] = "example/webhook:1"
    services["docker-api-proxy"]["image"] = "example/proxy:1"
    services["docker-status-monitor"]["image"] = "example/monitor:1"
    services["docker-api-proxy"]["volumes"] = [
        {
            "type": "bind",
            "source": "/var/run/docker.sock",
            "target": "/var/run/docker.sock",
            "read_only": True,
        }
    ]
    return {
        "services": services,
        "networks": {
            "monitor-internal": {"external": True},
            "docker-observe": {"internal": True},
            "runtime-egress": {"internal": False},
        },
    }


class ComposePolicyTests(unittest.TestCase):
    def test_valid_core_model(self):
        self.assertEqual(POLICY.validate(valid_model()), [])

    def test_rejects_host_pid_namespace(self):
        model = valid_model()
        model["services"]["general-webhook"]["pid"] = "host"
        self.assertTrue(any("pid host" in error for error in POLICY.validate(model)))

    def test_rejects_broad_run_mount(self):
        model = valid_model()
        model["services"]["docker-status-monitor"]["volumes"] = [
            {"source": "/run", "target": "/host/run", "read_only": True}
        ]
        self.assertTrue(any("host /run" in error for error in POLICY.validate(model)))

    def test_rejects_noncanonical_or_extra_socket_mount(self):
        model = valid_model()
        model["services"]["general-webhook"]["volumes"] = [
            {"source": "/run/docker.sock", "target": "/tmp/docker.sock", "read_only": True}
        ]
        errors = POLICY.validate(model)
        self.assertTrue(any("docker.sock mount must be exact" in error for error in errors))

    def test_rejects_build_key(self):
        model = valid_model()
        model["services"]["general-webhook"]["build"] = {"context": "."}
        self.assertTrue(any("build key forbidden" in error for error in POLICY.validate(model)))

    def test_allows_fsprobe_docker_data_mount(self):
        model = valid_model()
        model["services"]["docker-status-monitor"]["volumes"] = [
            {
                "source": "/var/lib/docker/.runtime-fsprobe",
                "target": "/host/fsprobe/docker-data",
                "read_only": True,
            }
        ]
        self.assertEqual(POLICY.validate(model), [])

    def test_allows_hardened_vector_adapter(self):
        model = valid_model()
        model["services"]["vector"] = secured_service(["monitor-internal"])
        model["services"]["vector"].update(
            {
                "image": "timberio/vector:0.46.1-alpine",
                "profiles": ["log-vector"],
                "cpus": 0.10,
                "mem_limit": "128m",
                "pids_limit": 64,
                "volumes": [
                    {"source": "/data/runtime/vector", "target": "/var/lib/vector"},
                    {
                        "source": "/data/runtime/log-inputs",
                        "target": "/var/log/runtime-inputs",
                        "read_only": True,
                    },
                    {
                        "source": "/opt/runtime/local/vector/vector.yaml",
                        "target": "/etc/vector/vector.yaml",
                        "read_only": True,
                    },
                ],
            }
        )
        self.assertEqual(POLICY.validate(model), [])

    def test_allows_hardened_fluent_bit_adapter(self):
        model = valid_model()
        model["services"]["fluent-bit"] = secured_service(["monitor-internal"])
        model["services"]["fluent-bit"].update(
            {
                "image": "fluent/fluent-bit:3.2.10",
                "profiles": ["log-fluent-bit"],
                "cpus": 0.05,
                "mem_limit": "64m",
                "pids_limit": 32,
                "volumes": [
                    {"source": "/data/runtime/fluent-bit", "target": "/var/lib/fluent-bit"},
                    {
                        "source": "/data/runtime/log-inputs",
                        "target": "/var/log/runtime-inputs",
                        "read_only": True,
                    },
                    {
                        "source": "/opt/runtime/local/fluent-bit/fluent-bit.conf",
                        "target": "/fluent-bit/etc/fluent-bit.conf",
                        "read_only": True,
                    },
                    {
                        "source": "/opt/runtime/local/fluent-bit/normalize.lua",
                        "target": "/fluent-bit/etc/normalize.lua",
                        "read_only": True,
                    },
                ],
            }
        )
        self.assertEqual(POLICY.validate(model), [])

    def test_rejects_writable_log_input(self):
        model = valid_model()
        model["services"]["vector"] = secured_service(["monitor-internal"])
        model["services"]["vector"].update(
            {
                "image": "timberio/vector:0.46.1-alpine",
                "profiles": ["log-vector"],
                "cpus": 0.10,
                "mem_limit": "128m",
                "pids_limit": 64,
                "volumes": [
                    {"source": "/data/runtime/vector", "target": "/var/lib/vector"},
                    {"source": "/data/runtime/log-inputs", "target": "/var/log/runtime-inputs"},
                    {
                        "source": "/opt/runtime/local/vector/vector.yaml",
                        "target": "/etc/vector/vector.yaml",
                        "read_only": True,
                    },
                ],
            }
        )
        self.assertTrue(
            any(
                "/var/log/runtime-inputs mount must be read_only" in error
                for error in POLICY.validate(model)
            )
        )

    def test_rejects_latest_adapter_image(self):
        model = valid_model()
        model["services"]["vector"] = secured_service(["monitor-internal"])
        model["services"]["vector"].update(
            {
                "image": "timberio/vector:latest",
                "profiles": ["log-vector"],
                "cpus": 0.10,
                "mem_limit": "128m",
                "pids_limit": 64,
                "volumes": [
                    {"source": "/data/runtime/vector", "target": "/var/lib/vector"},
                    {
                        "source": "/data/runtime/log-inputs",
                        "target": "/var/log/runtime-inputs",
                        "read_only": True,
                    },
                    {
                        "source": "/opt/runtime/local/vector/vector.yaml",
                        "target": "/etc/vector/vector.yaml",
                        "read_only": True,
                    },
                ],
            }
        )
        self.assertTrue(any("latest" in e for e in POLICY.validate(model)))

    def test_rejects_implicit_latest_core_image(self):
        model = valid_model()
        model["services"]["general-webhook"]["image"] = "example/webhook"
        self.assertTrue(any("implicit latest" in e for e in POLICY.validate(model)))

    def test_rejects_adapter_resource_limit_above_adr(self):
        model = valid_model()
        model["services"]["fluent-bit"] = secured_service(["monitor-internal"])
        model["services"]["fluent-bit"].update(
            {
                "image": "fluent/fluent-bit:3.2.10",
                "profiles": ["log-fluent-bit"],
                "cpus": 0.06,
                "mem_limit": "65m",
                "pids_limit": 33,
                "volumes": [
                    {"source": "/data/runtime/fluent-bit", "target": "/var/lib/fluent-bit"},
                    {
                        "source": "/data/runtime/log-inputs",
                        "target": "/var/log/runtime-inputs",
                        "read_only": True,
                    },
                    {
                        "source": "/opt/runtime/local/fluent-bit/fluent-bit.conf",
                        "target": "/fluent-bit/etc/fluent-bit.conf",
                        "read_only": True,
                    },
                    {
                        "source": "/opt/runtime/local/fluent-bit/normalize.lua",
                        "target": "/fluent-bit/etc/normalize.lua",
                        "read_only": True,
                    },
                ],
            }
        )
        errors = POLICY.validate(model)
        self.assertTrue(any("cpus" in error for error in errors))
        self.assertTrue(any("mem_limit" in error for error in errors))
        self.assertTrue(any("pids_limit" in error for error in errors))

    def test_rejects_unexpected_adapter_mount(self):
        model = valid_model()
        model["services"]["vector"] = secured_service(["monitor-internal"])
        model["services"]["vector"].update(
            {
                "image": "timberio/vector:0.46.1-alpine",
                "profiles": ["log-vector"],
                "cpus": 0.10,
                "mem_limit": "128m",
                "pids_limit": 64,
                "volumes": [
                    {"source": "/data/runtime/vector", "target": "/var/lib/vector"},
                    {
                        "source": "/data/runtime/log-inputs",
                        "target": "/var/log/runtime-inputs",
                        "read_only": True,
                    },
                    {
                        "source": "/opt/runtime/local/vector/vector.yaml",
                        "target": "/etc/vector/vector.yaml",
                        "read_only": True,
                    },
                    {"source": "/etc", "target": "/host/etc", "read_only": True},
                ],
            }
        )
        self.assertTrue(
            any("unexpected volume target" in error for error in POLICY.validate(model))
        )


if __name__ == "__main__":
    unittest.main()
