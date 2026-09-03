# Runtime 组件兼容性

## 当前 Release

**Runtime:** `0624c62` (HEAD)

### General Webhook

| 项目 | 值 |
|------|----|
| 代码仓库 HEAD | `909af14` (go1.26.6, heartbeat + log_policy) |
| Submodule pin (components/) | `affd934` (待 SSH 恢复后执行 `git submodule update --remote` 推进) |
| GHCR 镜像 | `ghcr.io/metrogenes/general_webhook:main` |
| 支持的 sources | `container-resource`, `container-status` (core)；`container-log` (log-vector profile) |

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
- Submodule pin 落后 GW HEAD 三个 commit（SSH 阻断）；功能上已兼容，build 使用 GHCR 镜像。
