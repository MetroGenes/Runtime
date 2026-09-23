# 2026-09-09 本机部署演练记录

> 注：演练时使用了临时交付包（tar.gz + manifest）；该交付方式已从部署指南移除，正式部署以 Git 仓库为准。

## 环境与边界

| 项目 | 实测值 |
| --- | --- |
| 主机 | Debian GNU/Linux 12 (bookworm)，x86_64，8 CPU，约 16 GiB 内存，cgroup v2 |
| Docker / Compose | Engine `29.8.0`，Compose 插件 `5.5.1` |
| DockerRootDir / socket GID | `/var/lib/docker` / `996` |
| 代码副本 | `/opt/runtime-deploy-test` |
| 数据目录 | `/opt/runtime-deploy-test/data` |
| 源码基准 | `e0c5277eeb4bdf1aac46bc72f0396e2df8c0b43d`，叠加本次工作区的部署修复；交付包 manifest 记录实际文件 SHA-256 |
| 测试前 Docker 状态 | 没有运行或停止的业务容器；只有默认 bridge/host/none 网络 |
| 配置 | 从 `.env.example` 新建，使用独立随机 source/admin token 和假 Telegram 参数；没有复制开发目录的 `.env` 或 `local/` |

宿主机已经安装所需依赖，没有重装 Docker。普通账号的 sudo 需要密码，特权 bootstrap/install 通过临时 Debian 12 工具容器执行：挂载宿主机工具、Docker Socket、测试目录及 Docker 数据目录，使用宿主机 Docker daemon 启动真实 Runtime 容器。测试容器的数据和配置实际位于宿主机 `/opt`，没有使用 Docker-in-Docker。最终 `doctor --live --report` 直接在宿主机执行，工具容器已退出。

## 使用的镜像

| 组件 | 实际测试镜像 |
| --- | --- |
| API Proxy | 从本仓库 Dockerfile 构建的 `local/runtime-docker-api-proxy:deploy-test` |
| Status Monitor | 从本仓库 Dockerfile 构建的 `local/runtime-docker-status-monitor:deploy-test` |
| General Webhook | `ghcr.io/metrogenes/general_webhook@sha256:46c63624501c190760ed82f04b1f2a84e2e6bd014467106b45101e587d40db17` |
| Vector | `timberio/vector@sha256:ca248fb6b6839d8a02b487a3abe3f612c8f97fe164b7a7ccbf8f795eda0d935d` |
| Fluent Bit | `fluent/fluent-bit@sha256:d6dec000c4929a439562525728c708f6e99800d7ddc82efd6aa4f45f3a20b562` |

两个 Runtime 私有镜像的匿名拉取返回 `unauthorized`，本机现存 GitHub 凭据也已失效。因此明确设置了 `RUNTIME_ALLOW_UNPINNED_IMAGES=1` 进行源码镜像演练，没有把这一结果记作私有发布镜像验证。General Webhook、Vector、Fluent Bit 的固定 digest 已成功拉取。

## 真实安装发现并修复的问题

1. **Vector 重复加载配置。** 原 Compose 同时设置 `--config /etc/vector/vector.yaml` 和 `VECTOR_CONFIG_DIR=/etc/vector`。日志显示同时加载文件和目录，随后报 `duplicate source/sink/transform id` 并进入重启。删除重复的目录设置后，真实 Compose 容器进入 healthy；集成测试也开始读取 Compose 的字面环境配置，覆盖此问题。
2. **本地配置更新没有生效。** 提前配置了日志 token 的 core 节点启用 Vector 后，Webhook 容器 ID 没变，日志路由仍返回 404。现在 Doctor 与部署脚本对 Webhook/adapter 配置计算内容指纹并写入 Compose label，对应文件变化会重建消费者；拉取镜像后再次校验，阻止检查之后的配置漂移。
3. **切换 profile 留下旧采集器。** 原 `up --remove-orphans` 切到 Fluent Bit 后，Vector 和 Fluent Bit 同时 healthy。现在检查和拉取成功后明确停止、移除未选中的 adapter 容器，再启动新 profile；不删除其 checkpoint/buffer 目录。无效等待超时在任何清理之前被拒绝。

