# local.example

Copy patterns from here into the gitignored `local/` directory on each host.

```sh
mkdir -p local
cp config/general-webhook.yaml.example local/general-webhook.yaml
```

Constraints:

- `local/general-webhook.yaml` is required for the webhook image build.
- Core sources are `container-resource` and `container-status`.
- That YAML must use `${ENV_NAME}` for source/admin auth and `${secret:NAME}`
  for action environment values — never real tokens.
- Changing routing YAML requires `docker compose build general-webhook`.
- Do not add a log source in this release. The future source name and ingestion protocol are intentionally undefined.
- A future log adapter must first satisfy `docs/CONTAINER_LOG_CONTRACT.md`; it must not be introduced as an undocumented host-local customization.
- `local/` is never committed; `git pull` will not overwrite it.
