#!/bin/bash
# Runtime 项目 Phase 0-1 完成后的提交和推送脚本

echo "=== Runtime Phase 0-1 完成 - Git 提交准备 ==="
echo ""

# 步骤 1：配置 git 用户（如果尚未配置）
echo "步骤 1：配置 git 用户信息"
echo "执行以下命令："
echo ""
echo "git config user.email \"your-email@example.com\""
echo "git config user.name \"Your Name\""
echo ""
read -p "已配置？按回车继续..."

# 步骤 2：认证 GitHub CLI
echo ""
echo "步骤 2：认证 GitHub CLI"
echo "执行以下命令："
echo ""
echo "gh auth login"
echo ""
echo "选择："
echo "- GitHub.com"
echo "- SSH"
echo "- 使用现有的 SSH key"
echo ""
read -p "已认证？按回车继续..."

# 步骤 3：查看暂存文件
echo ""
echo "步骤 3：查看即将提交的文件"
git status --short

echo ""
read -p "确认无误？按回车继续提交..."

# 步骤 4：提交
echo ""
echo "步骤 4：提交更改"
git commit -m "feat: Phase 0-1 完成 + Vector 集成

核心改进：
- 修复 F6 配置不一致（local/general-webhook.yaml 同步）
- 扩展 allowlist 支持 Vector 变量（10个）
- COMPOSE_PROFILES 现代化（支持 log-vector/log-fluent-bit）
- check-webhook-config.py 支持 container-log source
- 添加 Vector service 定义到 docker-compose.yaml
- 更新 topology.yaml 网络拓扑

新增脚本：
- runtime-deploy.sh：唯一部署入口
- runtime-build.sh：本地构建脚本
- runtime-live-checks.sh：运行态验证
- runtime-proxy-conformance.sh：代理合规性检查
- runtime-heartbeat.sh：心跳脚本
- check-webhook-config.py：配置验证器

测试：
- tests/doctor/：webhook 配置测试（3个用例）
- tests/test_topology.py：网络拓扑测试
- 所有测试通过（10/10）

文档：
- docs/DEPLOYMENT_STRATEGY_RECOMMENDATIONS.md：集成策略建议
- docs/COMPREHENSIVE_SUMMARY.md：完整总结
- docs/PHASE0_FINDINGS.md：Phase 0 排查报告
- docs/IMPROVEMENT_PLAN.md：6阶段改进计划

验证：
- ./bin/runtime-doctor.sh 零退出码
- docker compose config 验证通过
- Vector service 定义完整且安全

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"

# 步骤 5：推送
echo ""
echo "步骤 5：推送到远程仓库"
git push origin main

echo ""
echo "=== 完成！ ==="
echo ""
echo "接下来：为 general-webhook 仓库创建 GitHub Action"
