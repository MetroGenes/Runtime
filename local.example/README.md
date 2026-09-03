# local/

`local/` 是每台机器独有的配置，不进 Git。部署新机时用这里的模板初始化。

## 初始化

```sh
mkdir -p local/vector
cp config/general-webhook.yaml.example local/general-webhook.yaml
# 仅启用 Vector 时需要：
cp local.example/vector.yaml local/vector/vector.yaml
```

## 文件说明

| 文件 | 说明 |
|------|------|
| `local/general-webhook.yaml` | Webhook 源路由配置，是 webhook 镜像的构建输入（必需） |
| `local/vector/vector.yaml` | Vector 日志采集配置，仅 `COMPOSE_PROFILES=log-vector` 时需要 |

## 约束

- 认证 token 一律用 `${ENV_NAME}`，不要写明文。
- core 只有 `container-resource` 和 `container-status` 两个 source。
- 启用 `container-log` source 前须在 `.env` 设置 `COMPOSE_PROFILES=log-vector` 并配齐 `LOG_WEBHOOK_TOKEN`。
- `local/general-webhook.yaml` 修改后需重新 build 镜像。
- `local/` 不进 Git，`git pull` 不会覆盖。
