# Runtime 网络与权限拓扑

> 版本：0.4
> 日期：2026-09-05
> 当前平台：Debian 12（bookworm）
> 当前范围：General Webhook、Docker API Proxy、状态/性能监控，以及默认关闭的
> Vector / Fluent Bit 外部日志 adapter profile。

配套计划：[RUNTIME_PLAN.md](RUNTIME_PLAN.md)

## 1. 边界目标

Runtime 使用多个小权限容器完成单机性能监控和通知。“一个 Compose”表示统一编排，不表示把所有权责放进一个容器或一个网络。

当前必须满足：

1. 只有 `docker-api-proxy` 直接接触 `/var/run/docker.sock`；
2. `docker-status-monitor` 能读取受限 Docker observe API，但不能访问公网；
3. `general-webhook` 能接收内部事件并访问 Telegram，但不能访问 Docker API；
4. Runtime 不加入 `edge-nginx`，不发布任何宿主机端口；
5. 普通 App 不因被动性能监控而加入 Runtime 网络；
6. 日志采集默认不启动；启用时只能选择一个 adapter，并只读挂载显式批准的
   `LOG_INPUT_DIR`，不得挂载 Docker 日志根目录；
7. 所有服务使用非 root、只读根文件系统、最小资源和 capability 边界。

## 2. 当前运行拓扑

```text
                                      Internet
                                         |
                              api.telegram.org:443
                                         ^
                                         |
                           runtime-egress (bridge)
                           only general-webhook
                                         |
                         +---------------+----------------+
                         |        general-webhook          |
                         | no Docker socket / no HostPort  |
                         | SQLite outbox / generic actions |
                         +---------------+----------------+
                                         ^
                                         | POST /webhook/*
                    monitor-internal (external, Internal=true)
                         ^                               ^
                         |                               |
             +-----------+-----------+          +--------+---------+
             | docker-status-monitor |          | selected adapter |
             | host/container checks |          | vector/fluent-bit|
             +-----------+-----------+          +--------+---------+
                         |
                         | Docker observe GET
                         v
                docker-observe (Internal=true)
                         |
                +--------+---------+
                | docker-api-proxy |
                | method/path ACL  |
                +--------+---------+
                         |
                /var/run/docker.sock
                         |
                   Docker Engine

Host log input for the optional adapter (one profile at a time):
  approved LOG_INPUT_DIR/<service>/* -- read-only bind --> selected adapter
  adapter state/buffer stays in its own Runtime data directory.

Host metric read-only mounts into docker-status-monitor:
  /proc/stat
  /proc/meminfo
  /proc/loadavg
  RUNTIME_DATA_ROOT (filesystem usage only)
```

三个 Docker 网络之间没有路由转发。Webhook 同时加入内部入口网和出站网，不代表其它 `monitor-internal` 成员可以借它访问公网。

## 3. 网络定义与所有权

| 网络 | 驱动/属性 | 所有者 | 当前成员 | 用途 |
| --- | --- | --- | --- | --- |
| `monitor-internal` | bridge、`Internal=true`、external | 宿主机 Bootstrap | Webhook、status monitor、已启用的一个 log adapter | 稳定内部事件入口 |
| `docker-observe` | bridge、`Internal=true` | Runtime Compose | API Proxy、status monitor | Docker 观察平面 |
| `runtime-egress` | 普通 bridge、无 HostPort | Runtime Compose | 仅 Webhook | Telegram/批准的 HTTP action 出站 |
| `edge-nginx` | 保持现状 | Edge 层 | Nginx、明确公开的 App | 公网入口，与 Runtime 隔离 |
| `app-internal` | 保持业务用途 | App 层 | 业务服务 | App 内部通信，与 Runtime 权责分离 |

### 3.1 `monitor-internal` 为什么由宿主机创建

它由宿主机预先创建并保持稳定，供 Runtime 核心服务和所选日志 adapter 连接。
Runtime 执行 `docker compose down` 时不得删除它，也不得由业务 App 当作通用入口网络。

Bootstrap 的幂等语义：

```text
不存在：创建 bridge + Internal=true
已存在且 Internal=true：复用
已存在但 Internal=false：失败，要求维护窗口重建
```

Docker 不能原地修改网络的 `Internal` 属性，脚本不得静默接受错误网络。

### 3.2 Compose 自有网络

`docker-observe` 和 `runtime-egress` 由 Runtime Compose 创建和删除。它们不能声明为 external，也不能被普通 App 当作通用业务网络。

