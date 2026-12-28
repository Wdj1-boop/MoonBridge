# MoonBridge 技术文档索引

本目录已将原先分散在 `architecture/` 与 `design/` 下的设计文档按主题合并为 **5 份正文手册 + 1 份索引**，并保留 1 份合成示例能力包。当前 `docs/` 根目录共 **7 个文件、无子目录**。

## 手册导航

| 文件 | 覆盖内容 | 合并来源 |
|---|---|---|
| [architecture.md](architecture.md) | 产品定位与首版范围、运行拓扑与能力建模、写入状态机与异常、数据模型/API/MCP 契约、组织权限模型、委派令牌与动态工具、主导航与接入向导、AI 意图识别与响应决策 | 原 `design/README.md`、`01-architecture.md`、`02-execution.md`、`03-contracts.md` 及 `architecture/industrial-iam`、`delegation-tools-reports`、`navigation-and-onboarding` |
| [delivery.md](delivery.md) | 工程路线与部署验收、单一主线融合与生产交付方案、数据迁移/切换日计划/回退手册 | 原 `04-delivery.md`、`05-fusion.md`、`07-cutover.md`（含最新修订） |
| [operations.md](operations.md) | 生产化目标架构、多租户与权限安全、写状态机、Worker、连接器、RAG/MCP 安全、审计、可观测性、实施门禁、生产运行手册与备份恢复演练；历史实施日志收在文末折叠附录 | 原 `architecture/production-hardening.zh-CN.md`、`production-runbook.zh-CN.md` |
| [release-checks.md](release-checks.md) | 放行责任矩阵、融合专项回归、21 项业务验收、执行入口与数据保护、数字门槛与记录模板（`deploy/build.ps1` 打包为 `RELEASE-CHECKS.md`） | 原 `06-release-checks.md` |
| [report-center.md](report-center.md) | Agent 报表中心、模板体系、ReportSpec、对话式模板草案生命周期、导出预览、权限与验收标准 | 原 `08-agent-report-center.md` |

## 示例与部署资料

- [erp-pilot.yaml](erp-pilot.yaml)：合成试点能力包（本地演示与 Native 验收固定读取路径 `docs/erp-pilot.yaml`）。
- [部署与交付手册](../deploy/README.md) · [ERP 契约说明](../deploy/ERP.md) · [ERP 配置示例](../deploy/.env.example)。

## 仓库整洁约定

- **截图与测试证据**：本地冒烟测试与 UI 验收截图统一写入 `data/screenshots/`（已被 `.gitignore` 忽略），不再写入 `docs/`。历史遗留的本地未跟踪截图已迁移至该目录。
- **数据库迁移**：历史迁移逻辑版本 `1`～`59` 合并保存在 `migrations/baseline_bundle.sql` 中，每个节段保留原始文件名、逻辑版本和 SHA-256 摘要；已执行账本与节段名称/摘要对应，新增迁移使用下一个独立编号文件（如现有的 `migrations/060_rag_vector_store.sql`、`migrations/061_report_export_object_storage.sql`、`migrations/062_personnel_management.sql` 或后续递增编号文件）放在 `migrations/` 根目录。所有迁移统一通过 `migrate.mjs` 执行，禁止用 `psql -f` 直接运行 Bundle 文件。

## AI 助手意图与响应决策摘要

助手在权限计算之后生成结构化 `IntentFrame`，再选择直接回答、知识检索、业务接口、混合任务、多步骤处理或澄清。模型只提供候选意图，服务端负责 schema、置信度、子任务上限和权限校验；不会保存或展示完整思维链。完整接口列表与边界见 [architecture.md 第八部分](architecture.md)。
