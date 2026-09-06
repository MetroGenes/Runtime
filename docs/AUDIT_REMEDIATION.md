# 第三方审查处置记录

> 对照：仓库根目录 `REVIEW.md`（2026-09-04）
> 处置日期：2026-09-05

## 已完成

| 审查主题 | 处置 |
| --- | --- |
| 三种 Compose 渲染未进入 CI | CI 分别渲染 core、Vector、Fluent Bit，并对每份真实模型执行安全策略；两份 Webhook 模板都执行 Python checker 和上游 `-check-config`。 |
| Fluent Bit 无逐 service 限流 | Lua normalizer 按 service 实施每 60 秒最多 3 条，定期清理状态；Doctor 检查对应配置。 |
| App 主动事件声明与实现冲突 | 删除 Runtime 的 App 主动 source 与网络接入约定，只保留固定 resource/status/log source；业务自定义事件归 App 自身通知系统。 |
| 发布物迁移不完整 | Webhook、Vector、Fluent Bit 模板及安装脚本统一放入当前仓库路径，Bootstrap 按 profile 初始化主机 `local/`。 |
| 根目录危险手工脚本 | 删除会清卷或直接推送主分支的脚本。 |
| 独立心跳组件 | 删除组件目录、宿主脚本、dotenv key、CI 与文档接线；整机不可用检测交给外部部署的 General Webhook 或基础设施监控。 |
| Docker observe API 无二次鉴权 | Proxy 强制至少 32 字节的 Bearer token；Monitor 的轮询和事件流均发送该 token，转发到 Docker 前移除凭据。 |
| Docker 元数据暴露过宽 | 容器列表和事件只保留 opt-in 容器；inspect/stats 先验证 opt-in；list、inspect、stats、events、info 均做有界字段投影。 |
| 浮动镜像与权限门禁 | Doctor 要求所有启用镜像使用 `@sha256`，仅允许显式开发豁免；Compose 策略禁止所有服务使用 latest 或隐含 latest，并机械校验 adapter 资源上限。 |
| Fluent Bit 健康检查无效 | 健康检查改为加载实际配置的 `fluent-bit --dry-run`。 |
| 镜像供应与文档不一致 | 统一为生产拉取外部 digest、Runtime 自有镜像由 CI 发布、本地构建仅用于开发。 |
| 低风险与文档项 | 补齐 Runtime 自身日志排除、错误边界匹配、共享 Debian gate、最小 CI 权限、ADR 索引和发布验收 runbook。 |

## 明确决策

2026-09-06 发布复核另行修复了：两种 adapter 默认 JSON 数组与 Webhook 对象提取不兼容、
Vector 限流键未使用模板导致全局限流、UTF-8 字节截断与 JSON 凭据脱敏、Fluent Bit
健康检查的可执行文件路径、安装器悬空符号链接与参数冲突、严格 Shell 下 Debian
可选字段缺失，以及代理 opt-in 检查后继续按可变容器名称转发的问题。
这些路径已加入单元测试、安装器 fixture 和真实 Docker canary；镜像发布依赖所有检查通过。

- 不新增自动回滚脚本。发布记录保留旧 Git revision 与镜像 digest，故障处置按运维变更流程手工恢复。
- Proxy 与 Monitor 的共享 token 通过容器环境注入；本机 Docker 管理员仍可读取。它用于限制内部网络成员，不对抗宿主机管理员。
- Proxy 进程仍直接持有 Docker Socket。进程被攻破后，HTTP allowlist 无法约束其直接 Socket 访问，因此该镜像仍是高敏边界。

## 发布验证与目标机门禁

1. `1.0.0` 已发布；`.env.example` 固定两个正式多架构 manifest digest。
   Go、Shell、Python、三种 Compose 模型与真实 Docker canary 均通过版本 CI。
2. Debian 12 本地 canary 和 CI 均已完成错误日志、Webhook 中断恢复和公网负向探针；
   revision、digest 与 CI 链接见 [RELEASE_1.0.0.md](RELEASE_1.0.0.md)。
3. 每台实际部署目标机仍需按 [OPERATIONS.md](OPERATIONS.md) 执行
   `./bin/runtime-doctor.sh --live`，验证该机器自己的路径、权限、网络成员和凭据。
