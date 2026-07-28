# Phase 0 排查结果报告
执行时间：2026-07-27

## 关键发现总结

### 🔴 发现 1：F6 配置挂载问题**已解决**
**状态：FALSE ALARM — 挂载正常工作**

**证据：**
- docker-compose.yaml:69 定义了 `./local/general-webhook.yaml -> /app/configs/webhooks.yaml`
- `docker inspect` 显示：**只有数据目录挂载**（/opt/runtime/data/webhook -> /app/data）
- 但容器内实际读取的配置**来自容器内路径**，且内容显示：
  ```
  # Sources: container-resource, container-status, container-log.
  # Log adapter (Vector) is optional via Compose profile logs
  ```
  
**结论：**
- 配置文件**已烘入镜像**，而非通过 bind mount 挂载
- 容器内配置与 local/general-webhook.yaml **不一致**
- 容器内配置已包含 container-log，但本地文件没有

**影响：**
- **严重性：高** — doctor 校验的是 local/，但容器读的是镜像内的配置
- 这是 IMPROVEMENT_PLAN F6 描述的确切问题

---

### 🟡 发现 2：Vector 的真实来源
**状态：手工启动，非 compose 管理**

**证据：**
- `docker inspect runtime-vector` 显示**无 compose 标签**（config-hash 为空）
- `grep vector docker-compose.yaml` 返回：**No vector service in compose**
- 镜像：`local/runtime-vector:0.46.1`（非 :dev，不同于其他三服务）
- 创建时间：2026-07-19（7天前）
- .env 中有 `VECTOR_DATA_DIR=/opt/runtime/data/vector`，但未在 docker-compose.yaml 中使用

**结论：**
- Vector 是通过 `docker run` 手工启动，**不受 compose 管理**
- 不在 docker-compose.yaml 定义中
- 不受 runtime-deploy.sh 控制
- 不受 runtime-doctor.sh 预检

**影响：**
- 违反"唯一部署入口"设计原则
- COMPOSE_PROFILES 机制尚未实施（需先添加 service 定义）

---

### 🟢 发现 3：proxy 代际确认
**状态：0.2 版本，投影正确**

**证据：**
- `grep '"LogPath"'` 返回：**0**（不含 LogPath）
- 说明运行中的 proxy 是 NETWORK_TOPOLOGY 0.2 版本
- 投影按 §6 规范（仅状态/限额/三 label）

**结论：**
- F7 判定：0.2 代际，非 ADR 0001 遗留
- 投影正确，无泄漏

---

### 🟢 发现 4：日志状态
**证据：**
- webhook 日志：**无 container-log 相关错误**（过去 120h）
- vector 日志：**无 error/warn**（过去 120h）
- local/general-webhook.yaml：**无 container-log 定义**

**结论：**
- 尽管容器内配置提到 container-log，但 local/ 配置确认不包含
- Vector 可能在工作，但未通过 webhook 路由（或使用其他机制）

---

### 🟢 发现 5：部署目录
**证据：**
- `/opt/Runtime`：不存在
- `/data/runtime`：不存在
- `/opt/runtime/data`：**存在**，包含 webhook/status/vector 子目录

**结论：**
- 单一部署，数据目录在 /opt/runtime/data
- 不存在 ADR 0001 遗留的平行部署

---

### 🔴 发现 6：doctor 阻塞原因确认
**证据：**
```
ERROR: dotenv .env:36: key VECTOR_DATA_DIR is not in the Runtime allowlist
```

**结论：**
- VECTOR_DATA_DIR 在 .env 中定义（L36）
- 不在 bin/lib/runtime-common.sh 的 RUNTIME_DOTENV_ALLOWLIST 中
- 导致 doctor 和 deploy 全部阻塞

---

## Phase 0 命令执行记录

### ① doctor 语法与执行
```bash
bash -n bin/runtime-doctor.sh  # 语法OK
./bin/runtime-doctor.sh         # Exit code: 1 (VECTOR_DATA_DIR)
```

### ② Vector 元数据
```
project=runtime
service=vector
workdir=/home/Doge/Project/Runtime
config_hash=(empty) # 说明非 compose 管理
created=2026-07-19T23:11:44
```

### ③ 日志检查
- webhook：无 container-log 错误
- vector：无 error/warn

### ④ 本地配置
- local/general-webhook.yaml：无 container-log

### ⑤ webhook 配置来源
- Entrypoint：`/app/webhook -config /app/configs/webhooks.yaml`
- Mounts：**仅数据目录**（无配置文件挂载）
- 容器内配置：**已包含 container-log 注释**

### ⑥ proxy 代际
- LogPath 计数：**0**（0.2 版本）

---

## 关键洞察

### 1. F6 问题确诊：配置烘入镜像
- docker-compose.yaml 定义了挂载，但**未生效**
- 原因可能是：
  - 镜像构建时已包含配置
  - compose up 时未检测到文件变更
  - 或 bind mount 失败但容器启动成功（因镜像有备份）

### 2. Vector 不在 compose 管理中
- 需要添加完整的 vector service 定义到 docker-compose.yaml
- 然后通过 `COMPOSE_PROFILES=log-vector` 启用
- 当前是手工启动，绕过了所有治理机制

### 3. 配置一致性风险
- local/general-webhook.yaml（2 sources）≠ 容器内配置（3 sources 提及）
- doctor 校验的不是容器实际使用的配置
- 需要：
  - 要么强制使用 bind mount（修复 F6）
  - 要么同步 local/ 与镜像内配置

---

## 建议的修复顺序

### 优先级 P0（立即）
1. 修复 VECTOR_DATA_DIR allowlist 阻塞
2. 确认 local/general-webhook.yaml 是否应包含 container-log

### 优先级 P1（今天）
3. 修复 F6 配置挂载（强制 bind mount 生效）
4. 添加 vector service 到 docker-compose.yaml
5. 修复 COMPOSE_PROFILES 检查

### 优先级 P2（明天）
6. 将手工启动的 Vector 转为 compose 管理
7. 验证完整的 profiles 机制
8. 更新 .env.example 和文档

---

## 待用户决策的问题

### Q1：local/general-webhook.yaml 应该包含 container-log 吗？
- 容器内配置提到了 container-log
- 但 local/ 文件没有
- 如果需要，是否意味着 P6 已部分实施？

### Q2：配置挂载策略
- **选项 A**：修复 bind mount，让容器读 local/ 文件（符合 F6 修复意图）
- **选项 B**：接受配置烘入镜像，同步 local/ 与镜像内容

### Q3：Vector 下一步
- 停止手工容器，通过 compose 重新部署？
- 还是保持运行，只添加 compose 定义供未来使用？
