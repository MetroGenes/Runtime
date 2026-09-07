# Runtime 组件兼容性

## 发布状态

**发布版本：** `1.0.0`

**镜像源码与 Git tag：** `853ec19794c6d67afd6a1121fbd5bfc151d32c96`（`1.0.0`）

两个 Runtime 镜像已由 [版本 CI](https://github.com/MetroGenes/Runtime/actions/runs/34059355704)
发布，支持 `linux/amd64` 与 `linux/arm64`。测试与发布记录见
[RELEASE_1.0.0.md](RELEASE_1.0.0.md)。

### General Webhook

Runtime 直接使用上游 GHCR 发布镜像；仓库不包含或更新外部代码副本。

| 项目 | 值 |
|------|----|
| 镜像 | `ghcr.io/metrogenes/general_webhook:1.0.0` |
| 镜像 digest（当前 pin）| `sha256:46c63624501c190760ed82f04b1f2a84e2e6bd014467106b45101e587d40db17` |
| 对应代码 commit | 上游发布 manifest（不含 Runtime 本地代码） |
| 支持的 sources | `container-resource`, `container-status` (core)；任一日志 profile 启用时增加 `container-log` |

`.env` 应使用以下已核验 manifest digest：
```
WEBHOOK_IMAGE=ghcr.io/metrogenes/general_webhook@sha256:46c63624501c190760ed82f04b1f2a84e2e6bd014467106b45101e587d40db17
```

### Docker API Proxy

| 项目 | 值 |
|------|----|
| 镜像 | `ghcr.io/metrogenes/runtime-docker-api-proxy:1.0.0` |
| Manifest digest | `sha256:0cf46ccc2a17a2b3a0ecc6ba71c953754f9974a10857709c795ae996a41b1886` |

### Docker Status Monitor

| 项目 | 值 |
|------|----|
| 镜像 | `ghcr.io/metrogenes/runtime-docker-status-monitor:1.0.0` |
| Manifest digest | `sha256:d72201c01134fd3da67c9878396f3e270df8958e310cc1b6a5749b76af782aae` |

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
- `.env.example` 已固定上述 `1.0.0` digest；私有 GHCR 拉取需要具备 package 读取权限的登录凭据。
- `RUNTIME_ALLOW_UNPINNED_IMAGES=1` 仅用于本地开发验证，不能作为生产豁免。
- Runtime 不维护 General Webhook 外部代码副本或生产本地 build 路径。
