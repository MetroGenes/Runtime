# Runtime 计划（前期设计稿）

> 版本：0.1  
> 日期：2026-07-17  
> 范围：仓库边界、协同、配置方式与验收门槛。  
> 状态：P1 仓库骨架已按本文落地于 `MetroGenes/Runtime`；P3+ 实现仍按阶段门槛推进。

## 0. 这份计划要解决什么

当前 `monitor` 是一组只适合本机的脚本和 Compose。目标不是发布一个“Runtime 镜像”，而是建立一个可以长期更新的仓库：

```text
Git 远端 Runtime 仓库
        ↓ git pull
主机保留的 .env / local 配置
        ↓ docker compose build（本机 Dockerfile 构建）
本机 Runtime 容器组
```

每台机器都使用同一份仓库和同一份 Compose；差异只来自主机配置、Secret、已加入的业务容器和可选 profile。

本机构建仍会产生 Webhook、状态监控等各自独立的本地镜像，这是 Docker 运行所必需的中间产物；不制作单体 Runtime 镜像，也不把这些镜像作为跨机器发布物。

## 1. 已确定的设计决策

| 编号 | 决策 | 具体含义 |
| --- | --- | --- |
| D-01 | Git 仓库是发布物 | 不发布或依赖预构建 Runtime 镜像；镜像只在目标主机本地生成。 |
| D-02 | 单一 Compose 编排 | Webhook、状态监控、Docker API 代理、可选 Fluent Bit 由一个 `docker-compose.yaml` 管理。 |
| D-03 | 日志是可选层 | 默认 profile 不启动 Fluent Bit；没有日志需求的新机器无需准备日志目录。 |
| D-04 | General Webhook 保持通用 | 通用能力回馈 `General_Webhook` 上游；主机标签、TG 话题和 Runtime source 配置由 Runtime 层提供。 |
| D-05 | 本机配置不随 Git 覆盖 | `.env`、`local/` 和数据目录在仓库外/被 `.gitignore` 保护；更新代码只更新受版本控制内容。 |
| D-06 | 监控网络单独隔离 | `monitor-internal` 是告警入口面，不把 Runtime 服务塞回业务 `app-internal`。 |
| D-07 | 观察权与通知权分离 | Docker 观察服务不能访问 Telegram；Webhook 不接触 Docker Socket。 |
| D-08 | 论坛话题由模板配置 | 目标群组为 `-1003811007385`，话题为 `361`；消息固定以 `🖥 [HOST_LABEL]...` 开头。 |

## 2. 仓库形态（建议的第一版）

建议新建远端仓库 `MetroGenes/Runtime`；当前 `/home/Doge/monitor` 作为迁移前工作区，不直接假定它已经是 Git 仓库。

```text
Runtime/
├── docker-compose.yaml
├── .env.example
├── .gitignore
├── README.md
├── RUNTIME_PLAN.md
├── NETWORK_TOPOLOGY.md
├── docs/
│   ├── UPDATE.md
│   └── COMPATIBILITY.md
├── components/
│   └── general-webhook/          # General_Webhook 的固定 Git submodule
├── docker/
│   ├── general-webhook/Dockerfile
│   ├── docker-api-proxy/Dockerfile
│   ├── docker-status-monitor/Dockerfile
│   └── fluent-bit/Dockerfile
├── config/
│   ├── general-webhook.yaml.example
│   └── fluent-bit/
│       ├── fluent-bit.conf
│       ├── parsers.conf
│       └── inputs.d/README.md
├── local.example/
│   └── README.md
├── local/                         # .gitignore；主机专属非密配置
└── bin/
    ├── runtime-doctor.sh
    └── runtime-bootstrap.sh
```

### 为什么用 submodule

Runtime 不复制或私有分叉 General Webhook，而是记录一个经过验证的上游 commit。更新流程是：

1. General Webhook 上游发布通用变更或 tag。
2. Runtime 维护者更新 submodule 指针并跑兼容性测试。
3. Runtime 仓库提交新的指针和 Compose/Dockerfile 变更。
4. 机器只执行 `git pull --ff-only`，不会在生产机私自追踪上游分支。

