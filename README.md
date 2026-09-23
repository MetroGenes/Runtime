# Runtime

新主机部署请按 [完整部署指南](docs/DEPLOYMENT.md) 操作；包含主机依赖、GHCR 登录、
配置生成、两种日志采集器、验收、备份与回滚。

Runtime 是 Debian 12 单机 Docker 的基础层：它通过受限 Docker observe API
监管宿主机和明确 opt-in 的业务容器 CPU/MEM/生命周期，并把资源/状态以及
选定的错误日志交给外部 General Webhook，再由 Webhook 持久入队并投递到指定
Telegram 话题。Runtime 不把业务 App、Telegram 逻辑或日志产品烘焙进自己的
镜像。

发布物是本 Git 仓库。新机只需准备 `.env`，在 root shell 中运行一次
`./bin/runtime-install.sh`；Runtime 自有镜像和可选日志 adapter 都按
配置从外部 registry 拉取（`local/*` 仅用于明确的本地开发构建）。

## 服务

| 服务 | 作用 | 网络 |
|------|------|------|
| `general-webhook` | 事件鉴权、SQLite 队列、Telegram 通知 | `monitor-internal`, `runtime-egress` |
| `docker-api-proxy` | Docker Socket 唯一持有者，GET 观察 API 白名单 | `docker-observe` |
| `docker-status-monitor` | 宿主 CPU/MEM/load/磁盘 + opt-in 容器指标与 lifecycle | `monitor-internal`, `docker-observe` |
| `vector` *(可选)* | 中等资源日志采集/脱敏/磁盘缓冲，`COMPOSE_PROFILES=log-vector` 启用 | `monitor-internal` |
| `fluent-bit` *(可选)* | 轻量日志采集/脱敏/HTTP，`COMPOSE_PROFILES=log-fluent-bit` 启用 | `monitor-internal` |

## 首次部署（快速路径）

主机需预装 Docker Engine、Docker Compose v2 插件、Git、Python 3 与 `python3-yaml`。
安装脚本配置 Runtime 的网络和数据目录，不安装这些主机依赖。

```sh
sudo -i
git clone https://github.com/MetroGenes/Runtime.git /opt/runtime
cd /opt/runtime
docker login ghcr.io --username YOUR_GITHUB_USERNAME
install -m 600 .env.example .env
# 编辑 .env：HOST_LABEL、TG_*、ADMIN_TOKEN、DOCKER_API_TOKEN、RESOURCE/STATUS tokens、数据路径
./bin/runtime-install.sh
./bin/runtime-doctor.sh --live --report
```

`runtime-install.sh` 不会生成或覆盖 Secret：第一次运行只创建安全的 `.env`
并提示填写；再次运行会幂等执行 bootstrap → doctor →（必要时构建 `local/*`）
→ 拉取外部镜像 → `compose up --wait`。已有配置的主机也可继续分别运行
`runtime-bootstrap.sh`、`runtime-doctor.sh` 和 `runtime-deploy.sh`。

Runtime GHCR 镜像需要 package 读取权限，登录与安装应使用同一账号（上例统一为 root）。生产环境必须把
所有启用镜像固定为已验证的 `@sha256` digest；仅本地开发可设置
`RUNTIME_ALLOW_UNPINNED_IMAGES=1`。`.env.example` 已固定 Runtime `1.0.1` 的两个
多架构 manifest digest；版本与验证记录见 [docs/RELEASE_1.0.1.md](docs/RELEASE_1.0.1.md)。

## 日常更新

以下命令在部署时使用的 root shell、`/opt/runtime` 目录内执行。

更新前先让主机 `.env` 的键集合与当前 `.env.example` 对齐；严格 dotenv
解析器会拒绝已废弃或未知的键，但不会自行改写主机配置。

```sh
git pull --ff-only
./bin/runtime-doctor.sh
# 只有使用 local/* 开发镜像时才需要设置 RUNTIME_ALLOW_UNPINNED_IMAGES=1 并 build
./bin/runtime-deploy.sh
```

