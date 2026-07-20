# Runtime

Debian 12 单机 Docker 性能监控与通知基础层。发布物是本 Git 仓库；目标主机 `git pull` 后按本机 `.env` / `local/` 配置，用 Dockerfile 本地构建并由一个 `docker-compose.yaml` 编排核心服务。

> 状态：2026-07-19 审查整改已落地，仍须完成 P3/P4 受控压测与真实 canary 才可作为 production-ready 发布。当前只支持 Debian 12；日志采集不在本版本范围内。
> 设计依据：[RUNTIME_PLAN.md](RUNTIME_PLAN.md)、[NETWORK_TOPOLOGY.md](NETWORK_TOPOLOGY.md)。

## 固定原则

- 发布物是 Git 仓库，不是预构建 Runtime 镜像。
- 一个 `docker-compose.yaml` 编排 `general-webhook`、`docker-api-proxy`、`docker-status-monitor`。
- Docker Socket 只挂给 API Proxy；Proxy 仅放行观察类 GET/HEAD，并把 inspect 裁剪为 monitor 所需字段。
- 容器监控默认 label opt-in：`io.metrogenes.runtime.monitor=true`。
- 宿主指标只绑定有限的 `/proc/stat`、`/proc/meminfo`、`/proc/loadavg` 与 Runtime 数据盘，不挂载整个根文件系统。
- General Webhook 以固定 revision submodule 接入；主机名与 Telegram 话题不进通用代码。
- `.env` 与 `local/` 不进 Git；Bootstrap/Doctor 用允许键白名单解析 `.env`，从不 `source`。
- 本版本 Doctor、Bootstrap 和持续监控固定适配 **Debian 12**；Debian 13 后续单独认证。
- 最低支持 Docker Engine 24.0、Docker Compose plugin 2.20；当前串行轮询规模上限约为 20 个 opt-in 容器。
- 当前没有日志 service、profile、source、token 或宿主日志挂载；未来实现只受开放事件/权限契约约束，不预选采集器。

## 首次部署

```sh
git clone --recurse-submodules git@github.com:MetroGenes/Runtime.git /opt/runtime
cd /opt/runtime
cp .env.example .env
chmod 600 .env
# 编辑 .env：填写 HOST_LABEL、TG_*、ADMIN_TOKEN、RESOURCE/STATUS tokens
sudo ./bin/runtime-bootstrap.sh
./bin/runtime-doctor.sh
docker compose config -q
docker compose build --pull
docker compose up -d --wait
```

`docker compose up --wait` 不是完整验收。首次部署还必须验证 Proxy Socket 权限、Docker API 负向请求、monitor 最近采样和一条真实 Telegram canary。
必须先运行 Doctor；数值配置无效时 monitor 会 fail-fast，跳过 Doctor 直接 `up` 会触发 `restart: unless-stopped` 重启循环。

## 服务

| 服务 | 作用 |
| --- | --- |
| `general-webhook` | 入站事件、SQLite 队列、Telegram 出站 |
| `docker-api-proxy` | 唯一挂载 Docker Socket；观察 API 白名单 |
| `docker-status-monitor` | 宿主 CPU/MEM/load/磁盘 + 容器 CPU/MEM/health/OOM/lifecycle |

被监控的业务容器需要：

```yaml
labels:
  io.metrogenes.runtime.monitor: "true"
  io.metrogenes.runtime.service: "sillytavern"
  io.metrogenes.runtime.lifecycle: "true"
```

`monitor=true` 是资源与状态监控的主 opt-in；加入后 lifecycle 默认启用。只有明确设置 `io.metrogenes.runtime.lifecycle=false` 才关闭 start/restart/die/destroy/health/OOM 事件，建议在 App 配置中显式写出期望值。

只做被动监控的 App 不需要加入 Runtime 网络。当前模板没有 App 自定义 source；未来经评审增加独立 source/token 后，只有实际主动 POST 的 App 才显式加入 external `monitor-internal`。

## 性能检查边界

| 层次 | 当前检查 |
| --- | --- |
| 部署前 Doctor | CPU 核数、MemAvailable、load/core、Swap 状态、root/Runtime/Docker 文件系统容量与 inode、cgroup v2 |
| 持续 monitor | 宿主 CPU/MEM/load/Runtime 数据盘；opt-in 容器 CPU/MEM working set/health/OOM/lifecycle |

当前允许主机无 Swap。持续 monitor 不采集 Swap、inode、网络流量，也不自动覆盖位于另一文件系统的 DockerRootDir。

容器 CPU 有配额时表示配额利用率；无 `NanoCpus` 时按 `online_cpus` 归一化为可用容量利用率。容器内存从 cgroup usage 扣除可回收 `inactive_file` page cache。资源指标默认连续 3 个健康采样才发 recovery，越限会重置计数。

`docker-status-monitor` 健康检查同时要求宿主/Docker 轮询新鲜且 Docker events 流已连接；单纯进程仍在运行不视为监控健康。

General Webhook 的 `/metrics`、队列查询和人工 replay 使用独立 `ADMIN_TOKEN`，默认请求头为 `Authorization: Bearer <token>`。这些接口不发布 HostPort，只能从批准的内部运维路径访问。

## 网络边界（摘要）

| 网络 | 属性 | 成员 |
| --- | --- | --- |
| `monitor-internal` | external，`Internal=true` | Webhook、status monitor、批准的 App |
| `docker-observe` | Compose 创建，`Internal=true` | API Proxy、status monitor |
| `runtime-egress` | Compose 创建，无 HostPort | 仅 `general-webhook` |

Runtime 不加入 `edge-nginx`，不使用默认 `bridge`，不发布宿主机端口。完整方向和权责见 [NETWORK_TOPOLOGY.md](NETWORK_TOPOLOGY.md)。

## 日志扩展边界

日志采集当前未实现，也没有可启用的 profile。未来可以选择 agent、sidecar、App 主动事件或其它适配方式，但必须先通过独立 ADR，满足 [docs/CONTAINER_LOG_CONTRACT.md](docs/CONTAINER_LOG_CONTRACT.md) 的 opt-in、最小权限、脱敏、持久缓冲、背压和卸载要求。

具体采集器、输入协议、source 名称、profile 名称和 offset/buffer 方案都不是当前 Runtime 契约。

未来由 Runtime 管理的日志 adapter 仍必须容器化、从仓库 Dockerfile 本地构建，并作为默认关闭的可选 service 加入同一个 `docker-compose.yaml`；不会引入第二套主机级 Runtime 编排。

## 变更交付

实质性改动应在 feature 分支完成，经 CI、Doctor、受控压测和 canary 后通过 PR 合并；只有兼容性表记录的 revision 验收完成后才创建发布 tag。生产机只做 `--ff-only` 更新，不直接修改受 Git 管理文件。

## 文档

| 文档 | 内容 |
| --- | --- |
| [RUNTIME_PLAN.md](RUNTIME_PLAN.md) | 仓库边界、分层协同、阶段门槛 |
| [NETWORK_TOPOLOGY.md](NETWORK_TOPOLOGY.md) | 网络、权限矩阵、连接方向 |
| [docs/UPDATE.md](docs/UPDATE.md) | 主机更新与回滚 |
| [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) | Runtime 与 General Webhook revision |
| [docs/CONTAINER_LOG_CONTRACT.md](docs/CONTAINER_LOG_CONTRACT.md) | 供应商中立的未来日志扩展契约（本版不实现） |