这样既能持续更新，又能在出现问题时回滚到 Runtime commit 和对应的 Webhook commit。

## 3. 主机配置模型

首次部署只做一次：

```sh
git clone --recurse-submodules <RUNTIME_REPO_URL> /opt/runtime
cd /opt/runtime
cp .env.example .env
mkdir -p local
cp config/general-webhook.yaml.example local/general-webhook.yaml
chmod 600 .env
# 编辑 .env 和 local/ 中的主机配置
docker compose config -q
docker compose build --pull
docker compose up -d --wait
```

`.env` 至少包含：

```dotenv
HOST_LABEL=tokyo
TG_CHAT_ID=-1003811007385
TG_TOPIC_ID=361
TG_BOT_TOKEN=
RESOURCE_WEBHOOK_TOKEN=
STATUS_WEBHOOK_TOKEN=
LOG_WEBHOOK_TOKEN=
COMPOSE_PROFILES=
```

约束：

- `HOST_LABEL` 必须非空，建议使用小写短标签，如 `tokyo`、`osaka-01`。
- `TG_CHAT_ID` 和 `TG_TOPIC_ID` 是配置值，不是 Secret；Bot Token 和 source token 是 Secret。
- Secret 不写入 `config/`、Dockerfile、Git 历史或镜像层。
- `local/general-webhook.yaml` 是核心层必需的本机路由配置；没有日志需求时只有 `local/fluent-bit/` 可以不存在或为空。
- 运行时记录 `RUNTIME_GIT_COMMIT` 和 `GENERAL_WEBHOOK_GIT_COMMIT`，便于回滚和审计。

### 本地配置怎样进入本地镜像

`docker/general-webhook/Dockerfile` 的 build context 是 Runtime 仓库根目录，它执行两个明确动作：

1. 从 `components/general-webhook/` 编译固定 revision 的通用源码；
2. 将 `local/general-webhook.yaml` 复制为容器内生效配置。

因此路由配置修改后必须重新 build，符合“配置随 Dockerfile 构建”的约束；Bot Token 和 source token 仍由 Compose 在容器启动时注入，不进入 build context 或镜像层。

仓库根目录的 `.dockerignore` 必须排除 `.env`、数据目录、备份和整个 `local/`，然后只对白名单文件 `local/general-webhook.yaml` 放行。该 YAML 禁止出现真实 Secret，只能引用 `${ENV_NAME}` 或 Secret 文件路径。

### 日常更新怎样进行

生产机不直接修改受 Git 管理的 Dockerfile、Compose 或 submodule。标准更新顺序为：

```sh
cd /opt/runtime
# 记录当前 Runtime commit、General Webhook commit，并完成 SQLite 备份
git fetch --tags
git pull --ff-only
git submodule sync --recursive
git submodule update --init --recursive
# 检查 .env.example 与本机 .env 的新增键
docker compose config -q
docker compose build --pull
docker compose up -d --wait
# 执行 topic/status canary
```

`git pull` 只更新仓库内容；被忽略的 `.env` 和 `local/` 不会被覆盖。更新失败时使用先前记录的 Runtime commit 恢复 submodule 指针并重新 build；只有遇到不兼容数据库迁移时才恢复 SQLite 备份。

## 4. Compose 服务分层

### 默认核心层（所有机器）

| 服务 | 作用 | 是否需要 Docker 观察权 | 是否需要外网 |
| --- | --- | --- | --- |
| `general-webhook` | 接收事件、持久队列、发送 Telegram | 否 | 是，仅出站 |
| `docker-api-proxy` | 将 Docker API 限制为观察接口 | 是，唯一直接挂 Socket 的服务 | 否 |
| `docker-status-monitor` | CPU/MEM、容器生命周期、health/OOM 告警 | 通过 proxy | 否 |

### 可选日志层

| 服务 | 启动方式 | 依赖 |
| --- | --- | --- |
| `fluent-bit` | `COMPOSE_PROFILES=logs docker compose up -d` | 日志输入契约、持久 offset/buffer、Webhook source |

没有日志监控的机器不需要：

