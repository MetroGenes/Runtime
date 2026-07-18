# Runtime

单机 Docker 状态监控与通知基础层。发布物是本 Git 仓库；目标主机 `git pull` 后按本机 `.env` / `local/` 配置，用 Dockerfile 本地构建并 `docker compose` 编排。

> 状态：P1 仓库骨架。核心监控实现见 P3；日志 profile 见 P5。  
> 设计依据：[RUNTIME_PLAN.md](RUNTIME_PLAN.md)、[NETWORK_TOPOLOGY.md](NETWORK_TOPOLOGY.md)。

## 固定原则

- 发布物是 Git 仓库，不是预构建 Runtime 镜像。
- 一个 `docker-compose.yaml` 编排多个小权限容器。
- 默认只启 `general-webhook`、`docker-api-proxy`、`docker-status-monitor`。
- Fluent Bit 属于可选 `logs` profile。
- General Webhook 以固定 revision submodule 接入；主机名与 Telegram 话题不进通用代码。
- `.env` 与 `local/` 不进 Git；密钥不进镜像层。

## 仓库结构

```text
Runtime/
├── docker-compose.yaml
├── .env.example
├── RUNTIME_PLAN.md
├── NETWORK_TOPOLOGY.md
├── docs/
│   ├── UPDATE.md
│   └── COMPATIBILITY.md
├── components/
│   └── general-webhook/          # General_Webhook submodule
├── docker/
│   ├── general-webhook/
│   ├── docker-api-proxy/
│   ├── docker-status-monitor/
│   └── fluent-bit/
├── config/
├── local.example/
└── bin/
    ├── runtime-doctor.sh
    └── runtime-bootstrap.sh
```

## 首次部署（骨架验收）

```sh
git clone --recurse-submodules git@github.com:MetroGenes/Runtime.git /opt/runtime
cd /opt/runtime
cp .env.example .env
mkdir -p local
cp config/general-webhook.yaml.example local/general-webhook.yaml
chmod 600 .env
# 编辑 .env：填写 HOST_LABEL、TG_*、各 source token
./bin/runtime-bootstrap.sh
docker compose config -q
```

P1 完成门槛：`docker compose config -q` 通过，且不会读写生产数据目录以外的路径。  
完整 `build` / `up` 与真实告警链路属于后续阶段。

## 默认与可选服务

| Profile | 服务 | 说明 |
| --- | --- | --- |
| 默认 | `general-webhook` | 入站事件、SQLite 队列、Telegram 出站 |
| 默认 | `docker-api-proxy` | 唯一挂载 Docker Socket；只放行观察 API |
| 默认 | `docker-status-monitor` | CPU/MEM、lifecycle、health/OOM |
| `logs` | `fluent-bit` | 可选日志告警；默认不启动 |

启用日志层：

```sh
COMPOSE_PROFILES=logs docker compose up -d --build
```

## 网络边界（摘要）

| 网络 | 属性 | 成员 |
| --- | --- | --- |
| `monitor-internal` | external，`Internal=true` | Webhook、status monitor、可选 Fluent Bit、批准的 App |
| `docker-observe` | Compose 创建，`Internal=true` | API Proxy、status monitor、可选 Fluent Bit |
| `runtime-egress` | Compose 创建，无 HostPort | 仅 `general-webhook` |

Runtime 不加入 `edge-nginx`，不发布宿主机端口。详见 [NETWORK_TOPOLOGY.md](NETWORK_TOPOLOGY.md)。

## 文档

| 文档 | 内容 |
| --- | --- |
| [RUNTIME_PLAN.md](RUNTIME_PLAN.md) | 仓库边界、分层协同、阶段门槛 |
| [NETWORK_TOPOLOGY.md](NETWORK_TOPOLOGY.md) | 网络、权限矩阵、连接方向 |
| [docs/UPDATE.md](docs/UPDATE.md) | 主机更新与回滚 |
| [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) | Runtime 与 General Webhook revision |
