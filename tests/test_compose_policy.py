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


if __name__ == "__main__":
    unittest.main()