## 验证结果

| 验证项 | 结果与证据 |
| --- | --- |
| 首次 core 安装 | bootstrap、doctor、拉取、`up --wait` 完成，三个核心容器全部 healthy |
| Vector 与 Fluent Bit | 两种 profile 都通过真实安装，始终只有所选的一个 adapter，无宿主端口绑定 |
| 重复安装 | 分别重复安装两种 profile，容器 ID 和 `.env` 内容保持不变 |
| Fluent Bit 配置重载 | 修改 `normalize.lua` 后只重建 Fluent Bit，三个核心容器 ID 保持不变 |
| Vector 配置重载 | 修改 `vector.yaml` 后只重建 Vector |
| core → 日志 → core | 使用正确 JSON Content-Type 的无凭据探针：启用时日志路由返回 401，停用后返回 404；Webhook 重新加载匹配的 source 集合 |
| Vector → Fluent Bit | 旧 Vector 被移除，Fluent Bit healthy；核心服务容器 ID 保持不变 |
| 重启恢复 | 核心容器 restart 后重新等待健康，容器 ID 和 SQLite 文件 inode 保持不变 |
| 持久化与权限 | SQLite `PRAGMA integrity_check=ok`；`.env=0600`，Webhook/Status 目录分别为 `10001`/`10002` 所有；停用 adapter 后其数据目录仍存在 |
| 停机备份与同版本恢复 | 备份 `.env`、`local/`、完整数据根；保留原数据目录后恢复，配置内容、数值 UID/GID、SQLite schema/integrity 一致；重新安装后三个核心服务 healthy |
| 独立集成 canary | 修复后完整通过：代理鉴权/方法及路径边界、opt-in、字段投影、destroy 通知、两种 adapter 的脱敏、UTF-8 截断、限流、递归排除、Webhook 中断恢复 |
| 宿主机 live 验收 | `report: result=pass`，`exemptions=unpinned_images=development`；网络成员正确，Socket 只被 API Proxy 持有；内部网络出站失败、egress 成功；代理 conformance 通过 |
| 静态与回归 | ShellCheck、12 个 Shell 文件语法、dotenv/配置指纹、安装器和 Debian gate 测试通过；27 项 Python 检查通过；部署指南的 20 个 Bash 代码块通过语法检查 |

安装阶段的输出与容器摘要保存在 `/opt/runtime-deploy-test/evidence/`：`01`–`10` 对应重复安装、切换、配置重载和重启，`11-backup-restore` 对应恢复验证。停机备份位于 `/opt/runtime-deploy-test/backups/20260909T201428Z`，原数据目录保留为 `data-before-restore-20260909T201428Z`。

## 本次未证明的事项

- 没有目标主机的连接信息，因此这是本机演练，其他主机仍应按 [部署指南](DEPLOYMENT.md) 做现场验收。
- 没有实际向 Telegram 发消息；完整通知链在独立 canary 的本地接收器验收。目标机的真实 Bot、群权限、topic 与 Telegram 投递必须用指南中的专门步骤确认。
- 未重新验证两个私有 Runtime 发布镜像、arm64、其他 OS 或自定义 DockerRootDir。历史发布证据见 [RELEASE_1.0.0.md](RELEASE_1.0.0.md)。
- `DOCKER-USER` 链检查因本机 sudo 无法免密执行而产生 WARN；实际网络出站探针已通过，这不等于完成所有宿主机防火墙规则审计。
- 备份演练验证的是同版本配置/数据恢复，没有宣称跨版本数据库降级兼容性。

演练验收完成后清理本次 Runtime 容器和专用网络，保留 `/opt` 测试副本、数据、备份与证据。部署包只含源码、示例、指南及测试，不含这些主机配置和运行数据。
