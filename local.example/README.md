# local/

`local/` 是每台机器独有的配置，不进 Git。部署新机时用这里的模板初始化。

## 初始化

```sh
mkdir -p local/vector local/fluent-bit
# core-only（默认）：
cp local.example/general-webhook.yaml local/general-webhook.yaml
# 或启用 Vector 日志（COMPOSE_PROFILES=log-vector）：
cp local.example/general-webhook.with-log.yaml local/general-webhook.yaml
cp local.example/vector.yaml local/vector/vector.yaml
# 或启用轻量 Fluent Bit（COMPOSE_PROFILES=log-fluent-bit）：
cp local.example/general-webhook.with-log.yaml local/general-webhook.yaml
cp local.example/fluent-bit/fluent-bit.conf local/fluent-bit/fluent-bit.conf
cp local.example/fluent-bit/normalize.lua local/fluent-bit/normalize.lua
```

`bin/runtime-bootstrap.sh` 会按 `.env` 中的 `COMPOSE_PROFILES` 自动选择对应模板（两种 log profile 都用 with-log 版）并补齐缺失的 adapter 文件，无需手工复制。

## 文件说明

| 文件 | 说明 |
|------|------|
| `local.example/general-webhook.yaml` | Webhook 模板，core 两源（container-resource、container-status） |
| `local.example/general-webhook.with-log.yaml` | Webhook 模板，core + container-log，配合任一 adapter 使用 |
| `local.example/vector.yaml` | Vector 日志采集配置，仅 `COMPOSE_PROFILES=log-vector` 时需要 |
| `local.example/fluent-bit/fluent-bit.conf` | Fluent Bit 轻量采集配置，仅 `COMPOSE_PROFILES=log-fluent-bit` 时需要 |
| `local.example/fluent-bit/normalize.lua` | Fluent Bit 脱敏/标准化脚本，仅 `log-fluent-bit` 时需要 |
| `local/general-webhook.yaml` | Webhook 源路由配置，是运行时只读 bind mount（必需） |
| `local/vector/vector.yaml` | Vector 日志采集配置，仅 `COMPOSE_PROFILES=log-vector` 时需要 |

## 约束

- 认证 token 一律用 `${ENV_NAME}`，不要写明文。
- core 只有 `container-resource` 和 `container-status` 两个 source。
- 启用 `container-log` source 前须在 `.env` 设置一个（且只能一个）log profile，并配齐 `LOG_WEBHOOK_TOKEN`。
- 只采集明确批准的文件：将每个服务的日志放在 `${LOG_INPUT_DIR}/<service>/*.log` 或 `.txt`；Runtime 不扫描 Docker 日志根目录。
- `local/general-webhook.yaml` 修改后重新执行 bootstrap/doctor/deploy；无需重建 Webhook 镜像。
- `local/` 不进 Git，`git pull` 不会覆盖。
