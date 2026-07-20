# Runtime 实施计划

> 版本：0.2
> 日期：2026-07-18
> 当前平台：Debian 12（bookworm）
> 状态：核心性能监控审查整改已落地，正在完成生产验收；日志采集当前不实现，只保留供应商中立的扩展契约。

## 0. 目标

Runtime 是新机器上的单机 Docker 运行基层，发布物是可持续更新的 Git 仓库，而不是跨机器分发的单体镜像：

```text
MetroGenes/Runtime Git 仓库
        ↓ clone / pull（固定 Runtime revision）
主机保留 .env、local/ 和持久数据
        ↓ Dockerfile 本机构建
docker compose 管理的 Runtime 容器组
```

每台机器复用同一仓库、Dockerfile、Compose 和网络契约。机器差异只允许存在于本机 Secret、`HOST_LABEL`、资源阈值、数据路径和被监控 App 标签中。

当前 Runtime 负责：

- 部署 General Webhook，并把通知发送到指定 Telegram 超级群组话题；
- 通过受限 Docker API Proxy 观察容器；
- 持续检查宿主机和明确 opt-in 容器的性能与状态；
- 提供 Bootstrap、Doctor、更新、回滚和网络权责边界。

当前 Runtime 不负责：

- 容器或宿主日志采集；
- 日志存储、搜索或分析平台；
- Debian 13 或其它发行版兼容；
- 跨主机指标聚合和宿主机失联检测。

## 1. 已确定的设计决策

| 编号 | 决策 | 具体含义 |
| --- | --- | --- |
| D-01 | Git 仓库是发布物 | 目标机拉取固定 revision 后从 Dockerfile 本地构建；不发布单体 Runtime 镜像。 |
| D-02 | 单一 Runtime Compose | 当前只编排三个核心服务；未来由 Runtime 管理的 adapter 仍从 Dockerfile 构建并进入同一 `docker-compose.yaml`，不能形成第二套主机编排。 |
| D-03 | 日志接口开放 | 当前没有日志 service、profile、source、token 或目录；未来实现不预设采集器产品。 |
| D-04 | General Webhook 保持通用 | Runtime 只提供 source 配置；主机名、Telegram 话题和监控语义不写入上游通用代码。 |
| D-05 | 本机配置不随 Git 覆盖 | `.env`、`local/` 和数据目录不进 Git；更新仓库不会覆盖机器配置。 |
| D-06 | 观察权与通知权分离 | status monitor 只能观察 Docker 和投递内部事件；Webhook 能出网但不能访问 Docker。 |
| D-07 | Docker Socket 单点收敛 | 只有 Docker API Proxy 挂载 Socket，真正权限边界是 method/path allowlist。 |
| D-08 | App 默认不加入监控网络 | CPU、内存和 lifecycle 通过 Docker API 被动观察；只有主动事件生产者才加入 `monitor-internal`。 |
| D-09 | 当前只支持 Debian 12 | Doctor 对其它系统硬失败；Debian 13 在单独兼容阶段验证后再开放。 |
| D-10 | 生产验收以实测为准 | `config`、build、启动、负向权限测试、告警状态机和真实通知链路全部通过后才能发布。 |

## 2. 当前仓库形态

```text
Runtime/
├── docker-compose.yaml
├── .env.example
├── README.md
├── RUNTIME_PLAN.md
├── NETWORK_TOPOLOGY.md
├── components/
│   └── general-webhook/              # 固定 revision 的 Git submodule
├── docker/
│   ├── general-webhook/Dockerfile
│   ├── docker-api-proxy/
│   │   ├── Dockerfile
│   │   ├── go.mod
│   │   ├── main.go
│   │   └── main_test.go
│   └── docker-status-monitor/
│       ├── Dockerfile
│       ├── go.mod
│       ├── main.go
│       ├── events.go
│       └── *_test.go
├── config/
│   └── general-webhook.yaml.example
├── docs/
│   ├── COMPATIBILITY.md
│   ├── CONTAINER_LOG_CONTRACT.md      # 未来日志扩展端口，不是实现选型
│   └── UPDATE.md
├── local.example/
└── bin/
    ├── lib/runtime-common.sh
    ├── runtime-bootstrap.sh
    └── runtime-doctor.sh
```

