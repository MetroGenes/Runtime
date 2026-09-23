# ADR 0002：外部日志 adapter（Vector / Fluent Bit）

> 状态：Accepted
> 日期：2026-09-04
> 平台：Debian 12（bookworm）

## 背景

Runtime 的核心职责是监管宿主机和业务容器资源，并把少量高价值事件送进
General Webhook。日志采集不是每台机器都需要，也不应让 Runtime 获得整棵
Docker 日志树或公网权限。主机需要一个轻量选项和一个功能/缓冲能力更强的选项，
同时保持一个 Compose、一个 Webhook 入口和可回滚的生命周期。

## 决策

提供两个互斥、默认关闭的 Compose profile，直接使用外部烘焙好的镜像：

| profile | 镜像 | 定位 | 默认上限 |
| --- | --- | --- | --- |
| `log-fluent-bit` | `fluent/fluent-bit@sha256:<verified>` | 轻量 tail + Lua 脱敏/逐 service 限流 + HTTP | 0.05 CPU / 64 MiB / 32 PIDs |
| `log-vector` | `timberio/vector@sha256:<verified>` | 中等资源 VRL + 磁盘 buffer | 0.10 CPU / 128 MiB / 64 PIDs |

Runtime 仓库不重建采集器镜像；只维护 Compose 安全边界、配置模板、标准事件
转换和 Bootstrap/Doctor 校验。General Webhook 也作为外部镜像消费，Telegram
出站只属于 Webhook。

## 输入与事件

主机在 `LOG_INPUT_DIR/<service>/` 下放置经批准的 `.log` / `.txt` 文件，Compose
以单个只读 bind 挂载到 `/var/log/runtime-inputs`。service 名称来自路径，而不是
临时容器 ID。默认不扫描 stdout、`/var/log` 全树或
`/var/lib/docker/containers`；App 必须显式把需要上报的日志写到批准目录。

两个 adapter 都只保留 error/fatal/panic/critical 类行，做 Authorization、Cookie、
Token、Password、Secret、Bearer 脱敏，限制单行 800 字节，并产生：

```json
{
  "schema_version": "runtime.log.v1",
  "category": "log",
  "severity": "warn",
  "service": "new-api",
  "container": "new-api",
  "message": "redacted line",
  "observed_at": "2026-09-04T00:00:00Z",
  "dedupe_key": "new-api.log.warn.fingerprint"
}
```

事件经独立 `LOG_WEBHOOK_TOKEN` 发送到 Webhook 的 `container-log` source，不能复用
resource/status token。Webhook 再按主机 `.env` 的 Chat/Topic 模板投递到 Telegram。

## 可靠性与故障语义

- Vector 使用文件 checkpoint 和 512 MiB 磁盘 sink buffer；Fluent Bit 使用 tail DB、
  filesystem storage 和 512 MiB 输出上限。
- HTTP 重试有上限；两个 adapter 都按 service 限制为每 60 秒最多 3 条，本地缓冲满时丢弃新日志并记录 adapter 自身错误，不能占满
  Runtime 数据盘。核心 Webhook、Proxy、status monitor 不依赖 adapter 存活。
- adapter 重建后从 checkpoint/DB 恢复，不保证跨人工删除数据目录的 exactly-once；
  Webhook 自身仍以 dedupe key 和 durable queue 负责通知重试。
- Runtime 自身服务目录名在标准化阶段直接丢弃，防止递归告警。

## 权限与网络

两个 service 均继承非 root、read-only rootfs、`no-new-privileges`、`cap_drop: ALL`、
资源/PIDs 上限和无 HostPort，只加入 `monitor-internal`。它们没有 `runtime-egress`、
`docker-observe`、Docker Socket 或宿主 rootfs；状态目录分别为
`VECTOR_DATA_DIR` / `FLUENT_BIT_DATA_DIR`，输入目录只读。

## 运维

启用：在 `.env` 设置一个 profile、`LOG_WEBHOOK_TOKEN` 和输入目录，执行
`./bin/runtime-install.sh`（root shell）。停用：清空 profile 后运行 bootstrap/doctor/deploy；
核心三服务继续运行。切换实现时先停用旧 profile，再启用新 profile，不得同时读取
同一输入。升级只改镜像版本/digest，先跑 Doctor 和 adapter 配置检查，再执行
`runtime-deploy.sh`；回滚恢复旧 `.env` 镜像值和旧 Runtime revision。

## 验收

CI 对 core、Vector、Fluent Bit 三种 Compose 渲染分别执行安全策略；Doctor 检查
互斥 profile、source 数量、token、目录 owner/mode、只读输入挂载和配置关键项。
真实 Debian 12 发布前仍需完成一次正向错误日志 canary、Webhook 不可用时的缓冲
恢复测试和公网负向探针；这些测试不能被静态配置检查替代。
