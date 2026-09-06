# Runtime 1.0.0 发布记录

- 日期：2026-09-06
- Git tag：`1.0.0`
- 镜像源码：`853ec19794c6d67afd6a1121fbd5bfc151d32c96`
- Registry：私有 GHCR；架构：`linux/amd64`、`linux/arm64`
- [源码 CI](https://github.com/MetroGenes/Runtime/actions/runs/34058069711)：通过
- [1.0.0 发布 CI](https://github.com/MetroGenes/Runtime/actions/runs/34059355704)：通过

| 镜像 | Manifest digest |
| --- | --- |
| `ghcr.io/metrogenes/runtime-docker-api-proxy:1.0.0` | `sha256:0cf46ccc2a17a2b3a0ecc6ba71c953754f9974a10857709c795ae996a41b1886` |
| `ghcr.io/metrogenes/runtime-docker-status-monitor:1.0.0` | `sha256:d72201c01134fd3da67c9878396f3e270df8958e310cc1b6a5749b76af782aae` |

## 验证范围

- 两个 Go 模块：gofmt、Vet、单元测试、竞态测试；代理回归覆盖名称替换后的 opt-in 绕过。
- ShellCheck、所有 Shell 文件语法、dotenv/安装器/严格 Debian gate 回归测试。
- 21 项 Python 检查；core、Vector、Fluent Bit 三种真实 Compose 模型均通过安全策略。
- 两份 Webhook 模板通过固定上游镜像的 `-check-config`。
- Debian 12 本地与 CI canary：代理鉴权和字段投影、空闲事件流健康状态、容器销毁通知，
  两种 adapter 的单对象投递、JSON 凭据脱敏、800 字节 UTF-8 截断、逐服务限流、
  Runtime 日志排除、健康检查和 Webhook 中断后的缓冲恢复。
- 公网探针：两个内部网络拒绝外部 HTTPS，egress 网络允许；不发送 Telegram 消息。
- 发布 job 回拉正式 manifest，验证两个架构存在，并检查 amd64 镜像 OCI revision 对应上述源码。

正式产物可通过 `gh workflow run verify-release.yml -f version=1.0.0` 再次验证：
工作流按标签解析 GHCR manifest，检查 OCI version/revision，并以返回的 digest 运行 canary。
本记录及 `.env.example` 的 digest 回填属于发布后的元数据提交，镜像源码仍为上述 Git tag。

## 实验影响

首次 canary 曾使用默认监控 label，原有主机监控因此向其 Webhook 提交了 3 条
`canary-app` 测试告警。测试随后改用独立 `io.metrogenes.runtime.audit-monitor` label；
完整复测均使用独立容器、网络、数据目录和接收器，退出时清理测试资源。
