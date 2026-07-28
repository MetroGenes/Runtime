# Runtime 主机更新

生产机只更新受 Git 管理的内容；`.env` 与 `local/` 不会被 `git pull` 覆盖。当前更新流程只支持 Debian 12，且不包含任何日志采集器迁移步骤。

## 标准更新顺序

```bash
set -euo pipefail
cd /opt/runtime

# 1. Record revisions
git rev-parse HEAD
git -C components/general-webhook rev-parse HEAD

# 2. Parse the host dotenv with Runtime's allowlisted parser (never execute .env).
# shellcheck source=bin/lib/runtime-common.sh
source ./bin/lib/runtime-common.sh
runtime_set_safe_path
runtime_load_dotenv .env
: "${WEBHOOK_DATA_DIR:?WEBHOOK_DATA_DIR required}"
: "${RUNTIME_DATA_ROOT:?RUNTIME_DATA_ROOT required}"
RUNTIME_DATA_ROOT="$(runtime_abspath "$RUNTIME_DATA_ROOT")"
WEBHOOK_DATA_DIR="$(runtime_assert_data_path "$RUNTIME_DATA_ROOT" "$WEBHOOK_DATA_DIR" WEBHOOK_DATA_DIR)"
stamp="$(date +%Y%m%d%H%M%S)"
backup_root="${RUNTIME_DATA_ROOT}/backups/${stamp}"
sudo install -d -o root -g root -m 0700 "$backup_root"

# 3. Freeze Webhook, then copy the entire data directory (db + WAL + SHM).
#    Copying only webhook.db while SQLite is in WAL mode can miss committed pages
#    or produce an unrestorable backup.
docker compose stop general-webhook
if ! sudo cp -a -- "${WEBHOOK_DATA_DIR}" "${backup_root}/webhook"; then
  docker compose start general-webhook
  exit 1
fi
docker compose start general-webhook

# 4. Fast-forward Runtime and sync submodule pins
git fetch --tags
git pull --ff-only
git submodule sync --recursive
git submodule update --init --recursive

# 5. Diff new keys/config into host-local files manually.
#    ADMIN_TOKEN must be an independent random value of at least 16 bytes.
#    Keep RESOURCE/STATUS tokens independent and at least 16 bytes.
#    Reconcile config/general-webhook.yaml.example into local/general-webhook.yaml;
#    do not overwrite site changes or paste literal secrets into YAML.
# 6. Validate and roll
./bin/runtime-doctor.sh
docker compose config -q
docker compose build --pull
docker compose up -d --wait
```

若维护窗口允许更长停机，也可在整个 `docker compose down` 之后备份 `${WEBHOOK_DATA_DIR}`，再 `up`。

## 更新后验收

`up --wait` 只能证明容器达到 Compose 当前定义的运行/健康条件，不能替代 Runtime 功能验收。更新后至少确认：

1. `docker compose config --services` 只有 `general-webhook`、`docker-api-proxy`、`docker-status-monitor`；
2. Compose 没有 HostPort、host network、日志采集 service 或宿主日志目录挂载；
3. Proxy 能读取允许的 ping/list/inspect/stats，inspect 响应不含 `Config.Env`，并拒绝 Docker 写请求；
4. Proxy supplementary GID 与宿主 `/var/run/docker.sock` 实际 GID 一致；
5. status monitor 最近一次 Docker/宿主采样成功且 events 流已连接，而不是只处于 running 状态；
6. 受控 resource/status 事件经 General Webhook 持久化并到达正确 Telegram 话题；
7. 消息前缀为 `🖥 [HOST_LABEL][category][severity]`；
8. 使用 `ADMIN_TOKEN` 验证 `/metrics` 或 `/queue/stats` 可鉴权访问，未携带 token 时被拒绝；
9. 记录实际 Runtime/Webhook revision，不能以容器中的默认 `unknown` 作为发布证据。

从 `8b04021` 升级到 durable-delivery revision 时，Webhook 会原位迁移 SQLite，并尽力把旧 action snapshot 中可识别的凭据替换为 `${secret:NAME}` 引用。历史备份不会被改写；验收成功后应轮换曾由旧版本使用的 Telegram token，并按保留策略安全处理旧备份。

完整权限方向见 [../NETWORK_TOPOLOGY.md](../NETWORK_TOPOLOGY.md)，阶段门槛见 [../RUNTIME_PLAN.md](../RUNTIME_PLAN.md)。

## 回滚

1. `git checkout <previous-runtime-commit>`
2. `git submodule update --init --recursive`
3. `docker compose build && docker compose up -d --wait`
4. 回退到迁移前 Webhook 时必须先停止服务，再用 `sudo` 把升级前完整备份恢复到 `${WEBHOOK_DATA_DIR}`、确认 UID/GID 与 `0700` 权限，最后 start；不要让旧二进制直接打开已迁移数据库

## 禁止事项

- 在生产机直接修改受 Git 管理的 Dockerfile、Compose 或 submodule 指针
- 把真实 Token 写入 `local/general-webhook.yaml` 或任何会进入 build context 的文件
- 为 Runtime 发布宿主机端口或加入 `edge-nginx`
- 在 Webhook 仍在写入时只备份单个 `webhook.db` 文件
- 使用 `source .env` / `eval` 加载主机配置
- 在生产机本地临时加入日志 source、采集器、profile 或日志目录挂载；未来日志实现必须先通过扩展契约和 ADR