仓库中不存在日志采集器 Dockerfile、配置目录或 Compose service。这是当前版本的明确边界，不是缺失的默认配置。

## 3. 主机配置模型

### 3.1 首次部署

```sh
git clone --recurse-submodules git@github.com:MetroGenes/Runtime.git /opt/runtime
cd /opt/runtime
cp .env.example .env
chmod 600 .env
# 编辑 .env：HOST_LABEL、TG_*、RESOURCE/STATUS token、数据路径和阈值
sudo ./bin/runtime-bootstrap.sh
./bin/runtime-doctor.sh
docker compose config -q
docker compose build --pull
docker compose up -d --wait
```

Bootstrap 负责：

- 验证并创建 `monitor-internal`，且要求 `Internal=true`；
- 创建 Runtime 数据根目录、Webhook 数据目录和 monitor 状态目录；
- 设置目录 UID/GID 和权限；
- 从 `/var/run/docker.sock` 检测 `DOCKER_GID`；
- 在缺少本机路由配置时生成 `local/general-webhook.yaml`。

Doctor 负责：

- 验证 Debian 12、cgroup v2、Docker Engine 和 Compose；
- 检查 CPU、可用内存、load、Swap 状态、磁盘容量和 inode；
- 检查数据目录、网络、Compose 安全基线和两个固定 Webhook source；
- 验证 General Webhook checkout、gitlink 与兼容性表 pin 一致，并输出完整 Runtime/Webhook revision 供部署记录使用。

### 3.2 配置权责

| 配置 | 所有者 | 是否进 Git | 说明 |
| --- | --- | --- | --- |
| `.env.example` | Runtime | 是 | 键名、默认阈值和注释，不含真实 Secret。 |
| `.env` | 主机 | 否 | HOST_LABEL、Telegram、source token、目录、UID/GID 和资源限制。 |
| `config/general-webhook.yaml.example` | Runtime | 是 | 当前两个核心 source 的模板。 |
| `local/general-webhook.yaml` | 主机 | 否 | 本机构建时进入 Webhook 镜像，只能引用环境变量。 |
| Webhook/monitor 数据目录 | 主机 | 否 | SQLite、告警/去重状态、Docker events 重放游标和备份。 |

Bootstrap 和 Doctor 使用 allowlist dotenv 解析器，不执行 `.env`。生产机不得使用 `source .env` 或 `eval`。

`RUNTIME_GIT_COMMIT` 与 `GENERAL_WEBHOOK_GIT_COMMIT` 可以显式注入容器；在自动注入完善前，部署记录至少保存 `git rev-parse HEAD` 和 submodule revision，不能把默认的 `unknown` 当作有效审计值。

## 4. 核心服务与权限

| 服务 | 责任 | Docker 观察权 | 公网 | 持久写入 |
| --- | --- | --- | --- | --- |
| `general-webhook` | 鉴权、持久队列、通用 HTTP action、Telegram 通知 | 无 | 有，仅通过 `runtime-egress` | Webhook SQLite |
| `docker-api-proxy` | Docker observe API allowlist | 直接挂载 Socket | 无 | 无 |
| `docker-status-monitor` | 宿主/容器性能、health、OOM、lifecycle 事件 | 通过 Proxy | 无 | 告警和去重状态 |

共同基线：非 root、`read_only`、`no-new-privileges`、`cap_drop: ALL`、资源限制、无 HostPort。

## 5. 性能与状态监控范围

### 5.1 部署前一次性检查

Doctor 在容器启动前检查：

- CPU 核数；
- `MemAvailable`；
- 1 分钟 load / CPU core；
- Swap 是否存在（当前允许无 Swap）；
- `/`、Runtime 数据根目录和 DockerRootDir 的空间与 inode；
- Debian 12、cgroup v2、Docker/Compose、网络和目录权限。

### 5.2 持续检查

status monitor 当前持续观察：

- 宿主 CPU、内存、load 和 Runtime 数据目录所在文件系统；
- opt-in 容器的 CPU 与内存；
- 容器 running/exited/restarting、health 和 OOM 状态，以及事件流中的 start/restart/die/destroy；
- warn、critical 与 recovery 事件状态。

持续监控不等于完整宿主 metrics 平台：当前不持续采集 Swap、inode、网络流量，也不自动覆盖与 Runtime 数据目录位于不同文件系统的 DockerRootDir。

