# Runtime 部署策略与集成建议

**日期：** 2026-07-27  
**背景：** Phase 0-1 修复完成，Vector 集成就绪，需要决策 general-webhook 集成策略

---

## 一、general-webhook 集成策略

### 问题陈述

**现状：**
- general-webhook 是你的公开项目
- 当前作为 git submodule 集成到 Runtime
- 不只服务于 Runtime 单一项目（通用组件）

**决策点：**
- **选项 A：** 本地构建（git submodule + docker-compose.build.yaml）
- **选项 B：** GitHub Action CI/CD + 镜像仓库（GHCR）

---

### 🎯 推荐：选项 B（GitHub Action + GHCR）

#### 理由

**1. 符合 IMPROVEMENT_PLAN Phase 5 供应链原则**
```
决策 D4：镜像供应链
- 公共组件应有独立的 CI/CD
- 构建一次，多处使用
- 版本管理清晰，可追溯
```

**2. 部署流程简化**

**选项 A（当前）：**
```bash
# 新机部署
git clone --recurse-submodules runtime
cd runtime
cp .env.example .env
# 编辑 .env
sudo ./bin/runtime-bootstrap.sh
./bin/runtime-build.sh              # 🔴 额外步骤：构建所有镜像（5-10分钟）
./bin/runtime-doctor.sh
./bin/runtime-deploy.sh
```

**选项 B（推荐）：**
```bash
# 新机部署
git clone runtime                   # 🟢 无需 --recurse-submodules
cd runtime
cp .env.example .env
# 编辑 .env（包含预构建镜像地址）
sudo ./bin/runtime-bootstrap.sh
./bin/runtime-doctor.sh
./bin/runtime-deploy.sh             # 🟢 直接拉取镜像，无需构建
```

**3. 版本管理优势**

**选项 A：**
```bash
# .env
WEBHOOK_IMAGE=local/runtime-general-webhook:dev
GENERAL_WEBHOOK_GIT_COMMIT=affd934b616f5654cf6fe3f4c2b8b8cd2522eb94

# 问题：
- 需要手工记录 git commit
- 不同主机可能本地构建不一致
- 无法轻易回滚到特定版本
```

**选项 B：**
```bash
# .env
WEBHOOK_IMAGE=ghcr.io/your-org/general-webhook:v1.2.3
# 或使用 digest（更安全）
WEBHOOK_IMAGE=ghcr.io/your-org/general-webhook@sha256:abc123...

# 优势：
✅ 版本语义清晰（v1.2.3）
✅ 所有主机使用完全相同的镜像
✅ 一键回滚：改 .env 版本号即可
✅ doctor 可以验证 digest 匹配
```

**4. 多项目复用**

```
general-webhook (公开组件)
    ↓ 镜像 → ghcr.io/your-org/general-webhook:v1.2.3
    ↓
    ├─→ Runtime 项目（监控栈）
    ├─→ 其他项目 A（日志收集）
    └─→ 其他项目 B（告警系统）

每个项目只需在 .env 中指定版本号，无需重复构建
```

---

### 实施方案

#### 阶段 1：general-webhook 仓库设置（1-2 小时）

**1.1 创建 GitHub Action**

```yaml
# .github/workflows/build-and-push.yml
name: Build and Push Docker Image

on:
  push:
    branches: [main, develop]
    tags: ['v*']
  pull_request:

env:
  REGISTRY: ghcr.io
  IMAGE_NAME: ${{ github.repository }}

jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: write
    
    steps:
      - name: Checkout
        uses: actions/checkout@v4
      
      - name: Docker meta
        id: meta
        uses: docker/metadata-action@v5
        with:
          images: ${{ env.REGISTRY }}/${{ env.IMAGE_NAME }}
          tags: |
            # tag: v1.2.3 → 1.2.3
            type=semver,pattern={{version}}
            # tag: v1.2.3 → 1.2
            type=semver,pattern={{major}}.{{minor}}
            # branch: main → main-sha-abc123
            type=sha,prefix={{branch}}-
            # branch: main → main (latest)
            type=ref,event=branch
      
      - name: Login to GHCR
        uses: docker/login-action@v3
        with:
          registry: ${{ env.REGISTRY }}
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      
      - name: Build and push
        uses: docker/build-push-action@v5
        with:
          context: .
          push: ${{ github.event_name != 'pull_request' }}
          tags: ${{ steps.meta.outputs.tags }}
          labels: ${{ steps.meta.outputs.labels }}
          # 缓存加速
          cache-from: type=gha
          cache-to: type=gha,mode=max
      
      - name: Output digest
        run: echo "Image pushed with digest ${{ steps.meta.outputs.digest }}"
```

