# local.example

Copy patterns from here into the gitignored `local/` directory on each host.

```sh
mkdir -p local
cp config/general-webhook.yaml.example local/general-webhook.yaml
# optional logs profile:
# mkdir -p local/fluent-bit/inputs.d
```

Constraints:

- `local/general-webhook.yaml` is required for the core webhook image build.
- That YAML must reference `${ENV_NAME}` or secret file paths only — never real tokens.
- Changing routing YAML requires `docker compose build general-webhook`.
- `local/` is never committed; `git pull` will not overwrite it.
