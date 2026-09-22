# 新主机测试部署指南

本文把一台 Debian 12 主机部署成 Runtime 测试节点，覆盖准备、安装、日志采集、验收、更新与回滚。代码目录使用 `/opt/runtime`，持久数据使用 `/data/runtime`。本机实测记录见 [DEPLOYMENT_TEST_2026-09-09.md](DEPLOYMENT_TEST_2026-09-09.md)。

## 1. 部署前准备

| 项目 | 要求 |
| --- | --- |
| 系统 | Debian 12、cgroup v2；镜像提供 amd64/arm64，本次主机实测为 amd64 |
| 资源 | Doctor 至少要求 1 CPU、512 MiB **可用**内存、磁盘和 inode 使用率不超过 90%；测试节点建议 2 CPU / 2 GiB 内存并预留镜像及日志空间 |
| Docker | 本机 rootful Docker Engine、Compose 插件，支持 `up --wait --wait-timeout`；使用 `/var/run/docker.sock`，socket 的 GID 不能为 0 |
| Docker 数据目录 | 本版 fsprobe 固定挂载 `/var/lib/docker/.runtime-fsprobe`，本指南要求 DockerRootDir 为 `/var/lib/docker` |
| 权限 | 可以使用 root 或 sudo；Git 仓库读取权限与 GHCR package 读取权限分别准备 |
| 出网 | 能解析 DNS，访问 Debian/Docker 软件源、GHCR、Docker Hub 和 `https://api.telegram.org` |
| Telegram | 测试 Bot、启用话题的测试群、目标话题 ID；Bot 已加入该群且能在该话题发消息 |

Runtime 使用固定容器名和网络名，一台 Docker 主机只部署一套。`docker compose -p other` **不能**隔离第二套 Runtime。已有 `runtime-*` 容器或 `monitor-internal` / `docker-observe` / `runtime-egress` 网络时，先确认它们的归属，不能直接覆盖现有部署。

Runtime 不发布宿主机端口，不需要域名、反向代理或开放 8080/2375。业务容器只加监控 label，保持自己的应用网络。

下文安装和运维命令统一在目标机的 **root Bash** 中执行；这也保证私有镜像登录和部署使用同一份 Docker 凭据：

```bash
sudo -i
# 已经是 root 时不需要 sudo。
bash
set -euo pipefail
```

普通账号的 `docker login` 不会自动登录 root 的 Docker 客户端。没有 sudo 权限时，由目标机管理员执行本指南的主机准备和安装步骤。

## 2. 安装主机依赖

以下命令适用于尚未安装 Docker 的 Debian 12 新主机；已有 Docker 时先检查版本和配置，跳过软件源及安装步骤。

```bash
apt-get update
apt-get install -y ca-certificates curl git python3 python3-yaml nano
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
runtime_arch=$(dpkg --print-architecture)
cat > /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: bookworm
Components: stable
Architectures: ${runtime_arch}
Signed-By: /etc/apt/keyrings/docker.asc
EOF
apt-get update
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker
```

检查宿主机。这里的 `docker compose` 是插件命令，不能用旧的 `docker-compose` v1 替代。

```bash
cat /etc/os-release
test -f /sys/fs/cgroup/cgroup.controllers
python3 -c 'import yaml; print("PyYAML ready")'
docker version
docker compose version
docker info --format 'root={{.DockerRootDir}} cgroup={{.CgroupVersion}} cpu={{.NCPU}}'
test "$(docker info --format '{{.DockerRootDir}}')" = /var/lib/docker
stat -c 'Docker socket owner=%u group=%g mode=%a' /var/run/docker.sock
docker ps -a --format '{{.Names}}\t{{.Status}}'
docker network ls
```

Debian 13 的 `RUNTIME_ALLOW_UNCERTIFIED_OS=1` 是显式豁免，不代表通过 Debian 12 认证；本次不覆盖其他发行版、rootless Docker 或远端 Docker context。

## 3. 获取部署文件并登录镜像仓库

