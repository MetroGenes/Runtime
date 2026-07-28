# GHCR 集成状态报告

**时间**: 2026-07-28 12:06 UTC+8  
**状态**: ✅ general-webhook 成功推送到 GHCR

---

## general-webhook GHCR 集成完成 ✅

### Workflow 状态
- **Run ID**: 30327786039
- **状态**: ✅ success
- **触发**: push to main (c2ab272)

### 可用镜像
```
ghcr.io/metrogenes/general_webhook:main
ghcr.io/metrogenes/general_webhook:latest
ghcr.io/metrogenes/general_webhook:main-c2ab272
```

### Workflow 特性
- ✅ 多架构构建（linux/amd64, linux/arm64）
- ✅ 自动标签生成
- ✅ 构建缓存
- ✅ Provenance 和 SBOM

---

## Runtime 项目更新

### 已更新
- ✅ .env.example — WEBHOOK_IMAGE 改为 ghcr.io

### 配置变更
```diff
- WEBHOOK_IMAGE=local/runtime-general-webhook:dev
+ WEBHOOK_IMAGE=ghcr.io/metrogenes/general_webhook:main
```

---

## 新机部署测试

执行以下命令测试：
```bash
./test-new-deployment.sh
```

或手动验证：
```bash
docker pull ghcr.io/metrogenes/general_webhook:main
docker inspect ghcr.io/metrogenes/general_webhook:main
```

---

**下一步**: 执行新机部署测试
