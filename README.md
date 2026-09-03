# Runtime

Debian 12 单机 Docker 性能监控与通知基础层。发布物是本 Git 仓库，目标主机 `git pull` 后按本机 `.env` / `local/` 配置，用 Dockerfile 本地构建并由 `docker-compose.yaml` 编排。

## 服务

| 服务 | 作用 | 网络 |
|------|------|------|
| `general-webhook` | 事件鉴权、SQLite 队列、Telegram 通知 | `monitor-internal`, `runtime-egress` |
| `docker-api-proxy` | Docker Socket 唯一持有者，GET 观察 API 白名单 | `docker-observe` |
| `docker-status-monitor` | 宿主 CPU/MEM/load/磁盘 + opt-in 容器指标与 lifecycle | `monitor-internal`, `docker-observe` |
| `vector` *(可选)* | 日志采集转 Webhook，`COMPOSE_PROFILES=log-vector` 启用 | `monitor-internal` |

## 首次部署

```sh
git clone --recurse-submodules git@github.com:MetroGenes/Runtime.git /opt/runtime
cd /opt/runtime
cp .env.example .env && chmod 600 .env
# 编辑 .env：HOST_LABEL、TG_*、ADMIN_TOKEN、RESOURCE/STATUS tokens、数据路径
sudo ./bin/runtime-bootstrap.sh
./bin/runtime-doctor.sh
docker compose config -q
./bin/runtime-build.sh
./bin/runtime-deploy.sh
```

## 日常更新

```sh
git pull --ff-only && git submodule update --init
./bin/runtime-doctor.sh
./bin/runtime-build.sh
./bin/runtime-deploy.sh
```

## 可选日志采集（Vector）

```sh
# .env 设置
COMPOSE_PROFILES=log-vector
VECTOR_DATA_DIR=/data/runtime/vector
LOG_WEBHOOK_TOKEN=<独立 token，至少 16 字节>

# local/ 补充配置
cp local.example/vector.yaml local/vector/vector.yaml
# 并在 local/general-webhook.yaml 追加 container-log source

# 重新 build 并部署
./bin/runtime-build.sh
./bin/runtime-deploy.sh
```

## 机器间迁移

每台机器的差异只存在于 `local/` 和 `.env`。开发机准备好配置后 rsync 到新机：

```sh
rsync -av --exclude '*.db' local/ newhost:/opt/runtime/local/
rsync -av .env newhost:/opt/runtime/.env
# 新机上：
sudo ./bin/runtime-bootstrap.sh
./bin/runtime-doctor.sh
./bin/runtime-build.sh
./bin/runtime-deploy.sh
```

## App 接入

被监控的业务容器只需加 label，不需要加入 Runtime 网络：

```yaml
labels:
  io.metrogenes.runtime.monitor: "true"
  io.metrogenes.runtime.service: "myapp"
  io.metrogenes.runtime.lifecycle: "true"
```

只有主动 POST 事件的容器才需要加入外部网络 `monitor-internal`。

## 文档

| 文档 | 说明 |
|------|------|
| [NETWORK_TOPOLOGY.md](NETWORK_TOPOLOGY.md) | 网络边界与权限矩阵 |
| [RUNTIME_PLAN.md](RUNTIME_PLAN.md) | 仓库边界与设计决策 |
| [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) | 组件版本兼容性表 |
| [docs/CONTAINER_LOG_CONTRACT.md](docs/CONTAINER_LOG_CONTRACT.md) | 日志扩展契约（供应商中立） |
