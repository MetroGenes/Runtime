# Runtime 网络与权限骨架

> 版本：0.1  
> 日期：2026-07-17  
> 性质：目标拓扑；P1 Compose 已声明对应网络与服务成员，生产迁移仍按计划分阶段。  
> 配套计划：[RUNTIME_PLAN.md](RUNTIME_PLAN.md)

## 1. 边界目标

Runtime 使用多个小权限容器完成单机状态监控和通知，不把“一个 Compose”误解为“一个容器”或“一个网络”。

必须满足：

1. 只有 Docker API Proxy 直接接触 `/var/run/docker.sock`。
2. Docker 状态监控能观察容器，但不能访问 Telegram 或公网。
3. General Webhook 能接收内部告警并访问 Telegram，但不能观察或控制 Docker。
4. Fluent Bit 默认不启动；启用时也不能获得 Telegram 出站网络。
5. Runtime 不加入 `edge-nginx`，不发布宿主机端口。
6. 被动采集的 App 不需要加入监控网络；只有主动发送事件的 App 才加入。

## 2. 总体拓扑

```text
                                      Internet
                                         |
                              api.telegram.org:443
                                         ^
                                         |
                           runtime-egress (bridge)
                           仅 general-webhook 加入
                                         |
                         +---------------+----------------+
                         |        general-webhook          |
                         |  no Docker socket / no HostPort |
                         |  SQLite outbox / HTTP actions   |
                         +---------------+----------------+
                                         ^
                                         | POST /webhook/*
                    monitor-internal (bridge, Internal=true)
                        ^                ^                 ^
                        |                |                 |
        +---------------+----+     +-----+------+    +-----+----------------+
        | docker-status-monitor |   | fluent-bit |    | approved app producer|
        | resource + lifecycle  |   | [logs only]|    |      [optional]      |
        +------------+----------+   +-----+------+    +----------------------+
                     |                    |
                     | Docker GET/events  | Docker metadata GET
                     v                    v
                     docker-observe (bridge, Internal=true)
                                      |
                             +--------+---------+
                             | docker-api-proxy |
                             | only GET/observe |
                             +--------+---------+
                                      |
                         /var/run/docker.sock
                                      |
                              Docker Engine

  Optional log data path when logs profile is enabled:

  Docker json-file / approved host log directories --read-only--> fluent-bit
```

网络之间没有路由转发。`general-webhook` 同时拥有内部入口网和出站网，不代表其它 `monitor-internal` 成员能够借它访问公网。

## 3. 与业务网络的关系

```text
Internet
   |
edge-nginx  <--------------------------- 只处理公网/本机反代
   |
App networks (app-internal / database networks)
   |
App containers
   |
   +-- 被动 CPU/MEM/lifecycle 观察：无需增加网络
   |
   +-- 被动日志采集：按 logs profile 的日志契约，无需加入 webhook 网络
   |
   +-- 主动 POST 自定义事件：仅该 App 额外加入 monitor-internal
```

禁止仅仅为了监控 CPU、内存或容器状态，就让数据库、Redis、普通 App 加入 `monitor-internal`。

## 4. 网络定义与所有权

| 网络 | 驱动/属性 | 所有者 | 成员 | 用途 |
| --- | --- | --- | --- | --- |
| `monitor-internal` | bridge，`Internal=true`，external | 宿主机 Bootstrap | Webhook、status monitor、可选 Fluent Bit、批准的事件生产者 | 内部告警入口 |
| `docker-observe` | bridge，`Internal=true` | Runtime Compose | Docker API Proxy、status monitor、可选 Fluent Bit | 受限 Docker 观察 API |
| `runtime-egress` | 普通 bridge，无 HostPort | Runtime Compose | 仅 General Webhook | Telegram/其它批准 HTTP action 出站 |
| `edge-nginx` | 保持现状 | Edge 层 | Nginx 和明确需要反代的 App | 公网/本机入口 |
| `app-internal` | 保持业务用途 | App 层 | 业务服务 | App 间通信，不再承担 Runtime 告警平面 |

### 为什么 `monitor-internal` 由宿主机预创建

它是多个 Compose 项目可能共同使用的稳定边界：Runtime 使用它接收事件，App Compose 可以按需声明为 external。Runtime 执行 `down` 时不应自动删除这个网络。

创建或验证逻辑必须幂等：

```sh
network_name=monitor-internal
if docker network inspect "$network_name" >/dev/null 2>&1; then
  test "$(docker network inspect --format '{{.Internal}}' "$network_name")" = true
else
  docker network create --driver bridge --internal "$network_name"
fi
```

