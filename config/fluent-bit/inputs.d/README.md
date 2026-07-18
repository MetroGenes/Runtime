# Fluent Bit inputs (optional logs profile)

Host-specific input snippets belong under `local/fluent-bit/inputs.d/` (gitignored).

Rules from NETWORK_TOPOLOGY / RUNTIME_PLAN:

- Default profile must not start Fluent Bit or mount Docker log directories.
- Each input is label- or allowlist-opt-in; never scan all containers by default.
- Prefer container stdout/stderr via an approved logging driver; host paths are read-only allowlists only.
- Runtime's own containers are excluded to avoid alert loops.
- Offset DB and filesystem buffer live under `FLUENT_BIT_DATA_DIR`.

This directory in Git only documents the contract; P5 wires the real includes.