- 启动 `fluent-bit`；
- 挂载 `/var/lib/docker/containers`；
- 加入任何日志专用网络；
- 准备 `local/fluent-bit/inputs.d`。

## 5. General Webhook 上游需要做的“通用修改”

这些修改应进入 `General_Webhook` 项目本身，不把 Runtime 主机名或 Telegram 话题硬编码进通用代码。

### G-01：可验证配置入口

- 增加 `--check-config` 或等价的无启动校验命令。
- 支持通过环境变量指定配置文件路径，而不是只能使用镜像内固定路径。
- Compose 在 build/up 前可独立验证 source、URL、模板和 Secret 引用。

### G-02：Secret 文件读取

- 通用支持 `NAME_FILE` 或 Docker Secret 文件，不强迫所有 Secret 出现在环境变量中。
- 保留现有环境变量兼容性。
- 错误日志不得打印 Secret 展开值。

### G-03：批量日志输入的通用协议

Fluent Bit 可产生 JSON Lines 或批量 JSON，而当前 Webhook 接口按单个 JSON 文档处理。上游应定义一种通用行为：

- 接受单事件 JSON；
- 接受受限大小的 JSON 数组或 NDJSON，并拆成多个队列事件；
- 每个拆分事件仍有独立 event id、重试和审计记录。

这不是 Telegram 特性，而是通用 webhook ingestion 能力；在日志 profile 启用前必须完成。

### G-04：通用模板能力

- HTTP action 继续支持任意 JSON 字段插值，因此 `message_thread_id` 由配置模板表达，不新增 Telegram 专用代码。
- 可选提供通用 `event metadata`（source、received_at、event_id、attempt），供任何下游模板使用。

### G-05：保留现有安全边界

- 默认无宿主端口、非 root、只读根文件系统、独立 egress。
- Runtime 专用的 source 配置不应进入通用示例配置；通用仓库只提供能力和示例。

## 6. Runtime 自身的 source 约定

Runtime 的 `config/general-webhook.yaml.example` 定义三个可选 source：

| source | 生产者 | 默认状态 | 消息类别 |
| --- | --- | --- | --- |
| `container-resource` | `docker-status-monitor` | 核心 | `resource` |
| `container-status` | `docker-status-monitor` | 核心 | `status` |
| `container-log` | `fluent-bit` | logs profile | `log` |

统一消息首行：

```text
🖥 [${HOST_LABEL}][resource][warn] sillytavern CPU
```

后续字段至少包括：`service`、`severity`、`metric/event`、`message`、`observed_at`、`dedupe_key`。

每个 source 使用独立 Token。Runtime 配置只引用 `${HOST_LABEL}`、`${TG_CHAT_ID}`、`${TG_TOPIC_ID}` 等环境变量，不把本机值写进仓库模板。

## 7. 分阶段执行计划与完成条件

### P0：前期文档（当前阶段）

产物：

- `README.md`
- `RUNTIME_PLAN.md`
- `NETWORK_TOPOLOGY.md`

完成条件：仓库边界、默认/可选服务、网络方向、上游修改范围和本机更新流程得到确认。

### P1：建立远端仓库骨架

产物：

- 新 Runtime 远端仓库；
- General Webhook submodule；
- `.env.example`、`.gitignore`、目录骨架；
- `docker-compose.yaml` 的服务名和 profile 骨架；
- `COMPATIBILITY.md` 记录 Runtime 与 Webhook revision。

完成条件：一台没有现有业务的测试机可以 clone、填写最小 `.env`、执行 `config -q`，且不会读写生产数据。

### P2：General Webhook 通用能力

按 G-01～G-04 实现和测试，不加入任何 `tokyo`、话题 361 等主机专用值。

完成条件：上游单元测试通过；能校验配置；单事件和批量事件协议有固定测试夹具；旧的通用 webhook 示例仍可用。

### P3：核心 Runtime（默认无日志）

实现 `general-webhook`、`docker-api-proxy`、`docker-status-monitor`；Fluent Bit 不启动。

完成条件：