## 4. 与业务网络的关系

```text
Internet
   |
edge-nginx
   |
App networks (app-internal / database networks)
   |
App containers
   |
   +-- CPU/MEM/health/lifecycle 被动观察：不增加网络
   |
   +-- 日志输入：App 写入经批准的 LOG_INPUT_DIR 子目录，由 adapter 只读采集
```

数据库、Redis 和普通 App 不得仅为性能监控或日志读取加入 `monitor-internal` 或
`docker-observe`。日志 adapter 只加入 `monitor-internal`，不获得 Docker API。

## 5. 当前服务权限矩阵

| 能力 | general-webhook | docker-api-proxy | docker-status-monitor |
| --- | --- | --- | --- |
| 真实 Docker Socket | 禁止 | 只读 bind，但仍视为高权限 | 禁止 |
| Docker observe API | 不需要 | Bearer token + allowlist | 允许 |
| Docker write API | 禁止 | 必须拒绝 | 禁止 |
| `monitor-internal` | 是 | 否 | 是 |
| `docker-observe` | 否 | 是 | 是 |
| `runtime-egress` | 是 | 否 | 否 |
| 宿主机端口 | 无 | 无 | 无 |
| 持久写目录 | Webhook SQLite | 无 | 告警/去重状态 |
| 宿主 `/proc` | 禁止 | 禁止 | 三个明确文件只读 |
| Runtime 数据根 | 自己的数据子目录可写 | 禁止 | 根路径只读，用于 `statfs` |
| 宿主日志目录 | 禁止 | 禁止 | 禁止 |
| root 用户 | 禁止 | 禁止，使用 supplementary Docker GID | 禁止 |
| Linux capabilities | drop ALL | drop ALL | drop ALL |
| 根文件系统 | read-only | read-only | read-only |

启用的 Vector / Fluent Bit 还必须满足同一安全基线：非 root、read-only、drop ALL、
无 HostPort、只加入 `monitor-internal`；输入挂载为单个只读 `LOG_INPUT_DIR`，状态目录
独立可写且有磁盘上限。两者均使用外部发布镜像，Runtime 不在仓库内重烘焙采集器。

`docker.sock:ro` 只限制挂载点的文件系统操作，不能限制 Docker API 方法。Proxy 的 HTTP method/path allowlist 才是真正的 Docker 权限边界。
若 Proxy 进程本身被攻破，进程仍可直接使用 Socket；allowlist 只约束经过其 HTTP handler 的请求，因此 Proxy 镜像、依赖和网络成员仍必须视为高敏边界。

## 6. Docker API allowlist

当前观察接口：

```text
ALLOW  GET/HEAD /_ping
ALLOW  GET/HEAD /version
ALLOW  GET/HEAD /info (projected)
ALLOW  GET/HEAD /containers/json
ALLOW  GET/HEAD /containers/{id-or-name}/json
ALLOW  GET/HEAD /containers/{id-or-name}/stats
ALLOW  GET/HEAD /events

DENY   POST *
DENY   PUT *
DENY   PATCH *
DENY   DELETE *
DENY   /containers/{id}/exec
DENY   /build
DENY   /images/*
DENY   /volumes/*
DENY   /networks/*
DENY   /plugins/*
DENY   /swarm/*
```

每个请求都需要独立的 `DOCKER_API_TOKEN` Bearer token。`/info`、`/containers/{id}/json`、
`/containers/json`、`/events` 和 `/containers/{id}/stats` 均经过字段投影。Proxy 只返回监控
所需的引擎、运行状态、CPU/内存限制及三个 Runtime label；明确剥离 `Config.Env`、命令、
挂载和非 opt-in 容器。不得把 Secret 放入 label。

每次变更必须同时验证：

- 正向：ping、容器列表、inspect 和 stats 可用；
- 负向：容器创建/停止、exec、build、image、volume 和 network API 被拒绝；
- 可达性：只有 `docker-observe` 成员能解析 Proxy；
- Socket GID：容器 supplementary group 与宿主 Socket 实际 GID 一致。

未来组件不能因为接入 Runtime 就自动获得整个 allowlist。确需新的 observe 路径时必须逐项评审并增加负向测试。

## 7. 当前连接许可矩阵