## 可选日志采集（Vector 或 Fluent Bit）

```sh
# .env 设置（只能选择一个）
# log-vector：中等性能 Vector；log-fluent-bit：轻量 Fluent Bit
COMPOSE_PROFILES=log-vector
# COMPOSE_PROFILES=log-fluent-bit
LOG_INPUT_DIR=/data/runtime/log-inputs
VECTOR_DATA_DIR=/data/runtime/vector
LOG_WEBHOOK_TOKEN=<独立 token，至少 16 字节>

# local/ 补充配置（bootstrap 已自动选择/复制时可跳过）
# Vector:
cp local.example/vector.yaml local/vector/vector.yaml
# Fluent Bit:
# cp local.example/fluent-bit/fluent-bit.conf local/fluent-bit/fluent-bit.conf
# cp local.example/fluent-bit/normalize.lua local/fluent-bit/normalize.lua

# 使用本地 adapter 配置时无需重建外部 adapter；local/* Runtime 镜像才需要：
# RUNTIME_ALLOW_UNPINNED_IMAGES=1 ./bin/runtime-build.sh
./bin/runtime-deploy.sh
```

只把明确批准的日志放进 `LOG_INPUT_DIR/<service>/*.log` 或 `.txt`。两个
adapter 都过滤 error/fatal/panic、截断并脱敏后发送 `runtime.log.v1`；它们
不挂 Docker Socket、不读取 `/var/lib/docker/containers`，也没有 Telegram
出网权限。删除或停用 profile 不会影响三个核心服务。

## 机器间迁移

每台机器的差异只存在于 `local/` 和 `.env`。开发机准备好配置后 rsync 到新机：

```sh
rsync -av --exclude '*.db' local/ newhost:/opt/runtime/local/
rsync -av .env newhost:/opt/runtime/.env
# 新机上（root shell）：
./bin/runtime-bootstrap.sh
./bin/runtime-doctor.sh
./bin/runtime-deploy.sh
```

## App 接入

被监控的业务容器只需加 label，不需要加入 Runtime 网络：

```yaml
labels:
  io.metrogenes.runtime.monitor: "true"
  io.metrogenes.runtime.service: "myapp"
  io.metrogenes.runtime.lifecycle: "true"
```

被采集的 App 日志采用同一主机目录约定（示例）：

```yaml
services:
  myapp:
    volumes:
      - /data/runtime/log-inputs/myapp:/var/log/myapp
```

App 自己负责把需要上报的错误日志写入该目录；普通 stdout 不会被 Runtime
自动扫描。目录必须由主机运维显式批准，避免把密码、Token 或整棵宿主日志树
暴露给 adapter。

## 文档

| 文档 | 说明 |
|------|------|
| [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) | 新主机部署、验收、备份与回滚 |
| [docs/DEPLOYMENT_TEST_2026-09-09.md](docs/DEPLOYMENT_TEST_2026-09-09.md) | `/opt` 安装演练、发现的问题与验证范围 |
| [NETWORK_TOPOLOGY.md](NETWORK_TOPOLOGY.md) | 网络边界与权限矩阵 |
| [RUNTIME_PLAN.md](RUNTIME_PLAN.md) | 仓库边界与设计决策 |
| [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) | 组件版本兼容性表 |
| [docs/CONTAINER_LOG_CONTRACT.md](docs/CONTAINER_LOG_CONTRACT.md) | 日志扩展契约（供应商中立） |
| [docs/adr/0002-external-log-adapters.md](docs/adr/0002-external-log-adapters.md) | 外部日志 adapter 决策与验收 |
| [docs/OPERATIONS.md](docs/OPERATIONS.md) | Debian 发布 canary 与故障恢复验收 |
| [docs/AUDIT_REMEDIATION.md](docs/AUDIT_REMEDIATION.md) | `REVIEW.md` 发现项处置记录与发布前限制 |