本次跨主机测试可直接使用方式 B 的部署包，其中已包含当前工作区修复。方式 A 需要先确认这些修复已提交并推送到远端；Git clone 不会带上开发机尚未提交的改动。

### 方式 A：从 Git 获取

```bash
git clone https://github.com/MetroGenes/Runtime.git /opt/runtime
cd /opt/runtime
git rev-parse HEAD
```

私有 Git 仓库需要相应读取凭据；也可使用已经配置好 **root 账号** SSH key 的 `git@github.com:MetroGenes/Runtime.git`。应部署包含本指南与部署修复的 revision，并记录实际提交。不要直接退回旧 `1.0.0` Git tag：镜像版本与后续 Compose/脚本修复是两层发布物。

### 方式 B：复制本次交付的部署包

把 `runtime-deployment-2026-09-09.tar.gz` 和对应 `.sha256` 文件复制到目标机 `/tmp`。在 root Bash 中：

```bash
cd /tmp
sha256sum -c runtime-deployment-2026-09-09.tar.gz.sha256
test ! -e /opt/runtime
tar -xzf runtime-deployment-2026-09-09.tar.gz -C /opt
cd /opt/runtime
cat DEPLOYMENT_MANIFEST.json
```

部署包包含工作区的部署修复、示例和测试，不含 `.git`、`.env`、`local/`、凭据或运行数据。包中的 manifest 记录基准提交与各文件校验和；采用此方式时 Doctor 的 Git revision 显示 `unknown`，发布记录应保存 manifest 和压缩包校验和。后续更新继续使用审核后的包，不能在这个无 `.git` 的目录运行 `git pull`。

### 登录 GHCR

Runtime 的两个 GHCR 镜像需要 package 读取权限。使用有相应权限的账号与 classic PAT（至少 `read:packages`，组织要求 SSO 时同时授权），在 **root shell** 交互登录，不把 PAT 放入 `.env`：

```bash
docker login ghcr.io --username YOUR_GITHUB_USERNAME
```

输入提示中的 Password 是 PAT。`unauthorized` / `denied` 需要修复账号、package 权限或 root 的登录状态；反复执行 bootstrap 不会解决 registry 鉴权问题。

## 4. 配置本机 .env

首次创建；已存在时直接编辑，不能覆盖：

```bash
cd /opt/runtime
test ! -e .env
install -m 0600 .env.example .env
python3 - <<'PY'
from pathlib import Path
import re
import secrets

path = Path('.env')
text = path.read_text()
for key in ('ADMIN_TOKEN', 'RESOURCE_WEBHOOK_TOKEN', 'STATUS_WEBHOOK_TOKEN',
            'DOCKER_API_TOKEN', 'LOG_WEBHOOK_TOKEN'):
    text = re.sub(rf'(?m)^{key}=$', f'{key}={secrets.token_hex(32)}', text)
path.write_text(text)
path.chmod(0o600)
PY
nano .env
```

生成器只填写空的独立 token，不覆盖已有值，不生成 Telegram Bot token。

| 配置 | 填写方式 |
| --- | --- |
| `HOST_LABEL` | 每台机器不同，例如 `test-debian-01`；小写字母、数字、点、横线或下划线，最长 64 字符 |
| `TG_BOT_TOKEN` | 测试 Bot 的真实 token |
| `TG_CHAT_ID` | 测试群的数值 ID，超级群通常以 `-100` 开头 |
| `TG_TOPIC_ID` | 该群内目标话题的数值 ID，不是群 ID |
| 五个独立 token | 上述生成器已设置；不要互相复用。`DOCKER_API_TOKEN` 至少 32 字节，其余至少 16 字节 |
| `COMPOSE_PROFILES` | 首次留空；核心验收后选择 `log-vector` 或 `log-fluent-bit`，只能一个 |
| 数据路径 | 默认全部在 `/data/runtime` 下；改根路径时同时修改下面列出的全部子路径 |
| UID/GID | 通常保留 `10001:10001` 与 `10002:10002`；`DOCKER_GID` 留空，由 bootstrap 检测 |
| 镜像 | 保留 `.env.example` 中已固定的 digest；正式部署保持两个 `RUNTIME_ALLOW_*` 豁免为空 |

