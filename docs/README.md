# MoonBridge 技术文档

## MoonBit Native 交付

- [运行手册](../deploy/README.md) · [发布验收矩阵](design/06-release-checks.md) · [ERP 契约](../deploy/ERP.md)

## 新项目设计提案

- [企业 AI 可信执行平台设计方案](design/README.md) · 产品范围、架构、执行状态机、数据与接口、交付验收
- [融合与生产交付方案](design/05-fusion.md) · [验收矩阵](design/06-release-checks.md) · [迁移切换手册](design/07-cutover.md)

## 生产化参考

- [生产化全量设计与实施路线](architecture/production-hardening.zh-CN.md)

- [生产运行手册](architecture/production-runbook.zh-CN.md)

- [工业级组织与权限模型](architecture/industrial-iam.zh-CN.md)

- [主导航与系统接入向导](architecture/navigation-and-onboarding.zh-CN.md)

## AI 助手意图与响应决策

助手在权限计算之后生成结构化 `IntentFrame`，再选择直接回答、知识检索、业务接口、混合任务、多步骤处理或澄清。模型只提供候选意图，服务端负责 schema、置信度、子任务上限和权限校验；不会保存或展示完整思维链。

- `POST /api/v1/assistant/intent:analyze`：仅分析，不执行。
- `POST /api/v1/assistant/respond`：统一分析、检索、执行与回答。
- `POST /api/v1/assistant/intent:confirm`：提交澄清补充并继续。
- `GET /api/v1/assistant/turns/{turnId}`：查看决策摘要、子任务和检索证据。
- `POST /api/v1/assistant/feedback`：保存当前用户对回答的反馈。
- `GET/POST /api/v1/assistant/intent-policy`：读取或配置部门阈值策略。
- `GET/POST /api/v1/assistant/evaluations`：查询或运行脱敏确定性回归评测。

数据迁移 `045_assistant_intent.sql` 增加轮次、子任务、检索、反馈、策略和评测记录。写操作仍然只生成预检，意图置信度不会扩大权限或绕过审批。
