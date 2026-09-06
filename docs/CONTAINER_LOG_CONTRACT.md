# 日志事件扩展契约

> 状态：Vector 与 Fluent Bit 实现已落地（互斥、默认关闭）
> 平台：Debian 12（bookworm），与 Runtime 主体一致
> 原则：固定最小事件与权限边界，不固定采集器、协议、profile 或存储产品

## 1. 当前事实

当前 Runtime 的日志功能：

- 日志采集 service 为可选 Compose profile：`log-vector`（中等性能）或 `log-fluent-bit`（轻量），默认关闭且只能启用一个；
- Webhook `container-log` source 仅在启用任一 log profile 时配置（模板：`local.example/general-webhook.with-log.yaml`）；
- 日志 token 为 `LOG_WEBHOOK_TOKEN`，与 core token 独立；
- Vector 的 offset/buffer 由 `local/vector/vector.yaml` 控制，Fluent Bit 由 `local/fluent-bit/fluent-bit.conf` 控制；
- 只读取明确批准挂载进 `/var/log/runtime-inputs/` 的日志目录；
- 只发送过滤后的 error/fatal/panic 级日志，且经脱敏处理；两种 adapter 均使用外部发布镜像，Runtime 不重新烘焙采集器。

其余采集器实现仍适用本文件的开放边界。

## 2. 开放实现边界

未来事件生产者可以是：

- 独立日志 agent；
- App sidecar（写入批准的主机输入目录）；
- App 自身的结构化事件输出（由 App 自身系统处理，不进入 Runtime source）；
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

若生产者由 Runtime 仓库负责部署，则必须进入现有 `docker-compose.yaml` 的默认关闭 profile；
采集器本身直接使用经过验证的外部镜像，Runtime 只维护配置、权限和契约。App 原生
生产者和 App sidecar 仍归各自 App 仓库管理，不复制进 Runtime。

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
- App 将批准的错误日志写入主机 `LOG_INPUT_DIR/<service>/`，由选定 adapter 发送到独立 source；Runtime 不接收 App 主动自定义事件。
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

Webhook 不可用时不能静默丢弃，也不能无限占满主机磁盘。当前 Vector/Fluent Bit
都使用有上限的本地状态/缓冲和有限重试；满盘时按 adapter 配置丢弃新事件并保留
核心服务可用。生产变更仍须记录最大保留时间和审计方式。

## 7. General Webhook 接口

当前 General Webhook 配置在 core profile 使用 resource/status 两个 source；启用任一
日志 profile 时追加固定的 `container-log` source。日志 source 的鉴权、事件字段和队列
限制与 adapter 一并版本化。

当前两个 adapter 每个 HTTP 请求发送一个 JSON 事件对象。Vector 必须配合
`batch.max_events: 1` 和 `framing.method: newline_delimited`；Fluent Bit 使用
`Body_Key` / `Headers_Key` 从 Lua 标准化记录逐条发送。两者默认的 JSON 数组封装
与当前 Webhook 的对象字段提取路径不兼容；后续批量 ingestion 需另行设计和验证。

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

本 release 的双 adapter ADR、实现、测试和操作文档已随仓库落地；新增其它采集器仍须
单独 ADR，不能绕过本契约直接加入 Compose、`.env.example` 或 Webhook source。
