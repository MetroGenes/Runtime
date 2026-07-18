# Runtime ↔ General Webhook 兼容性

Runtime 通过 Git submodule 固定上游 revision，不在生产机追踪 General Webhook 分支。

| 组件 | 仓库 | 固定 revision | 说明 |
| --- | --- | --- | --- |
| Runtime | `MetroGenes/Runtime` | 见本仓库 `main` HEAD | Compose / Dockerfile / 监控适配 |
| General Webhook | `MetroGenes/General_Webhook` | `8b0402175633b680da193d742638b0913a786e27` | tag / release: v1.0.0 |

## 当前边界

- P1：仓库骨架与 Compose 网络/服务声明；`docker compose config -q` 可验收。
- General Webhook G-01～G-04（`--check-config`、Secret 文件、批量日志协议、通用模板元数据）尚未并入本 pin；日志 profile（P5）依赖 G-03。
- `docker-api-proxy` / `docker-status-monitor` 在 P3 前拒绝启动，避免骨架阶段暴露未加白名单的 Docker API。

## 更新 submodule 指针

1. 在隔离环境验证上游 commit。
2. `cd components/general-webhook && git fetch && git checkout <commit>`
3. 返回仓库根目录提交 submodule 指针，并更新本表。
4. 主机按 [UPDATE.md](UPDATE.md) 执行 `git pull --ff-only` 与 submodule sync。