数据根修改为 `/opt/runtime-data` 时，必须同步设置：

```dotenv
RUNTIME_DATA_ROOT=/opt/runtime-data
WEBHOOK_DATA_DIR=/opt/runtime-data/webhook
STATUS_DATA_DIR=/opt/runtime-data/status
LOG_INPUT_DIR=/opt/runtime-data/log-inputs
VECTOR_DATA_DIR=/opt/runtime-data/vector
FLUENT_BIT_DATA_DIR=/opt/runtime-data/fluent-bit
```

目录必须为实际目录，不能是符号链接；所有子路径必须严格位于根目录内。保留默认的资源边界和阈值，按容量测试结果再调整。

`.env` 使用受限 `KEY=VALUE` 语法：写完整绝对路径，不写 `${RUNTIME_DATA_ROOT}/webhook`、命令替换、行尾注释或额外变量。运维命令不要 `source .env`。容器所需的 `${ENV}` 引用只放在 `local/*.yaml` 模板中。

## 5. 安装及核心验收

```bash
cd /opt/runtime
./bin/runtime-install.sh
docker compose ps
./bin/runtime-doctor.sh --live --report
```

安装顺序是 bootstrap → doctor → 必要的本地构建 → 拉取镜像 → Compose 等待健康。首次没有 `.env` 时，安装器创建权限为 0600 的空模板并以状态码 2 退出，这是要求填写配置，不是安装成功。

通过标准：

- 安装以 `Runtime installation complete` 结束。
- `runtime-general-webhook`、`runtime-docker-api-proxy`、`runtime-docker-status-monitor` 都为 `healthy`，没有重复重启。
- `--live --report` 返回 `report: result=pass`。正式镜像部署为 `exemptions=none`。
- 两个内部网络出网失败，`runtime-egress` 出网成功；Docker Socket 只被 API Proxy 持有。
- `docker compose ps` 可以显示 `8080/tcp` 等容器端口，但不能出现 `0.0.0.0:8080->...` 等宿主端口绑定。

`--live` 会创建并清理短暂探针，只访问 Telegram 的 HTTPS 首页，不发送消息。它检查整台主机的 Socket 持有者；其他直接挂载 Docker Socket 的管理容器也会导致检查失败。

日常查看状态和日志：

```bash
docker compose ps
docker compose logs --since 10m --tail 100 general-webhook docker-api-proxy docker-status-monitor
```

### Telegram 链路验收（会向配置的话题发送一条测试消息）

在确认 `.env` 指向测试群之后执行。请求在 Webhook 容器内部完成，不需要暴露 HTTP 端口，也不需要把 token 复制到命令行：

```bash
docker compose exec -T general-webhook sh -ec '
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  key="deployment-check-$(date +%s)"
  payload="{\"category\":\"status\",\"severity\":\"info\",\"service\":\"deployment-canary\",\"container\":\"manual-check\",\"event\":\"deployment-test\",\"message\":\"Runtime deployment verification\",\"observed_at\":\"$now\",\"dedupe_key\":\"$key\"}"
  wget -qO- --header="Content-Type: application/json" \
    --header="X-Webhook-Token: $STATUS_WEBHOOK_TOKEN" \
    --post-data="$payload" http://127.0.0.1:8080/webhook/container-status
'
```

Webhook 接收成功只证明事件已入队；还需在目标群的目标话题看到带正确 `HOST_LABEL` 的 `deployment-canary` 消息，才能证明真实 Telegram 投递成功。失败时看 Webhook 日志：401 常见于 Bot token 错误，403 常见于 Bot 权限不足，400 常见于 chat/topic 错误，429 表示限流。

没有测试 Bot 时，可运行第 8 节的本地接收器验收；这不能替代目标机的真实 Telegram 验收。

## 6. 启用、切换与停用日志采集