| 来源 | 目标 | 端口/协议 | 状态 | 说明 |
| --- | --- | --- | --- | --- |
| status monitor | Docker API Proxy | TCP 2375 / HTTP | 允许 | 仅 `docker-observe` 内可达，使用独立 `DOCKER_API_TOKEN` |
| status monitor | General Webhook | TCP 8080 / HTTP | 允许 | resource/status source，独立 token |
| App | General Webhook | TCP 8080 / HTTP | 禁止作为 Runtime source | App 自定义事件由 App 自身通知系统管理 |
| General Webhook | Telegram API | TCP 443 / HTTPS | 允许 | 通过 `runtime-egress` |
| General Webhook | Docker API Proxy | 任意 | 禁止 | 无共同网络 |
| status monitor | Internet | 任意 | 禁止 | 所在网络均 Internal |
| Docker API Proxy | General Webhook | 任意 | 禁止 | 无共同网络 |
| database/Redis | Runtime | 任意 | 禁止 | 默认不加入 Runtime 网络 |

## 8. 性能与状态数据路径

### 8.1 宿主性能

status monitor 通过明确只读挂载读取：

- `/proc/stat`：CPU total/idle delta 与 host CPU 数；
- `/proc/meminfo`：MemTotal、MemAvailable；
- `/proc/loadavg`：1 分钟 load，并按 CPU core 归一化；
- `RUNTIME_DATA_ROOT`：所在文件系统使用率。

Doctor 另行检查 rootfs、Runtime 数据盘、DockerRootDir 的容量和 inode，以及 Swap 是否存在。持续 monitor 当前不替代这些一次性检查。

### 8.2 容器 opt-in

```yaml
labels:
  io.metrogenes.runtime.monitor: "true"
  io.metrogenes.runtime.service: "sillytavern"
  io.metrogenes.runtime.lifecycle: "true"
```

`monitor=true` 是主 opt-in，lifecycle 默认随之启用；只有显式设置 `io.metrogenes.runtime.lifecycle=false` 才关闭 start/restart/die/destroy/health/OOM。示例保留显式 `true` 以声明 App 预期。

当前轮询观察仍存在于 Docker 列表中的 running、exited、restarting、health 和 OOM 状态；同时通过 Proxy 持续消费 Docker `/events`，补充 start、restart、die、OOM、health 与容器删除后的 `destroy` 事件。重放游标使用 `timeNano`，成功后推进 1ns，投递失败时保留失败事件作为包含式重放边界；旧秒级游标自动迁移。成功读取事件会把退避复位到 1s，healthcheck 同时要求轮询新鲜且 events 流已连接。

warn、critical、冷却、严重度升级和 recovery 计数均持久化。CPU/MEM/DISK/LOAD 默认连续三个健康采样才恢复；destroy/孤儿对账立即清理 CPU、MEM、health 和 OOM 活跃状态。

## 9. 可插拔日志 adapter

Runtime 提供两个默认关闭、互斥的 profile：

| profile | 外部镜像 | 定位 | 状态目录 |
| --- | --- | --- | --- |
| `log-fluent-bit` | `fluent/fluent-bit@sha256:<verified>` | 轻量 tail/filter/HTTP | `FLUENT_BIT_DATA_DIR` |
| `log-vector` | `timberio/vector@sha256:<verified>` | 中等资源、VRL/磁盘 buffer | `VECTOR_DATA_DIR` |

选择 profile 后，Bootstrap 会补齐对应配置和目录，Doctor 会检查 profile、source、token、
挂载和资源上限；Compose 不会同时启动两个 adapter。

```text
approved read-only LOG_INPUT_DIR/<service>/*
             |
             v
selected external log adapter (Vector or Fluent Bit)
             |
             | normalized, redacted events
             v
monitor-internal -> General Webhook

optional Docker metadata:
future log adapter -> docker-observe -> Docker API Proxy
                     only after a separate allowlist review
```

当前实现不需要 Docker metadata：service 身份来自 `LOG_INPUT_DIR/<service>` 路径；因此
adapter 不挂 Docker Socket，也不挂 `/var/lib/docker/containers`。App 将需要上报的日志写入
自己的输入子目录，未被批准的文件不会进入采集器。

adapter 使用外部烘焙好的镜像，Runtime 只维护 Compose 安全边界、配置模板和标准事件转换。
App 自身或 App sidecar 的自定义事件仍由 App 仓库及其通知系统管理，不进入 Runtime source。

无论选择什么实现，都必须满足：