**1.2 发布流程**

```bash
# 开发
git commit -m "feat: add new feature"
git push origin main
# → 自动构建：ghcr.io/your-org/general-webhook:main-sha-abc123

# 发布稳定版本
git tag v1.2.3
git push origin v1.2.3
# → 自动构建：
#   - ghcr.io/your-org/general-webhook:1.2.3
#   - ghcr.io/your-org/general-webhook:1.2
#   - ghcr.io/your-org/general-webhook:main
```

---

#### 阶段 2：Runtime 仓库适配（2-3 小时）

**2.1 更新 .env.example**

```bash
# General Webhook 镜像
# 生产环境使用固定版本号或 digest
# 开发环境可使用 :main 跟随最新
WEBHOOK_IMAGE=ghcr.io/your-org/general-webhook:1.2.3
# 或使用 digest（最安全）
# WEBHOOK_IMAGE=ghcr.io/your-org/general-webhook@sha256:abc123...

# Git commit 用于审计（可选，由 CI 填充）
GENERAL_WEBHOOK_GIT_COMMIT=affd934b616f5654cf6fe3f4c2b8b8cd2522eb94
```

**2.2 保留 docker-compose.build.yaml（开发用）**

```yaml
# docker-compose.build.yaml
# 仅用于本地开发/测试，生产环境不使用
services:
  general-webhook:
    build:
      context: ./components/general-webhook
      dockerfile: Dockerfile
    image: local/runtime-general-webhook:dev
```

**2.3 更新 runtime-doctor.sh 镜像检查**

```bash
# 当前（L450-460）：
if [[ "$WEBHOOK_IMAGE" =~ ^local/ ]]; then
  warn "WEBHOOK_IMAGE uses local/ prefix (transition; pin @sha256 before cutoff)"
fi

# 更新为：
if [[ "$WEBHOOK_IMAGE" =~ ^local/ ]]; then
  warn "WEBHOOK_IMAGE uses local/ prefix (dev mode; production must use registry + digest)"
elif [[ "$WEBHOOK_IMAGE" =~ @sha256: ]]; then
  ok "WEBHOOK_IMAGE pinned by digest"
elif [[ "$WEBHOOK_IMAGE" =~ :[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  ok "WEBHOOK_IMAGE uses semantic version"
else
  warn "WEBHOOK_IMAGE should use semantic version or digest"
fi
```

**2.4 更新 README.md 部署流程**

```markdown
## 首次部署

### 生产环境（推荐）

```bash
git clone git@github.com:MetroGenes/Runtime.git /opt/runtime
cd /opt/runtime
cp .env.example .env
chmod 600 .env

# 编辑 .env：填写 HOST_LABEL、TG_*、tokens
# WEBHOOK_IMAGE 使用预构建镜像（ghcr.io/...）

sudo ./bin/runtime-bootstrap.sh
./bin/runtime-doctor.sh
./bin/runtime-deploy.sh
```

### 开发环境（本地构建）

```bash
git clone --recurse-submodules git@github.com:MetroGenes/Runtime.git
cd Runtime
cp .env.example .env
chmod 600 .env

# 编辑 .env：使用 local/ 镜像前缀
# WEBHOOK_IMAGE=local/runtime-general-webhook:dev

sudo ./bin/runtime-bootstrap.sh
./bin/runtime-build.sh    # 本地构建所有镜像
./bin/runtime-doctor.sh
./bin/runtime-deploy.sh
```

### 日志监控（可选）

```bash
# 编辑 .env
COMPOSE_PROFILES=log-vector  # 或 log-fluent-bit

# 部署
./bin/runtime-deploy.sh

# 验证
docker ps | grep runtime-vector
```
```

---