在 `.env` 中选择一个 profile，并确保已有独立 `LOG_WEBHOOK_TOKEN`：

```dotenv
COMPOSE_PROFILES=log-vector
# 或者 COMPOSE_PROFILES=log-fluent-bit；不能同时设置两个。
```

```bash
./bin/runtime-install.sh
docker compose ps
./bin/runtime-doctor.sh --live --report
```

Bootstrap 自动补齐对应 adapter 文件，并在未自定义的 Webhook 模板间切换。修改过的 `local/general-webhook.yaml` 不会被覆盖；需手动合并 `local.example/general-webhook.with-log.yaml` 的 `container-log` source，停用时则移除它。

部署脚本用配置内容指纹检测 `local/` 变化。修改 Webhook、Vector 或 Fluent Bit 配置后重新运行安装/部署入口，对应容器会重新创建以读取新文件；配置未变化时保留容器。不要只运行 `docker compose up` 来应用本地配置。

以下示例按默认 `LOG_INPUT_DIR=/data/runtime/log-inputs`、`RUNTIME_GID=10002` 执行；改过配置时同步替换路径和 GID。创建空文件后等待采集器发现，再追加日志：

```bash
install -d -o root -g 10002 -m 0750 /data/runtime/log-inputs/deployment-canary
install -o root -g 10002 -m 0640 /dev/null /data/runtime/log-inputs/deployment-canary/check.log
sleep 15
printf '%s\n' \
  'INFO deployment-canary should-not-alert' \
  'ERROR deployment-canary Authorization: Bearer do-not-send' \
  'CRITICAL deployment-canary Token=do-not-send' \
  >> /data/runtime/log-inputs/deployment-canary/check.log
```

测试话题应收到两条日志告警，普通 INFO 不投递，文本不能包含 `do-not-send`。只把批准的 `.log` / `.txt` 文件放到 `LOG_INPUT_DIR/<service>/`；Runtime 不自动读取 Docker stdout。采集器默认从新文件末尾读取，不能用已经写满的文件判断首次采集是否成功。

切换 adapter 前等待旧采集器缓冲发送完成。两个 adapter 的 checkpoint 与缓冲互不转换；直接切换不能迁移旧缓冲。将 `.env` 改为另一 profile 后重新安装，脚本在检查和镜像拉取成功后停止、移除旧采集器，再启动新采集器；核验只剩一个采集器。停用时设 `COMPOSE_PROFILES=` 并重新安装；状态目录保留，便于以后恢复。不能只依靠 Compose 的 `--remove-orphans`：已停用的 profile 不算 orphan。

## 7. 业务容器接入

给业务服务的 Compose 加 label，然后用业务项目自己的命令更新该容器：

```yaml
labels:
  io.metrogenes.runtime.monitor: "true"
  io.metrogenes.runtime.service: "myapp"
  io.metrogenes.runtime.lifecycle: "true"
```

业务容器不需要加入 Runtime 网络，不需要 Docker Socket 或任何 Runtime token。验证 lifecycle 时只启动、停止自己专用的测试容器，不要操作现有业务。日志目录由业务维护者写入，采集器以 `RUNTIME_GID` 读取；父目录必须可遍历，文件必须对该组可读。

## 8. 不发送 Telegram 消息的独立集成测试

这组测试用随机名称、独立监控 label、临时目录、测试 token 和本地 HTTP 接收器。需 Docker、Go（版本见两个模块的 `go.mod`）和 `python3-yaml`；不读取主机 `.env` / `local/`，退出时清理本轮测试容器及网络。可以与 Runtime 同机运行，但不要同时执行 `doctor --live`，因为 canary 也临时持有 Socket。

有 GHCR 权限时直接验证发布镜像：

```bash
PROXY_IMAGE=ghcr.io/metrogenes/runtime-docker-api-proxy@sha256:0cf46ccc2a17a2b3a0ecc6ba71c953754f9974a10857709c795ae996a41b1886 \
MONITOR_IMAGE=ghcr.io/metrogenes/runtime-docker-status-monitor@sha256:d72201c01134fd3da67c9878396f3e270df8958e310cc1b6a5749b76af782aae \
python3 tests/integration/runtime_canary.py
```