monitor 的 `/healthz` 只在宿主必需指标与 Docker 采样同时成功后刷新；任一路径持续失败超过采样宽限期都会转为 unhealthy。

### 5.3 App 接入

业务容器必须显式 opt-in：

```yaml
labels:
  io.metrogenes.runtime.monitor: "true"
  io.metrogenes.runtime.service: "sillytavern"
  io.metrogenes.runtime.lifecycle: "true"
```

`monitor=true` 是主 opt-in，并默认同时启用 lifecycle；App 只有显式设置 `io.metrogenes.runtime.lifecycle=false` 才关闭 start/restart/die/destroy/health/OOM 事件。示例显式写 `true`，便于代码审查时看清预期。

只需要被动监控的 App 不加入任何 Runtime 网络。当前核心模板没有 App 自定义 source；未来经评审增加独立 source/token 后，只有主动 POST 的 App 才额外加入 external `monitor-internal`。

## 6. 通知契约

当前 General Webhook 只配置两个 Runtime source：

| source | 生产者 | 类别 | 用途 |
| --- | --- | --- | --- |
| `container-resource` | status monitor | `resource` | CPU、内存、load、磁盘阈值与恢复 |
| `container-status` | status monitor | `status` | lifecycle、health、OOM |

统一首行：

```text
🖥 [${HOST_LABEL}][${category}][${severity}] ${service} ${metric_or_event}
```

当前目标为超级群组 `-1003811007385` 的话题 `361`。每个 source 使用独立 token；Bot Token 只在主机 `.env` 中保存。

## 7. 未来日志扩展端口

日志采集当前不在 Compose、Bootstrap、Doctor 或 Webhook source 中启用。未来是否引入以及使用哪种实现，必须通过独立设计评审决定。

当前只固定输出契约，不固定：

- 采集器产品或语言；
- 从 Docker logging driver、文件、Forward 协议或其它接口读取；
- Compose profile 名称；
- offset、buffer 和索引实现；
- 单事件、批量 JSON 或 NDJSON 传输方式。

若未来 adapter 由 Runtime 负责部署，它必须容器化、从仓库内 Dockerfile 本地构建，并作为默认关闭的可选 service 加入现有 `docker-compose.yaml`。具体启用机制和 profile 名称仍由 ADR 决定。App 自身主动产生标准事件不因此被强制搬入 Runtime Compose。

任何未来实现都必须满足 [docs/CONTAINER_LOG_CONTRACT.md](docs/CONTAINER_LOG_CONTRACT.md)，至少包括：

- 默认不启动，逐输入 label/allowlist opt-in；
- 不直接获得 Telegram 或任意公网权限；
- 不直接挂 Docker Socket，确需 metadata 时只通过 Proxy 的单独 allowlist；
- 日志源只读，状态和 buffer 使用独立持久目录；
- 发送前脱敏，失败时有背压、重试和限流；
- Runtime 自身日志默认排除；
- 以标准事件进入 General Webhook，不把具体采集器语义写入通用 Webhook。

选型落地时需要新增 ADR，明确威胁模型、输入权限、数据保留、资源上限、失败语义和卸载方式，然后才允许修改 Compose、`.env.example` 与 source 配置。

## 8. General Webhook 上游边界

通用能力应进入 `General_Webhook` 上游，Runtime 不维护主机专用分叉。可能需要的通用增强包括：

- 无启动配置校验入口；
- Secret 文件读取；
- 有大小上限的数组或 NDJSON 批量 ingestion；
- 通用 event metadata 和模板变量；
- HTTP action 幂等、重试审计和敏感目标脱敏。

这些能力不能包含 `tokyo`、话题 `361`、Runtime 网络名或某个日志采集器的专用逻辑。Runtime 通过固定 submodule revision 消费经过验证的上游版本。

## 9. 阶段与验收门槛

