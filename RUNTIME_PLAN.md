# Runtime 设计决策与边界

> 版本：0.3（清理版）
> 平台：Debian 12（bookworm）
> 更新：2026-09-04

## 1. 定位

Runtime 是单机 Docker 运行基层，发布物是 Git 仓库而非预构建镜像。每台机器 clone 之后按本机 `.env` / `local/` 配置，从仓库 Dockerfile 本地 build，由一个 `docker-compose.yaml` 编排。

机器差异只允许存在于：Secret、`HOST_LABEL`、资源阈值、数据路径、被监控 App 标签，以及是否启用日志 profile。

## 2. 核心设计决策

| 编号 | 决策 |
|------|------|
| D-01 | Git 仓库是发布物。Runtime 自有镜像（proxy、monitor）从仓库 Dockerfile 本地构建；General Webhook 直接使用上游 GHCR 发布镜像，不维护 submodule |
| D-02 | 单一 `docker-compose.yaml` 编排所有服务，日志 adapter 作为 profile 加入同一文件 |
| D-03 | General Webhook 保持通用，HOST_LABEL / Telegram 话题 / 监控语义不写入上游代码 |
| D-04 | Docker Socket 只挂给 API Proxy，真实边界是 method/path allowlist |
| D-05 | `.env` 和 `local/` 不进 Git；Bootstrap/Doctor 用 allowlist 解析 `.env`，从不 source |
| D-06 | 普通 App 不因被动监控加入 Runtime 网络；只有主动 POST 事件的 App 才加入 monitor-internal |
| D-07 | 日志采集默认关闭（COMPOSE_PROFILES 空）；启用时只需设置 COMPOSE_PROFILES=log-vector 和对应 token |
| D-08 | 本版本只支持 Debian 12；其他系统需单独验证 |

## 3. 服务与权限矩阵

| 服务 | 责任 | Docker 权限 | 公网 | 持久写 |
|------|------|------------|------|--------|
| `general-webhook` | 鉴权、SQLite 队列、Telegram 通知 | 无 | 是（仅 runtime-egress）| webhook.db |
| `docker-api-proxy` | Docker observe API 白名单 | 直接挂载 socket | 无 | 无 |
| `docker-status-monitor` | 宿主/容器指标、health、OOM、lifecycle | 经 proxy | 无 | 告警状态 |
| `vector` *(可选)* | 日志采集转 Webhook | 无 | 无 | buffer |

共同基线：非 root、`read_only`、`no-new-privileges`、`cap_drop: ALL`、资源限制、无 HostPort。

## 4. 网络边界

| 网络 | 属性 | 成员 |
|------|------|------|
| `monitor-internal` | external，Internal=true | webhook、status monitor、vector（log-vector）、批准的 App |
| `docker-observe` | Compose 建，Internal=true | API proxy、status monitor |
| `runtime-egress` | Compose 建，无 HostPort | 仅 webhook |

## 5. 持续监控范围

宿主：CPU、MEM（MemAvailable）、load、Runtime 数据目录和 DockerRootDir 磁盘。
容器（opt-in label）：CPU、内存 working set、running/exited/restarting 状态、health、OOM、lifecycle 事件。
不持续采集：Swap、inode、网络流量。

## 6. 日志扩展边界

日志采集通过 `COMPOSE_PROFILES=log-vector` 启用，默认关闭。
配置模板在 `local.example/vector.yaml`，启用时复制到 `local/vector/vector.yaml`。
Webhook 侧需补充 `container-log` source（见 `local/general-webhook.yaml`）和 `LOG_WEBHOOK_TOKEN`。
采集器具体选型、offset/buffer 策略、脱敏 pattern 由 `local/vector/vector.yaml` 控制，不写入 Runtime 核心代码。

启用日志采集后需在 `local/general-webhook.yaml` 追加 `container-log` source，同时在 `local/vector/vector.yaml` 配置 Vector sink。

## 7. 变更交付原则

- 仓库 feature 分支 → CI → doctor → 受控压测 → PR 合并
- 生产机只做 `git pull --ff-only` + submodule update，不直接改 Git 管理文件
- 配置变更（.env / local/）不经 Git，rsync 到新机后重新 build + deploy
