# Runtime 组件兼容性

## 发布状态

**源码基线：** `6f7a582`

**加固版本：** 待发布。当前工作区包含 `REVIEW.md` 对应修复；在这些改动合入且 CI
发布两个 Runtime 自有镜像前，不存在可填写到生产 `.env` 的对应 digest。

### General Webhook

Runtime 直接使用上游 GHCR 发布镜像；仓库不包含或更新外部代码副本。

| 项目 | 值 |
|------|----|
| 镜像 | `ghcr.io/metrogenes/general_webhook` |
| 镜像 digest（当前 pin）| `sha256:49136f15d8f354afa3fd324658fb115ac22185b3e89a8d70c010c438d87de06c` |
| 对应代码 commit | 上游发布 manifest（不含 Runtime 本地代码） |
| 支持的 sources | `container-resource`, `container-status` (core)；任一日志 profile 启用时增加 `container-log` |

`.env` 应使用以下已核验 manifest digest：
```
WEBHOOK_IMAGE=ghcr.io/metrogenes/general_webhook@sha256:49136f15d8f354afa3fd324658fb115ac22185b3e89a8d70c010c438d87de06c
```

### Docker API Proxy

| 项目 | 值 |
|------|----|
| 镜像 | `ghcr.io/metrogenes/runtime-docker-api-proxy@sha256:<待本次 CI 发布>` |

### Docker Status Monitor

| 项目 | 值 |
|------|----|
| 镜像 | `ghcr.io/metrogenes/runtime-docker-status-monitor@sha256:<待本次 CI 发布>` |

### Vector（可选，中等性能）

| 项目 | 值 |
|------|----|
| 镜像 | `timberio/vector@sha256:ca248fb6b6839d8a02b487a3abe3f612c8f97fe164b7a7ccbf8f795eda0d935d` |
| 启用方式 | `.env` 设置 `COMPOSE_PROFILES=log-vector` |

### Fluent Bit（可选，轻量）

| 项目 | 值 |
|------|----|
| 镜像 | `fluent/fluent-bit@sha256:d6dec000c4929a439562525728c708f6e99800d7ddc82efd6aa4f45f3a20b562` |
| 启用方式 | `.env` 设置 `COMPOSE_PROFILES=log-fluent-bit` |
| 配置 | `local/fluent-bit/fluent-bit.conf` + `normalize.lua` |

## 部署说明

- 生产机只拉取已验证 digest；`:latest`、隐含 latest 和未固定 tag 会被 Doctor 拒绝。
- Runtime 自有镜像由 CI 发布 GHCR；新 digest 必须来自包含当前源码与鉴权协议的发布构建。
- `.env.example` 的 `:release-pending` 是不可用于生产的显式哨兵；发布后将其替换为上述两个 digest。
- `RUNTIME_ALLOW_UNPINNED_IMAGES=1` 仅用于本地开发验证，不能作为生产豁免。
- Runtime 不维护 General Webhook 外部代码副本或生产本地 build 路径。