#### 阶段 3：自动化依赖更新（可选，1 小时）

**3.1 Runtime 仓库添加依赖检查**

```yaml
# .github/workflows/check-deps.yml
name: Check Dependencies

on:
  schedule:
    - cron: '0 2 * * *'  # 每天 02:00 UTC
  workflow_dispatch:

jobs:
  check-webhook:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      
      - name: Get latest general-webhook version
        id: webhook
        run: |
          # 获取最新 v1.x.x tag
          LATEST=$(curl -s https://api.github.com/repos/your-org/general-webhook/releases/latest \
            | jq -r '.tag_name')
          echo "latest=$LATEST" >> $GITHUB_OUTPUT
          
          # 获取 digest
          DIGEST=$(docker manifest inspect ghcr.io/your-org/general-webhook:$LATEST \
            | jq -r '.manifests[0].digest')
          echo "digest=$DIGEST" >> $GITHUB_OUTPUT
      
      - name: Check if update needed
        id: check
        run: |
          CURRENT=$(grep "WEBHOOK_IMAGE=" .env.example | cut -d= -f2)
          if [[ "$CURRENT" != *"${{ steps.webhook.outputs.latest }}"* ]]; then
            echo "update_needed=true" >> $GITHUB_OUTPUT
          fi
      
      - name: Update .env.example
        if: steps.check.outputs.update_needed == 'true'
        run: |
          sed -i "s|WEBHOOK_IMAGE=.*|WEBHOOK_IMAGE=ghcr.io/your-org/general-webhook@${{ steps.webhook.outputs.digest }}|" .env.example
          sed -i "s|# Version:.*|# Version: ${{ steps.webhook.outputs.latest }}|" .env.example
      
      - name: Create Pull Request
        if: steps.check.outputs.update_needed == 'true'
        uses: peter-evans/create-pull-request@v5
        with:
          commit-message: "chore: update general-webhook to ${{ steps.webhook.outputs.latest }}"
          title: "Update general-webhook to ${{ steps.webhook.outputs.latest }}"
          body: |
            Automated dependency update
            
            - general-webhook: ${{ steps.webhook.outputs.latest }}
            - Digest: ${{ steps.webhook.outputs.digest }}
            
            Please review and merge.
          branch: deps/webhook-${{ steps.webhook.outputs.latest }}
```

---

### 迁移计划

#### Phase A：准备（不影响当前运行）

1. ✅ general-webhook 仓库添加 GitHub Action
2. ✅ 推送 v1.0.0 tag，验证镜像构建
3. ✅ Runtime 更新 .env.example（添加注释说明两种模式）

#### Phase B：试点（单机验证）

4. ✅ 测试主机修改 .env：使用 ghcr.io 镜像
5. ✅ 执行 `./bin/runtime-deploy.sh`
6. ✅ 验证功能正常

#### Phase C：全面推广

7. ✅ 更新 README.md 部署流程
8. ✅ 更新 runtime-doctor.sh 镜像检查
9. ✅ 所有主机迁移到 ghcr.io 镜像
10. ✅ 保留 docker-compose.build.yaml 供开发使用

---

### 对比总结

| 维度 | 选项 A（本地构建） | 选项 B（镜像仓库） |
|------|-------------------|-------------------|
| **部署速度** | 5-10 分钟（构建） | 1-2 分钟（拉取） |
| **新机部署** | 需要 submodule | 仅需 runtime 仓库 |
| **版本管理** | Git commit（不直观） | Semantic version（清晰） |
| **一致性** | 可能不一致 | 完全一致（同一镜像） |
| **回滚** | 需要 git checkout | 改 .env 版本号 |
| **多项目复用** | 每个项目都要构建 | 构建一次，到处使用 |
| **供应链安全** | 本地控制 | 可用 digest 固定 |
| **CI/CD 集成** | 困难 | 容易 |
| **开发体验** | 可本地改代码 | 需发布新版本 |

---

## 二、网络拓扑图优化

### 当前状态

```
topology.yaml (已更新)：
- monitor-internal: webhook, monitor, (vector*)
- docker-observe: proxy, monitor
- runtime-egress: webhook
- adapter_profiles: 定义了 log-vector 和 log-fluent-bit

*conditional：当 COMPOSE_PROFILES=log-vector 时
```

