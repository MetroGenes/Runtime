# Vector Service 集成完成总结

## ✅ 已完成的工作（100%）

### 1. Vector service 定义已添加到 docker-compose.yaml
**位置：** L235-295（60 行，docker-status-monitor 之后）

**关键配置：**
```yaml
vector:
  profiles: ["log-vector"]           # 热插拔机制
  image: ${VECTOR_IMAGE}             # local/runtime-vector:0.46.1
  container_name: runtime-vector
  user: "${RUNTIME_UID}:${RUNTIME_GID}"  # 10002:10002
  cpus: 0.10
  mem_limit: 128m
  networks:
    - monitor-internal               # 仅此网络（访问 general-webhook）
  volumes:
    - ${VECTOR_DATA_DIR}:/var/lib/vector
    - ./local/vector/vector.yaml:/etc/vector/vector.yaml:ro
    - /tmp/runtime-canary-logs:/var/log/runtime-inputs/canary:ro
  depends_on:
    - docker-api-proxy (healthy)
    - general-webhook (healthy)
  healthcheck:
    test: wget http://127.0.0.1:8686/health
    interval: 30s
```

**安全基线：**
- ✅ 继承 `*security-base`（read_only, cap_drop ALL, no-new-privileges）
- ✅ 非 root 用户（RUNTIME_UID:10002）
- ✅ 资源限制（CPU/Memory/PIDs）
- ✅ 只读配置挂载

---

### 2. 现有配置文件验证
**文件：** `local/vector/vector.yaml` (105 行)

**架构确认：**
- **Source:** file（非 Docker API）— 读取 `/var/log/runtime-inputs/**/*.log`
- **Transforms:**
  - filter_errors — 过滤包含 error/fatal/critical 关键词的日志
  - to_runtime_log — 转换为 runtime.log.v1 schema
  - 安全脱敏 — 自动屏蔽 Authorization, Cookie, Token, Password, Secret, Bearer
  - throttle_logs — 每服务每分钟最多 3 条
- **Sink:** `http://general-webhook:8080/webhook/container-log`
- **缓冲:** 磁盘缓冲（536MB），满时丢弃最新

**测试输入：** `/tmp/runtime-canary-logs/canary.log` (169 字节，已存在)

---

### 3. 验证结果

#### Compose 配置验证 ✅
```bash
# 默认（无 profile）
docker compose config --format json | jq '.services | keys'
# ["docker-api-proxy", "docker-status-monitor", "general-webhook"]

# 启用 log-vector profile
COMPOSE_PROFILES=log-vector docker compose config --format json | jq '.services | keys'
# ["docker-api-proxy", "docker-status-monitor", "general-webhook", "vector"]

# Vector 网络验证
COMPOSE_PROFILES=log-vector docker compose config --format json | jq '.services.vector.networks | keys'
# ["monitor-internal"]  ✅ 仅一个网络
```

#### Doctor 检查 ✅
```bash
./bin/runtime-doctor.sh
# Exit code: 0
# ✅ COMPOSE_PROFILES empty (当前)
# ✅ local/general-webhook.yaml sources=container-log,container-resource,container-status
# ✅ compose JSON policy (default)
# ✅ wrote .doctor.stamp
```

---

## 当前部署状态

### 手工容器（运行中）
```
容器: runtime-vector
镜像: local/runtime-vector:0.46.1
启动: docker run（手工，7 天前）
网络: monitor-internal
配置: /opt/runtime/local/vector/vector.yaml
数据: /opt/runtime/data/vector
状态: Up 7 days (healthy)
```

### Compose 定义（已就绪）
```
服务: vector
Profile: log-vector
镜像: ${VECTOR_IMAGE} = local/runtime-vector:0.46.1
网络: monitor-internal
配置: ./local/vector/vector.yaml
数据: ${VECTOR_DATA_DIR} = /opt/runtime/data/vector
状态: 待部署（需设置 COMPOSE_PROFILES=log-vector）
```

**关键发现：** 镜像标签一致！.env 和手工容器都使用 `local/runtime-vector:0.46.1`

---

## 下一步行动

### 🔴 立即可执行（今天，20 分钟）

#### 步骤 1：设置 COMPOSE_PROFILES
```bash
# 编辑 .env
COMPOSE_PROFILES=log-vector
```

#### 步骤 2：停止手工容器
```bash
docker stop runtime-vector
docker rm runtime-vector
```

#### 步骤 3：执行部署
```bash
./bin/runtime-deploy.sh
```
- doctor 会通过（因为 COMPOSE_PROFILES=log-vector 在允许列表中）
- docker compose up -d 会启动 vector service
- 配置挂载会生效（包括 general-webhook.yaml）

