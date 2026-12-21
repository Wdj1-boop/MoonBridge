# 09 · 实施验证与交付记录

**版本**　MoonBridge 1.0.0，2026-12-21，Windows x64 / MoonBit Native。实现差异和兼容决策见 [实施清单](08-triage.md)。本文记录本地与隔离环境结果，不代替企业生产签字。

## 1. 已通过验证

| 验证 | 结果 |
|---|---|
| `moon check --target native --deny-warn` | 通过，无警告 |
| `moon test --target native kernel backend` | 50 项通过，包含新增 Schema、角色、传输和模型协议回归 |
| `moon test --target wasm kernel` | 34 项通过，与 Native 有重合用例，不合并计算独立覆盖 |
| `npm test` | 旧版 97 项全部通过 |
| `npm run check`、`npm run test:console` | 源码语法检查与迁移清单单元测试通过 |
| `npm --prefix apps/console run build` | TypeScript 与 Vite 生产构建通过，PDF 资源单独打包 |
| `apps/console/verify.mjs` | 空库、低权限运行账号、API + 双 Worker、真实 HTTP 模拟、20 并发、审批、崩溃查证、接口复核、接入依赖和生产身份边界通过。新增特殊入口幂等、异步规划、多部门上下文、过期上传拒绝和待审期间旧定义持续可用验证 |
| `npm run test:local` | 3210 实际启动，基础助手、模型管理、真实模型连续对话、PDF/DOCX、异步接口、RAG、多 Agent、组织、中间件和响应式 UI 全部通过 |
| `npm run test:migrations` | 空库、004 升级、重复执行、结构对比和历史摘要防篡改通过 |
| `npm run test:legacy-import` | 角色、用户、服务、接口、模型、历史证据和撤销状态知识正文导入通过。重复执行、源变化、目标冲突、多部门绑定和秘密字段排除均有回归 |
| `deploy/rehearse.ps1` | 重复迁移、备份和恢复通过，恢复后写入关闭，实测恢复约 1.15 秒 |
| `deploy/audit-archive.mjs` 连续两次执行 | 首批 1000 条与后续 466 条归档成功，摘要和数据库清单一致 |
| OpenAPI 解析与漂移检查 | `deploy/openapi.yaml` 可解析，包含 61 个核心与管理路径，生成器检查通过 |

一次加固后的 Release 端到端运行中，20 个并发目录请求 P95 为 19 ms，20 个完整月度查询总耗时 279 ms。该结果是本机短测，不等同于 30 分钟生产容量报告。

## 2. 交付物

候选目录为 `%LOCALAPPDATA%\MoonBridge-dev\release\moonbridge-1.0.0-delivery-final`，包含：

- `api.exe`、`worker.exe` 和 React 静态包。
- 001～020 SQL 迁移与 SHA-256 清单。
- 统一迁移器、SQLite 离线导入器及独立锁文件。
- 备份恢复、审计归档、OpenAPI、容器、Compose、Nginx 和环境模板。

本地启动仍为 `npm start` 或 `.\start.ps1`，地址固定为 `http://127.0.0.1:3210/`。演示账号为 `admin`、`sales`、`finance`，密码均为 `Demo@12345`，只用于本地合成数据。

## 3. 当前环境限制

- 当前机器没有 Docker 命令，未在本机执行镜像构建。CI 已配置根 Dockerfile 的 runtime 与 web 构建。
- 没有企业 OIDC、真实 ERP、独立财务签字报表、真实身份委派和客户模型出口，因此未签署 G2/G3。
- 没有 30 分钟容量数据、生产规模 WAL 恢复、Firefox 与真实移动 Safari 结果。当前浏览器自动化使用本机 Chrome，并覆盖桌面与移动视口。
- 多部门使用独立 Binding 和显式部门上下文，导入的身份默认禁用并由管理员复核，具体决策见 [08](08-triage.md)。
- Docker Hub 认证在本次环境不可达，基础镜像可通过构建参数使用企业批准摘要。MoonBit 工具包与 core 已在 Dockerfile 中固定 SHA-256。

这些事项需要相应外部环境，不影响本地候选制品复现。生产写入默认关闭，缺少 ERP 写入契约时使用人工办理。