### 需要的文档更新

#### 2.1 更新 NETWORK_TOPOLOGY.md（如果存在）

添加 Vector 说明：
```markdown
### 网络：monitor-internal

**成员（核心）：**
- runtime-general-webhook
- runtime-docker-status-monitor

**成员（可选，按 COMPOSE_PROFILES）：**
- runtime-vector（当 COMPOSE_PROFILES=log-vector）
- runtime-fluent-bit（当 COMPOSE_PROFILES=log-fluent-bit）

**用途：**
- webhook 接收监控事件
- monitor 推送事件到 webhook
- vector/fluent-bit 推送日志事件到 webhook
```

#### 2.2 创建网络拓扑图（可视化）

```
# docs/network-diagram.md

## Runtime 网络拓扑

```
宿主机
 ├─ monitor-internal (internal=true)
 │   ├─ runtime-general-webhook ──┐
 │   ├─ runtime-docker-status-monitor ─┤
 │   └─ runtime-vector* ───────────────┘
 │       (条件：COMPOSE_PROFILES=log-vector)
 │
 ├─ docker-observe (internal=true)
 │   ├─ runtime-docker-api-proxy (/var/run/docker.sock)
 │   └─ runtime-docker-status-monitor (API 客户端)
 │
 └─ runtime-egress (internal=false)
     └─ runtime-general-webhook → Telegram API
```

**数据流：**
```
容器日志文件 → Vector (file source)
    ↓
    └─→ HTTP POST → webhook:8080/webhook/container-log
        └─→ 脱敏、节流、队列
            └─→ Telegram API (runtime-egress)

容器状态 → Docker Engine
    ↓
    └─→ Docker API → Proxy (观察白名单)
        └─→ Monitor 轮询
            └─→ HTTP POST → webhook:8080/webhook/container-*
                └─→ Telegram API
```
```

---

## 三、README.md 部署流程详尽化

### 当前 README.md 问题

1. ❌ 没有提到日志监控（Vector）
2. ❌ 没有区分生产/开发部署
3. ❌ 没有说明 COMPOSE_PROFILES
4. ❌ 验收步骤不完整

### 建议的 README.md 结构

```markdown
# Runtime

Debian 12 单机 Docker 性能监控与通知基础层。

> **状态：** Phase 0-1 完成，Vector 日志监控集成就绪 (2026-07-27)

## 快速开始

### 生产部署（推荐）

```bash
# 1. 克隆仓库
git clone git@github.com:MetroGenes/Runtime.git /opt/runtime
cd /opt/runtime

# 2. 配置
cp .env.example .env
chmod 600 .env
# 编辑 .env：填写 HOST_LABEL、TG_*、tokens

# 3. 部署
sudo ./bin/runtime-bootstrap.sh
./bin/runtime-doctor.sh
./bin/runtime-deploy.sh

# 4. 验证
docker ps --filter "name=runtime-"
docker logs runtime-general-webhook --tail 20
```

### 开发部署（本地构建）

```bash
git clone --recurse-submodules git@github.com:MetroGenes/Runtime.git
cd Runtime
cp .env.example .env
chmod 600 .env

# 使用 local/ 镜像前缀
sed -i 's|ghcr.io/.*|local/runtime-general-webhook:dev|' .env

sudo ./bin/runtime-bootstrap.sh
./bin/runtime-build.sh    # 本地构建
./bin/runtime-doctor.sh
./bin/runtime-deploy.sh
```

## 服务架构

### 核心服务（必需）

| 服务 | 作用 | 网络 |
|------|------|------|
| `general-webhook` | 事件队列 + Telegram 通知 | monitor-internal, runtime-egress |
| `docker-api-proxy` | Docker Socket 代理（观察白名单） | docker-observe |
| `docker-status-monitor` | 宿主 + 容器指标采集 | monitor-internal, docker-observe |

### 可选服务（通过 COMPOSE_PROFILES 启用）

| Profile | 服务 | 作用 |
|---------|------|------|
| `log-vector` | `vector` | Vector 日志适配器（推荐） |
| `log-fluent-bit` | `fluent-bit` | Fluent Bit 日志适配器 |

#### 启用日志监控

```bash
# 编辑 .env
COMPOSE_PROFILES=log-vector  # 或 log-fluent-bit

