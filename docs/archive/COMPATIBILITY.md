# Runtime ↔ General Webhook 兼容性

Runtime 通过 Git submodule 固定上游 revision，不在生产机追踪 General Webhook 分支。

| 组件 | 仓库 | 固定 revision | 说明 |
| --- | --- | --- | --- |
| Runtime | `MetroGenes/Runtime` | 见本仓库 `main` HEAD | Compose / Dockerfile / 监控 |
| General Webhook | `MetroGenes/General_Webhook` | `affd934b616f5654cf6fe3f4c2b8b8cd2522eb94` | post-v1.0.0 durable-delivery fix; no newer tag |

## 当前边界

- 默认启动 `general-webhook`、`docker-api-proxy`、`docker-status-monitor`。
- 当前唯一支持平台为 **Debian 12（bookworm）+ cgroup v2**。
- 最低支持 Docker Engine 24.0 与 Docker Compose plugin 2.20；更旧版本不进入兼容矩阵。
- Debian 13 和其它发行版当前由 Doctor 明确拒绝；完成独立兼容测试后再更新本表。
- 日志采集不在本版本，也没有既定实现；未来扩展见 [CONTAINER_LOG_CONTRACT.md](CONTAINER_LOG_CONTRACT.md)。
- Proxy 通过 `group_add: DOCKER_GID` 访问 docker.sock，不以 root 运行。
- Runtime 自有 Proxy/Monitor 与固定的 General Webhook revision 均按 Go 1.26.5 module 与 builder 验证。
- 当前串行轮询模型支持约 20 个 opt-in 容器；超过该规模需先完成并发/超时专项测试。
- 核心性能监控仍处于生产验收阶段；Runtime revision 应在审查问题关闭和完整 canary 后标记。

## 平台矩阵

| 平台 | 状态 | 门槛 |
| --- | --- | --- |
| Debian 12 / amd64 / cgroup v2 / Engine ≥24 / Compose ≥2.20 | 当前支持、验收中 | Doctor、build/up、Proxy 负向测试、受控性能测试、完整 Telegram canary |
| Debian 13 | 不支持 | Doctor 适配、Docker/cgroup 回归、Bootstrap 与真实告警测试 |
| 其它发行版/架构 | 不支持 | 独立设计与兼容认证 |

“镜像可以构建”不等于平台兼容。只有本表明确列为支持且完成对应门槛，才能进入生产部署。

## 更新 submodule 指针

1. 在隔离环境验证上游 commit。
2. `cd components/general-webhook && git fetch && git checkout <commit>`
3. 返回仓库根目录提交 submodule 指针，并更新本表。
4. 主机按 [UPDATE.md](UPDATE.md) 执行 `git pull --ff-only` 与 submodule sync。
