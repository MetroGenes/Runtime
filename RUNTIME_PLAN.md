# Runtime 设计决策与边界

> 版本：0.4（双日志 adapter）
> 平台：Debian 12（bookworm）
> 更新：2026-09-04

## 1. 定位

Runtime 是单机 Docker 运行基层，发布物是 Git 仓库与经过核验的外部镜像 digest。每台机器 clone 之后按本机 `.env` / `local/` 配置，由一个 `docker-compose.yaml` 编排；`local/*` 镜像只用于显式开发构建。

机器差异只允许存在于：Secret、`HOST_LABEL`、资源阈值、数据路径、被监控 App 标签，以及是否启用日志 profile。

## 2. 核心设计决策

| 编号 | 决策 |
|------|------|
| D-01 | Git 仓库是配置与源码发布物；生产从 GHCR/上游 registry 拉取固定 digest，Runtime 自有镜像由 CI 发布；本地 Dockerfile build 仅限显式开发豁免，不复制外部源码 |
| D-02 | 单一 `docker-compose.yaml` 编排所有服务；日志 adapter 作为互斥 profile 加入同一文件 |
| D-03 | General Webhook 保持通用，HOST_LABEL / Telegram 话题 / 监控语义不写入上游代码 |
| D-04 | Docker Socket 只挂给 API Proxy，真实边界是 method/path allowlist |
| D-05 | `.env` 和 `local/` 不进 Git；Bootstrap/Doctor 用 allowlist 解析 `.env`，从不 source |
| D-06 | 普通 App 不因被动监控或日志采集加入 Runtime 网络；Runtime 只接受固定 core/log source，不提供 App 主动事件入口 |
| D-07 | 日志采集默认关闭（COMPOSE_PROFILES 空）；启用时选择一个 `log-vector` 或 `log-fluent-bit` 并设置独立 token |
| D-08 | GW、Vector、Fluent Bit 均消费外部发布镜像；Runtime 只维护 Compose 边界、模板和标准事件转换 |
| D-09 | 本版本只支持 Debian 12；其他系统需单独验证 |

## 3. 服务与权限矩阵

| 服务 | 责任 | Docker 权限 | 公网 | 持久写 |
|------|------|------------|------|--------|
| `general-webhook` | 鉴权、SQLite 队列、Telegram 通知 | 无 | 是（仅 runtime-egress）| webhook.db |
| `docker-api-proxy` | Docker observe API 白名单 | 直接挂载 socket | 无 | 无 |
| `docker-status-monitor` | 宿主/容器指标、health、OOM、lifecycle | 经 proxy | 无 | 告警状态 |
| `vector` *(可选)* | 中等性能日志采集转 Webhook | 无 | 无 | buffer |
| `fluent-bit` *(可选)* | 轻量日志采集转 Webhook | 无 | 无 | offset/buffer |

共同基线：非 root、`read_only`、`no-new-privileges`、`cap_drop: ALL`、资源限制、无 HostPort。

## 4. 网络边界

| 网络 | 属性 | 成员 |
|------|------|------|
| `monitor-internal` | external，Internal=true | webhook、status monitor、已选一个 adapter |
| `docker-observe` | Compose 建，Internal=true | API proxy、status monitor |
| `runtime-egress` | Compose 建，无 HostPort | 仅 webhook |

## 5. 持续监控范围

宿主：CPU、MEM（MemAvailable）、load、Runtime 数据目录和 DockerRootDir 磁盘。
容器（opt-in label）：CPU、内存 working set、running/exited/restarting 状态、health、OOM、lifecycle 事件。
不持续采集：Swap、inode、网络流量。

## 6. 日志扩展边界

日志采集默认关闭，且两个 adapter profile 互斥：

| profile | 外部镜像 | 适用场景 | 默认资源 |
| --- | --- | --- | --- |
| `log-fluent-bit` | `fluent/fluent-bit@sha256:<verified>` | 轻量 tail/filter/HTTP | 0.05 CPU / 64 MiB / 32 PIDs |
| `log-vector` | `timberio/vector@sha256:<verified>` | 中等资源、VRL、磁盘 buffer | 0.10 CPU / 128 MiB / 64 PIDs |

两者都读取 `LOG_INPUT_DIR/<service>/*.log|*.txt` 的显式批准文件（只读），将
`runtime.log.v1` 事件投递到 General Webhook 的 `container-log` source。Bootstrap 按 profile
自动创建目录和配置，Doctor 检查 token、配置、挂载与资源边界。采集器不挂 Docker Socket、
不访问 Telegram，失败时在独立数据目录做有限持久缓冲。

启用日志采集：`.env` 设置一个 profile + `LOG_WEBHOOK_TOKEN`，将需要上报的 App 日志放入
`LOG_INPUT_DIR/<service>/`，然后在 root shell 执行 `./bin/runtime-install.sh`（或 bootstrap → doctor →
deploy）。切换 adapter 前排空旧缓冲，再设置新的 profile 并重新安装；部署脚本先停止并移除旧采集器容器，保留其数据目录，再启动新采集器。

## 7. 变更交付原则

- 仓库 feature 分支 → CI → doctor → 受控压测 → PR 合并
- 生产机只做 `git pull --ff-only`，并按 `.env` 中的已核验 digest 拉取镜像
- 配置变更（.env / local/）不经 Git，rsync 到新机后重新执行 doctor + deploy