如果同名网络存在但 `Internal=false`，Bootstrap 必须失败。Docker 不能原地修改该属性，应另建新网络或安排停机重建，不能静默复用。

## 5. 服务权限矩阵

| 能力 | general-webhook | docker-api-proxy | docker-status-monitor | fluent-bit（可选） |
| --- | --- | --- | --- | --- |
| 真实 Docker Socket | 禁止 | 只读挂载，但视为高权限 | 禁止 | 禁止 |
| Docker 观察 API | 不需要 | 提供 allowlist | 允许 | 仅需要 metadata 时允许 |
| Docker 写 API | 禁止 | 必须拒绝 | 禁止 | 禁止 |
| `monitor-internal` | 是 | 否 | 是 | 是 |
| `docker-observe` | 否 | 是 | 是 | 按输入模式决定 |
| `runtime-egress` | 是 | 否 | 否 | 否 |
| 宿主机端口 | 无 | 无 | 无 | 无 |
| 持久写目录 | Webhook SQLite | 无 | 告警/去重状态 | offset 和 buffer |
| 宿主日志目录 | 禁止 | 禁止 | 禁止 | 启用时只读 allowlist |
| root 用户 | 禁止 | 仅 Socket 权限确有需要时 | 禁止 | 优先禁止；文件权限不足时单独评审 |
| Linux capabilities | drop ALL | 最小集合/优先 drop ALL | drop ALL | drop ALL |
| 根文件系统 | read-only | read-only | read-only | read-only |

说明：`docker.sock:ro` 只限制文件系统挂载，不足以限制 Docker API 方法。因此真正的权限边界是 Proxy 的 HTTP method/path allowlist，而不是 `:ro` 字样。

## 6. Docker API Allowlist 骨架

第一版状态监控只需要观察接口：

```text
ALLOW  GET /_ping
ALLOW  GET /version
ALLOW  GET /info                     # 仅确有需要时
ALLOW  GET /containers/json
ALLOW  GET /containers/{id}/json
ALLOW  GET /containers/{id}/stats
ALLOW  GET /events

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

实现时必须通过负向测试证明写接口被拒绝，不能只检查正常的 Stats 请求成功。

## 7. 连接许可矩阵

| 来源 | 目标 | 端口/协议 | 默认 | 说明 |
| --- | --- | --- | --- | --- |
| status monitor | Docker API Proxy | TCP 2375 / HTTP | 允许 | 仅 `docker-observe` 内可达 |
| status monitor | General Webhook | TCP 8080 / HTTP | 允许 | resource/status source，独立 token |
| Fluent Bit | Docker API Proxy | TCP 2375 / HTTP | 可选 | 仅动态 metadata 需要时 |
| Fluent Bit | General Webhook | TCP 8080 / HTTP | logs profile | log source，独立 token |
| 批准的 App | General Webhook | TCP 8080 / HTTP | 按需 | App 必须显式加入 `monitor-internal` |
| General Webhook | Telegram API | TCP 443 / HTTPS | 允许 | 通过 `runtime-egress` |
| General Webhook | Docker API Proxy | 任意 | 禁止 | 无共同网络 |
| status/Fluent Bit | Internet | 任意 | 禁止 | 没有 egress 网络 |
| Docker API Proxy | General Webhook | 任意 | 禁止 | 无共同网络 |
| 数据库/Redis | Runtime | 任意 | 禁止 | 不加入 Runtime 网络 |

## 8. 默认核心 profile

```text
docker compose up -d --build

启动：
  - general-webhook
  - docker-api-proxy
  - docker-status-monitor

不启动：
  - fluent-bit
```

核心状态监控范围：

- CPU/MEM 阈值；
- start、die、restart、destroy；
- OOMKilled；
- health `healthy/unhealthy`（App 必须定义 healthcheck）；
- warn/critical/recovery；
- 去重、迟滞、冷却和持久状态。

状态监控默认按 label opt-in；Runtime 自身容器和临时构建容器默认排除。

建议 App 标签骨架：

```yaml
labels:
  io.metrogenes.runtime.monitor: "true"
  io.metrogenes.runtime.service: "sillytavern"
  io.metrogenes.runtime.lifecycle: "true"