1. 默认不启动，每个输入由 label 或主机 allowlist 显式批准；
2. 不直接访问公网或 Telegram；
3. 不直接挂 Docker Socket；
4. 日志源只读，状态目录独立可写；
5. 失败时有持久缓冲、背压、重试和逐 service 限流；
6. 入队前脱敏 Authorization、Cookie、Token 和已知 Secret；
7. Runtime 自身日志默认排除；
8. 输出遵循 [docs/CONTAINER_LOG_CONTRACT.md](docs/CONTAINER_LOG_CONTRACT.md)，不把 adapter 私有字段写成 Runtime 核心契约；
9. 启用、停用和删除 adapter 不影响三个核心服务及其网络。

## 10. Telegram 通知路径

```text
source event
   ↓ X-Webhook-Token
General Webhook durable queue
   ↓ generic HTTP action
Telegram Bot API / sendMessage

chat_id:           <TG_CHAT_ID>
message_thread_id: <TG_TOPIC_ID>
text prefix:       🖥 [HOST_LABEL][category][severity]
```

固定到 Runtime 配置的是事件字段和消息模板，不是 Telegram 专用业务代码。Bot Token、source token 和真实 `HOST_LABEL` 只存在于主机 `.env`。

## 11. 固定 source 与日志输入

当前核心配置只允许 `container-resource` 与 `container-status`；启用任一日志 profile 时
追加固定的 `container-log` source。Runtime 不提供 App 主动事件 source，也不允许业务容器
为了发送自定义事件加入 `monitor-internal`；这类事件由 App 自身通知系统管理。

## 12. 当前主机网络映射

| 当前名称 | Runtime 用途 | 动作 |
| --- | --- | --- |
| `edge-nginx` | 无 | 保留，不接 Runtime |
| `app-internal` | 无 | 保留为业务通信网 |
| `monitor-internal` | 稳定事件入口 | Bootstrap 验证 `Internal=true` 后复用 |
| `bridge` | 无 | Runtime 不显式使用 |
| `host` / `none` | 无 | Runtime 核心服务不使用 |
| `docker-observe` | Docker 观察平面 | Runtime Compose 创建 |
| `runtime-egress` | Webhook 出站 | Runtime Compose 创建 |

网络 ID 是临时值，不写入配置契约；只依赖稳定网络名、属性和成员规则。

## 13. Doctor 检查边界

当前 Doctor 应验证：

1. Debian 12、cgroup v2、Docker Engine 和 Compose；
2. CPU、MemAvailable、load/core、Swap 状态；
3. rootfs、Runtime 数据目录和 DockerRootDir 的容量与 inode；
4. `HOST_LABEL`、Chat ID、Topic ID、Token 和非零 UID/GID 格式；
5. `.env` 权限不宽于 `0600`，且不执行 dotenv；
6. 数据路径位于 `RUNTIME_DATA_ROOT` 下，目录 owner/mode 正确；
7. `monitor-internal` 存在且 `Internal=true`；
8. Compose 没有 HostPort、`network_mode: host`、`pid: host`、`ipc: host` 或 privileged，且各服务满足 non-root、read-only、drop ALL、no-new-privileges 与固定网络成员关系；
9. 只有 API Proxy 以精确、只读 bind 挂载 Docker Socket；禁止通过 `/run`、`/var/run` 或宿主根目录旁路；
10. 当前 Compose 只有三个核心服务，或加上选中的一个日志 adapter；日志输入仅为单个只读挂载；
11. 本机 Webhook 路由配置只使用环境 Secret 引用；core profile 恰为两个 source，log profile
    恰为三个 source；
12. 日志 adapter 配置、独立 token、缓冲目录和资源上限与 profile 一致；
13. Runtime revision 与兼容性表、启用镜像 digest 一致，并输出完整 revision。

Doctor 不是运行时健康监控。Proxy Socket 可读、status monitor 最近一次采样成功、Webhook 队列可写和 Telegram 可达仍需要 healthcheck/canary 验证。

## 14. 同机 Runtime 无法覆盖的故障

同一台机器上的 Runtime 无法可靠自行报告：

- 宿主机断电；
- 整机网络中断；
- Docker daemon 完全不可用；
- 磁盘故障导致 Runtime 与 Webhook 同时不可写；
- Telegram Bot 被封禁、移出群组或 Token 被撤销且本机通知路径完全失效。

这些故障需要由 General Webhook 的外部部署或基础设施监控覆盖；本 Runtime 不提供独立心跳服务。