只做源码开发验收、暂时没有私有镜像权限时：

```bash
docker build -f docker/docker-api-proxy/Dockerfile -t local/runtime-docker-api-proxy:audit-1.0.0 .
docker build -f docker/docker-status-monitor/Dockerfile -t local/runtime-docker-status-monitor:audit-1.0.0 .
python3 tests/integration/runtime_canary.py
```

期待最后输出 `PASS: Runtime release canary`。覆盖代理鉴权/只读边界、opt-in、字段投影、destroy 通知、两种 adapter 的 JSON 脱敏、UTF-8 截断、逐服务限流、递归排除、Webhook 中断恢复及网络出站边界。

如需用源码镜像演练**安装器**，只在测试机 `.env` 中显式设置：

```dotenv
DOCKER_API_PROXY_IMAGE=local/runtime-docker-api-proxy:deploy-test
STATUS_MONITOR_IMAGE=local/runtime-docker-status-monitor:deploy-test
RUNTIME_ALLOW_UNPINNED_IMAGES=1
```

然后执行 `./bin/runtime-install.sh`，安装器会构建这两个 Runtime 镜像；已明确完成构建时可用 `--no-build`。General Webhook 和日志 adapter 仍使用外部 digest。Doctor 会记录 `unpinned_images=development`；这一路径不证明私有发布镜像可拉取，也不适用于正式部署。

## 9. 更新、备份与回滚

备份必须包含 `.env`、`local/` 与所有持久数据。SQLite 运行时不能只复制一个 `webhook.db` 文件，否则可能遗漏 WAL；下面使用短暂停机备份，按本指南的默认数据路径执行：

```bash
cd /opt/runtime
runtime_backup_dir="/opt/runtime-backups/$(date -u +%Y%m%dT%H%M%SZ)"
install -d -m 0700 "$runtime_backup_dir"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  git rev-parse HEAD > "$runtime_backup_dir/revision.txt"
else
  cp DEPLOYMENT_MANIFEST.json "$runtime_backup_dir/"
fi
./bin/runtime-doctor.sh --report > "$runtime_backup_dir/doctor.txt"
docker compose --profile log-vector --profile log-fluent-bit stop
tar -C /opt/runtime -czf "$runtime_backup_dir/config.tar.gz" .env local
tar --numeric-owner -C /data -czf "$runtime_backup_dir/data.tar.gz" runtime
chmod 0600 "$runtime_backup_dir"/*.tar.gz
./bin/runtime-deploy.sh
```

改过数据路径时替换 `tar -C /data ... runtime`，确保整个 `RUNTIME_DATA_ROOT` 都被备份。备份含凭据和队列，按主机机密保存。切换采集器可能造成文件 offset 语义变化，更新前也应确认缓冲已经排空。

Git 部署更新：

```bash
git pull --ff-only
# 对照新的 .env.example 手动补齐/删除键，保留本机值。
./bin/runtime-install.sh
./bin/runtime-doctor.sh --live --report
```

安装器会保留 `.env` 与已有自定义 `local/`；但严格 dotenv 解析器会拒绝过时或未知键。只改已有配置、不需要补目录时可用 `./bin/runtime-deploy.sh`。

回滚时先停止当前栈，恢复审核过的代码版本或部署包、配套 `.env` / `local/` 与镜像 digest。Git 部署示例（先把备份路径替换为自己的实际目录）：

```bash
cd /opt/runtime
runtime_backup_dir=/opt/runtime-backups/20260909T193000Z
test -f "$runtime_backup_dir/config.tar.gz"
test -f "$runtime_backup_dir/revision.txt"
docker compose --profile log-vector --profile log-fluent-bit down --remove-orphans
runtime_restore_revision=$(cat "$runtime_backup_dir/revision.txt")
git switch --detach "$runtime_restore_revision"
tar -xzf "$runtime_backup_dir/config.tar.gz" -C /opt/runtime
```

