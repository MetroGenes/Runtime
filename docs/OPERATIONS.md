# 发布验收

新主机首次部署和日常运维步骤见 [DEPLOYMENT.md](DEPLOYMENT.md)，本机完整安装演练记录见 [DEPLOYMENT_TEST_2026-09-09.md](DEPLOYMENT_TEST_2026-09-09.md)。

本文是 Debian 12 主机完成静态检查后的手动验收入口。测试使用专用服务、专用日志目录和测试 token，不把测试数据写入生产告警队列。

## 自动隔离 canary

CI 在发布镜像前执行以下检查；开发机也可使用 Docker、Go 和 python3-yaml 运行：

```bash
docker build -f docker/docker-api-proxy/Dockerfile -t local/runtime-docker-api-proxy:audit-1.0.0 .
docker build -f docker/docker-status-monitor/Dockerfile -t local/runtime-docker-status-monitor:audit-1.0.0 .
python3 tests/integration/runtime_canary.py
```

Canary 使用随机命名的容器、网络、临时数据目录、测试 token 和独立监控 label。
它通过固定 digest 的 General Webhook 把通知投递到内部测试接收器，检查代理鉴权、
opt-in、字段投影、空闲事件流和 destroy 通知，以及两种 adapter 的单事件 JSON、
脱敏、UTF-8 字节截断、逐服务限流、递归日志排除、健康检查和 Webhook 中断恢复。
公网探针只请求 Telegram 的 HTTPS 首页，验证两个内部网络拒绝出站而 egress 网络允许。
退出时清理本轮容器和网络；不读取主机 `.env` 或 `local/`。设置 `PROXY_IMAGE` 和
`MONITOR_IMAGE` 可对已发布的 digest 运行相同检查。

私有 GHCR 镜像也可通过仓库现有的只读 package 权限验证：

```bash
gh workflow run verify-release.yml -f version=1.0.1
```

该工作流按版本标签从 GHCR 解析 manifest，核验 amd64/arm64、OCI version 与 Git tag
指向的源码提交，再按不可变 digest 回拉镜像运行相同 canary。

## 部署前

1. 在 `.env` 固定所有启用镜像的 `@sha256` digest，并确认 `DOCKER_API_TOKEN` 至少 32 字节。
2. 在 root shell 中执行 `./bin/runtime-bootstrap.sh` 和 `./bin/runtime-doctor.sh`；生产环境不要设置 `RUNTIME_ALLOW_UNPINNED_IMAGES=1`。
3. 执行 `docker compose config --format json | python3 bin/runtime-compose-policy.py`，并确认只渲染 core 或所选的一个日志 profile。

## 错误日志 canary

先启动选定的 adapter，再创建一个空 canary 文件并等待采集器发现它。随后写入一条普通
信息、一条带 `Authorization` 的错误和一条带 `Token` 的 critical 日志：

```bash
IFS=$'\t' read -r log_input_dir runtime_gid < <(
  sudo bash --noprofile --norc -c '
    set -euo pipefail
    source ./bin/lib/runtime-common.sh
    runtime_set_safe_path
    runtime_load_dotenv .env
    : "${RUNTIME_DATA_ROOT:?RUNTIME_DATA_ROOT required}"
    : "${RUNTIME_GID:?RUNTIME_GID required}"
    : "${LOG_INPUT_DIR:=${RUNTIME_DATA_ROOT}/log-inputs}"
    [[ "$RUNTIME_GID" =~ ^[1-9][0-9]*$ ]] || runtime_die "RUNTIME_GID must be a non-zero integer"
    LOG_INPUT_DIR="$(runtime_assert_data_path "$RUNTIME_DATA_ROOT" "$LOG_INPUT_DIR" LOG_INPUT_DIR)"
    printf "%s\t%s\n" "$LOG_INPUT_DIR" "$RUNTIME_GID"
  '
)
canary_dir="${log_input_dir}/canary"
sudo install -d -o root -g "$runtime_gid" -m 0750 "$canary_dir"
./bin/runtime-deploy.sh
sudo install -o root -g "$runtime_gid" -m 0640 /dev/null "$canary_dir/check.log"
sleep 15
printf '%s\n' \
  'INFO canary should-not-alert' \
  'ERROR canary Authorization: Bearer do-not-send' \
  'CRITICAL canary Token=do-not-send' \
  | sudo tee -a "$canary_dir/check.log" >/dev/null
```

检查 `docker compose logs` 和 General Webhook 队列：两条错误行应生成 `runtime.log.v1`，
普通行应被丢弃，通知文本不得包含 `do-not-send`。删除 canary 文件并清理测试队列。

## Webhook 中断恢复

1. 暂停 General Webhook：`docker compose stop general-webhook`。
2. 在 canary 目录写入至少四条错误日志，确认 adapter 保留本地 checkpoint/buffer 且不超过配置上限。
3. 恢复服务：`docker compose start general-webhook`，等待健康检查通过。
4. 确认缓冲事件随后入队并按 `dedupe_key` 去重；检查 adapter 和 Webhook 日志没有明文 token。

## 公网负向探针

执行 `./bin/runtime-doctor.sh --live` 并保留输出。Doctor 会分别在
`monitor-internal`、`docker-observe` 和 `runtime-egress` 创建临时探针；前两个网络访问
`https://api.telegram.org` 应失败，只有出站网络应成功。`runtime-live-checks.sh` 是 Doctor
加载的内部函数库，不是独立命令入口。

完成上述步骤后记录 Runtime revision、镜像 digest、profile、canary 时间和结果，作为发布记录的一部分。Runtime 不提供独立心跳服务；整机可用性由 General Webhook 的外部部署或基础设施监控负责。