```

标签名在实现阶段一次确定，之后作为跨仓库契约保持兼容。

## 9. 可选 logs profile

启用方式：

```sh
COMPOSE_PROFILES=logs docker compose up -d --build
```

启用后增加 `fluent-bit`，但不改变核心服务网络权限。

### 日志输入优先级

1. 容器 stdout/stderr，Docker 使用受支持的 logging driver；
2. 明确批准的宿主日志目录只读挂载；
3. Fluent Forward 输入作为后续适配接口。

禁止默认扫描并上报所有容器日志。每个输入必须通过 label 或本机 allowlist 明确启用。

建议标签骨架：

```yaml
labels:
  io.metrogenes.runtime.logs: "error"
  io.metrogenes.runtime.service: "new-api"
  io.metrogenes.runtime.log-parser: "json"
```

### 日志权限和可靠性

- Fluent Bit 只读日志源；
- offset DB 和 filesystem buffer 使用独立持久目录；
- 容器重建后能重新发现日志源；
- Webhook 不可用时先落 buffer，不直接丢弃；
- 发送前脱敏 Authorization、Cookie、Token 和已知密钥格式；
- 按 service/dedupe key 限流，不能使用一个全局阈值压掉其它服务；
- Runtime 自身日志默认排除，避免告警环路。

## 10. Telegram 通知路径

```text
source event
   ↓ token auth
General Webhook durable queue
   ↓ generic HTTP action
POST https://api.telegram.org/bot${TG_BOT_TOKEN}/sendMessage

chat_id:           -1003811007385
message_thread_id: 361
text:              🖥 [tokyo][resource][warn] sillytavern CPU
```

变量来自本机 `.env`：

- `HOST_LABEL`
- `TG_CHAT_ID`
- `TG_TOPIC_ID`
- `TG_BOT_TOKEN`

General Webhook 上游只负责通用 JSON 模板插值，不识别 `tokyo`，也不硬编码 Telegram 群组。

如果多台机器复用同一 Bot Token，任一机器泄露都会扩大到同一个 Bot 的权限范围。首期可以接受，但应记录 Token 轮换步骤；更严格时可以让不同信任域使用不同 Bot，仍发送到同一群组和话题。

## 11. App 主动事件接入骨架

只有需要主动上报业务事件的服务才增加：

```yaml
services:
  app:
    networks:
      - app-network
      - monitor-internal
    environment:
      WEBHOOK_URL: http://general-webhook:8080/webhook/<approved-source>
      WEBHOOK_TOKEN_FILE: /run/secrets/<source-token>

networks:
  app-network:
    external: true
  monitor-internal:
    external: true
    name: monitor-internal
```

接入 App 不获得 `runtime-egress` 或 `docker-observe`。加入 internal 网络也不能对抗拥有 Docker daemon 管理权限的用户，因此 Docker 组权限仍按 root 权限管理。

## 12. 主机实例化映射

以当前网络命名为例，目标映射是：

| 当前名称 | 目标用途 | 动作 |
| --- | --- | --- |
| `edge-nginx` | 对外暴露 App | 保留，不接 Runtime |
| `app-internal` | App 通讯网桥 | 保留，逐步移出 Webhook/Monitor |
| `monitor-internal` | Runtime 告警入口 | 检查 `Internal=true` 后复用；否则计划重建 |
| `bridge` | Docker 默认网 | Runtime 不显式使用 |
| `host` / `none` | Docker 内置 | Runtime 不使用 |
| `docker-observe` | Docker 观察 API | 由 Runtime Compose 新建 |
| `runtime-egress` | Webhook 出站 | 由 Runtime Compose 新建 |

网络 ID 是临时值，不写入配置或文档契约；只依赖稳定网络名和属性。

## 13. 部署前 Doctor 检查项

`runtime-doctor.sh` 最终至少检查：

1. Docker Engine 和 Compose 版本满足要求；
2. `HOST_LABEL`、Chat ID、Topic ID 和必需 Token 非空且格式正确；
3. `.env` 权限不宽于 `0600`；
4. `monitor-internal` 存在且 `Internal=true`；
5. 数据目录存在、UID/GID 和权限正确；
6. Runtime Compose 无 `ports`/`network_mode: host`；
7. 只有 API Proxy 挂载 Docker Socket；
8. 默认 profile 不启动或挂载 Fluent Bit 日志源；
9. 本机没有另一个 General Webhook 实例共享同一 SQLite；
10. 本次部署的 Runtime/Webhook Git revision 已记录。

## 14. 无法由本机 Runtime 覆盖的故障

以下故障不能依靠同一台机器上的 Telegram Webhook 自行报告：

- 宿主机断电；
- 整机网络中断；
- Docker daemon 完全不可用；
- Runtime 所在磁盘完全损坏；
- Telegram Bot 被封禁或 Token 失效。

这不是增加本机容器能解决的问题。生产成熟阶段应由另一台机器提供 heartbeat/dead-man 检查，但不纳入第一版 Runtime。
