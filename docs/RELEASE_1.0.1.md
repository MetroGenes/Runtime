# Runtime 1.0.1 发布记录

- 日期：2026-09-23
- Git tag：`1.0.1`（`0bd11d0e8a9454be7c98d8b9775c84efa57e14e9`）
- Registry：私有 GHCR；架构：`linux/amd64`、`linux/arm64`
- [标签 CI](https://github.com/MetroGenes/Runtime/actions/runs/35802857162)：通过
- [verify-release](https://github.com/MetroGenes/Runtime/actions/runs/35803665872)：通过

| 镜像 | Manifest digest |
| --- | --- |
| `ghcr.io/metrogenes/runtime-docker-api-proxy:1.0.1` | `sha256:4b6c5df3650378db6b59c984bc990094cc0adf135c0d7f97942d59b40e3f3d75` |
| `ghcr.io/metrogenes/runtime-docker-status-monitor:1.0.1` | `sha256:a3a4e570eab5ad06ba72dfe75a89c571573bb931bce3dff053f9d76b0584a727` |

General Webhook 未变化，仍为 `ghcr.io/metrogenes/general_webhook:1.0.0`。

## 本版内容

1.0.1 是部署脚本与文档发布；两个 Runtime 镜像由与 1.0.0 相同的 proxy/monitor 源码
在新提交上重建，digest 因此更新。

- 部署脚本修复：对 `local/` 配置计算内容指纹并写入 Compose label，配置变化时重建消费者；
  切换 profile 时在启动前移除未选中的 adapter；在触碰容器前校验 `RUNTIME_WAIT_TIMEOUT`。
- 文档对齐：统一 root shell 约定；修正 `.env` 示例的行尾注释；用 `runtime-deploy.sh`
  替换手工 `compose up`；移除无工具支持的"方式 B"交付包路径与 `DEPLOYMENT_MANIFEST.json`
  处理；清除 `NETWORK_TOPOLOGY.md` 中的真实 Telegram chat/topic ID。
- 删除未跟踪的 `bin/test_telegram.py` 辅助脚本（README/DEPLOYMENT 的手工 `wget`
  验收步骤保留）。
## 计划外发现与处置（CI 测试脆弱性）

推送 1.0.1 后 CI `runtime-policy` 失败：
`test_removes_only_inactive_adapters_before_up` 在 CI 环境报
`'compose pull general-webhook' is not in list`。本地与审查环境都没有设置
`VECTOR_IMAGE` / `FLUENT_BIT_IMAGE`，而 CI 在 job 级设置了它们，于是启用的 adapter
也被拉取，实际命令为 `compose pull general-webhook vector`，精确字符串断言失效。这是
`8f91008` 引入、从未进入 CI 的测试脆弱性。

处置：

1. 新增提交 `test: isolate deploy gate fixture from runner image overrides`，把 fixture
   的 adapter 镜像显式置空，使该测试不再依赖 runner 环境变量；已用 CI 同款环境变量本地
   复现并验证修复。
2. 首次 `1.0.1` 标签指向 CI 失败的 `dc1f6bc`，且 `build-and-push` 被跳过、未发布任何
   镜像；因此删除并重建远端 `1.0.1` 到修复后的 `0bd11d0` 再推送。重跑后标签 CI
   （[run](https://github.com/MetroGenes/Runtime/actions/runs/35802857162)）与后续 main CI 全绿。

## 验证范围

- 标签 CI：两个 Go 模块 gofmt/vet/单元测试/竞态测试、ShellCheck 与全部 Shell 语法、
  20 项 Python 检查、doctor 与 Debian gate、三种 Compose 渲染安全策略、真实 Docker
  canary，全部通过；`build-and-push` 发布两个多架构清单。
- `verify-release.yml -f version=1.0.1` 按标签回拉两个镜像，核验 amd64/arm64、OCI
  version/revision，并以返回的 digest 运行 canary。
- digest 回填提交完成本记录与 `.env.example` / `COMPATIBILITY.md` 更新；镜像源码仍为
  上述 Git tag 提交。
