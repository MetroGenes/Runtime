# Runtime 项目文档

**最后更新**：2026-07-27

---

## 📋 核心文档（7 份，按优先级）

### 1. 🎯 [FINAL_DEPLOYMENT_SUMMARY.md](FINAL_DEPLOYMENT_SUMMARY.md)
**6.8KB | 218 行 | 新机部署完成总结**

**快速了解项目现状** - GHCR 集成、Vector 热插拔、新机部署测试完整报告。

**关键内容**：
- ✅ 3 大目标达成（GHCR、Vector、新机部署）
- ✅ 4/4 容器健康运行
- 🐛 发现并修复 4 个阻塞性问题
- 📈 性能提升：部署时间 ↓60-75%，测试覆盖 ↑30%

**适合**：快速了解项目状态、向他人介绍项目

---

### 2. 📋 [IMPROVEMENT_PLAN.md](IMPROVEMENT_PLAN.md)
**23KB | 369 行 | 6 阶段改进计划（主控文档）**

**项目路线图** - Phase 0-6 完整改进计划，安全边界强化、监控能力提升、部署治理。

**阶段状态**：
- Phase 0：现场排查 ⏸️
- Phase 1：Doctor 修复 ✅
- Phase 2：运行态验证 ✅
- Phase 3：出口治理 ⚠️ 部分完成
- Phase 4：心跳监控 ⚠️ 脚本完成
- Phase 5：供应链 ✅
- Phase 6：日志收编 ❌ 计划中

**适合**：理解项目架构、规划下一步工作

---

### 3. 🐛 [DEPLOYMENT_ISSUES_FOUND.md](DEPLOYMENT_ISSUES_FOUND.md)
**5.2KB | 201 行 | 新机部署问题详细报告**

**问题与修复** - 新机部署测试发现的 4 个阻塞性问题，含根因分析、修复方案、经验教训。

**问题清单**（已全部修复）：
1. VECTOR_DATA_DIR 不存在
2. Policy 拒绝 vector service
3. log_policy 字段不支持
4. LOG_WEBHOOK_TOKEN 未注入

**适合**：排查部署问题、了解已知坑点

---

### 4. 🔧 [DEPLOYMENT_STRATEGY_RECOMMENDATIONS.md](DEPLOYMENT_STRATEGY_RECOMMENDATIONS.md)
**18KB | 717 行 | GHCR 集成策略详细分析**

**方案对比** - 方案 A（本地构建 + label 治理）vs 方案 B（GitHub Action + GHCR），含部署流程详尽化。

**决策结果**：✅ 采用方案 B（自动化优先）

**适合**：理解 GHCR 集成决策、部署流程设计

---

### 5. 📊 [COMPREHENSIVE_SUMMARY.md](COMPREHENSIVE_SUMMARY.md)
**20KB | 687 行 | Phase 0-1 综合总结**

**详细记录** - Phase 0-1 完整实施过程，包含所有修复、验证、测试结果。

**内容涵盖**：
- Phase 0 排查结果（F1-F6）
- Phase 1 所有修复细节
- Doctor/Policy/Bootstrap 完整验证
- 测试覆盖情况（10/10 通过）

**适合**：深入了解修复细节、回溯历史决策

---

### 6. 📝 [CONTAINER_LOG_CONTRACT.md](CONTAINER_LOG_CONTRACT.md)
**6.3KB | 152 行 | 容器日志契约（runtime.log.v1）**

**Phase 6 设计** - 日志事件格式、字段定义、Vector/fluent-bit 集成规范。

**内容**：
- 事件模式：resource/status/log
- 字段契约：category/severity/service/container/message
- 示例 Vector 配置

**适合**：Phase 6 实施参考、日志集成开发

---

### 7. 📖 [README.md](README.md)
**本文档** - 文档导航索引

---

## 🗂️ 文档分类

### 按阶段
| 阶段 | 文档 |
|------|------|
| Phase 0-1 | COMPREHENSIVE_SUMMARY.md |
| Phase 2-5 | IMPROVEMENT_PLAN.md |
| Phase 6 | CONTAINER_LOG_CONTRACT.md |
| 部署实战 | FINAL_DEPLOYMENT_SUMMARY.md |
| 问题排查 | DEPLOYMENT_ISSUES_FOUND.md |
| 策略决策 | DEPLOYMENT_STRATEGY_RECOMMENDATIONS.md |

