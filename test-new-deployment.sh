# 新机部署测试脚本
# 模拟全新主机部署 Runtime 项目（使用 GHCR 镜像）

set -e

echo "========================================="
echo "Runtime 新机部署测试（GHCR 镜像）"
echo "========================================="
echo ""

# 步骤 1：备份当前状态
echo "步骤 1：备份当前 .env"
if [ -f .env ]; then
  cp .env .env.backup-$(date +%Y%m%d-%H%M%S)
  echo "✅ 备份完成: .env.backup-$(date +%Y%m%d-%H%M%S)"
else
  echo "⚠️  未找到 .env 文件"
fi
echo ""

# 步骤 2：停止现有容器
echo "步骤 2：停止现有容器"
docker compose down -v 2>/dev/null || echo "无运行中的容器"
echo "✅ 容器已停止"
echo ""

# 步骤 3：移除本地镜像（模拟新机）
echo "步骤 3：移除本地 general-webhook 镜像"
docker rmi local/runtime-general-webhook:dev 2>/dev/null && echo "✅ 已移除 local/runtime-general-webhook:dev" || echo "⚠️  镜像不存在，跳过"
echo ""

# 步骤 4：从 .env.example 重新生成配置
echo "步骤 4：从 .env.example 生成新配置"
echo "⚠️  需要手动操作："
echo ""
echo "  cp .env.example .env"
echo "  chmod 600 .env"
echo "  vim .env  # 填充以下变量："
echo "    - TG_BOT_TOKEN"
echo "    - RESOURCE_WEBHOOK_TOKEN"
echo "    - STATUS_WEBHOOK_TOKEN"
echo "    - LOG_WEBHOOK_TOKEN"
echo "    - ADMIN_TOKEN"
echo "    - COMPOSE_PROFILES=log-vector"
echo ""
read -p "配置完成后按回车继续..."

# 步骤 5：执行部署
echo ""
echo "步骤 5：执行部署流程"
echo ""

echo "5.1 Bootstrap（初始化）"
./bin/runtime-bootstrap.sh
echo "✅ Bootstrap 完成"
echo ""

echo "5.2 Doctor（预检）"
./bin/runtime-doctor.sh
echo "✅ Doctor 通过"
echo ""

echo "5.3 Deploy（部署）"
./bin/runtime-deploy.sh
echo "✅ Deploy 完成"
echo ""

# 步骤 6：验证
echo "步骤 6：验证部署结果"
echo ""

echo "6.1 容器状态"
docker ps --filter "name=runtime-" --format "table {{.Names}}\t{{.Status}}\t{{.Image}}"
echo ""

echo "6.2 镜像来源（应显示 ghcr.io）"
docker images | grep -E "(general_webhook|REPOSITORY)"
echo ""

echo "6.3 健康检查"
HEALTHY=$(docker ps --filter "health=healthy" --filter "name=runtime-" --format "{{.Names}}" | wc -l)
TOTAL=$(docker ps --filter "name=runtime-" --format "{{.Names}}" | wc -l)
echo "健康容器: $HEALTHY / $TOTAL"
docker ps --filter "name=runtime-" --format "table {{.Names}}\t{{.Status}}"
echo ""

echo "6.4 配置挂载验证"
docker inspect runtime-general-webhook --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}' | grep yaml || echo "⚠️  配置挂载未找到"
echo ""

echo "========================================="
echo "部署测试完成！"
echo "========================================="
echo ""
echo "查看日志："
echo "  docker logs runtime-general-webhook --tail 50"
echo "  docker logs runtime-vector --tail 50"
echo ""
echo "如需回滚："
echo "  ./bin/runtime-build.sh  # 本地构建镜像"
echo "  编辑 .env：WEBHOOK_IMAGE=local/runtime-general-webhook:dev"
echo "  ./bin/runtime-deploy.sh"
