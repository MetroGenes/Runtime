# 修复进展报告 - 第一阶段完成

## 已完成的修复（2026-07-27）

### ✅ 1. 配置同步（F6 修复）
**问题：** local/general-webhook.yaml 与容器内配置不一致
**解决：** 
- 从容器复制完整配置到 local/（包含 container-log source）
- 添加 log_policy 定义（mode: allowlist, services: []）
- 备份旧配置到 local/general-webhook.yaml.backup-20260727

**验证：**
```bash
python3 bin/check-webhook-config.py local/general-webhook.yaml
# 输出: sources=container-log,container-resource,container-status
```

### ✅ 2. VECTOR_DATA_DIR 阻塞修复
**问题：** VECTOR_DATA_DIR 不在 RUNTIME_DOTENV_ALLOWLIST 导致 doctor 失败
**解决：** 添加到 bin/lib/runtime-common.sh 的 allowlist：
- VECTOR_DATA_DIR
- LOG_ADAPTER_DATA_DIR
- LOG_WEBHOOK_TOKEN
- VECTOR_CPU_LIMIT
- VECTOR_MEMORY_LIMIT
- VECTOR_MEMORY_SWAP_LIMIT
- VECTOR_MEMORY_RESERVATION
- VECTOR_PIDS_LIMIT
- VECTOR_IMAGE

**验证：**
```bash
./bin/runtime-doctor.sh
# Exit code: 0 ✅
```

### ✅ 3. COMPOSE_PROFILES 检查更新
**问题：** doctor 硬拒绝任何 profile（L102-106）
**解决：** 
- 修改检查逻辑，允许 log-vector、log-fluent-bit 或空
- 更新 .env.example 注释，说明 profiles 用途

**验证：**
```bash
COMPOSE_PROFILES=log-vector ./bin/runtime-doctor.sh  # ✅ 通过
COMPOSE_PROFILES=invalid ./bin/runtime-doctor.sh     # ❌ 拒绝
```

### ✅ 4. check-webhook-config.py 更新
**问题：** ALLOWED_SOURCES 不包含 container-log
**解决：**
- 添加 container-log 到 ALLOWED_SOURCES
- 修改 log_policy 检查逻辑：空 services 数组有效（安全默认）

---

## 当前状态

### Doctor 检查结果
```
✅ python3-yaml available
✅ docker compose 5.3.0
✅ .env mode 600
✅ required .env keys non-empty
✅ COMPOSE_PROFILES empty
✅ 所有阈值检查通过
✅ 数据目录权限正确
✅ OS Debian 12 (bookworm)
✅ 资源容量充足
✅ local/general-webhook.yaml sources=container-log,container-resource,container-status
✅ compose JSON policy (default)
✅ General Webhook revision pinned
⚠️  WEBHOOK_IMAGE uses local/ prefix (transition)
⚠️  DOCKER_API_PROXY_IMAGE uses local/ prefix (transition)
⚠️  STATUS_MONITOR_IMAGE uses local/ prefix (transition)
✅ wrote .doctor.stamp

Exit code: 0 ✅
```

### 配置文件状态
- ✅ local/general-webhook.yaml: 125 行（包含 3 sources）
- ✅ bin/check-webhook-config.py: 支持 container-log
- ✅ bin/lib/runtime-common.sh: 包含所有 Vector 变量
- ✅ bin/runtime-doctor.sh: 支持 profiles 机制
- ✅ .env.example: 更新 profiles 说明

---

## 待完成的工作

### 立即（今天）
1. **添加 Vector service 到 docker-compose.yaml**
   - 当前 Vector 是手工启动（不在 compose 中）
   - 需要完整的 service 定义（profiles: ["log-vector"]）
   
2. **添加 LOG_WEBHOOK_TOKEN 到 .env**
   - 当前 .env 缺少此变量
   - 需要生成至少 16 字节的安全 token

3. **验证配置挂载**
   - 重新部署后确认 bind mount 生效
   - `docker inspect` 应显示 local/general-webhook.yaml 挂载

### 短期（明天）
4. **将手工 Vector 转为 compose 管理**
   - 停止手工容器
   - 设置 COMPOSE_PROFILES=log-vector
   - 通过 runtime-deploy.sh 重新部署

5. **实现 runtime-live-checks.sh**
   - 按 IMPROVEMENT_PLAN 附录 C 实现
   - 网络成员 diff、Internal 位断言、socket 持有者枚举

6. **更新 topology.yaml**
   - 添加 runtime-vector 到期望成员（按 profiles 条件）

---

## 验证清单

### P1 验收 — 部分完成
- [x] `./bin/runtime-doctor.sh` 零退出码
- [x] `python3 bin/check-webhook-config.py local/general-webhook.yaml` 通过
- [x] COMPOSE_PROFILES 支持 log-vector/log-fluent-bit
- [x] VECTOR_DATA_DIR 等变量在 allowlist
- [ ] 配置挂载在容器中生效
- [ ] Vector service 在 docker-compose.yaml 中
- [ ] 负向测试用例更新

---

## 关键文件变更

### 修改的文件
1. `bin/lib/runtime-common.sh` — 添加 9 个 Vector 相关变量
2. `bin/runtime-doctor.sh` — profiles 检查从硬拒绝改为白名单
3. `bin/check-webhook-config.py` — 支持 container-log + log_policy
4. `local/general-webhook.yaml` — 从 94 行扩展到 125 行
5. `.env.example` — 更新 COMPOSE_PROFILES 注释

### 备份文件
- `local/general-webhook.yaml.backup-20260727` — 原始配置（2 sources）

---

## 下一步建议

1. 添加 Vector service 定义到 docker-compose.yaml
2. 生成并添加 LOG_WEBHOOK_TOKEN 到 .env
3. 运行 runtime-deploy.sh 验证完整流程
4. 检查配置挂载是否生效
5. 逐步实现 P2-P6 的剩余工作

**预计时间：** 1-2 小时完成 Vector compose 集成