| 阶段 | 状态 | 产物/门槛 |
| --- | --- | --- |
| P0 设计与权责 | 已完成，本文持续维护 | 仓库、配置、网络、通知和多级责任边界。 |
| P1 仓库与 Compose 骨架 | 已完成 | Git 仓库、submodule、三服务 Compose、Dockerfile 和本机配置模型。 |
| P2 General Webhook 基线 | 已固定 | 使用兼容性表记录的 durable-delivery revision；后续通用增强独立升级。 |
| P3 核心性能监控 | 整改完成，验收中 | 已修复资源计算、状态机、事件健康和 recovery；等待受控压测与 canary。 |
| P4 当前主机灰度 | 进行中 | Debian 12 真实 build/up、网络负向测试、受控压测和 Telegram canary。 |
| P5 日志扩展 | 未排期 | 先 ADR 和供应商中立契约验收，再选择实现；不影响核心 Runtime。 |
| P6 生产与新机器复用 | 待 P3/P4 通过 | 版本记录、备份、回滚、首次安装和迁移窗口。 |

P3 生产门槛：

1. 告警、冷却、严重度升级和 recovery 状态机有单元测试与真实复现测试；
2. Webhook 不可用时不会错误确认、长时间压制或产生恢复风暴；
3. 环境数值配置由 Doctor 在启动前验证；不得跳过 Doctor 直接 `up`，以免 fail-fast 配置错误形成重启循环；
4. CPU/MEM 计算通过受控容器压测；
5. lifecycle/health/OOM 的实现范围与文档一致；
6. Proxy 正向观察 API 和负向写 API 测试通过；
7. 所有服务无 HostPort，网络与挂载符合最小权限矩阵。

## 10. 多级协同和责任矩阵

| 层级 | 负责内容 | 不负责内容 | 更新方式 |
| --- | --- | --- | --- |
| L0 宿主机 | Debian/Docker、网络、数据目录、Secret、备份、防火墙 | Runtime 业务逻辑 | Bootstrap、Doctor、运维流程 |
| L1 General Webhook 上游 | 通用接收、鉴权、队列、action 和通用 ingestion | HOST_LABEL、机器网络、Telegram 话题 | 上游 tag/commit |
| L2 Runtime 仓库 | Compose、Dockerfile、Proxy、性能监控、source 模板、扩展契约 | 每台机器的 Secret | Runtime commit/tag |
| L3 主机本地配置 | HOST_LABEL、Token、Topic、路径、阈值和资源限制 | 修改通用源码 | `.env` / `local/` |
| L4 App 仓库 | healthcheck、监控 label、可选主动事件、未来日志 opt-in | Docker API 和 Telegram 权限 | App Compose |
| L5 通知运营 | Bot、超级群组、话题、成员和限流策略 | 容器采集逻辑 | Telegram/运维变更 |

变更顺序：

```text
通用能力变更（需要时先进入 General_Webhook）
        ↓ 上游测试与固定 revision
Runtime 更新实现、契约和兼容性表
        ↓ Doctor / build / 权限负向测试 / canary
Debian 12 主机灰度
        ↓ 验收通过
生产滚动更新与 App 按契约 opt-in
```

## 11. 更新与回滚

生产更新必须：

1. 记录 Runtime 和 General Webhook revision；
2. 停止 Webhook 写入并完整备份 SQLite 数据目录；
3. `git pull --ff-only` 并同步 submodule；
4. 对比 `.env.example` 的新增键；
5. 运行 Doctor、Compose config、build 和 canary；
6. 失败时回到旧 revision 并重新构建，只有数据库不兼容时才恢复备份。

具体命令见 [docs/UPDATE.md](docs/UPDATE.md)。

## 12. 当前明确不纳入

- 任何默认或预选的日志采集器；
- 日志搜索、长期索引、Prometheus/Loki 类平台；
- Debian 13 或其它发行版；
- Docker 网络带宽、连接数、丢包时序监控；
- 宿主机断电、整机断网和 Docker daemon 完全失效的同机自报；
- 预构建 Runtime 镜像仓库；
- 强制所有 App 加入 Runtime 网络。

Debian 13 支持必须单独完成 Doctor 适配、Docker/cgroup 回归、镜像构建、Bootstrap 和真实告警测试后再加入兼容性矩阵，当前不提前承诺。

## 13. 下一验收点

当前优先顺序：

1. 重跑受控 CPU/MEM、Webhook 故障、三采样 recovery、lifecycle 和权限负向测试；
2. 使用真实 Bot Token 走完整 `status monitor -> General Webhook -> topic 361` canary；
3. 在具备 root 权限的 Debian 12 环境执行完整 Bootstrap；
4. 通过后记录 Runtime release revision，并进入 P6 灰度发布。