### 按类型
| 类型 | 文档 |
|------|------|
| 📋 计划 | IMPROVEMENT_PLAN.md |
| 📊 总结 | FINAL_DEPLOYMENT_SUMMARY.md, COMPREHENSIVE_SUMMARY.md |
| 🐛 问题 | DEPLOYMENT_ISSUES_FOUND.md |
| 🔧 策略 | DEPLOYMENT_STRATEGY_RECOMMENDATIONS.md |
| 📝 设计 | CONTAINER_LOG_CONTRACT.md |

---

## 🔍 快速查找

**我想了解...**

| 问题 | 文档 | 章节 |
|------|------|------|
| 如何部署新机？ | FINAL_DEPLOYMENT_SUMMARY.md | § 部署流程 |
| 当前完成了什么？ | FINAL_DEPLOYMENT_SUMMARY.md | § 目标达成 |
| 有哪些已知问题？ | DEPLOYMENT_ISSUES_FOUND.md | 全文 |
| 下一步做什么？ | FINAL_DEPLOYMENT_SUMMARY.md | § 下一步建议 |
| GHCR 集成方案？ | DEPLOYMENT_STRATEGY_RECOMMENDATIONS.md | § 方案对比 |
| Phase 6 日志设计？ | CONTAINER_LOG_CONTRACT.md | 全文 |
| 所有修复细节？ | COMPREHENSIVE_SUMMARY.md | § Phase 1 修复 |
| Doctor 检查失败？ | COMPREHENSIVE_SUMMARY.md | § Doctor 验证 |
| Policy 验证失败？ | DEPLOYMENT_ISSUES_FOUND.md | 问题 #2 |
| Vector 如何配置？ | CONTAINER_LOG_CONTRACT.md | § Vector 示例 |

---

## 📌 推荐阅读顺序

### 🚀 快速入门（15 分钟）
1. **FINAL_DEPLOYMENT_SUMMARY.md** - 了解项目现状和成果
2. **IMPROVEMENT_PLAN.md** § Phase 0-6 概览 - 理解整体架构

### 🔧 部署实施（30 分钟）
1. **FINAL_DEPLOYMENT_SUMMARY.md** § 部署流程
2. **DEPLOYMENT_ISSUES_FOUND.md** - 预防已知问题
3. **IMPROVEMENT_PLAN.md** § Phase 1-2 - Doctor 和验证细节

### 📚 深入研究（1-2 小时）
1. **COMPREHENSIVE_SUMMARY.md** - 所有修复细节
2. **DEPLOYMENT_STRATEGY_RECOMMENDATIONS.md** - 策略决策背景
3. **CONTAINER_LOG_CONTRACT.md** - Phase 6 设计规范

---

## 📦 归档文档

历史开发过程文档已移到 [`docs/archive/`](archive/) 目录。

**归档原则**：
- 已被新文档整合的临时报告
- 已过时的阶段性总结
- 已完成的任务状态文档

详见：[docs/archive/README.md](archive/README.md)

---

## 📏 文档维护原则

1. **单一事实源** - 同一信息只在一份文档中维护
2. **最新优先** - 优先阅读日期最新的文档
3. **整合优于重复** - 新文档应整合旧文档，而非并存
4. **归档不删除** - 历史文档移到归档区，保留追溯能力
5. **高效实时** - 文档应反映当前状态，过时内容立即归档

---

## 📊 文档统计

- **核心文档**：7 份（包含本索引）
- **总字数**：~80KB
- **归档文档**：10 份（~18KB）
- **最后更新**：2026-07-27

---

**有问题？**
- 部署问题：先查 DEPLOYMENT_ISSUES_FOUND.md
- 配置问题：先查 COMPREHENSIVE_SUMMARY.md § 验证结果
- 架构问题：先查 IMPROVEMENT_PLAN.md

**文档反馈**：如发现文档过时、错误或缺失，请及时更新或归档。
