# Runtime 组件兼容性

## 当前 Release

**Runtime:** `0624c62` (HEAD)

### General Webhook

Runtime 不再维护 submodule，直接使用上游 GHCR 发布镜像。

| 项目 | 值 |
|------|----|
| 镜像 | `ghcr.io/metrogenes/general_webhook:main` |
| 镜像 digest（当前 pin）| `sha256:e0d6602e9af4b12819828664c193701d1def2e82a92fb88f0308e83ec835a42f` |
| 对应代码 commit | `909af14` (go1.26.6, heartbeat + log_policy) |
| 支持的 sources | `container-resource`, `container-status` (core)；`container-log` (log-vector profile) |

将 `.env` 里的 `WEBHOOK_IMAGE` 改为 digest 形式可启用 doctor 两方对账：
```
WEBHOOK_IMAGE=ghcr.io/metrogenes/general_webhook@sha256:e0d6602e9af4b12819828664c193701d1def2e82a92fb88f0308e83ec835a42f
```

### Docker API Proxy

| 项目 | 值 |
|------|----|
| 镜像 | `local/runtime-docker-api-proxy:dev` → 目标 `ghcr.io/metrogenes/runtime-docker-api-proxy:main` |

### Docker Status Monitor

| 项目 | 值 |
|------|----|
| 镜像 | `local/runtime-docker-status-monitor:dev` → 目标 `ghcr.io/metrogenes/runtime-docker-status-monitor:main` |

### Vector（可选）

| 项目 | 值 |
|------|----|
| 镜像 | `timberio/vector:0.43.1-alpine` |
| 启用方式 | `.env` 设置 `COMPOSE_PROFILES=log-vector` |

## 部署说明

- 生产机只拉取已验证 revision，不直接使用 `:latest`。
- Docker API Proxy 和 Status Monitor 尚未完成 GHCR 迁移，当前从 Runtime 仓库 Dockerfile 本地 build。
- General Webhook 已完成 GHCR 迁移，Runtime CI 自动 push。
- General Webhook 通过 GHCR digest 消费；Runtime 不再维护 submodule 或本地 build 路径。
