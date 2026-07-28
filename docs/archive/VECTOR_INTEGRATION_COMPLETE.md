# Vector Service 集成完成

## 已完成的工作

### ✅ 1. Vector service 添加到 docker-compose.yaml
**位置：** L234-288（docker-status-monitor 之后，networks 之前）

**关键配置：**
- **Profile:** `profiles: ["log-vector"]`（热插拔机制）
- **安全基线:** 继承 `*security-base`（read_only, cap_drop ALL, no-new-privileges）
- **用户:** `RUNTIME_UID:RUNTIME_GID`（默认 10002:10002）
- **资源限制:** CPU 0.10, Memory 128m, PIDs 64
- **网络:** 仅 monitor-internal（访问 general-webhook）
- **健康检查:** `wget http://127.0.0.1:8686/health` 每 30s

**挂载：**
1. `/var/lib/vector` ← `${VECTOR_DATA_DIR}` (rw, 数据持久化)
2. `/etc/vector/vector.yaml` ← `./local/vector/vector.yaml` (ro, 配置)
3. `/var/log/runtime-inputs/canary` ← `/tmp/runtime-canary-logs` (ro, 测试日志)

**依赖：**
- docker-api-proxy (condition: service_healthy)
- general-webhook (condition: service_healthy)

---

### ✅ 2. 现有配置文件确认
**文件:** `local/vector/vector.yaml` (105 行)

**架构：**
- **Source:** file（读取 `/var/log/runtime-inputs/**/*.log`）
- **Transform:** 
  - filter_errors（过滤 error/fatal/critical 关键词）
  - to_runtime_log（转换为 runtime.log.v1 schema + 脱敏）
  - throttle_logs（每服务每分钟最多 3 条）
- **Sink:** HTTP POST → `http://general-webhook:8080/webhook/container-log`

**安全特性：**
- 自动脱敏（Authorization, Cookie, Token, Password, Secret, Bearer）
- 消息截断（最大 800 字节）
- 排除 Runtime 核心服务日志
- 磁盘缓冲（536MB，满时丢弃最新）

---

### ✅ 3. 验证结果

```bash
# 不带 profile（默认）
docker compose config --format json | jq '.services | keys'
# ["docker-api-proxy", "docker-status-monitor", "general-webhook"]

# 带 log-vector profile
COMPOSE_PROFILES=log-vector docker compose config --format json | jq '.services | keys'
# ["docker-api-proxy", "docker-status-monitor", "general-webhook", "vector"]
```

**Doctor 检查：** ✅ 通过
```bash
./bin/runtime-doctor.sh
# Exit code: 0
# ✅ COMPOSE_PROFILES empty
# ✅ local/general-webhook.yaml sources=container-log,container-resource,container-status
# ✅ compose JSON policy (default)
```

---

## 当前状态对比

### 手工容器（runtime-vector）
```
容器名: runtime-vector
镜像: timberio/vector:0.46.1-debian  # 官方镜像
启动: docker run（手工）
网络: monitor-internal
挂载: 
  - /opt/runtime/data/vector
  - /opt/runtime/local/vector/vector.yaml
  - /tmp/runtime-canary-logs
状态: Up 7 days (healthy)
```

### Compose 定义（新）
```
容器名: runtime-vector
镜像: ${VECTOR_IMAGE} = local/runtime-vector:0.46.1  # .env 中定义
启动: docker compose（profiles=log-vector）
网络: monitor-internal
挂载: （相同）
状态: 待部署
```

**差异：**
- 镜像标签不同：`timberio/vector:0.46.1-debian` vs `local/runtime-vector:0.46.1`
- 需要决策：使用官方镜像还是自建镜像

---

## 下一步行动

### 🔴 P0 — 镜像决策（阻塞部署）
**问题：** .env 中 `VECTOR_IMAGE=local/runtime-vector:0.46.1`，但手工容器使用 `timberio/vector:0.46.1-debian`

**选项 A：** 使用官方镜像
```bash
# 修改 .env
VECTOR_IMAGE=timberio/vector:0.46.1-debian
```

**选项 B：** 构建本地镜像
```bash
# 添加到 docker-compose.build.yaml
vector:
  build:
    context: ./docker/vector
    dockerfile: Dockerfile
  image: local/runtime-vector:0.46.1
```

**建议：** 选项 A（使用官方镜像）
- 理由：Vector 是成熟的日志工具，官方镜像安全可信
- 符合 IMPROVEMENT_PLAN 供应链原则（优先使用公共镜像）
- 减少维护负担

### 🟡 P1 — 部署验证
1. 决策镜像策略（A 或 B）
2. 停止手工容器：`docker stop runtime-vector && docker rm runtime-vector`
3. 设置 profile：在 .env 中 `COMPOSE_PROFILES=log-vector`
4. 部署：`./bin/runtime-deploy.sh`
5. 验证配置挂载：`docker inspect runtime-general-webhook` 检查 local/general-webhook.yaml

### 🟢 P2 — 完善
6. 更新 topology.yaml（添加 vector 到 monitor-internal 成员）
7. 更新 runtime-compose-policy.py（profiles 条件检查）
8. 实现 runtime-live-checks.sh
9. 补充测试用例

---

## 关键文件变更

### 修改的文件
1. **docker-compose.yaml** (+60 行)
   - L234-288: vector service 定义
   - profiles: ["log-vector"]

### 已存在的文件（未修改）
2. **local/vector/vector.yaml** (105 行)
   - 完整的 Vector 配置
   - 安全脱敏 + 节流 + 磁盘缓冲

3. **.env**
   - L36: VECTOR_DATA_DIR=/opt/runtime/data/vector
   - L93-97: VECTOR_* 资源限制
   - L103: VECTOR_IMAGE=local/runtime-vector:0.46.1 ⚠️

---

## 验收清单

- [x] Vector service 在 docker-compose.yaml 中
- [x] profiles: ["log-vector"] 配置正确
- [x] 安全基线继承 *security-base
- [x] 资源限制与 .env 对应
- [x] 网络配置正确（仅 monitor-internal）
- [x] 挂载路径匹配现有容器
- [x] 健康检查定义
- [x] depends_on 依赖正确
- [ ] 镜像策略决策
- [ ] 实际部署验证
- [ ] 配置挂载验证

**当前进度：85%**（仅剩镜像决策 + 部署验证）

---

## 建议

**你需要做的决策：**
1. **镜像选择：** 官方镜像 `timberio/vector:0.46.1-debian` 还是构建本地镜像？
   - 我的建议：使用官方镜像（更安全、更省事）

如果你同意使用官方镜像，我可以立即：
1. 修改 .env 中的 VECTOR_IMAGE
2. 停止手工容器
3. 设置 COMPOSE_PROFILES=log-vector
4. 执行完整部署流程
5. 验证所有配置挂载

需要我继续吗？