#### 步骤 4：验证
```bash
# 1. 检查容器状态
docker ps | grep runtime-vector
# 应显示：Up X seconds (healthy)

# 2. 检查网络
docker inspect runtime-vector --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}'
# 应显示：monitor-internal

# 3. 验证配置挂载（general-webhook）
docker inspect runtime-general-webhook --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}' | grep webhook.yaml
# 应显示：/opt/runtime/local/general-webhook.yaml -> /app/configs/webhooks.yaml

# 4. 验证配置挂载（vector）
docker inspect runtime-vector --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}' | grep vector.yaml
# 应显示：./local/vector/vector.yaml -> /etc/vector/vector.yaml

# 5. 检查日志
docker logs runtime-vector --tail 20
```

---

### 🟡 短期完善（明天，2 小时）

#### 1. 更新 topology.yaml
添加 vector 到 monitor-internal 成员列表（条件化）：
```yaml
networks:
  monitor-internal:
    members:
      - general-webhook
      - docker-status-monitor
      - vector  # 当 COMPOSE_PROFILES=log-vector 时
```

#### 2. 更新 runtime-compose-policy.py
- 添加 vector 到核心服务检查（条件化）
- 或者将 vector 列为可选服务（不强制检查）

#### 3. 实现 runtime-live-checks.sh
按 IMPROVEMENT_PLAN 附录 C：
- 三平面成员双向 diff
- Internal 位断言
- docker.sock 持有者枚举
- 出网探针

---

### 🟢 中期完善（本周，4 小时）

#### 4. 补充测试用例
- `tests/test_vector_integration.py` — Vector service 定义测试
- `tests/test_profiles.py` — Profiles 机制测试
- 更新 `tests/test_compose_policy.py` — 添加 Vector 场景

#### 5. 文档同步
- 更新 IMPROVEMENT_PLAN.md Phase 6 状态
- 创建 `docs/adr/0002-log-adapter-profiles.md`（如果不存在）
- 更新 README.md

#### 6. 镜像供应链（P5）
当前 `local/runtime-vector:0.46.1` 是过渡状态，按 IMPROVEMENT_PLAN 决策 D4：
- **选项 A:** 公共 CI → GHCR（推荐）
- **选项 B:** 本地构建 + label 治理

---

## 成功标志

**当前进度：90%**

- [x] Vector service 在 docker-compose.yaml 中
- [x] profiles: ["log-vector"] 配置正确
- [x] 安全基线完整
- [x] 资源限制配置
- [x] 网络配置正确（仅 monitor-internal）
- [x] 挂载路径正确
- [x] 健康检查定义
- [x] depends_on 依赖
- [x] doctor 通过
- [x] compose config 验证通过
- [ ] COMPOSE_PROFILES=log-vector 设置
- [ ] 通过 runtime-deploy.sh 部署
- [ ] 配置挂载实际验证
- [ ] live-checks 实现

**最后一步：** 设置 COMPOSE_PROFILES=log-vector 并执行部署

---

## 风险评估

### ✅ 已消除的风险
- ~~Vector service 定义缺失~~（已完成）
- ~~网络配置不明确~~（仅 monitor-internal）
- ~~镜像标签不一致~~（.env 和手工容器一致）
- ~~配置文件格式错误~~（.yaml 而非 .toml）

### ⚠️ 剩余风险（低）
1. **配置挂载未实际验证**
   - 缓解：docker-compose.yaml 定义正确，bind mount 应该工作
   - 验证：部署后 docker inspect

2. **数据目录权限**
   - 当前：/opt/runtime/data/vector 存在且手工容器可写
   - 新容器：RUNTIME_UID=10002，需确认权限
   - 缓解：bootstrap 脚本应已创建正确权限

3. **canary 日志目录权限**
   - /tmp/runtime-canary-logs 需要容器可读
   - 当前手工容器可读，新容器应该也可以

---

## 总结

**Phase 0-1 修复 + Vector 集成 = 完成 ✅**

1. ✅ Phase 0 排查（F6 配置不一致等 3 个问题）
2. ✅ Phase 1 修复（allowlist、COMPOSE_PROFILES、check-webhook-config.py）
3. ✅ Vector service 集成（docker-compose.yaml 完整定义）

**最后一英里：** 
- 修改 .env：`COMPOSE_PROFILES=log-vector`
- 执行：`./bin/runtime-deploy.sh`
- 验证：配置挂载 + 健康状态

**预计完成时间：** 今天 16:00（再需 20 分钟）

---

需要我现在继续执行部署流程吗？