部署包方式则在停止栈后，把当前 `/opt/runtime` 改名留存，在 `/opt` 解压备份时保存的原始部署包，核验校验和，再恢复 `config.tar.gz`。不要直接用旧包覆盖一棵包含新版本多余文件的代码树。

**仅当版本变化要求恢复旧数据时**，才在停止栈后执行下面的默认数据路径示例；普通配置回滚保留当前队列，跳过此步：

```bash
runtime_saved_data="/data/runtime-before-restore-$(date -u +%Y%m%dT%H%M%SZ)"
test ! -e "$runtime_saved_data"
mv /data/runtime "$runtime_saved_data"
tar --numeric-owner -xzf "$runtime_backup_dir/data.tar.gz" -C /data
```

恢复整个数据根并保留数值 UID/GID；不要把旧 SQLite 文件直接覆盖进运行中的队列。恢复旧快照会回退入队/投递状态，需留意重复通知和快照之后的事件。最后重新安装和验收：

```bash
cd /opt/runtime
./bin/runtime-install.sh
./bin/runtime-doctor.sh --live --report
```

停止和删除容器，不删除持久数据：

```bash
docker compose --profile log-vector --profile log-fluent-bit down --remove-orphans
```

两种 profile 只在这里用于指定停止/清理范围，不能用于 `up`。`monitor-internal` 是 external 网络，Compose down 不会删除它；确认无成员且不再使用 Runtime 时再执行 `docker network rm monitor-internal`。数据目录、配置、镜像都不会自动删除。`restart: unless-stopped` 能恢复意外重启前运行的容器；手动 down 后需要重新部署。

## 10. 常见问题与交付记录

| 现象 | 处理 |
| --- | --- |
| `sudo: a password is required` | 先取得 root shell；不是 Runtime 配置问题 |
| `unauthorized` / `denied` 拉镜像失败 | 用部署账号重新登录 GHCR，确认 package 读取权限；不要改为 `latest` |
| Doctor 提示 `.env` 权限不正确 | `chmod 600 .env`；继续用同一部署账号操作 |
| `.doctor.stamp` 无法写入 | 不混用 root 和普通账号运行部署；本指南统一使用 root |
| `DOCKER_GID` 不匹配或为 0 | 检查 rootful Docker Socket 属组，然后重新 bootstrap；不要手填 GID 0 |
| `monitor-internal Internal=false` | 已有同名非内部网络；确认成员和维护窗口后重建，bootstrap 不会在线改网络属性 |
| `compose fingerprint mismatch` | 检查过程中配置改变；停止并行编辑后重新部署，不要手改 stamp |
| `unknown ... .env key` | 对照 `.env.example` 删除废弃键；不能通过 `source .env` 绕过检查 |
| Vector `duplicate source/sink/transform id` | 确认 Compose 已移除 `VECTOR_CONFIG_DIR`；它和 `--config` 会重复加载同一文件 |
| 启用日志后 `/webhook/container-log` 仍 404 | 使用包含配置指纹修复的部署脚本重新安装，使 Webhook 读取新路由 |
| 容器 unhealthy / 超时 | 查看对应服务日志、数据目录 UID/GID 和配置；慢机可在 `.env` 将 `RUNTIME_WAIT_TIMEOUT` 增至 300 后重试 |
| healthy 但收不到通知 | 继续检查队列投递日志和 Telegram 权限；健康检查不验证 Bot token、群或话题 |
| adapter 读不到文件 | 核查 `LOG_INPUT_DIR`、服务子目录和文件的组读/遍历权限；等待发现空文件后再追加错误行 |

每台目标机保留：主机标识、系统/架构、Docker/Compose 版本、Git revision 或部署包 manifest、实际镜像 digest、profile、安装时间、doctor 报告、测试话题消息确认以及备份位置。不要把 `.env`、完整 `docker inspect` 或展开后的 `docker compose config` 作为公开验收附件，它们可能包含 token。