# 部署
./bin/runtime-deploy.sh

# 验证
docker ps | grep runtime-vector
docker logs runtime-vector --tail 30
```

## 网络拓扑

详见 [docs/network-diagram.md](docs/network-diagram.md)

```
monitor-internal (内部) ← webhook, monitor, vector*
docker-observe (内部)   ← proxy, monitor
runtime-egress (出站)   ← webhook → Telegram
```

## 运维

### 更新部署

```bash
cd /opt/runtime
git pull
./bin/runtime-doctor.sh
./bin/runtime-deploy.sh
```

### 日志查看

```bash
# 查看所有服务日志
docker compose logs -f

# 查看特定服务
docker logs runtime-general-webhook -f
docker logs runtime-vector -f --since 10m
```

### 健康检查

```bash
# 容器状态
docker ps --filter "name=runtime-" --format "table {{.Names}}\t{{.Status}}"

# 运行态验证（Phase 2）
./bin/runtime-live-checks.sh

# 代理合规性（Phase 2）
./bin/runtime-proxy-conformance.sh
```

### 故障排查

**问题：doctor 失败**
```bash
./bin/runtime-doctor.sh --report
# 查看具体失败项
```

**问题：容器无法启动**
```bash
docker compose logs <service-name>
docker inspect <container-name>
```

**问题：配置挂载未生效**
```bash
docker inspect runtime-general-webhook \
  --format '{{range .Mounts}}{{.Source}} → {{.Destination}}{{"\n"}}{{end}}'
```

## 开发

### 本地测试

```bash
# 构建镜像
./bin/runtime-build.sh

# 运行测试
python3 -m pytest tests/

# 单个测试
python3 tests/test_compose_policy.py
```

### 代码结构

```
Runtime/
├── bin/                    # 运维脚本
│   ├── runtime-doctor.sh       # 预检门禁
│   ├── runtime-deploy.sh       # 部署入口
│   ├── runtime-build.sh        # 构建脚本
│   ├── runtime-live-checks.sh  # 运行态验证
│   └── lib/runtime-common.sh   # 公共函数
├── docker/                 # Dockerfile
├── local/                  # 主机配置（不进 git）
│   ├── general-webhook.yaml
│   └── vector/
│       └── vector.yaml
├── tests/                  # 测试套件
├── topology.yaml           # 网络拓扑定义
└── docker-compose.yaml     # 服务编排
```

## 更新日志

- **2026-07-27**: Phase 0-1 完成，Vector 集成就绪
- **2026-07-19**: 审查整改落地
- **2026-07-15**: 初始发布

## 许可证

MIT

## 联系

[GitHub Issues](https://github.com/MetroGenes/Runtime/issues)
```

---

## 四、总结与建议

### 推荐的实施顺序

#### 今天（2026-07-27）
1. ✅ **执行最后部署**（设置 COMPOSE_PROFILES=log-vector + deploy）
2. ✅ **验证所有功能正常**

#### 明天（2026-07-28）
3. ✅ **general-webhook 添加 GitHub Action**
4. ✅ **发布 v1.0.0**
5. ✅ **测试镜像拉取**

#### 本周内
6. ✅ **更新 README.md**（详细部署流程）
7. ✅ **创建网络拓扑图文档**
8. ✅ **更新 runtime-doctor.sh**（镜像检查优化）
9. ✅ **单机试点迁移到 ghcr.io 镜像**

#### 下周
10. ✅ **所有主机迁移到镜像仓库模式**
11. ✅ **实施自动依赖更新（可选）**
12. ✅ **完善文档和测试**

### 最终架构优势

✅ **部署简化** — 新机部署只需 git clone + 配置 + deploy  
✅ **版本清晰** — 语义化版本 + digest 固定  
✅ **多项目复用** — general-webhook 一次构建，到处使用  
✅ **供应链安全** — CI/CD 自动化 + digest 验证  
✅ **灵活性** — 支持生产（镜像）和开发（本地构建）两种模式  

---

需要我现在执行最后部署步骤吗？
