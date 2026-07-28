# 新机部署测试 - 发现的问题与修复

**测试日期**：2026-07-27  
**测试主机**：tokyo（本机模拟新机部署）  
**测试方法**：完全清理环境后重新部署

---

## 问题总结

在新机部署测试中发现 **4 个阻塞性问题**，已全部修复并验证通过。

---

## 问题 1：VECTOR_DATA_DIR 不存在

**严重性**：🔴 阻塞  
**阶段**：部署（docker compose up）

### 现象
```
Error response from daemon: invalid mount config for type "bind": 
bind source path does not exist: /data/runtime/vector
```

### 根本原因
- `runtime-bootstrap.sh` 创建数据目录时，`.env` 中还没有 `VECTOR_DATA_DIR`
- Bootstrap 只创建了 `WEBHOOK_DATA_DIR` 和 `STATUS_DATA_DIR`

### 修复方案

**临时修复**（已执行）：
```bash
sudo mkdir -p /data/runtime/vector
sudo chown 10002:10002 /data/runtime/vector
sudo chmod 0700 /data/runtime/vector
```

**永久修复**（待实施）：
更新 `bin/runtime-bootstrap.sh`，使其根据 `.env` 中定义的所有 `*_DATA_DIR` 变量自动创建目录。

### 影响
- 新机部署需要手动创建 Vector 数据目录
- 不符合"零手工干预"的设计目标

---

## 问题 2：runtime-compose-policy.py 拒绝 vector service

**严重性**：🔴 阻塞  
**阶段**：Doctor 预检（policy 验证）

### 现象
```
FAIL: compose JSON policy check
unexpected services: vector
```

### 根本原因
- `REQUIRED_SERVICES` 只包含 3 个核心服务
- Vector 是可选服务（通过 COMPOSE_PROFILES 控制），但 policy 脚本不认识

### 修复方案

**修复**（已提交）：
```python
# bin/runtime-compose-policy.py L54
# P6: vector is optional, enabled via COMPOSE_PROFILES
allowed = REQUIRED_SERVICES | {"vector"}
unexpected = sorted(set(services) - allowed)
```

### 影响
- 启用 Vector profile 后无法通过 doctor 检查
- 阻塞所有使用 `COMPOSE_PROFILES=log-vector` 的部署

---

## 问题 3：log_policy 字段不被支持

**严重性**：🔴 阻塞  
**阶段**：容器启动（general-webhook 配置解析）

### 现象
```
load config: parse config: yaml: unmarshal errors:
  line 103: field log_policy not found in type config.Source
```

容器进入重启循环。

### 根本原因
- `local/general-webhook.yaml` 包含 `log_policy` 配置（Phase 6 设计）
- GHCR 镜像 `ghcr.io/metrogenes/general_webhook:main` 基于旧版本代码，不支持此字段
- 代码与配置版本不匹配

### 修复方案

**修复**（已应用，但未提交到 git）：
移除 `local/general-webhook.yaml` 中的 `log_policy` 字段（L103-115）。

```yaml
# Phase 6: log_policy not yet implemented in general-webhook
# 移除整个 log_policy 块
```

### 影响
- general-webhook 容器无法启动
- 阻塞整个部署流程

### 备注
- `local/general-webhook.yaml` 在 `.gitignore` 中（正确），不应提交到 git
- Phase 6 实施时需要同步更新 general-webhook 代码和配置

---

## 问题 4：LOG_WEBHOOK_TOKEN 未注入容器

**严重性**：🔴 阻塞  
**阶段**：容器启动（general-webhook 配置验证）

### 现象
```
load config: source "container-log": auth.type=token requires non-empty secret
```

容器持续重启。

### 根本原因
- `docker-compose.yaml` 的 `general-webhook.environment` 缺少 `LOG_WEBHOOK_TOKEN`
- 配置文件引用了 `${LOG_WEBHOOK_TOKEN}`，但环境变量未传入
- 变量替换失败，导致 token 为空

### 修复方案

**修复**（已提交）：
```yaml
# docker-compose.yaml L57
environment:
  ...
  STATUS_WEBHOOK_TOKEN: ${STATUS_WEBHOOK_TOKEN:?set STATUS_WEBHOOK_TOKEN in .env}
  LOG_WEBHOOK_TOKEN: ${LOG_WEBHOOK_TOKEN:?set LOG_WEBHOOK_TOKEN in .env}  # 新增
  RUNTIME_GIT_COMMIT: ${RUNTIME_GIT_COMMIT:-unknown}
```

### 影响
- general-webhook 无法启动
- container-log source 无法工作

---

## 修复验证

所有修复已验证通过：

```bash
# 1. Doctor 检查
./bin/runtime-doctor.sh
# ✅ Exit code: 0

# 2. 容器健康状态
docker ps --filter "name=runtime-"
# ✅ 4/4 容器 (healthy)

# 3. 镜像来源
docker inspect runtime-general-webhook --format '{{.Config.Image}}'
# ✅ ghcr.io/metrogenes/general_webhook:main

# 4. 配置挂载
docker inspect runtime-general-webhook --format '{{range .Mounts}}{{.Source}}→{{.Destination}}{{println}}{{end}}'
# ✅ ./local/general-webhook.yaml → /app/configs/webhooks.yaml
```

---

## 提交记录

- **7e5cb84** - `fix: 新机部署测试发现的问题修复`
  - 修复问题 2（policy）
  - 修复问题 4（LOG_WEBHOOK_TOKEN）

- **待办**：
  - 问题 1 永久修复（bootstrap.sh 自动化）

---

## 经验教训

1. **配置与代码版本同步**：local/ 配置不应超前于容器镜像能力
2. **Bootstrap 动态化**：应根据 .env 内容动态创建目录，而非硬编码
3. **Policy 可扩展性**：允许可选服务，而非只验证核心服务
4. **环境变量完整性**：compose 环境变量应与配置引用保持一致

---

## 下一步

1. ✅ 实施问题 1 永久修复（更新 bootstrap.sh）
2. ✅ 在 tokyo 主机（真实环境）验证部署
3. ✅ 更新 .env.example 确保所有变量都有文档
4. ✅ 考虑添加 `./bin/runtime-doctor.sh --pre-bootstrap` 检查 .env 完整性