- CPU/MEM 计算通过受控压测；
- start/die/restart/oom/health 事件可去重并有 recovery；
- Webhook 重启后队列和状态可恢复；
- 无宿主端口；
- Docker API 写接口被代理拒绝。

### P4：当前主机辅助验证

只在现有机器上做灰度，不替换旧服务：

1. `runtime-doctor` 检查网络、目录、端口和 `.env`。
2. 使用独立 Runtime 数据目录和唯一容器名。
3. 发一条合成 resource/status 事件到话题 361。
4. 验证前缀为 `🖥 [tokyo]...`。
5. 验证 webhook 停止/恢复、监控服务重启和回滚。

完成条件：通知链路、话题、标签、队列和权限均通过；在用户确认前不迁移现有生产实例。

### P5：可选日志 profile

只在有日志需求的机器启用：

- label/allowlist 定义输入容器；
- 容器重建后自动跟随新日志路径；
- offset 和失败重试持久化；
- 敏感字段脱敏和逐容器限流；
- 通过 G-03 的批量协议送入 Webhook。

完成条件：没有 `fluent-bit` 时核心 Runtime 完全正常；启用/停用 logs profile 不影响核心网络和数据。

### P6：生产迁移和新机器复用

产物：`UPDATE.md`、备份/回滚步骤、支持矩阵和首次安装检查表。

完成条件：

- `git pull` 不覆盖主机 `.env`/`local/`；
- 更新前可记录和恢复两个 Git revision；
- 新机器只需完成 Bootstrap 前置条件即可复用同一流程；
- 旧的 `app-internal` 连接和现有服务迁移有明确窗口与回滚路径。

## 8. 多级协同和责任矩阵

| 层级 | 负责内容 | 不负责内容 | 更新方式 |
| --- | --- | --- | --- |
| L0 宿主机 Bootstrap | Docker Engine、网络、数据目录、Secret、备份、UFW | Runtime 业务逻辑 | 主机脚本/运维手册 |
| L1 General Webhook 上游 | 通用接收、鉴权、队列、批量协议、通用 HTTP action | HOST_LABEL、机器网络名、TG 话题 | 上游 tag/commit |
| L2 Runtime 仓库 | Compose、Dockerfile、状态监控、可选日志适配、Webhook source 模板 | 每台机器的 Secret | Runtime commit/tag |
| L3 主机本地配置 | `HOST_LABEL`、Token、Topic、阈值、可选日志 allowlist | 修改通用源码 | `.env`/`local/`，不进 Git |
| L4 App 仓库 | healthcheck、日志格式、可选事件生产、监控 label | Docker API 权限和 Telegram | 各 App Compose |
| L5 通知运营 | Bot、超级群组、话题、限流、成员权限 | 容器采集逻辑 | Telegram/运维变更 |

更新顺序固定为：

```text
General_Webhook 上游变更
        ↓ 兼容性测试
Runtime 更新 submodule 与 Compose
        ↓ 本机 doctor / build / canary
主机滚动更新
        ↓
App 按契约接入或启用 logs profile
```

## 9. 当前不纳入第一版

- 预构建镜像仓库或跨机器镜像分发；
- 默认启用 Fluent Bit；
- Prometheus、Loki、全量日志存储；
- Docker 网络带宽/流量时序监控；
- 将所有 App 强制加入监控网络；
- 把 Telegram 或 `HOST_LABEL` 写死进 General Webhook 通用代码。

如果“网络监控”实际指带宽、连接数或丢包，而不是网络隔离和服务可达性，应另立一个 metrics 方案，不并入这版 Runtime 基础层。

## 10. 前期讨论门槛

进入 P1 前只需要确认以下五项：

1. 远端仓库是否采用建议名 `MetroGenes/Runtime`；
2. General Webhook 是否采用 submodule 固定 revision；
3. 默认状态监控是否包含 lifecycle/health/OOM，而不仅是 CPU/MEM；
4. `monitor-internal` 是否迁移为真正的 Docker internal 网络；
5. 日志 profile 是否按 label opt-in。

确认这五项后，才进入文件骨架和 Compose 实现，不提前修改现有生产配置。
