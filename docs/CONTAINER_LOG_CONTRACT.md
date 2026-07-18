# 未来日志事件扩展契约

> 状态：仅设计端口，当前版本不实现
> 适用平台：未来实现仍需单独声明，不自动继承 Runtime 的 Debian 12 认证
> 原则：固定最小事件与权限边界，不固定采集器、协议、profile 或存储产品

## 1. 当前事实

当前 Runtime：

- 没有日志采集 service；
- 没有日志 Compose profile；
- 没有任何 Webhook 日志 source；
- 没有日志 source token；
- 没有 offset、buffer 或索引目录；
- 没有挂载 Docker 或宿主日志目录；
- 不会扫描或发送任何容器日志。

因此本文件不能作为“启用日志功能”的操作手册。它只定义未来实现进入 Runtime 前必须满足的接口和验收条件。

## 2. 开放实现边界

未来事件生产者可以是：

- 独立日志 agent；
- App sidecar；
- App 自身的结构化事件输出；
- 读取明确批准文件的主机适配器；
- 接收某种转发协议的网关；
- 其它通过安全评审的实现。

Runtime 不预先决定：

- 使用哪个项目或语言；
- 从 stdout/stderr、文件、socket、logging driver 或远端协议读取；
- 单事件、JSON array、NDJSON 或其它批量传输；
- offset、buffer、索引和长期存储实现；
- 是否以及如何使用 Compose profile；
- 是否需要 Docker metadata。

选择具体实现时必须新增 ADR，而不是直接把产品假设写回核心拓扑。

若生产者由 Runtime 仓库负责部署，则必须容器化、由仓库内 Dockerfile 构建，并作为默认关闭的可选 service 进入现有 `docker-compose.yaml`。App 原生生产者和 App sidecar 仍归各自 App 仓库管理，不复制进 Runtime。

## 3. 标准输出事件

未来 adapter 应把输入转换为供应商中立的 JSON。最小建议形态：

```json
{
  "schema_version": "runtime.log.v1",
  "category": "log",
  "severity": "warn",
  "service": "new-api",
  "container": "new-api-1",
  "message": "redacted log line or bounded summary",
  "observed_at": "2026-07-18T06:00:00Z",
  "dedupe_key": "new-api.log.error.fingerprint"
}
```

字段约束：

| 字段 | 要求 |
| --- | --- |
| `schema_version` | 必需；不兼容变更必须增加版本。 |
| `category` | 必须为 `log`，用于与 resource/status 分流。 |
| `severity` | 规范化为有限集合，如 `info/warn/critical`；映射策略由 adapter 配置。 |
| `service` | 必需；稳定业务标识，不使用临时容器 ID。 |
| `container` | 可选；能确定来源容器时填写名称或稳定实例标识。 |
| `message` | 必需；已脱敏且有长度上限，可以是单行或聚合摘要。 |
| `observed_at` | 必需；UTC RFC3339。 |
| `dedupe_key` | 必需；由 service、规则和稳定 fingerprint 构成，不包含 Secret。 |

未来可以增加 `stream`、`rule_id`、`fingerprint` 或受限 `attributes`，但必须先定义大小、基数和敏感信息规则。采集器私有字段不得直接成为 Runtime 核心字段。

## 4. 输入 opt-in

所有输入默认关闭。未来实现至少支持以下一种显式批准方式：

- App label；
- 主机本地 allowlist；
- App 自身主动发送到独立 source；
- 版本化的 Runtime 本地配置。

建议 label 只表达业务意图，不绑定具体采集器：

```yaml
labels:
  io.metrogenes.runtime.logs: "error"
  io.metrogenes.runtime.service: "new-api"
  io.metrogenes.runtime.log-format: "json"
```

不得默认扫描所有容器、整个 `/var/log` 或 Docker 数据根目录。

## 5. 权限边界

未来 adapter 必须：

1. 非 root、只读根文件系统、`no-new-privileges`、`cap_drop: ALL`；
2. 不加入 `runtime-egress`，不直接访问 Telegram 或任意公网；
3. 不直接挂载 `/var/run/docker.sock`；
4. 日志输入使用逐路径只读挂载，禁止整机 rootfs 挂载；
5. offset/buffer 使用独立最小可写目录；
6. 仅为向 Webhook 投递标准事件而加入 `monitor-internal`；
7. 只有确需 Docker metadata 且完成单独 allowlist 评审时，才加入 `docker-observe`；
8. 使用独立 source token，不复用 resource/status token。

## 6. 数据安全与可靠性

生产实现必须具备：

- 入队前脱敏 Authorization、Cookie、Token、密码、私钥和本机已知 Secret；
- 单事件和批次大小上限；
- 逐 service/rule 限流，避免一个输入压制全部服务；
- 失败重试、持久 buffer、背压和磁盘上限；
- offset 在重建后可恢复，且不会无界重复发送；
- Runtime 自身服务默认排除，避免递归告警；
- 明确的数据保留、删除和审计策略；
- 对畸形输入、高基数字段和超长行的负向测试。

Webhook 不可用时不能静默丢弃，也不能无限占满主机磁盘。满盘策略必须在 ADR 中明确，例如丢弃优先级、最大保留时间和本地告警方式。

## 7. General Webhook 接口

当前 General Webhook 配置只有 resource/status source。未来日志 source 的名称、鉴权、批量协议和队列限制必须在实现阶段一并版本化。

无论选择何种 adapter：

- Webhook 只接收标准事件，不识别采集器产品；
- Telegram 话题由 Runtime 模板表达，不进入 adapter；
- 单事件与批量 ingestion 都必须有请求大小限制；
- 每个拆分事件需要独立 event id、审计、重试和终态；
- adapter 重试与 Webhook action 重试的责任必须明确，避免重复放大。

## 8. 选型 ADR 必答项

引入任何日志实现前，ADR 必须回答：

1. 哪些主机需要日志功能，默认为什么关闭；
2. 输入来自哪里，最小只读权限是什么；
3. 是否需要 Docker metadata，为什么现有 label/静态配置不足；
4. 如何解析、脱敏、fingerprint、聚合和限流；
5. Webhook 不可用、磁盘将满和 adapter 重启时如何处理；
6. CPU、内存、PIDs、磁盘和网络上限；
7. 如何启用、停用、升级、回滚和彻底卸载；
8. 如何证明不影响 Webhook、Proxy 和 status monitor 三个核心服务；
9. 如何在 Debian 12 上完成构建、权限和真实故障测试；
10. 哪些配置属于 Runtime 仓库，哪些属于主机 `local/`。

只有 ADR、实现、测试和操作文档同时通过，才能在 Compose、`.env.example` 和 Webhook 配置中增加对应 service/source。此前本契约保持为开放扩展端口。
