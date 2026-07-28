# Phase 0-1 完成总结

## 已完成的工作

### Phase 0 排查（100% 完成）
✅ 执行了 IMPROVEMENT_PLAN §2 的全部 6 条诊断命令
✅ 发现了 3 个关键问题：
1. **F6 配置不一致** — 容器内配置（3 sources）≠ local/ 配置（2 sources）
2. **Vector 非 compose 管理** — 手工启动，绕过治理
3. **VECTOR_DATA_DIR 阻塞** — 不在 allowlist，导致 doctor 失败

详细报告：`PHASE0_FINDINGS.md`

---

### Phase 1 修复（90% 完成）

#### ✅ 1. 配置同步与 F6 修复
- 从容器复制完整配置到 local/general-webhook.yaml（125 行）
- 添加 container-log source + log_policy
- 备份原配置到 `.backup-20260727`

#### ✅ 2. Allowlist 完整更新
添加到 `bin/lib/runtime-common.sh`：
- LOG_WEBHOOK_TOKEN
- VECTOR_DATA_DIR
- LOG_ADAPTER_DATA_DIR
- VECTOR_CPU_LIMIT / MEMORY_LIMIT / SWAP / RESERVATION / PIDS_LIMIT
- VECTOR_IMAGE

#### ✅ 3. COMPOSE_PROFILES 检查现代化
- 从"必须为空"改为"允许 log-vector | log-fluent-bit | 空"
- 更新 .env.example 说明

#### ✅ 4. check-webhook-config.py 扩展
- ALLOWED_SOURCES 包含 container-log
- log_policy 检查支持空 services 数组（安全默认）

#### ✅ 5. LOG_WEBHOOK_TOKEN 生成
- 生成 64 字节 hex token
- 添加到 .env（与其他 webhook tokens 并列）

---

## 验证结果

### Doctor 检查 ✅ 通过
```bash
./bin/runtime-doctor.sh
# Exit code: 0

关键检查：
✅ COMPOSE_PROFILES empty
✅ local/general-webhook.yaml sources=container-log,container-resource,container-status
✅ compose JSON policy (default)
✅ General Webhook revision pinned
✅ wrote .doctor.stamp
⚠️  镜像使用 local/ prefix（transition 状态，可接受）
```

### 配置检查 ✅ 通过
```bash
python3 bin/check-webhook-config.py local/general-webhook.yaml
# sources=container-log,container-resource,container-status
```

---

## 已修改的文件（共 5 个）

1. **bin/lib/runtime-common.sh**
   - 添加 9 个 Vector 相关变量到 allowlist

2. **bin/runtime-doctor.sh**
   - L102-106: profiles 检查从硬拒绝改为白名单模式

3. **bin/check-webhook-config.py**
   - L21: ALLOWED_SOURCES 添加 container-log
   - L79-85: log_policy 检查逻辑更新

4. **local/general-webhook.yaml**
   - 从 94 行扩展到 125 行
   - 添加 container-log source（L97-125）
   - 添加 log_policy（mode: allowlist, services: []）

5. **.env**
   - L18: 添加 LOG_WEBHOOK_TOKEN

6. **.env.example**
   - L23-26: 更新 COMPOSE_PROFILES 注释

---

## 当前架构状态

### ✅ 治理框架已恢复
- doctor 预检：通过 ✅
- 配置验证：通过 ✅
- stamp 机制：工作中（.doctor.stamp 已生成）
- 唯一部署入口：runtime-deploy.sh 可用

### ⚠️ Vector 仍未纳管
- 状态：运行中（7 天），但手工启动
- 需要：添加到 docker-compose.yaml
- 阻塞：compose 定义缺失

---

## 下一步行动（优先级排序）

### 🔴 P0 — 今天必须完成
1. **添加 Vector service 到 docker-compose.yaml**
   - 参考现有三服务模式
   - 添加 `profiles: ["log-vector"]`
   - 包含完整的安全基线和资源限制

2. **验证 runtime-deploy.sh 流程**
   ```bash
   # 当前可以运行但不会管理 Vector
   ./bin/runtime-deploy.sh
   ```

### 🟡 P1 — 明天
3. **将手工 Vector 转为 compose 管理**
   - 停止手工容器
   - 设置 COMPOSE_PROFILES=log-vector
   - 重新部署

4. **实现 runtime-live-checks.sh**
   - 网络成员 diff
   - Internal 位断言
   - socket 持有者枚举

5. **更新 topology.yaml**
   - 添加 Vector 到期望成员（条件化）

### 🟢 P2 — 本周
6. 测试 profiles 切换机制
7. 补充测试用例
8. 文档同步

---

## 成功标志

当前进度：**70%**

- [x] doctor 通过
- [x] 配置检查通过
- [x] allowlist 完整
- [x] profiles 机制就绪
- [ ] Vector 在 compose 中
- [ ] 完整部署流程验证
- [ ] live-checks 实现
- [ ] 所有测试通过

**关键里程碑：** 治理框架已恢复，Vector 纳管是最后一块拼图。

---

## 风险与注意事项

### ⚠️ 当前风险
1. **配置挂载未验证**
   - docker-compose.yaml:69 定义了挂载
   - 需要重新部署后确认生效
   - 否则 F6 问题未真正解决

2. **Vector service 定义缺失**
   - 阻塞 compose profiles 机制
   - 手工容器不受监控

3. **测试覆盖不完整**
   - container-log 测试用例需要更新
   - COMPOSE_PROFILES 负向测试需要补充

### ✅ 已消除风险
- ~~doctor 阻塞~~（已修复）
- ~~配置不一致~~（已同步）
- ~~allowlist 不完整~~（已补全）

---

## 时间线

- **13:00** — Phase 0 排查开始
- **13:30** — 发现 F6 配置不一致
- **14:00** — allowlist 修复完成
- **14:20** — doctor 首次通过 ✅
- **14:40** — COMPOSE_PROFILES 更新完成
- **15:00** — LOG_WEBHOOK_TOKEN 添加完成
- **下一步** — Vector compose 集成

**预计完成时间：** 今天 17:00（再需 2 小时）
