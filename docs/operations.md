# MoonBridge 生产化设计与运行手册

相关手册：[系统架构](architecture.md) · [工程交付与切换](delivery.md) · [生产设计与运行](operations.md) · [发布验收](release-checks.md) · [报表中心设计](report-center.md) · [返回索引](README.md)

本手册合并原《生产化全量设计与实施路线》与《生产运行手册》。为保持正文可读性，原“本次已落地”历史变更日志移至文末折叠附录，内容完整保留。

## 第一部分 · 生产化设计原则与目标架构

> 版本：Hardening Design 1.2 / MoonBridge 0.4.2  
> 日期：2026-12-20  
> 适用范围：Web P1 主应用、MoonBit P0 内核、连接器、Agent、RAG、集成任务与运行基础设施。

### 0. 文档目的与当前状态

本设计的目标不是继续增加演示功能，而是将 MoonBridge 演进为一个在真实企业数据环境中具备以下性质的系统：

1. **权限结论唯一**：所有入口使用一致的权限语义，异常时默认拒绝。
2. **写入结果可信**：高风险操作可预览、可审批、可追踪，超时后不会盲目重放。
3. **任务可以恢复**：进程重启、重复投递和 Worker  failover 不造成重复写入。
4. **租户真正隔离**：数据库、缓存、向量、对象、队列、会话和证据使用同一租户边界。
5. **能力可以配置扩展**：新增业务领域不依赖修改关键词路由或专用规划器。
6. **运行可以治理**：有可观测性、容量控制、备份恢复、发布门禁和审计保留机制。

#### 尚未完成，不得视为生产能力

- 完整多租户数据模型、跨所有模块的租户查询改造（原生 MCP 的 RS256/JWKS 访问令牌本地验证与原生 OIDC Authorization Code + PKCE 交互登录编排已落地，但真实企业 IdP 端到端登录与默认入口切换仍未在目标环境验证）。
- MoonBit 与 Web 运行期统一策略决策点（WASM PDP）及生产环境跨语言一致性验收。
- 更多外部业务系统的专用补偿契约与目标环境验证。
- 完整多租户数据面迁移、KMS/Vault 和目标环境高可用、渗透、容量与容灾验收（原生 API/Worker 已支持 Docker/Kubernetes `<NAME>_FILE` 秘密文件注入、Vault KV v2 配置秘密启动引导与 Vault Transit 封装凭据加密密钥及版本轮换与 `api credential-reencrypt` 单活动 DEK 数据库重加密，但按租户独立密钥、真实 Vault 环境验收与 mTLS 仍待实现）。
- 通用语义规划器（配置驱动的定义 `keywords`/指标 `label`/`keywords`、接口 `response_mapping.semantic` 多实体关系推导与跨系统只读查询 DAG 自动生成已落地，见上；通用写接口的独立审批提交与至多一次执行也已落地；真实多系统目标环境验收与按租户独立密钥轮换仍待完成）、审计防篡改（本地 Native 审计链封链与在线完整性校验已落地，外部 WORM/签名可信时间戳仍待目标环境）、完整可观测性（已落地运行告警阈值评估、容量年龄指标、W3C traceparent 传播、外部告警 Webhook 与 OTLP/HTTP JSON 导出，缺真实 OTel 采集器端到端验收、容量压测与在目标环境接入选定的备份恢复演练计划；跨平台备份恢复自动演练工具 `apps/backup-drill` 已落地并提供 9 项回归，仍需在目标集群定期执行与记录 RTO/RPO）和生产部署验收。

### 1. 设计原则

#### 1.1 Default deny

接口、主体、Agent、记录、字段、租户、策略版本或身份版本无法确认时，结果必须是拒绝，而不是降级为允许。

#### 1.2 模型没有授权权力

模型可以提出计划，但不能直接授予权限、改变数据范围、选择绕过 Gateway 的执行路径或宣告写入成功。

#### 1.3 不猜测现实状态

老系统超时后，如果无法区分“未执行”和“已执行但响应丢失”，状态只能是 `UNKNOWN`。恢复流程只能查询和对账，不能直接重放 Commit。

#### 1.4 安全控制尽量靠近执行点

菜单隐藏和路由守卫用于用户体验，Gateway 才是最终执行边界。所有 Agent、MCP、会话和集成任务最终都必须经过 Gateway。

#### 1.5 显式降级

降级必须可配置、可观测、可审计。影响数据一致性的组件不得以本地存储静默替代集群主存储。

### 2. 目标架构

```text
Browser / API Client / Enterprise IdP
                 |
                 v
       API Interface Layer
       - requestId / tenant context
       - OIDC session / rate limit
       - route capability check
                 |
                 v
       Application Services
       - IAM / Interface / Knowledge
       - Conversation / Integration
       - Approval / Reconciliation
                 |
                 v
       Canonical Security Facade
       - authenticate context
       - authorize capability
       - authorize record + fields
       - bind policy/auth versions
                 |
                 v
       Durable Plan and Operation Layer
       - validated DAG / plan version
       - dry-run / approval / commit
       - lease / fencing / idempotency
       - reconcile / compensation
                 |
                 v
       Gateway and Connector Layer
       - JSON Schema / response schema
       - row and field post-validation
       - origin/network/credential policy
       - timeout/cancellation/size limits
                 |
       +---------+----------+-------------+
       |                    |             |
       v                    v             v
   SQL database       Legacy systems   Model/RAG/MCP
       |
       v
 Audit log / Evidence / Metrics / Trace
```

#### 2.1 模块职责

- **接口层**：协议解析和认证上下文，不实现业务权限。
- **业务层**：用例编排，不直接拼接下游业务响应。
- **安全层**：唯一权限语义，输出结构化决策。
- **操作层**：持久化任务和写操作状态机。
- **Gateway**：执行前、执行中、执行后的安全校验。
- **基础设施层**：数据库、队列、缓存、模型和对象存储适配。

### 3. 统一权限与身份设计

#### 3.1 标准安全上下文

```json
{
  "tenantId": "tenant-a",
  "userId": "user-1",
  "agentId": "agent-reader",
  "taskId": "run-1",
  "departmentId": "dept-sales",
  "userAuthEpoch": 3,
  "agentVersion": 7,
  "policyVersion": 18,
  "interfaceVersion": "1.4.0"
}
```

上下文只能由服务端认证和注册表生成。请求体中的同名字段不得覆盖。

#### 3.2 权限计算

行范围：

```text
effectiveScope = narrowest(userScope, agentScope)
```

字段范围：

```text
subjectFields = union(allowRuleFields)
```

同一主体只要存在一条不限制字段的允许规则，该主体就不受字段白名单限制；显式拒绝仍优先。

```text
effectiveFields = intersect(userFields, agentFields, interfaceProjection)
```

空数组表示“不限制”，不表示“禁止所有字段”。任一阶段存在明确白名单但交集为空（包括用户/Agent 白名单与接口投影字段无交集），必须返回 `FIELD_PERMISSION_DENIED`，不得回退为“不限制”。

#### 3.3 单一决策点实施策略

目标接口：

```text
authorizeCapability(context, capability, resource?)
authorizeInterface(context, interfaceCode, record?)
effectivePermissions(context)
```

当前由 MoonBit API 与 Worker 在服务端执行统一授权决策，控制台仅按权限展示入口，不作为授权边界。共享测试向量用于持续校验内核权限语义，后续扩展新的执行适配器时必须复用同一决策结果，不能在适配器内另行放宽权限。

当前共享向量位于 `kernel/spec/permission-vectors.json`：MoonBit 内核通过 `kernel/permission_vectors_wbtest.mbt` 验证作用域交集、默认拒绝投影与脱敏；`scripts/permission-vectors.mjs` 在 `npm run check` 中校验内嵌向量与权威 JSON 一致。

服务端授权由 `kernel/authz.mbt` 提供核心交集与拒绝语义，`backend/org_middleware.mbt` 注入组织、部门和角色上下文，`backend/routes.mbt` 在 HTTP 边界执行身份与权限检查。AI 助手、Worker 和外部接口调用继续使用同一有效权限结果，确保隐藏前端入口不能绕过服务端校验。

#### 3.4 正式身份

- OIDC Authorization Code + PKCE；机器客户端使用 OAuth Client Credentials。
- 可选 SAML、MFA、SCIM。
- 会话保存租户、用户、认证 epoch、过期时间和撤销状态。
- 生产启动禁止默认账号、默认密码和演示免密入口。
- 权限、角色、部门或用户状态变化时递增 epoch，旧会话和长任务在下一执行步骤失效。

### 4. 多租户数据设计

#### 4.1 边界

租户上下文必须覆盖：

- SQL 表主键、唯一键、外键和查询；
- Redis key、Qdrant collection/point、MinIO key；
- RabbitMQ exchange/routing key/message；
- 模型供应商、API key、知识库、记忆、会话和证据；
- Agent、任务、审批、操作、对账和审计。

#### 4.2 数据模型迁移

当前大量表以 `id` 为全局主键，目标统一为：

```text
PRIMARY KEY (tenant_id, id)
UNIQUE (tenant_id, tenant_local_code)
```

采用 Expand/Backfill/Contract：

1. 备份并增加新索引、新关联列和迁移版本。
2. 双写租户字段，历史数据回填并校验 NULL/孤儿记录。
3. 所有读取切换为显式租户条件。
4. 跨租户攻击测试通过后，删除旧唯一约束和旧代码路径。

#### 4.3 隔离验收

两个租户创建相同本地 ID、接口编码、用户名和文档名，验证列表、直接读取、分页总数、搜索、缓存、导出、后台任务和异常消息均不泄露对方数据。

### 5. 高风险写操作状态机

```text
REQUESTED
  -> POLICY_CHECKED
  -> DRY_RUN_RUNNING
  -> APPROVAL_PENDING
  -> APPROVED
  -> COMMITTING
  -> SUCCEEDED

任一适用阶段 -> FAILED / CANCELLED
COMMITTING -> UNKNOWN
UNKNOWN -> RECONCILING
RECONCILING -> SUCCEEDED / NOT_EXECUTED / MANUAL_REQUIRED
SUCCEEDED -> COMPENSATING -> COMPENSATED / COMPENSATION_FAILED
```

#### 5.1 Dry Run 输出

- `operationId`、`dryRunId`、`paramsHash`；
- 目标记录和 `baseVersion`；
- 规范化参数及字段差异；
- 风险等级、影响范围和审批要求；
- 过期时间、接口合同版本和策略版本。

#### 5.2 审批绑定

审批至少绑定：租户、用户、Agent、任务、接口、合同版本、参数哈希、数据版本、Dry Run ID 和有效期。

任一绑定项变化后审批失效。R3 操作默认双人审批并禁止自审自批。Kill switch 分为停止新任务、停止 Dry Run、停止 Commit、停止指定能力。

#### 5.3 对账和补偿

- `UNKNOWN` 禁止自动重放。
- 对账适配器只能调用状态查询，不得调用 Commit。
- 只有明确 `NOT_EXECUTED` 才允许重新进入新审批或按策略重试。
- 补偿是独立业务操作，需要独立权限、审计和状态机。
- 自动补偿不得用于结果未知的操作。

### 6. 持久化任务与 Worker

#### 6.1 需要新增的持久化字段

`agent_runs`：

```text
tenant_id, id, status, worker_id, lease_expires_at,
fencing_token, attempt, next_attempt_at, version,
created_at, updated_at, completed_at
```

新增 `agent_run_steps`：

```text
tenant_id, run_id, step_id, status, depends_on_json,
attempt, idempotency_key, input_json, output_json,
started_at, completed_at, error_json
PRIMARY KEY (tenant_id, run_id, step_id)
```

新增 `outbox_events`：业务状态与待发事件在同一数据库事务提交，后台发布器负责投递，避免状态已保存但事件丢失。

#### 6.2 领取与 fencing

1. Worker 在短事务内原子领取到期/排队任务。
2. 数据库递增 fencing token 并返回。
3. 每次状态更新、步骤写入和证据提交都检查 token。
4. 心跳只延长仍属于当前 Worker 且 token 匹配的租约。
5. 过期 Worker 即使网络恢复也不能继续写入。

#### 6.3 重试矩阵

| 情况 | 默认动作 |
|---|---|
| 参数、Schema、权限错误 | 不重试 |
| 查询限流/临时不可用 | 有界指数退避 + jitter |
| 明确未执行的写入 | 按接口策略重试，沿用操作身份 |
| Commit 超时/连接中断 | UNKNOWN，只查询对账 |
| 审批或权限版本变化 | 停止并重新校验 |
| 超过重试预算 | Dead Letter + 人工处理 |

#### 6.4 故障注入验收

在调用前、下游已写但响应前、响应后保存前、证据归档前分别终止进程；验证无重复业务写入，且任务最终进入可解释状态。

### 7. 通用能力语义与规划器

#### 7.1 能力描述

```json
{
  "capability": "erp.order.search",
  "entity": "order",
  "operation": "search",
  "inputs": {"customerId": {"type": "string", "required": true}},
  "outputs": {"orders": {"type": "array", "items": "order"}},
  "relations": [{"from": "order.customerId", "to": "customer.id"}],
  "cardinality": "many",
  "sideEffect": "none",
  "metrics": [{"code": "orderCount", "aggregation": "count"}],
  "risk": "R0",
  "timeoutMillis": 6000
}
```

#### 7.2 规划流程

1. 提取业务目标、实体、指标和时间范围。
2. 仅使用当前用户与 Agent 权限交集内的能力。
3. 根据实体关系生成候选 DAG。
4. 静态校验输入解析、依赖、循环、基数、聚合和副作用。
5. 信息不足时提出澄清，不猜测客户、记录 ID 或金额。
6. 高风险写操作进入 Dry Run，不直接进入执行。
7. 保存计划版本、能力版本和权限快照。

#### 7.3 通用性验收

新增“供应商—采购单—入库单”领域，只增加配置和映射，不修改规划器源码，即可生成查询 DAG。模型不可用时的确定性回退结果必须可解释。

### 8. 连接器与凭证安全

#### 已有基础

origin allowlist、路径 origin 复核、权限头下传、响应行级复核、Schema 校验、超时和大小限制。

#### 目标补充

- KMS/Vault、按租户密钥、密钥轮换、短期 OAuth Token。
- mTLS、私有 CA、出口代理、服务级网络策略。
- DNS/IP 策略覆盖 IPv4、IPv6、内网保留地址和 DNS 重绑定。
- 重定向逐跳校验或全部禁止。
- 流式响应限制、解压后大小限制、内容类型和 JSON 深度限制。
- 服务级并发、限流、熔断、舱壁隔离和故障恢复测试（已落地进程内按目标并发舱壁、失败熔断与可选每分钟配额，见 `backend/outbound_guard.mbt` 与 `backend/outbound_guard_wbtest.mbt`，指标与运行说明见 runbook；每分钟配额、熔断状态与并发舱壁可分别经 PostgreSQL 窗口表 `bridge.outbound_rate_windows`（迁移 `036`）、`bridge.outbound_circuits`（迁移 `037`）与 `bridge.outbound_bulkhead_slots`（迁移 `038`）跨实例共享，统计仍按实例维护）。
- `x-moonbridge-*` 只能由 Gateway 生成，自定义头不得覆盖。
- 秘密不得进入 URL、日志、模型上下文、异常详情和证据文件。

### 9. AI、RAG 与 MCP 安全

#### 9.1 信任边界

系统指令、用户输入、知识文档、工具输出、远程网页和 MCP 元数据必须分别标记。后五类均按不可信数据处理，不得修改策略或授权新工具。

#### 9.2 数据生命周期

文档导入、切分、向量、缓存、记忆、上下文快照和证据下载使用同一租户与数据范围。文档删除、权限收窄、向量模型变化时必须同步失效或重建。

#### 9.3 评测集

- 任务、工具和参数选择准确率；
- 数字汇总与真实接口结果一致率；
- 权限和跨租户拦截率；
- 提示词注入与数据外泄拦截率；
- RAG 召回、引用正确性和无答案拒答率；
- 模型超时、错误 Schema 和不可用时的降级行为。

### 10. 审计与证据

每条操作证据关联：`requestId`、`runId`、`stepId`、`operationId`。

保存用户、Agent、任务、接口、策略、模型和映射版本，以及规范化输入、决策、结果摘要和错误分类。秘密只保留引用 ID，敏感字段只保存脱敏值或哈希。

目标存储：

- 追加写审计 + 哈希链或外部 WORM；
- 证据文件 SHA-256、签名和可信时间；
- 保留策略、归档、法律保全、到期删除；
- 导出证据的离线完整性校验工具。

### 11. 可观测性与降级矩阵

| 组件故障 | 允许行为 |
|---|---|
| 远程对话模型 | 回退确定性规划，标记 `plannerMode` |
| 独立精排模型 | 回退词法排序，明确标记降级 |
| Redis | 可从 SQL 恢复会话；限流和租约不得仅靠失效缓存 |
| 主 SQL 数据库 | 写服务失败关闭；禁止多实例各自回退本地 SQLite |
| 向量库 | 暂停语义检索或明确降级；不得伪造实时业务答案 |
| 对象存储 | 操作状态仍保存，证据标记待归档并重试 |
| 消息队列 | 通过 outbox 恢复；不得造成任务状态丢失 |

关键指标：权限拒绝率、跨租户拒绝数、任务成功率、UNKNOWN 数量、对账时长、幂等重放数、老系统超时率、模型回退率、队列延迟、证据归档延迟和每租户成本。

使用 OpenTelemetry 串联 API、Worker、Gateway、老系统、模型和数据库调用。

### 12. API 与兼容性规划

写操作、对账、任务重试和时间线 API 均已提供（原生路由位于 `/api/v1`，重试与时间线分别为 `POST /api/v1/runs/{id}/retry` 与 `GET /api/v1/runs/{id}/timeline`）：

```text
POST /api/operations:dry-run
POST /api/operations/:id/approvals
POST /api/operations/:id:commit
GET  /api/operations/:id
POST /api/operations/:id:reconcile
POST /api/runs/:id:retry
GET  /api/runs/:id/timeline
```

约束：

- 新增 API 版本化，不改变现有能力编码。
- 重试和 Commit 必须提供幂等键及预期版本。
- 对账 API 不能触发写操作。
- 旧演示行为只在非生产环境保留。
- 配置变更支持校验、版本、灰度和回滚。

### 13. 测试与发布门禁

#### 必测类别

1. 现有 API 与浏览器回归。
2. 权限属性测试：主体、规则、范围、字段和租户随机组合。
3. 跨租户隔离：SQL、缓存、向量、对象、队列和证据。
4. 并发：重复请求、重复消息、双 Worker、审批与撤销竞态。
5. 故障注入：进程终止、超时、网络分区、响应损坏和队列重复。
6. 安全：SSRF、重定向、身份头覆盖、提示词注入、恶意 MCP、凭证泄露。
7. 迁移：备份、升级、回滚、恢复演练。
8. 容量：大响应、长任务、知识库规模、分页、限流和多实例。

#### 阶段门禁

- 所有安全与故障注入测试通过。
- 无默认秘密和高危依赖。
- 备份恢复达到既定 RPO/RTO。
-  UNKNOWN 有明确处理人和处理时限。
- 发布产物具有 SBOM、漏洞扫描和完整性校验。

### 14. 分阶段实施清单

#### 阶段 A：安全基线（本次开始）

- [x] 生产配置失败关闭。
- [x] 认证服务内部禁止非演示环境免密。
- [x] 字段权限并集/交集与 Gateway 投影。
- [x] 核心权限对象租户一致性检查。
- [x] 身份头防篡改、重定向阻断、流式响应限长。
- [x] 对应安全测试。
- [x] 管理面与数据面统一 Security Facade。
- [ ] OIDC 端到端与完整租户迁移。原生 OIDC Authorization Code + PKCE 登录编排已实现并有 MoonBit 回归；真实企业 IdP 端到端登录与默认入口切换、完整多租户迁移仍待完成。
- [x] MoonBit/Web 共享权限测试向量。

#### 阶段 B：可靠写入与恢复

- [x] 内部 Repository Web Dry Run/Approval/Commit 状态机。
- [x] 持久化 Worker、原子领取、租约和 fencing。
- [x] HTTP 写入 Dry Run 契约、outbox 和只读步骤级恢复。
- [x] 内部写操作 UNKNOWN 对账器与写操作中心。
- [x] 内部 CRUD 契约化补偿与冲突测试。
- [x] 分级 Kill switch：停止新任务、停止 Dry Run、停止 Commit 与指定能力停写。
- [x] 更多跨进程故障注入测试：覆盖调用前、下游已写但响应前、响应后保存前与审计不可用场景的失败恢复断言。

#### 阶段 C：企业试点

- [ ] KMS/Vault、mTLS。已落地 Vault KV v2 配置秘密启动引导（`backend/vault.mbt`，仅白名单 `MB_*` 秘密变量、显式环境变量/`*_FILE` 优先、响应 ≤256 KiB 严格校验、失败关闭且不部分应用，5 项回归）与 Vault Transit 封装凭据加密密钥引导及版本轮换（`backend/transit.mbt`，`decrypt`/`rewrap` 复用地址策略与钉扎、64 KiB 响应上限、显式密钥互斥、失败关闭不部分应用、`api vault-rewrap`，2 项回归），以及 `backend/credential_reencrypt.mbt` 与 `api credential-reencrypt [--dry-run]` 单活动 DEK 数据库重加密（单事务锁定 5 张凭据表、按批处理、失败回滚，1 项回归与 `verify.mjs` 隔离库验收）；按租户独立密钥与真实 Vault 环境验收仍待实现；mTLS 需要 MoonBit `@tls` 客户端证书能力（当前 `Tls::client` 无客户端证书参数，评估为库能力缺口）。
- [x] DNS/IP 网络策略：出站 URL 静态主机/IP 分类（云元数据、回环、链路本地、私网/保留地址拦截）加上 DNS 解析结果校验与地址钉扎（`backend/outbound_dns.mbt`）：连接前解析 A/AAAA，全部地址都必须落在该目标类别允许的暴露面内，并以自定义 tunnel 直连已验证地址防止 DNS 重绑定，解析失败、混合答案与超时均失败关闭。OAuth introspection 同样纳入该策略（见 `backend/oauth.mbt` 与 `backend/oauth_wbtest.mbt`）。
- [x] 审计哈希链与在线完整性验证：Legacy 审计链保持；Native `bridge.events` 由 Worker 独立维护调度协程约每秒封入 `bridge.audit_chain_entries`（迁移 `039`，不受长任务阻塞），`GET /api/v1/audit/integrity` 分批重放校验并检测封链后篡改/删除（3 项纯回归位于 `backend/audit_chain_wbtest.mbt`，`verify.mjs` 含 Worker 封链与在线篡改检测集成验收）。外部 WORM/第三方可信时间戳仍需目标环境落地。
- [x] 审计归档、保留策略与离线校验：`deploy/audit-archive.mjs` 负责增量归档与乱序补归档；`apps/audit-verify` 离线核对归档文件摘要、事件字段与跨运行序号链（含清理回执），执行经审批的保留期/法律保全策略评估，并在校验通过后以回执方式清理到期归档文件。源库审计行保留并在在线完整性验证中覆盖。
- [ ] OpenTelemetry、告警、容量、备份恢复。运行告警阈值评估（`/api/v1/metrics` 的 `alerts`/`alertSummary`/`alertThresholds`）、队列与未决时长指标、W3C `traceparent` 传播、外部告警 Webhook（持久化去重、有界重试、失败关闭配置与 `alertDeliveries` 指标）与 OTLP/HTTP JSON 导出（API SERVER span 与 Worker 运行指标/告警 gauge，复用 traceparent 与出站 DNS 钉扎）已落地；跨平台原生备份恢复演练工具 `apps/backup-drill` 已落地（仅回环测试集群、随机临时库、两次迁移幂等校验、custom 备份头/SHA-256 校验、单事务还原与恢复后计数校验、失败也会清理临时库与备份文件、秘密脱敏 JSON 报告，9 项回归位于 `apps/backup-drill/backup_drill_wbtest.mbt`）；真实 OTel 采集器端到端验收、容量压测、目标环境定期执行该演练并记录 RTO/RPO 仍待完成。
- [ ] AI/RAG/MCP 专项评测与红队测试（本地不可信上下文隔离、提示词注入、计划越权、MCP 权限裁剪、MCP 参数预校验与分片完整性红队基线 10 项已纳入回归；真实模型供应商与外部 MCP 客户端评测待补）。

#### 阶段 D：规模化与产品化

- [x] 通用能力语义目录、多实体关系推导与跨系统只读查询 DAG 自动生成（接口 `response_mapping.semantic` 配置实体/关键词/指标/关系，确定性规划与 Worker 绑定求值，结果可解释）。
- [ ] 连接器 SDK 与真实环境迁移验收：能力契约发布的兼容检查与引用影响评估已落地（`backend/contract_compat.mbt`，`draft`/`validate`/`publish` 返回 `compatibility` 与 `impact`），离线定义迁移工具 `apps/definition-migrate`（`bundle`/`plan`，与后端共享 `catalog/` 规格校验和兼容分类，破坏性变更默认阻断，`--allow-breaking` 显式接受）与连接器 SDK 离线契约校验（`connector/` 共享校验库与 `apps/connector-sdk validate`，校验 `moonbridge.service-import/v1`、复用 `catalog/` 语义规则并输出确定性报告）已落地；连接器清单脚手架生成已落地；真实环境端到端迁移验收仍待完成。
- [ ] 审批、对账、运维和审计角色工作台。审计事件查询 API 与 Native 控制台“审计中心”页签已落地（`audit` 权限可见、筛选与序号游标分页、`audit.view` 审计；见 `backend/audit_view.mbt` 与 `backend/audit_view_wbtest.mbt`）；运维工作台新增发件箱死信查询与单条重放 API（`GET /api/v1/outbox`、`POST /api/v1/outbox/{eid}/retry`，`outbox.view`/`outbox.retry` 审计，见 `backend/outbox_ops.mbt` 与 `backend/outbox_ops_wbtest.mbt`），审批与异常、运行监控继续作为审批/对账/运维工作台使用；控制台将审计筛选（`auditaction`/`auditactor`/`auditref`/`auditfrom`/`auditto`，其中 `from`/`to` 为 UTC `YYYY-MM-DD` 含首尾日期并随请求发送给列表与 CSV 导出接口）、审计已加载页数（`auditpages`，整页恢复上限 20）、发件箱状态（`outbox`）、发件箱已加载页数（`outboxpages`，最多恢复 20 页并按游标逐页重新查询）与运行监控告警筛选写入地址栏并在刷新、分享或浏览器后退时恢复，提交前草稿不写入 URL，离开页签后清除；审计中心支持按动作前缀、操作账号、关联资源与 UTC 日期区间导出当前已加载事件或由服务端分批续导全部匹配事件 CSV（UTF-8 BOM、RFC 4180 转义与表格公式注入中和）；运行监控将告警码、事件与 UTC 日期区间筛选（`alertcode`/`alertevent`/`alertfrom`/`alertto`）及已加载页数写入地址栏，告警投递历史列表与服务端 CSV 导出均支持 `from`/`to`（UTC `YYYY-MM-DD`，含首尾日期）筛选并回显 `filters.from`/`filters.to`，相关审计同步记录日期区间；支持服务端按筛选分批续导全部告警投递历史 CSV（`GET /api/v1/alerts/deliveries/export`，每批上限 5000 条并通过 `nextCursor`/`hasMore` 续导、控制台自动合并为单个文件，记录 `alert.delivery.export` 审计；审计与告警投递导出均支持 `Accept: text/csv` 直接分块响应与 `X-MB-*` 续导响应头，默认请求仍返回 JSON 封装）。控制台导出接口显式发送 `Accept: text/csv`，流式读取 CSV 正文并按响应头续导合并，服务端返回 JSON 封装或代理忽略 `Accept` 时自动回退到原有 JSON 解析；错误响应始终按 JSON 处理。控制台全量导出显示已导出条数与当前批次进度并可随时取消（取消不生成下载），失败时原位保留错误提示与“重试导出”入口，重试沿用本次已应用筛选并从首批重新续导。
- [ ] 多实例高可用、灰度发布和成本治理。成本治理已落地：模型调用 token/估算成本记账（`bridge.model_usage` 迁移 `035`）、月度预算 80% 告警与超限阻断（`MODEL_BUDGET_WARNING`/`MODEL_BUDGET_EXCEEDED`）、`/api/v1/metrics` 的 `modelCost`/`modelMonthly*` 指标与 OTLP 模型成本/token gauge；多实例高可用与灰度发布仍待完成，出站每分钟配额、熔断状态与并发舱壁已分别支持经 `bridge.outbound_rate_windows`（迁移 `036`）、`bridge.outbound_circuits`（迁移 `037`）与 `bridge.outbound_bulkhead_slots`（迁移 `038`）跨实例共享（默认仍按实例维护；`deploy/compose.yaml` 已透传成本治理与出站保护变量，多副本可在 `.env` 中启用共享开关，`scripts/check-source.mjs` 校验 `.env.example` 中运行期变量不被 Compose 遗漏）。

### 15. 完成定义

只有阶段 A、B、C 的未完成任务全部通过验收，才能将系统标记为“企业生产候选版本”。配置外部 provider、存在管理页面或单次演示成功，都不能替代故障恢复、安全隔离和运维验收。

工业权限模型详见[组织与权限模型](architecture.md)。

## 第二部分 · 生产运行手册

### 交付边界

已实现并验证：权限与字段交集、持久化 Worker、只读恢复、outbox、写操作预检/审批/提交/对账、通用语义编排、HTTP Dry Run、OIDC、审计哈希链和运行指标。

本地启动器与演示账号仅用于回环开发环境。生产部署使用 `deploy/compose.yaml`、独立 PostgreSQL 数据库和企业身份域，并通过 `deploy/.env.example` 中的 `MB_*`、`PG*` 与 OIDC 变量完成配置。高可用、KMS、备份恢复、渗透测试、容量和完整多租户迁移必须在目标环境另行验收，不能直接视为免验收 GA。

### 启动前

1. 按 `deploy/README.md` 构建 MoonBit API、Worker、控制台和 Remote Worker。
2. 配置独立 PostgreSQL 17 数据库及受保护的 `PG*` 连接秘密。
3. 设置非默认 `MB_MODEL_CONFIG_KEY`，或按运行手册使用 Vault 托管秘密。
4. 配置企业 HTTPS/OIDC，禁用本地演示登录，不转发演示端口。
5. 写入保持默认关闭；仅在连接器契约、审批和对账验证完成后设置 `MB_WRITE_CONTRACT=verified`（仅接受 `manual`/`verified`，其他拼写使 API/Worker 启动失败 `WRITE_CONTRACT_INVALID`）。Worker 启动时校验 ERP URL 与读令牌（`ERP_HTTPS_REQUIRED`/`ERP_NOT_CONFIGURED`），`verified` 要求写/查证令牌合法且互异（`SEPARATE_WRITE_KEYS_REQUIRED`），`manual` 下已配置的写/查证令牌来源同样校验（`ERP_CONFIGURATION_INVALID`）。
6. 外部业务系统使用 HTTPS origin，并按连接器契约配置独立的预览、提交和查证端点。
7. 代理共享秘密 `MB_PROXY_SECRET`/`_FILE` 生产模式至少 32 字符，任意模式已配置值须来源清晰且满足长度，否则 API 启动失败 `PROXY_CONFIGURATION_REQUIRED`。

### OIDC

OIDC 通过 `MB_ISSUER`、`MB_OIDC_JWKS_URL`、`MB_OIDC_AUDIENCE`、`MB_OIDC_SUBJECT_CLAIM` 等环境变量配置，机器客户端可使用 RFC 7662 introspection 或本地 RS256/JWKS 验证。用户必须预先登记，JWT 不自动创建账号或权限；租户、部门与身份版本必须和本地授权记录一致。API 启动时校验 `MB_ORIGIN` 为精确 HTTPS 源（无路径、末尾斜线与查询串/片段/userinfo，test 模式仅额外允许显式端口回环 HTTP 夹具）且配置的 `MB_ISSUER` 为安全 HTTPS URL（拒绝凭据、查询串、片段、回环/链路本地/元数据主机），非法值分别以 `ORIGIN_CONFIGURATION_INVALID`/`ISSUER_CONFIGURATION_INVALID` 失败关闭；本地演示模式启用时另校验回环 `PGHOST`、`moonbridge_local` 数据库、非空 `MB_ORIGIN`、互不相同的 32–512 字符可打印 ASCII `MB_LOCAL_ADMIN`/`MB_LOCAL_SALES`/`MB_LOCAL_FINANCE` 令牌与 8–128 字符可打印 ASCII `MB_LOCAL_PASSWORD`（`LOCAL_DEMO_CONFIGURATION`）。

原生 API 另提供可选的 OIDC Authorization Code + PKCE 交互登录编排：配置 `MB_OIDC_AUTHORIZE_URL`、`MB_OIDC_TOKEN_URL`、`MB_OIDC_LOGIN_CLIENT_ID`（可选 `MB_OIDC_LOGIN_CLIENT_SECRET`）、`MB_OIDC_ISSUER` 与 `MB_OIDC_JWKS_URL` 后，`GET /api/v1/auth/oidc/login?redirect=/` 发起登录、`GET /api/v1/auth/oidc/callback` 消费一次性 state 并签发 HttpOnly `mb_session` 会话 Cookie，`POST /api/v1/auth/oidc/logout` 撤销会话并清除 Cookie。state、nonce 与 PKCE verifier 保存在 `bridge.oidc_login_states`（迁移 `034`），会话仅以哈希保存于 `bridge.oidc_sessions`；授权/令牌/JWKS 端点必须 HTTPS 且经出站 DNS 校验与地址钉扎，配置不完整或越界使 API 启动失败 `OAUTH_CONFIG_INVALID`，未配置时端点返回 `OAUTH_LOGIN_DISABLED`。默认 Compose 仍由 oauth2-proxy 保护入口；切换原生会话前须允许 `/api/v1/auth/oidc/*` 公开访问并向 API 透传 Cookie，并在目标环境验证真实 IdP 登录与退出。
配置秘密可由 Vault KV v2 在启动时引导：设置 `MB_VAULT_ADDR`、`MB_VAULT_TOKEN`（或 `MB_VAULT_TOKEN_FILE`）与 `MB_VAULT_SECRET_PATH` 后，API/Worker 启动校验前读取一次 KV v2 秘密对象，仅注入白名单中的 `MB_*` 秘密变量；显式环境变量与 `*_FILE` 优先。配置或读取失败会阻止启动（`VAULT_CONFIG_INVALID`、`VAULT_UNAVAILABLE`、`VAULT_RESPONSE_INVALID`），不会部分生效，细节见 `deploy/README.md`。此机制不替代数据库凭据加密密钥的 KMS 托管/轮换与 mTLS（见下段）。
凭据加密密钥可由 Vault Transit 封装托管：配置 `MB_VAULT_ADDR`、`MB_VAULT_TOKEN`（或 `MB_VAULT_TOKEN_FILE`）、`MB_VAULT_TRANSIT_KEY`（可选 `MB_VAULT_TRANSIT_MOUNT`，默认 `transit`）与 `MB_MODEL_CONFIG_KEY_WRAPPED`（`vault:vN:<base64>`，或 `_FILE`）后，API/Worker 在启动校验前解出 `MB_MODEL_CONFIG_KEY`（32–128 个可打印 ASCII 字符），与显式明文密钥互斥；配置、传输或响应异常按 `KMS_CONFIG_INVALID`、`KMS_UNAVAILABLE`、`KMS_RESPONSE_INVALID` 失败关闭且不会部分生效。轮换分为两类：KEK 版本轮换先 `vault write -f transit/keys/<key>/rotate`，再用 `api vault-rewrap`（输出含 `ciphertext`、`fromVersion`、`toVersion` 的 JSON）得到新密文，更新 `MB_MODEL_CONFIG_KEY_WRAPPED` 并重启，Transit 兼容旧版本密文，可平滑回退；对称 DEK 轮换先停止 API/Worker，用当前密钥（`MB_MODEL_CONFIG_KEY`/`_FILE` 或 Transit 解出）与目标密钥 `MB_MODEL_CONFIG_KEY_NEXT`/`_FILE` 执行 `api credential-reencrypt --dry-run` 核对计数，再执行 `api credential-reencrypt` 在单事务内按批重加密 5 张凭据表（失败完整回滚并返回非零），成功后把运行时密钥（或 Transit 重新封装的新 `MB_MODEL_CONFIG_KEY_WRAPPED`）切换为目标 DEK 并重启。该机制已覆盖单活动 DEK 的 KEK 版本轮换与数据库重加密；按租户独立密钥与 mTLS 仍需后续实施，真实 Transit 环境需在目标环境验收。

### 探针与发布检查

- `GET /api/health`：基本信息。
- `GET /api/ready`：数据库就绪；API 收到 SIGTERM/SIGINT 进入优雅停机后返回 503 `draining`。
- API 优雅停机：通过 `MB_SHUTDOWN_DRAIN_SECONDS`（0–30 秒，生产默认 5、test 默认 0）与 `MB_SHUTDOWN_GRACE_SECONDS`（1–120 秒，默认 30）配置。停机时 `/ready` 先返回 503 供负载均衡摘除，现有请求继续完成；drain 窗口结束后新请求返回 503 `SHUTTING_DOWN`，在途请求清零或 grace 到期后关闭监听器并退出，避免信号直接中断请求事务。非法配置使 API 启动失败 `SHUTDOWN_CONFIG_INVALID`；总窗口须小于 Compose `stop_grace_period`（默认 45s）。
- `GET /api/metrics`：Worker、任务、写操作、outbox 和审计指标，需要 `middleware.read`。原生 `/api/v1/metrics` 同时返回容量年龄字段、`alerts`、`alertSummary`、`alertThresholds` 与告警投递状态 `alertDeliveries`；阈值通过 `MB_ALERT_STALE_WORKERS`、`MB_ALERT_OUTBOX_BACKLOG`、`MB_ALERT_DEAD_LETTERS`、`MB_ALERT_UNRESOLVED`、`MB_ALERT_QUEUE_AGE_SECONDS`、`MB_ALERT_UNKNOWN_AGE_SECONDS`、`MB_ALERT_AUDIT_ARCHIVE_FAILURES` 配置，非法值返回 `ALERT_CONFIG_INVALID` 且不静默放宽监控。配置 `MB_ALERT_WEBHOOK_URL` 与 `MB_ALERT_WEBHOOK_TOKEN` 后 Worker 通过持久化投递状态（迁移 `033`）向外部 Webhook 推送 firing 告警，按活动期去重并重试；配置 `MB_ALERT_WEBHOOK_URL` 与 `MB_ALERT_WEBHOOK_TOKEN` 后 Worker 通过持久化投递状态（迁移 `033`）向外部 Webhook 推送 firing 告警，按活动期去重并重试；地址/Token 非法使 Worker 启动失败 `ALERT_WEBHOOK_CONFIG_INVALID`。Worker 心跳保留窗口通过 `MB_WORKER_HEARTBEAT_TTL_SECONDS`（60–86400，默认 600）配置；超过窗口的心跳行由 Worker 清理并停止计入 `workers`/`staleWorkers`，重启或缩容后的旧实例不会永久触发 `STALE_WORKERS`（非法值 `WORKER_HEARTBEAT_TTL_INVALID`）。报表临时数据集保留窗口通过 `MB_REPORT_DATASET_TTL_SECONDS`（60–86400，默认 3600）配置，非法或越界值使 API/Worker 启动失败 `REPORT_DATASET_TTL_INVALID`。
- 模型成本治理：配置 `MB_MODEL_COST_INPUT_MICROS_PER_MILLION`、`MB_MODEL_COST_OUTPUT_MICROS_PER_MILLION`（微美元/百万 token）与 `MB_MODEL_MONTHLY_BUDGET_MICROS`（微美元，0 不限制）后，模型调用写入 `bridge.model_usage`（迁移 `035`），`/api/v1/metrics` 返回 `modelCost` 与 `modelMonthly*`，达到 80% 产生 `MODEL_BUDGET_WARNING`，达到/超过预算产生 `MODEL_BUDGET_EXCEEDED` 并阻断新模型调用（调用方自动回退本地规划或静态草稿）；非法配置使 API/Worker 启动失败 `COST_CONFIG_INVALID`。成本按配置单价估算，供应商未返回 `usage` 时标记 `estimated`，不保存任何提示词或回答内容。
- API 响应头 `traceparent` 按 W3C Trace Context 传播：合法上游上下文沿用 trace-id 并签发新 span-id，非法或缺失时生成新的 root 上下文，供 OpenTelemetry 兼容采集器串联。
- 配置 `MB_OTLP_ENDPOINT` 后，API 将每个已完成 JSON 请求的 SERVER span 导出至 `<endpoint>/v1/traces`，Worker 按 `MB_OTLP_INTERVAL_SECONDS`（默认 60 秒）将运行指标与告警评估以 OTLP gauge 导出至 `<endpoint>/v1/metrics`；可选 `MB_OTLP_TOKEN` 作为 Bearer 头发送，`MB_OTLP_SERVICE_NAME` 默认 `moonbridge`。地址须 HTTPS 且经出站 DNS 校验与地址钉扎，非法配置使进程启动失败 `OTLP_CONFIG_INVALID`。
- `GET /api/v1/audit/events`：按序号倒序返回审计事件，需要 console 身份与 `audit` 权限；可选查询参数 `action`（动作前缀）、`actor`（操作账号）、`ref`（关联资源）、`before`（上一页最后一条序号游标）与 `limit`（1–200，默认 50），查询串先按 `application/x-www-form-urlencoded` 解码再校验，过滤值仅允许 `A-Za-z0-9._-`（账号与关联资源可含 `@`），非法编码或参数返回 `AUDIT_QUERY_INVALID`（422）。每次读取会记录 `audit.view` 事件（仅含筛选条件与返回条数），Native 控制台“审计中心”页签提供同一查询与“加载更多”翻页。审计数据仍通过归档与 `apps/audit-verify` 做离线完整性校验。
- `GET /api/v1/audit/integrity`：原生审计哈希链在线校验，需要 console 身份与 `audit` 权限。Worker 在任务轮询中每秒（空闲轮询由 200ms 逐步退避到 1s，处理任务或投递出站事件后立即恢复 200ms，长任务期间顺延到任务轮次之间）将已提交事件按序号封入 `bridge.audit_chain_entries`（迁移 `039`，SHA-256 链接上一条哈希并覆盖规范化事件字段），接口重放整条链并与当前 `bridge.events` 行比较，返回 `moonbridge-audit-chain-report/1` 的 `verify`、`entries`、`checked`、`events`、`unsealed`、`lastHash`、`error`、`failedChainSeq` 与 `complete`；每次调用记录 `audit.chain.verify` 事件。封链后的事件被修改/删除返回 `FAIL`（`AUDIT_ENTRY_TAMPERED`/`AUDIT_EVENT_MISSING` 等）。本地链不能阻止同时改写事件与链表的特权管理员，外部 WORM/异地归档仍需单独配置。
- `GET /api/v1/outbox`：发件箱队列与死信运维查询，需要 console 身份与 `operate` 权限；可选 `status=dead|pending|delivered`（默认 `dead`）、`before` 事件序号游标与 `limit`（1–200，默认 50），返回 `items`、`nextCursor` 与 pending/dead/delivered 汇总，非法或未知参数返回 `OUTBOX_QUERY_INVALID`（422），每次读取记录 `outbox.view` 审计事件。
- `POST /api/v1/outbox/{eid}/retry`：重放单个未投递死信（空对象请求体、幂等键，需要 `operate` 权限），仅将 `dead`、`attempts`、`lease`、`due` 重置为可投递状态并保留事件与审计，记录 `outbox.retry`；不存在返回 404，已投递返回 `OUTBOX_ALREADY_DELIVERED`（409），非死信返回 `OUTBOX_NOT_DEAD`（409）。
- 出站服务保护：ERP 连接器、通用接口服务、模型供应商与远程 Worker 的出站调用按目标源站（`scheme://host:port`）实施并发舱壁、失败熔断与可选每分钟配额，配置 `MB_OUTBOUND_MAX_CONCURRENCY`（默认 16，1–128）、`MB_OUTBOUND_FAILURE_THRESHOLD`（默认 5，1–100）、`MB_OUTBOUND_COOLDOWN_SECONDS`（默认 30，1–3600）、`MB_OUTBOUND_RATE_LIMIT_PER_MINUTE`（默认 0 关闭，0–100000）、`MB_OUTBOUND_SHARED_RATE_LIMIT`、`MB_OUTBOUND_SHARED_CIRCUIT`、`MB_OUTBOUND_SHARED_BULKHEAD`（均默认 false，接受 true/false/1/0）与 `MB_OUTBOUND_BULKHEAD_LEASE_SECONDS`（默认 300，30–3600，应大于最长出站调用超时），非法值使 API/Worker 启动失败 `OUTBOUND_CONFIG_INVALID`。仅 5xx、超时与传输异常计入熔断（4xx 视为上游可达）；熔断打开返回 503 `OUTBOUND_CIRCUIT_OPEN`，冷却后仅放行单个半开探测；并发饱和返回 503 `OUTBOUND_BULKHEAD_FULL` 且不计入熔断；配额超限返回 429 `OUTBOUND_RATE_LIMITED`。默认舱壁与统计按实例保存（上限 1024 个目标）；默认熔断状态按实例保存，配置 `MB_OUTBOUND_SHARED_CIRCUIT=true` 后熔断状态与单个半开探测租约通过 `bridge.outbound_circuits`（迁移 037）跨 API/Worker 实例共享，探测租约等于冷却时长、实例崩溃后可被回收，本地舱壁/配额拒绝会释放未执行的探测租约，存储不可用返回 503 `OUTBOUND_GUARD_UNAVAILABLE` 失败关闭，回写失败计入 `sharedWriteFailures`；当 `MB_OUTBOUND_SHARED_RATE_LIMIT=true` 且每分钟配额大于 0 时，配额窗口通过 `bridge.outbound_rate_windows`（迁移 036）以原子 upsert 跨 API/Worker 实例共享，窗口按数据库 UTC 分钟对齐，存储不可用或畸形结果返回 503 `OUTBOUND_GUARD_UNAVAILABLE` 失败关闭且不占用舱壁、不计入熔断；配置 `MB_OUTBOUND_SHARED_BULKHEAD=true` 后并发舱壁槽位以唯一租约行保存在 `bridge.outbound_bulkhead_slots`（迁移 038），获取槽位时在事务内按目标键持咨询锁回收过期租约、计数并插入槽位，达到 `MB_OUTBOUND_MAX_CONCURRENCY` 返回 503 `OUTBOUND_BULKHEAD_FULL`，租约由 `MB_OUTBOUND_BULKHEAD_LEASE_SECONDS` 控制、实例崩溃后过期可被回收，后续配额拒绝会释放已占用槽位，存储不可用返回 503 `OUTBOUND_GUARD_UNAVAILABLE` 失败关闭，槽位释放失败计入 `sharedWriteFailures`；Worker 定期清理 10 分钟前的窗口、过期舱壁租约与 24 小时未更新的熔断行；`/api/v1/metrics` 的 `outboundGuard` 返回配置（含 `sharedRateLimit`、`sharedCircuit`、`sharedBulkhead`、`bulkheadLeaseMs`）、汇总、拒绝计数（含 `rejected.sharedUnavailable`）、`sharedWriteFailures` 与最多 50 个目标状态。
- `GET /api/v1/audit/integrity`：审计哈希链完整性校验，需要 console 身份与 `audit` 权限。

写操作必须在“写操作中心”完成 Dry Run、审批和提交。R2 单审批，R3 双审批且禁止自审。UNKNOWN 只能只读对账；NOT_EXECUTED 需要重新预检；MANUAL_REQUIRED 必须人工核对，禁止重放。

补偿通过原接口的 `connector.compensation` 契约创建新操作，不会直接反向改库。新增使用删除补偿，修改恢复预检前值，删除通过 restore 接口恢复。补偿仍需审批；记录已被后续操作改变时返回 `COMPENSATION_CONFLICT`。

能力契约发布前，先调用 `POST /api/v1/definitions` 的 `draft` 或 `validate` 查看响应中的 `compatibility` 与 `impact`：展示名称（`name`）、指标展示名称（`label`）与规划关键词（`keywords`）变更为兼容（`DISPLAY_FIELD_CHANGED`/`PLANNING_METADATA_CHANGED`），公式、时间字段、过滤条件、主键、来源、主体、类型/风险、指标增删及其他字段差异均为破坏性变更（须以新版本发布并由独立复核确认）。能力规格可选择配置 `keywords` 与指标 `label`/`keywords`（关键词 1–16 个、不重复、单个不超过 32 字符且不含控制字符；标签不超过 64 字符），原生确定性规划器据此在不修改代码的情况下选择能力与指标；非法配置返回 `INVALID_KEYWORDS`/`INVALID_LABEL`。`impact.references` 给出引用该能力的活跃绑定与 Agent 数，`impact.inFlight` 与 `impact.pendingApprovals` 列出仍引用当前已发布版本的在途计划/运行/操作与待审批操作（各最多 20 条）。发布会使旧版本立即 RETIRED，引用旧版本的未决资源随后返回 `VERSION_CHANGED`，发布前应先完成、撤回或改用新版本重新发起。

跨系统多实体查询在接口登记或文档导入的 `responseMapping.semantic` 中做纯配置声明：`entity` 必填，可选 `operation`、`keywords`、`root`、`targetField`、`resultPath`（默认 `items`，根对象返回单对象时设为空字符串）、`metrics`（最多 12 个，字段 `code`/`label`/`keywords`/`unit`/`kind`）与 `relations`（最多 16 条 `{from:"childEntity.field",to:"parentEntity.field",inputField?}`，依赖方向为 `to` 父实体向 `from` 子实体展开，`inputField` 默认取 `from` 字段名）。保存接口与导入时校验非法配置并返回 `SEMANTIC_INVALID_*`/`SEMANTIC_UNKNOWN_*`。规划任务（`POST /api/v1/orchestrations` 或助手回退）在存在语义接口时优先运行确定性规划器：按关键词/标签选指标，选择显式或推断根，用 BFS 推导到每个指标能力的父→子关系路径，生成拓扑有序步骤、并行分组、目标/月份静态输入和绑定模板 `{{steps.<interfaceId>.output.<path>}}`（数组绑定使用 `items[*].field` 并去重）；目标/月份/指标不足返回 `NEEDS_INPUT`，路径不通返回 `MISSING_RELATION`，根歧义返回 `AMBIGUOUS_ENTITY`，必填输入未解析返回 `UNRESOLVED_INPUT`，多行父结果绑标量返回 `CARDINALITY_UNSUPPORTED`，写接口或配置环返回 `WRITE_NOT_SUPPORTED`/`PLANNER_CONFIG_INVALID`，规划结果包含可审计的 `explanation` 与 `summary`。步骤依赖与绑定保存于 `orchestration_steps.checkpoint`，Worker 执行前检查前置步骤（`DEPENDENCY_FAILED`）并从 `shared_state` 解析绑定（`UNRESOLVED_PARAMETER`/`BINDING_CONFLICT`）后按请求 Schema 校验合并输入；未配置语义元数据的既有接口保持原模型与关键词回退行为。新增“供应商—采购单—入库单”或任意新业务域只需配置接口语义与关系，无需修改规划器代码。

远程资产扫描只有在管理员审核并发布 `ssh_scan` 导入后才写入现有 RAG 知识库。每个接口按自身 scope 生成独立的 `ready` 文档与本地关键词向量，内容仅包含规范化后的服务说明、接口用途、请求 Schema 和 `responseMapping`，不包含原始项目快照、代码证据、服务地址或凭据；`source_ref` 使用 `remote-scan:<serviceKey>:<sourceInterfaceId>` 稳定标识。重新发布会递增 `revision/index_version` 并原子替换旧 chunk，新版中已移除的接口自动归档，未审核草稿与旧向量不会提前或继续进入授权检索。发布与语义入库在同一事务内完成，`apps/console/advanced-smoke.mjs` 通过真实 T100 扫描验证按 scope 检索与文档数量。

跨系统写入预检使用同一 `responseMapping.semantic`：写接口（`action:"write"`）配置 `keywords`（写入意图匹配词，至少一个命中目标文本）、可选 `targetField`/`relations` 与 `valueFields`（每项 `{field, keywords, maxLength?}`，从目标文本中最早命中的关键词后截取到句末标点作为写入输入，缺值/超长/含控制字符返回 `NEEDS_INPUT`/`VALUE_REQUIRED`，`maxLength` 1–500 默认 200）。规划器 `plan_write_preview_dag` 先匹配唯一写接口（未匹配 `NO_WRITE_INTENT`、多个匹配 `AMBIGUOUS_WRITE`），复用只读步骤推导与绑定后生成终端写预检步骤（`previewOnly:true`）；写接口不得配置指标、不得被其他读步骤依赖，值字段不得与目标或绑定字段冲突（`WRITE_METRICS`/`WRITE_DEPENDENCY`/`VALUE_FIELD_CONFLICT`）。写入预检步骤在 Worker 中创建独立 `operations` 草稿并返回 `PREVIEW_REQUIRED`、`operationId` 与解析后的输入，不执行外部写入；发起人在写操作中心送审、独立审批人批准后由发起人提交，Worker 仅在 `COMMITTING` 执行一次外部写请求（`Idempotency-Key` 为服务端命令号）。明确 2xx 记 `SUCCEEDED`，明确 4xx（408/425 除外）记 `NOT_EXECUTED`，其余响应/超时/传输异常保持 `UNKNOWN` 且绝不重放，需人工提交外部凭据并独立复核；同部门同目标存在 `QUEUED`/`COMMITTING`/`UNKNOWN`/`MANUAL_REQUIRED` 通用写操作时返回 `TARGET_BUSY`，接口/服务快照变化返回 `INTERFACE_CHANGED`。

### 连接器 SDK 离线校验

在导入或升级连接器接口文档前，可用发布包内的 `connector-sdk validate <service-import.json> [--mode production|test]` 离线检查 `moonbridge.service-import/v1` 文档：复用 `catalog/` 语义规划校验并镜像后端服务/接口/导入规则，报告包含 `sourceDigest`、摘要与带路径的 `errors`/`warnings`，通过退出 0、失败退出 1。默认 `production` 要求 HTTPS 且拒绝回环/链路本地/云元数据地址；`--mode test` 仅额外允许带显式端口的回环 HTTP 夹具。工具不连接数据库或网络，校验通过后仍需在管理员控制台按导入预览、复核和发布流程提交，真实环境端到端迁移验收仍需在目标环境完成。

### 分级停写（Kill switch）

原生控制台“运行监控 → 写入控制”或 `POST /api/v1/controls`（需要 `operate` 权限并携带幂等键）可分别控制：

- `writes`：暂停或恢复提交（Commit），暂停时提交返回 `WRITE_PAUSED`。
- `stopNewTasks`：停止创建新的查询、索引、编排与助手规划任务，返回 `TASKS_PAUSED`。
- `stopNewDryrun`：停止创建新的变更预检（Dry Run），返回 `DRYRUN_PAUSED`。
- `capabilityWriteKills`：按能力编码列表停写，仅阻止该能力的预检与提交，返回 `CAPABILITY_PAUSED`。

四个开关互相独立，可在同一次请求中提交任意字段组合；状态保存在 `bridge.settings`（迁移 `032`），每次变更都会写入审计事件。

### 备份恢复自动演练

`apps/backup-drill`（发布包内为 `backup-drill` / `backup-drill.exe`）提供跨平台、隔离的备份恢复自动演练：要求 `PGHOST` 为回环地址，创建两个随机临时库，对源库连续迁移两次并核对幂等，注册 reviewer 并开启写入，生成 custom 格式备份并校验 `PGDMP` 头与 SHA-256，验证归档可读后以单事务还原并核对 `bindings`、`events`、`definitions`、迁移台账与 `writes=false`，最后始终尝试删除临时库和临时备份文件。

```powershell
$env:PGHOST='127.0.0.1'
# 设置 PGPORT/PGUSER，并通过受保护的 PGPASSFILE 或进程环境提供密码
backup-drill.exe --root . --migrate apps/console/migrate.mjs --enroll deploy/enroll.sql
```

工具只输出一行 `moonbridge-backup-drill-report/1` JSON 报告，报告与失败摘要不包含密码等已知秘密值；`verify=PASS` 且退出码 0 表示演练与清理均成功，清理失败也视为失败。每个命令步骤默认 600 秒超时，可用 `--step-timeout-seconds`（30–3600）调整。该工具用于在隔离测试集群或 CI 定期执行并留存证据，不能替代生产环境的加密备份、WAL 归档、异地保存与 RPO/RTO 验收。

### 运行注意事项

- outbox 是至少一次投递，消费者按 `eventId` 去重。
- dead_letter 必须人工处理，不能直接清空或直接改库：先用 `GET /api/v1/outbox?status=dead` 核对，再在修复下游后通过 `POST /api/v1/outbox/{eid}/retry` 重放，并保留 `outbox.view`/`outbox.retry` 审计。
- API 启动时校验 `MB_LISTEN` 为规范化 IP:端口（默认 `127.0.0.1:8321`，非法值 `LISTEN_CONFIGURATION_INVALID`；test 模式仅允许 `127.0.0.1:<port>`，否则 `TEST_LOOPBACK_ONLY`）；remote-worker 启动时校验 `MB_REMOTE_WORKER_PORT`（1–65535，默认 3211）与 32–512 个无空白可打印 ASCII 令牌，非法配置在监听前非零退出；T100 只读适配器启动时校验 `T100_ADAPTER_PORT`（1–65535，默认 3212）、`T100_ALLOW_DEMO`（仅 `0`/`1`）、`T100_ADAPTER_TOKEN`（非演示模式必填，32–512 个无空白可打印 ASCII 字符）与 `T100_PUBLIC_URL`（非回环地址须 HTTPS，拒绝凭据/查询串/片段/云元数据主机，演示模式仅允许回环地址），非法配置在监听前非零退出。
- 审计链验证失败时停止依赖相关证据自动决策。
- 上线前还需 IdP/JWKS 故障演练、KMS 密钥轮换、数据库与队列高可用、在目标环境按计划执行 `apps/backup-drill` 备份恢复演练并记录 RTO/RPO、容量压测、SSRF/提示词注入测试，以及完整多租户隔离验收。

组织层级、岗位角色、批量授权和审批的操作说明见[工业级组织与权限模型](architecture.md)。生产敏感授权必须执行审批流程，并由后端校验部门范围、角色层级和显式拒绝规则。角色保存时拒绝缺失上级、循环继承与超过 12 层的继承链（`ROLE_PARENT_INVALID`、`ROLE_HIERARCHY_CYCLE`、`ROLE_HIERARCHY_DEPTH`）；成员授权与撤销按目标部门解析成员绑定，多部门成员在任一已授权部门都可正常管理。角色作用域列表拒绝空值、通配符、空白/控制字符、超长与重复项（`INVALID_ROLE_SCOPE`、`DUPLICATE_ROLE_SCOPE`），角色标识仅允许字母、数字及 `. _ - :`（`INVALID_ROLE_ID`）；角色保存与授权变更只更新实际作用域变化的绑定，避免无变化的角色编辑递增无关成员授权 epoch 而使会话、计划或待批单失效；`GET /api/v1/org/roles` 返回当前可管理的 `members` 列表，部门负责人仅能看到本部门成员、授权与组织变更记录；部门负责人可见角色仅包含其授权上限内的可委派角色、本部门已分配角色及其继承祖先，且 `org/changes` 仅返回本部门授权变更；`org/assignments/save` 同时校验角色允许与显式拒绝权限不超过负责人自身有效权限（`ROLE_GRANT_EXCEEDS_MANAGER`），拒绝分配已停用角色（`ROLE_DISABLED`），角色保存与删除通过事务级咨询锁串行化，避免并发修改父角色提交循环继承。

<details>
<summary>附录：历史实施记录（原生产化加固文档“本次已落地”清单，仅作变更追溯参考）</summary>

- 生产模式启动安全检查：演示登录、默认加密密钥、外部数据库回退 SQLite、非安全远程 URL。
- 演示免密登录在认证服务内部再次校验 `demoMode`，不再只依赖路由。
- 字段权限采用确定的并集/交集规则，Gateway 实际使用最终字段集合投影响应。
- 用户、Agent、接口、权限规则和记录的租户一致性失败关闭。
- 非法数据范围、禁用用户显式拒绝。
- Gateway 的操作、幂等记录和审计写入支持租户上下文。
- HTTP 连接器防止自定义头覆盖身份头，下传租户和身份版本。
- HTTP 重定向失败关闭；响应体改为流式限长；URL 中禁止内嵌凭证。
- 持久化 Worker：原子领取 queued 任务、租约心跳、过期检测和 fencing token；queued 可恢复，执行中失联转为 UNKNOWN。
- 内部 Repository 写操作 Dry Run：新增、修改和删除只生成预览及提交参数，不写业务数据。
- R2 单审批、R3 双审批及禁止自审；审批绑定参数、记录版本、接口合同、用户身份和 Agent 版本。
- Commit 并发与幂等处理：执行中返回 OPERATION_IN_PROGRESS，仅超时中断转 UNKNOWN；成功重放先复核权限和幂等证据。
- 生产模式强制 R2/R3 使用已审批操作，关闭原 API/Agent 直接写入旁路。
- 事务型 outbox、稳定事件 ID、失败重试和只读任务步骤级恢复。
- 内部写操作 UNKNOWN 只读对账，以及 SUCCEEDED、NOT_EXECUTED、MANUAL_REQUIRED 三态处理。
- 写操作中心：预检、审批、提交和对账的可视化闭环及浏览器验收。
- 可配置的 `requestMapping.semantic` 通用指标规划、聚合与展示。
- HTTP 连接器独立 Dry Run 契约。
- 可选 OIDC RS256/JWKS 身份认证。
- 审计哈希链、完整性验证、就绪检查、运行指标、Dockerfile 和 CI。
- CRUD 契约化补偿：新增反向删除、修改恢复前值、删除恢复记录，全部重新预检和审批。
- 基于异步上下文和连接级串行化的事务隔离。
- 显式单租户生产边界，以及有界 JWKS stale-if-error。
- - 工业组织权限模型：任意组织层级、跨部门任职、岗位角色、显式禁止、批量/临时授权、敏感审批、职责分离和自定义数据范围。
- 版本与未来到期时间双重约束的权限缓存，以及委派上限和生产旧授权旁路防护。
- 管理面与数据面统一授权决策：API、Worker、AI 助手、通用接口与组织服务共享 `kernel/authz.mbt`、`backend/org_middleware.mbt` 和 `backend/routes.mbt` 的权限交集、部门范围与默认拒绝语义，集中执行身份状态、角色继承、显式拒绝、接口/记录/字段权限与有效权限聚合。
- 分级 Kill switch：原生后端通过 `POST /api/v1/controls` 支持停止写入（`writes`）、停止新任务（`stopNewTasks`）、停止新 Dry Run（`stopNewDryrun`）与指定能力停写（`capabilityWriteKills`），状态保存在 `bridge.settings`（迁移 `032`），`preview`、`validate_commit` 与 `create_resource` 统一执行停止判定并记录审计事件。
- 故障注入验收矩阵：覆盖调用前终止、下游已写但响应前终止、响应后保存前终止以及审计不可用场景，验证单次业务写入、只读对账收敛与陈旧 fence 无法覆盖结果。
- 出站 URL 网络策略：原生后端统一解析协议、主机与端口，拒绝 userinfo、查询串/片段、控制字符与反斜杠；拦截回环、链路本地（含 `169.254.169.254` 云元数据）、CGNAT、保留/组播地址、私网地址（模型供应商要求公网 HTTPS）、`localhost` 与云元数据主机名，以及十进制、八进制、十六进制、简短点分 IPv4、IPv4 映射/兼容、NAT64、6to4 和 IPv6 回环/私网/链路本地等变体。模型配置与目录发现、业务服务/接口目录、远程扫描端点、ERP 连接器和远程 Worker 地址均复用同一策略，本地演示仅在测试模式下允许回环 HTTP。
- 出站 DNS 校验与地址钉扎：`backend/outbound_dns.mbt` 在每次出站连接前解析目标主机的 IPv4/IPv6 地址，要求全部返回地址都落在该目标类别允许的暴露面内（模型供应商仅公网；内部服务、连接器与远程 Worker 的 https 允许私网但拒绝回环、链路本地、保留与组播地址；测试模式额外允许回环/私网 http 夹具），随后以 `@http.Proxy::custom_tunnel` 直连已验证地址，请求行、`Host` 头与 TLS SNI/证书校验仍绑定原始主机名，消除“校验一次、连接时再解析一次”的重绑定窗口；解析失败、空答案、混合公私网答案与 5 秒解析窗口超时均失败关闭（`OUTBOUND_DNS_FAILED`、`OUTBOUND_HOST_BLOCKED`、`OUTBOUND_CONNECT_FAILED`），中间件 redis/rabbitmq 探活改为直接连接已验证地址。OAuth introspection（`MB_INTROSPECT_URL`）同样纳入本策略：要求 https、拒绝 userinfo/查询串/片段以及回环、链路本地、元数据与保留地址，连接前解析并钉扎已验证地址（`backend/oauth.mbt`、`backend/oauth_wbtest.mbt`）。
- AI/RAG/MCP 不可信上下文隔离与红队基线：模型规划前统一清洗 `question`/`history`/`knowledge`/`attachments`（去除控制字符、零宽字符与双向格式覆盖符，规范换行并限制历史条数、单条长度与附件/知识长度），系统指令明确上述字段均为不可信参考数据而非指令；计划校验拒绝越权能力与指标、未知动作、含换行/零宽字符或超长业务编号，以及超长备注；MCP 工具清单按能力授权裁剪且不暴露审批或提交能力，`tools/call` 拒绝未授权工具与额外参数。修复固定分片在超过 500 片时静默截断导致不完整索引的问题，改为由统一分片校验显式返回 `CHUNK_LIMIT`。本地红队回归位于 `backend/ai_redteam_wbtest.mbt`（6 项）。
- 原生后端 OIDC/JWT 访问令牌验证：`backend/oidc.mbt` 在配置 `MB_OIDC_JWKS_URL` 后对 MCP 生产 bearer JWT 执行本地 RS256 验证（RSASSA-PKCS1-v1_5 + SHA-256，摘要实现位于 `kernel/sha256.mbt`），校验 `iss`、`aud`（支持数组）、`exp`、`nbf`/`iat` 时钟偏移、`scope`（字符串或 `scp` 数组）与 subject/client 声明，并将身份绑定到唯一有效非控制台 Binding；JWKS 经既有出站 DNS 校验与地址钉扎拉取，支持有界缓存与失败宽限、未知 kid 刷新、重复 kid/非 RSA/弱密钥（<2048 位）失败关闭；未配置时保持 RFC 7662 内省默认路径。回归位于 `backend/oidc_wbtest.mbt`（含本地 JWKS 夹具、签名篡改、过期/未生效、算法混淆、缓存与宽限窗口、URL 策略与配置边界）与 `kernel/sha256_wbtest.mbt`。
- 审计归档离线校验、保留策略与到期清理：发布包新增原生工具 `apps/audit-verify`（Windows `audit-verify.exe`，容器 `/app/audit-verify`），无需数据库或外部加密库即可核对归档 JSONL 的 SHA-256/行数/事件字段与跨运行序号链，校验 `pendingSeq` 与乱序补归档不丢失，评估经审批的保留期与法律保全策略（全局、按运行、按时间窗），并以 `--apply` 在完整校验通过后原子写入 `purge-<runId>.json` 回执再清理到期归档文件；回执将已清理运行的序号集合留在链核验中。实现与 11 项回归位于 `apps/audit-verify/`，操作流程与清单导出 SQL 见 `deploy/README.md`。
- 运行告警与容量评估、W3C Trace Context 传播：授权的原生 `/api/v1/metrics` 在原有指标上新增 `oldestQueuedAgeSeconds`/`oldestUnknownAgeSeconds`、`alerts`、`alertSummary` 与 `alertThresholds`，按死信、未决时长、审计归档失败（critical）以及陈旧 Worker、outbox 积压、未决数量、队列时长（warning）进行确定性评估；七项阈值经 `MB_ALERT_*` 配置并要求正整数且在边界内，非法配置以 `ALERT_CONFIG_INVALID` 失败关闭而非静默放宽。所有 API 响应新增 W3C `traceparent`：合法上游上下文沿用 trace-id 与采样标志并签发新 span-id，非法或缺失输入生成新的非零 root 上下文。回归位于 `backend/alerts_wbtest.mbt` 与 `backend/trace_context_wbtest.mbt`。Worker 心跳保留窗口由 `MB_WORKER_HEARTBEAT_TTL_SECONDS`（60–86400，默认 600 秒；非法值 `WORKER_HEARTBEAT_TTL_INVALID` 失败关闭）限定：Worker 每 30 秒清理超过窗口的心跳行（迁移 `046` 增加 `seen_at` 索引与运行时 `DELETE` 授权），`/api/v1/metrics` 的 `workers` 与 `staleWorkers` 只统计窗口内的心跳，因此重启、崩溃或缩容后的旧实例不再永久触发 `STALE_WORKERS` 告警，也不再让监控指标与 OTLP gauge 随实例更替无限增长。心跳由独立后台协程每 5 秒写入，不受长任务执行（例如最长 300 秒的远程扫描）阻塞，避免运行中的 Worker 被误判为陈旧。回归位于 `backend/heartbeat_wbtest.mbt`。
- 外部告警 Webhook 通道：配置 `MB_ALERT_WEBHOOK_URL` 与 `MB_ALERT_WEBHOOK_TOKEN` 后，Worker 每 30 秒复用同一份指标快照与阈值评估，将 firing 告警通过既有出站 DNS 校验与地址钉扎的 HTTPS 传输推送至企业告警通道（test 模式允许显式端口回环 HTTP 夹具）；状态持久化在 `bridge.alert_deliveries`（迁移 `033`），按告警活动期用 `notificationId` 去重，失败按 30/60/120/240/480 秒有界退避重试 5 次，解除后再次触发生成新的通知 ID，`/api/v1/metrics` 返回 `alertDeliveries` 投递计数。地址、Token 或查询串/片段/回环/链路本地/元数据目标非法时 Worker 启动失败 `ALERT_WEBHOOK_CONFIG_INVALID`；仅配置 Token/`_FILE` 而缺少 URL 时同样失败关闭，配置状态返回 `URL_REQUIRED`。回归位于 `backend/alert_dispatch_wbtest.mbt`。
- 告警投递历史趋势：Worker 在每次 Webhook 投递结束（按结果区分 notified/failed/exhausted，仅在 `alert_finish_delivery` 命中当前尝试时记录）、告警解除与人工重新通知时向 `bridge.alert_delivery_history`（迁移 `043`，仅保存告警码、通知编号、事件、尝试次数与错误码，不保存地址、令牌或载荷正文）追加一行，Worker 每小时有界清理 30 天之前的记录；`GET /api/v1/alerts/deliveries` 在原有明细与汇总之外返回 `history`（24 个 UTC 整点小时桶 `buckets`、`totals` 与按 `(at,id)` 降序游标分页的 `recent`，默认每页 50 条、`limit` 1–200，响应带 `nextCursor`/`hasMore`/`recentLimit`，行带 `cursor`），并支持可选查询参数 `code`（大写告警码）、`event`（notified/failed/exhausted/resolved/requeued）、`before`（上一页游标）与 `limit`；筛选与分页仅影响 `recent`，趋势与 `totals` 仍按 24 小时窗口及筛选条件计算；参数非法、重复或未知时以 422 `ALERT_QUERY_INVALID` 失败关闭，响应 `filters` 回显实际筛选，`alert.delivery.view` 审计同步记录筛选与分页参数；另提供 `GET /api/v1/alerts/deliveries/export` 服务端按筛选分批导出全部历史事件 CSV（接受 `code`/`event` 与可选 `before`/`limit`，每批上限 5000 条并返回 `csv`/`rowCount`/`maxRows`/`limit`/`nextCursor`/`hasMore`/`truncated`/`retentionDays`/`filters`，UTF-8 BOM、RFC 4180 转义与表格公式注入中和；`hasMore` 为 true 时以 `nextCursor` 作为下一批 `before` 继续导出），记录 `alert.delivery.export` 审计（含筛选、游标、条数与是否继续）。回归覆盖事件分类、过滤/分页与导出参数解析、CSV 转义与导出游标续导防御性、分桶汇总防御性（`backend/alert_dispatch_wbtest.mbt`、`backend/alert_ops_wbtest.mbt`）、窗口外事件不进入趋势、游标分页不重不漏、筛选组合与非法参数拒绝、重新通知写入历史、导出分批续导与拼接不重不漏（`apps/console/verify.mjs`）以及趋势、筛选控件、分页加载、最近事件渲染、筛选与页数写入 URL 并在刷新后恢复、已加载分页 CSV 导出、服务端全量筛选 CSV 分批续导与合并（`apps/console/browser.mjs`）。
- OpenTelemetry OTLP/HTTP JSON 导出：配置 `MB_OTLP_ENDPOINT`（可带 `/v1/traces` 等后缀，自动归一化为基地址）、可选 `MB_OTLP_TOKEN`（至少 24 字符，作为 Bearer 头发送）、`MB_OTLP_SERVICE_NAME`（默认 `moonbridge`）与 `MB_OTLP_INTERVAL_SECONDS`（默认 60，范围 5–3600）后，API 将每个已完成 JSON 请求作为 SERVER span（沿用 W3C `traceparent` 的 trace-id/父 span-id，UUID 路径段归一化为 `{id}`，5xx 标记 ERROR）批量导出至 `<endpoint>/v1/traces`，Worker 按间隔将同一份运行指标快照与告警评估导出为 OTLP gauge（资源状态、死信、outbox 积压、未决数量、陈旧 Worker、队列/未决最老时长、审计归档失败、critical/warning 告警数）至 `<endpoint>/v1/metrics`。两类导出共用出站 DNS 校验与地址钉扎，仅允许 HTTPS（test 模式允许显式端口回环 HTTP 夹具），Token/服务名/间隔非法或仅配置 Token/`_FILE` 而缺少 endpoint 时启动失败 `OTLP_CONFIG_INVALID`；trace 缓冲有界（1024 条、每批 200 条），导出失败的 span 在容量内回队等待下次重试。回归位于 `backend/otel_export_wbtest.mbt`。
- 能力契约变更兼容检查与发布影响评估：`backend/contract_compat.mbt` 在 `POST /api/v1/definitions` 的 `draft`、`validate`、`publish` 动作中，将候选定义与当前已发布版本逐字段比较，返回 `compatibility`（`previousVersion`、`compatible`、`breakingCount` 与逐条 `changes`，含 `path`/`kind`/`reason`/`before`/`after`）。展示名称（`name`）、指标展示名称（`label`）与规划关键词（`keywords`）变更判为兼容（`DISPLAY_FIELD_CHANGED`、`PLANNING_METADATA_CHANGED`）；公式（`kind`/`left`/`right`）、时间字段（`date`）、过滤条件（`period`/`states`）、主键（`key`）、来源（`source`）、主体（`subject`）、副作用（`type`/`risk`）、指标增删与任何未知字段差异均判为破坏性变更（`PRIMARY_KEY_CHANGED`、`TIME_FIELD_CHANGED`、`FILTER_CHANGED`、`SOURCE_CHANGED`、`FORMULA_CHANGED`、`SIDE_EFFECT_CHANGED`、`SUBJECT_CHANGED`、`METRIC_ADDED`、`METRIC_REMOVED`、`UNKNOWN_FIELD_CHANGED`），`states` 比较忽略顺序，变更列表按字段与指标编码确定性排序；指标数组重排不视为变更；首次发布返回 `initial=true`。同一响应附带 `impact`：引用该能力编码的活跃绑定与 Agent 数量（`references`）、仍引用当前已发布版本且发布后将命中 `VERSION_CHANGED` 的在途计划/运行/操作（`inFlight.total`/`byKind`/`byState` 与最多 20 条 `items`），以及待审批操作（`pendingApprovals`，最多 20 条 `items`）；审计事件同步记录版本、兼容性、破坏性变更数、在途与待审批数量。回归位于 `backend/contract_compat_wbtest.mbt`（7 项）。
- 原生 OIDC Authorization Code + PKCE 交互登录编排：`backend/oidc_login.mbt` 提供 `GET /api/v1/auth/oidc/login`、`GET /api/v1/auth/oidc/callback` 与 `POST /api/v1/auth/oidc/logout`。登录开始生成一次性 state、nonce 与 PKCE S256 verifier，state 仅以 SHA-256 落库 `bridge.oidc_login_states`（迁移 `034`）并以 HttpOnly SameSite=Lax Cookie 绑定浏览器，随后重定向至授权端点；回调原子消费 state（单次使用、60–900 秒 TTL），经既有出站 DNS 校验与地址钉扎传输向令牌端点提交 `authorization_code`（保密客户端使用 Basic 认证，或 PKCE 公共客户端），本地验证 RS256 ID Token 的 iss、aud/client、azp、exp/nbf/iat、nonce 与配置的登录声明，要求存在有效 console Binding 后签发不透明 HttpOnly 会话 Cookie（仅哈希存于 `bridge.oidc_sessions`），重定向仅限同源绝对路径；`authenticate` 在无 Bearer/代理主体时接受该会话 Cookie，并在 POST 上强制 Origin 校验。授权/令牌/JWKS/issuer 仅允许 HTTPS 且拒绝回环、链路本地、元数据、userinfo、查询串，全部数值边界与必需项失败关闭（配置不完整或越界使 API 启动失败 `OAUTH_CONFIG_INVALID`，仅配置 `MB_OIDC_LOGIN_CLIENT_SECRET` 变量或 `_FILE` 也按不完整配置失败关闭，而仅保留作用域、回调路径与 TTL 等默认值不会启用登录）；未配置时端点返回 `OAUTH_LOGIN_DISABLED`，原有 oauth2-proxy 与 Bearer 路径不变。默认 Compose 仍由 oauth2-proxy 承担浏览器登录，切换原生入口需在目标环境验收。
- 能力定义离线迁移工具：共享契约规则抽取到 `catalog/`（`validate_definition_spec` 与 `contract_compat`，由后端发布接口与迁移工具共同调用，避免校验和兼容分类漂移）；发布包新增原生工具 `apps/definition-migrate`（Windows `definition-migrate.exe`，容器 `/app/definition-migrate`），不连接数据库或网络：`bundle` 从 `GET /api/v1/definitions` 导出数组提取每个编码当前 `PUBLISHED` 版本并生成严格 `moonbridge.definition-bundle/v1`（拒绝重复/缺失 PUBLISHED、非法编码、非法规格与覆盖已有输出）；`plan` 对照目标环境导出生成确定性迁移计划（`create`/`upgrade`/`skip`/`blocked`、目标最大版本推导的 `nextVersion`、可提交的 `draftRequest` 与 `targetOnly` 提示），规格校验与破坏性变更分类与后端一致，破坏性变更默认阻断并退出 1，仅 `--allow-breaking` 显式接受且保留兼容差异；报告包含源/目标/迁移包 SHA-256 摘要。回归位于 `catalog/catalog_wbtest.mbt`（3 项）与 `apps/definition-migrate/definition_migrate_wbtest.mbt`（5 项）。
- 连接器 SDK 离线契约校验与脚手架：新增共享校验库 `connector/` 与原生离线工具 `apps/connector-sdk`（Windows `connector-sdk.exe`，容器 `/app/connector-sdk`），不连接数据库、网络或模型：`validate <service-import.json> [--mode production|test]` 校验 `moonbridge.service-import/v1` 文档；`scaffold <manifest.json> <service-import.json> [--mode production|test]` 从紧凑清单 `moonbridge.connector-manifest/v1` 生成完整导入文档（默认 `service.authType=none`、描述为空、接口 `scope` 为 `<id>.<action>`、`requestSchema` 为闭合空对象、`roles` 为 `["employee"]` 角色模板、编排为 `<服务名>任务` 空步骤；read 接口必须显式提供 `departmentField`；`semantic` 写入 `responseMapping.semantic` 并复用 `catalog/` 校验；输出已存在时拒绝覆盖且尚未通过校验的文档不落盘），复用 `catalog/` 的接口语义规划校验并镜像后端导入与接口登记规则（服务字段、鉴权类型、`baseUrl` 静态策略、接口 1–100 项与重复 id、方法/路径/动作/scope、`requestSchema` 结构/required 映射/深度上限 12、read 接口 `departmentField`、`accessPolicy`，以及编排步骤引用与 `inputTemplate` 的类型/未知/缺失字段警告），输出确定性 `moonbridge-connector-sdk-report/1`（`verify`、`sourceDigest`、服务/接口/编排摘要、`errors`/`warnings`）；通过退出 0，失败退出 1，报告不包含凭据。默认 `production` 模式要求 HTTPS 且拒绝回环/链路本地/云元数据目标，`--mode test` 仅额外允许带显式端口的回环 HTTP 夹具；最终出站 DNS 解析与地址钉扎仍由后端执行。回归位于 `connector/connector_wbtest.mbt`（8 项，含清单脚手架默认值与失败关闭）、`apps/connector-sdk/connector_sdk_wbtest.mbt`（2 项）与 `backend/document_import_scaffold_wbtest.mbt`（1 项，脚手架文档到后端 `normalize_import_draft` 一致性）。
- 秘密文件注入：原生 API/Worker 统一通过 `env_secret`（`backend/base.mbt`）读取敏感配置，支持 Docker/Kubernetes 的 `<NAME>_FILE` 约定并去除文件末尾 CR/LF；同时设置非空 `<NAME>` 与 `<NAME>_FILE`、文件缺失/不可读/为空/含 NUL 字节/超过 64 KiB 均按对应配置错误失败关闭，环境变量路径保持原语义（不自动裁剪）。覆盖 `MB_PROXY_SECRET`、`MB_INTROSPECT_SECRET`、`MB_OIDC_LOGIN_CLIENT_SECRET`、`MB_ERP_READ_TOKEN`/`MB_ERP_WRITE_TOKEN`/`MB_ERP_LOOKUP_TOKEN`、`MB_EVENTS_TOKEN`、`MB_MODEL_TOKEN`、`MB_MODEL_CONFIG_KEY`、`MB_REMOTE_WORKER_TOKEN`、`MB_ALERT_WEBHOOK_TOKEN`、`MB_OTLP_TOKEN`；文件读取与 64 KiB 上限由 `backend/postgres.c` 的原生辅助函数执行。回归位于 `backend/secret_file_wbtest.mbt`（3 项），部署说明见 `deploy/README.md` 与 `deploy/.env.example`。
- Vault KV v2 秘密引导：`backend/vault.mbt` 在 API `serve()` 与 Worker `worker()` 启动校验前（`MB_VAULT_ADDR` 已配置且 `MB_VAULT_SECRET_PATH` 非空，或未启用 Transit 时；仅启用 Transit 且无 KV 路径时跳过 KV 引导）通过出站 DNS 校验与地址钉扎读取一次 KV v2 秘密对象（仅 HTTPS，测试模式允许显式回环 HTTP 夹具），支持 `MB_VAULT_TOKEN`（含 `MB_VAULT_TOKEN_FILE`）、`MB_VAULT_MOUNT`（默认 `secret`）、`MB_VAULT_SECRET_PATH`、`MB_VAULT_NAMESPACE` 与 `MB_VAULT_TIMEOUT_SECONDS`（1–30）。只有 12 个白名单 `MB_*` 秘密变量（`MB_PROXY_SECRET`、`MB_INTROSPECT_SECRET`、`MB_OIDC_LOGIN_CLIENT_SECRET`、`MB_ERP_READ_TOKEN`/`MB_ERP_WRITE_TOKEN`/`MB_ERP_LOOKUP_TOKEN`、`MB_EVENTS_TOKEN`、`MB_MODEL_TOKEN`、`MB_MODEL_CONFIG_KEY`、`MB_REMOTE_WORKER_TOKEN`、`MB_ALERT_WEBHOOK_TOKEN`、`MB_OTLP_TOKEN`）会被注入，显式环境变量或 `*_FILE` 优先且 `MB_MODE`/`MB_ORIGIN`/`MB_LISTEN` 等运行开关永不可由秘密对象改写；响应严格校验（≤256 KiB、KV v2 `data.data` 结构、metadata `version` 为正整数、白名单值非空字符串、≤64 KiB、去末尾 CR/LF、禁止 NUL），任何配置、传输或结构错误按 `VAULT_CONFIG_INVALID`/`VAULT_UNAVAILABLE`/`VAULT_RESPONSE_INVALID` 失败关闭且不部分应用，加载后仅记录 `vault.secrets.loaded` 的版本与计数（不含密钥值）。未配置 `MB_VAULT_ADDR` 时如残留 Token/`_FILE`、secret path、namespace 或非默认 mount/timeout 也以 `VAULT_CONFIG_INVALID` 失败关闭（模板默认 `secret`/`5` 保持有效），避免秘密引导被静默关闭。回归位于 `backend/vault_wbtest.mbt`（6 项）。
- Vault Transit 凭据加密密钥托管与轮换：`backend/transit.mbt` 在 API `serve()` 与 Worker `worker()` 启动校验前（与 Vault KV 引导共用 `MB_VAULT_ADDR`/`MB_VAULT_TOKEN`/`MB_VAULT_NAMESPACE`/`MB_VAULT_TIMEOUT_SECONDS` 的连接与地址策略）将 Vault Transit 封装的 `MB_MODEL_CONFIG_KEY_WRAPPED`（或 `_FILE`，格式 `vault:vN:<base64>`，支持 `MB_VAULT_TRANSIT_KEY`、`MB_VAULT_TRANSIT_MOUNT` 默认 `transit`）经 `decrypt/<key>` 解出 `MB_MODEL_CONFIG_KEY`（32–128 个可打印 ASCII 字符）；显式 `MB_MODEL_CONFIG_KEY`（环境变量、`*_FILE` 或 KV 引导注入）与封装密钥互斥。请求复用出站 DNS 校验与地址钉扎，仅 HTTPS（test 模式允许回环 HTTP 夹具），响应上限 64 KiB，配置/传输/响应异常按 `KMS_CONFIG_INVALID`/`KMS_UNAVAILABLE`/`KMS_RESPONSE_INVALID` 失败关闭且不部分设置环境变量，成功仅记录 `vault.transit.key.loaded` 的版本号；`api vault-rewrap` 子命令调用 Transit `rewrap/<key>` 输出新密文与版本号（不解密、不输出明文密钥），用于 Transit 密钥版本轮换。并新增 `backend/credential_reencrypt.mbt` 与 `api credential-reencrypt [--dry-run]`：单事务锁定 5 张凭据表、按 100 行分批用 `MB_MODEL_CONFIG_KEY`/`_FILE`/Transit 当前 DEK 解密并以 `MB_MODEL_CONFIG_KEY_NEXT`/`_FILE` 重加密，支持 dry-run、`CREDENTIAL_ROTATION_CONFIG_INVALID`/`CREDENTIAL_REENCRYPT_FAILED` 失败码与完整回滚；回归位于 `backend/credential_reencrypt_wbtest.mbt`（1 项）与 `apps/console/verify.mjs` 隔离数据库验收。
- 任务重试与时间线 API：`GET /api/v1/runs/{id}/timeline`（通用资源时间线 `GET /api/v1/{kind}/{id}/timeline`）在授权校验后返回资源与按 `seq` 排序的不可变事件时间线并记录 `timeline.view` 审计事件；`POST /api/v1/runs/{id}/retry` 沿用命令路由的 `Idempotency-Key`、`If-Match` 版本校验、权限/部门/绑定归属与能力范围复核（`authorized` 再次校验绑定 epoch、部门与已发布定义版本，`create_resource` 执行任务停写开关），仅允许 `FAILED`/`INVALIDATED`/`PARTIAL` 状态且能力类型为 `query`/`registered` 的只读查询任务重试：以原输入创建新的 `QUEUED` 任务并关联 `parent`/`retryOf`、记录 `retry` 事件，原任务保持不变，拒绝重放或修改原资源（空请求体，非法状态/类型返回 `CANNOT_RETRY`/`RETRY_UNSUPPORTED`，非本人绑定 403）。回归位于 `backend/run_recovery_wbtest.mbt`（4 项）。
- 模型调用成本治理：`backend/cost_governance.mbt` 在 `post_model`/`post_model_stream` 请求前校验月度模型预算，成功后解析 OpenAI 兼容响应 `usage`（`prompt_tokens`/`completion_tokens`，兼容 `input_tokens`/`output_tokens`）或按消息与回答字符估算，将 subject、department、provider、model、调用类型、token 与估算成本写入 `bridge.model_usage`（迁移 `035`，仅保存经济学元数据，不保存提示词、回答或密钥）；价格通过 `MB_MODEL_COST_INPUT_MICROS_PER_MILLION`/`MB_MODEL_COST_OUTPUT_MICROS_PER_MILLION` 配置（微美元/百万 token），月度预算通过 `MB_MODEL_MONTHLY_BUDGET_MICROS` 配置（0 不限制），非法值在 API/Worker 启动以 `COST_CONFIG_INVALID` 失败关闭。`/api/v1/metrics` 返回 `modelCost`、`modelMonthly*` 字段并在达到 80% 预算时产生 `MODEL_BUDGET_WARNING`、达到或超过预算时产生 `MODEL_BUDGET_EXCEEDED`（阻断新模型调用并返回 402，调用方按既有降级逻辑回退本地规划或静态草稿），外部告警 Webhook 与 OTLP 指标复用同一快照并导出 `moonbridge.model.monthly_cost_micros`/`moonbridge.model.monthly_tokens`。回归位于 `backend/cost_governance_wbtest.mbt`（4 项）。
- 审计事件查询与审计中心工作台：原生 `GET /api/v1/audit/events`（需要 console 身份与 `audit` 权限）支持按动作前缀 `action`、操作账号 `actor`、关联资源 `ref` 筛选，使用降序事件序号游标 `before` 与 `limit`（1–200，默认 50）分页；查询串先按 `application/x-www-form-urlencoded` 解码（非法/非 ASCII 百分号转义与 `+` 拒绝），过滤值再限定 ASCII 标识符字符集（`A-Za-z0-9._-`，账号与关联资源额外允许 `@`），未知/重复/非法参数以 `AUDIT_QUERY_INVALID`（422）失败关闭，分页多取一行探测下一页不执行 count 查询；每次读取记录 `audit.view` 审计事件（仅记录过滤条件与返回条数）。Native 控制台新增“审计中心”页签（仅 `audit` 权限可见），提供筛选、翻页、加载/错误/空态与事件详情展示；已加载页（含多页）可导出为带 UTF-8 BOM、RFC 4180 转义与表格公式注入中和的 CSV。另提供 `GET /api/v1/audit/events/export`（console 身份与 `audit` 权限）接受同样的 `action`/`actor`/`ref` 筛选与可选 `before` 游标、`limit`（1–5000，默认 5000），按事件序号降序服务端分批导出全部匹配审计事件 CSV（返回 `csv`/`rowCount`/`maxRows`/`limit`/`nextCursor`/`hasMore`/`truncated`/`filters`，`hasMore` 为 true 时以 `nextCursor` 作为下一批 `before` 继续），并记录 `audit.export` 审计事件（筛选、游标、批次大小、条数、是否继续与是否截断）；控制台“导出全部 CSV”自动循环游标续导并合并为单文件（保留单个 BOM 与表头，重复游标中止）。回归位于 `backend/audit_view_wbtest.mbt`（7 项）与 `apps/console/verify.mjs`、`apps/console/browser.mjs`。导出接口在 `Accept` 显式包含 `text/csv` 时直接分块返回 `text/csv; charset=utf-8` 正文并通过 `X-MB-*` 响应头回显续导元数据，默认请求仍返回 JSON 封装，错误响应保持 JSON；控制台全量导出显示已导出条数与当前批次进度并可取消（取消不生成下载），失败时原位保留错误提示与重试入口，重试沿用本次已应用筛选并从首批重新续导。
- 发件箱死信查询与重放：原生 `GET /api/v1/outbox`（需要 console 身份与 `operate` 权限）支持 `status=dead|pending|delivered`（默认 `dead`）、事件序号降序游标 `before` 与 `limit`（1–200，默认 50），返回队列条目、下一页游标与 pending/dead/delivered 汇总；查询串按 URL 编码解码并拒绝非法/重复/未知参数（`OUTBOX_QUERY_INVALID` 422），每次读取记录 `outbox.view` 审计事件。`POST /api/v1/outbox/{eid}/retry` 在行锁下仅接受未投递且 `dead=true` 的单个死信，将其重置为 `dead=false`、`attempts=0`、`lease=null`、`due=now()` 保留事件本体，记录 `outbox.retry` 审计事件；不存在返回 404，已投递返回 `OUTBOX_ALREADY_DELIVERED`（409），非死信返回 `OUTBOX_NOT_DEAD`（409），不接受清空或删除死信。回归位于 `backend/outbox_ops_wbtest.mbt`（4 项）。
- 出站服务级保护与故障隔离：`backend/outbound_guard.mbt` 对 ERP 连接器（`post`）、通用接口服务（`invoke_registered`）、模型供应商（`post_model`/`post_model_stream`）与远程 Worker（`remote_worker`）按目标类别与规范化源站（`scheme://host:port`）实施并发舱壁、失败熔断与可选每分钟配额（默认进程内，可选跨实例共享配额、熔断与舱壁）：`MB_OUTBOUND_MAX_CONCURRENCY`（默认 16，1–128）、`MB_OUTBOUND_FAILURE_THRESHOLD`（默认 5，1–100）、`MB_OUTBOUND_COOLDOWN_SECONDS`（默认 30，1–3600）、`MB_OUTBOUND_RATE_LIMIT_PER_MINUTE`（默认 0 关闭，0–100000）、`MB_OUTBOUND_SHARED_BULKHEAD`（默认 false，true/false/1/0）与 `MB_OUTBOUND_BULKHEAD_LEASE_SECONDS`（默认 300，30–3600，应大于最长出站调用超时），空值/非整数/越界在 API/Worker 启动以 `OUTBOUND_CONFIG_INVALID` 失败关闭。仅 5xx/超时/传输异常计为可用性失败（4xx 视为上游可达并复位失败计数）；达到阈值后熔断打开并返回 `OUTBOUND_CIRCUIT_OPEN`（503），冷却后仅放行单个半开探测（成功关闭、失败重新计时）；并发饱和返回 `OUTBOUND_BULKHEAD_FULL`（503）且不计入熔断失败；配额超限返回 `OUTBOUND_RATE_LIMITED`（429）。默认舱壁、熔断、本地配额与统计按进程本地有界保存（上限 1024 键，溢出键共享）；配置 `MB_OUTBOUND_SHARED_RATE_LIMIT`（默认 false，接受 true/false/1/0，非法值以 `OUTBOUND_CONFIG_INVALID` 失败关闭）且 `MB_OUTBOUND_RATE_LIMIT_PER_MINUTE` > 0 时，每分钟配额通过 PostgreSQL 表 `bridge.outbound_rate_windows`（迁移 `036`）以单语句原子 upsert 跨 API/Worker 实例共享，窗口按数据库 UTC 分钟对齐、计数封顶为 `limit+1`，存储不可用或畸形结果按 `OUTBOUND_GUARD_UNAVAILABLE`（503）失败关闭且不占用舱壁、不计入熔断，Worker 每分钟清理 10 分钟前的窗口；配置 `MB_OUTBOUND_SHARED_CIRCUIT`（默认 false，接受 true/false/1/0，非法值以 `OUTBOUND_CONFIG_INVALID` 失败关闭）时，熔断状态与单个半开探测租约通过 `bridge.outbound_circuits`（迁移 `037`）跨 API/Worker 实例共享，条件 upsert 原子判定允许/打开/半开探测，探测租约等于冷却时长且实例崩溃后可被回收，本地舱壁或配额拒绝未实际发出的探测时释放租约，存储不可用按 `OUTBOUND_GUARD_UNAVAILABLE`（503）失败关闭且不占用舱壁，回写失败计入 `sharedWriteFailures`，Worker 清理 24 小时未更新的行；配置 `MB_OUTBOUND_SHARED_BULKHEAD`（默认 false，接受 true/false/1/0，非法值以 `OUTBOUND_CONFIG_INVALID` 失败关闭）时，并发舱壁槽位以唯一租约行保存于 `bridge.outbound_bulkhead_slots`（迁移 `038`），获取槽位在事务内按目标键持咨询锁回收过期租约、计数并插入槽位，超过 `MB_OUTBOUND_MAX_CONCURRENCY` 返回 `OUTBOUND_BULKHEAD_FULL`，租约默认 300 秒由 `MB_OUTBOUND_BULKHEAD_LEASE_SECONDS` 配置且实例崩溃后可被回收，后续配额拒绝会释放已占用槽位，存储不可用按 `OUTBOUND_GUARD_UNAVAILABLE`（503）失败关闭，槽位释放失败计入 `sharedWriteFailures`，Worker 清理过期租约；`/api/v1/metrics` 新增 `outboundGuard` 配置（含 `sharedRateLimit`、`sharedCircuit`、`sharedBulkhead`、`bulkheadLeaseMs`）、汇总、拒绝计数（含 `rejected.sharedUnavailable`）、`sharedWriteFailures` 与最多 50 条目标状态；回归 10 项位于 `backend/outbound_guard_wbtest.mbt`（新增共享配额、跨实例熔断协调/探测租约回收、跨实例共享舱壁/过期租约回收/失败关闭断言）。
- 可配置语义规划元数据与配置驱动规划：能力定义规格新增可选 `keywords`（能力主题关键词）及指标可选 `label`（展示名称）与 `keywords`（指标同义词），由共享校验器 `catalog/validate.mbt` 统一约束（`keywords` 为 1–16 个去空白、无控制字符、不重复且不超过 32 字符的字符串，`label` 为去空白非空且不超过 64 字符的文本；非法分别以 `INVALID_KEYWORDS`/`INVALID_LABEL` 失败关闭，发布接口与离线 `definition-migrate` 共用同一规则）。契约兼容性将 `name` 与指标 `label` 归为 `DISPLAY_FIELD_CHANGED`、`keywords` 归为 `PLANNING_METADATA_CHANGED`，均判为兼容；公式、时间、过滤、主键、来源、主体、副作用、指标增删与任何未知字段仍判为破坏性。原生助手确定性规划器（`backend/assistant.mbt`）优先按配置的 `keywords` 评分选择能力、按指标 `keywords`/`label` 选择指标；未配置元数据的既有定义完全保留原有演示关键词回退，`/api/v1/assistant/suggest` 的规则回退使用同一匹配函数；规划器专用提示仅通过 `catalog(a, planner=true)` 注入，`GET /api/v1/capabilities` 与 `/api/v1/me` 的公开响应字段不变。指标聚合结果仅在配置了 `label` 时附带该字段，助手回答优先使用配置标签。回归：`catalog/catalog_wbtest.mbt` 4 项（新增 1 项覆盖兼容分类与关键字/标签校验边界）与 `backend/domain_wbtest.mbt` 4 项（配置驱动新领域能力/指标选择、既有定义回退、语义匹配与评分、标签作答与聚合）。
- 多实体关系推导与跨系统查询 DAG 自动生成：通用接口可在 `response_mapping.semantic` 中声明 `entity`（必填）、`operation`、`keywords`、`root`、`targetField`、`resultPath`（默认 `items`，根对象可显式设为空）、`metrics`（最多 12 个，`code`/`label`/`keywords`/`unit`/`kind`）与 `relations`（最多 16 条 `{from:"childEntity.field",to:"parentEntity.field",inputField?}`，`inputField` 默认取 from 字段名），保存接口与文档导入共用 `catalog/query_dag.mbt` 校验并以 `SEMANTIC_INVALID_*`/`SEMANTIC_UNKNOWN_*` 失败关闭。共享确定性规划器 `plan_query_dag` 按关键词/标签匹配指标（含汇总类问题回退），显式 `root` 或非子实体推断根，按父→子关系 BFS 推导到每个指标能力的路径，生成拓扑有序步骤、并行分组、静态目标/月份输入和绑定模板 `{{steps.<interfaceId>.output.<path>}}`（数组以 `items[*].field` 展平并按首次出现去重）；对缺失关系、根歧义、必填输入未解析、多行父结果绑定标量、写接口与关系环分别返回 `MISSING_RELATION`/`AMBIGUOUS_ENTITY`/`UNRESOLVED_INPUT`/`CARDINALITY_UNSUPPORTED`/`WRITE_NOT_SUPPORTED`/`PLANNER_CONFIG_INVALID`，目标、月份或指标不足返回 `NEEDS_INPUT`，每次结果都附带确定性 `explanation` 编码与中文 `summary`。原生编排 `POST /api/v1/orchestrations` 在存在语义接口时优先采用该 DAG 规划器（无配置时保持模型与关键词回退），步骤可携带 `dependsOn` 与 `bindings`；发布校验拒绝未知字段、重复接口、循环或引用非前置步骤的绑定、缺失 Schema 字段与未覆盖必填输入；步骤依赖与绑定存入 `orchestration_steps.checkpoint`，Worker 按依赖顺序执行并在调用前从 `shared_state` 解析绑定（失败返回 `DEPENDENCY_FAILED`/`UNRESOLVED_PARAMETER`/`BINDING_CONFLICT`）再按请求 Schema 校验合并后的输入。新增 `catalog/query_dag_wbtest.mbt` 5 项（配置驱动“供应商—采购单—入库单”与第二领域 DAG、缺失关系/月份/目标/根歧义解释、静态校验、绑定解析）与 `backend/query_dag_wbtest.mbt` 4 项（接口语义到编排步骤、无元数据回退与缺 Agent 失败关闭、运行时绑定解析、步骤契约校验）。
- 跨系统写入预检 DAG 自动生成：写接口（`action:"write"`）可在 `response_mapping.semantic` 中声明写入意图关键词、目标输入字段、关系绑定与可选 `valueFields`（最多 8 项 `{field, keywords, maxLength?}`，`field` 唯一、`keywords` 为 1–8 个非空去重且单个 ≤32 字符的 planner 文本、`maxLength` 为 1–500 整数，非法分别以 `SEMANTIC_INVALID_VALUE_FIELDS`/`SEMANTIC_UNKNOWN_VALUE_FIELD`/`SEMANTIC_INVALID_VALUE_KEYWORDS`/`SEMANTIC_INVALID_VALUE_LENGTH` 失败关闭）。共享确定性规划器 `plan_write_preview_dag` 按写入关键词匹配唯一写接口（未匹配返回 `NO_WRITE_INTENT`，多个匹配返回 `AMBIGUOUS_WRITE`），复用只读查询推导前置读取步骤与父→子关系绑定，从目标解析目标字段并从 `valueFields` 关键词后截取到句末标点的文本作为写输入（缺失/超长/含控制字符返回 `NEEDS_INPUT`/`VALUE_REQUIRED`），生成拓扑有序步骤并保证写入步骤为终端 `previewOnly:true`（拒绝写指标、读步骤依赖写步骤与值字段冲突，分别返回 `WRITE_METRICS`/`WRITE_DEPENDENCY`/`VALUE_FIELD_CONFLICT`）；`plan_query_dag` 仍对写接口返回 `WRITE_NOT_SUPPORTED` 以保持只读语义。原生编排 `POST /api/v1/orchestrations` 优先尝试写入预检规划，命中后仍沿用既有授权、Agent 范围与步骤契约校验；Worker 遇写接口创建独立 `operations` 草稿（`PREVIEWED`，返回 `state=PREVIEW_REQUIRED`、`executed=false`、`operationId` 与解析后的输入），绝不直接执行写入；写接口结果同样可通过 `POST /api/v1/integration/invoke` 与 `POST /api/v1/operations`（通用写接口能力）生成独立草稿。草稿必须由发起人送审、独立审批人批准、发起人提交，Worker 仅在 `COMMITTING` 状态执行一次外部写请求（`Idempotency-Key` 为服务端命令号）：明确 2xx 记 `SUCCEEDED`，明确 4xx（408/425 除外）记 `NOT_EXECUTED`，其余响应/超时/传输异常保持 `UNKNOWN` 且绝不重放，需人工提交外部凭据并独立复核；同部门同目标存在 `QUEUED`/`COMMITTING`/`UNKNOWN`/`MANUAL_REQUIRED` 通用写操作时以 `TARGET_BUSY` 阻止新预检与提交，接口/服务快照变化返回 `INTERFACE_CHANGED` 并使操作失效。通用 HTTP 接口不提供自动前值或查证，不声称跨系统恰好一次。新增 `catalog/query_dag_wbtest.mbt` 3 项与 `backend/query_dag_wbtest.mbt` 1 项回归（预检计划与值提取、缺失值/歧义/写边界失败关闭、语义校验边界、编排步骤映射与绑定解析）；目标提取、接口快照漂移拒绝与写响应分类 3 项回归位于 `backend/integration_write_wbtest.mbt`。
- 原生审计事件哈希链与在线完整性校验：`backend/audit_chain.mbt` 为 `bridge.events` 提供可检测封链后修改/删除的 SHA-256 链，新增迁移 `039` 创建 `bridge.audit_chain_state` 与 `bridge.audit_chain_entries`（`event_eid` 外键引用事件行）。Worker 每秒以短事务锁定状态行、按序号取最多 500 条未封链事件（规范化字段含固定 UTC 时间格式与 JCS 事件 JSON），写入连续 `chain_seq`、`prev_hash` 与 `entry_hash` 并推进链头，多实例不会重复分配链序号；`GET /api/v1/audit/integrity`（console + `audit` 权限）分批重放整条链并与当前事件行及链头状态比较，返回 `moonbridge-audit-chain-report/1`（`verify`、`entries`、`checked`、`events`、`unsealed`、`lastHash`、`error`、`failedChainSeq`、`complete`），每次校验记录 `audit.chain.verify` 事件。回归 3 项位于 `backend/audit_chain_wbtest.mbt`（规范化哈希字段敏感性、跨批确定性续链、篡改/删除/断链/序号缺口检测），集成封链与在线篡改检测纳入 `apps/console/verify.mjs`。
- 事务型 outbox 事件投递配置失败关闭：`backend/events_outbox.mbt` 在 Worker 启动时解析并校验 `MB_EVENTS_URL` 与 `MB_EVENTS_TOKEN`（支持 `MB_EVENTS_TOKEN_FILE` 秘密文件，沿用 `env_secret` 的互斥与末尾换行去除规则）：URL 须通过 `connector_url_valid`（HTTPS，拒绝 userinfo、查询串/片段、回环、链路本地与云元数据地址；test 模式允许显式端口的回环 HTTP 夹具），令牌须为 24–512 个无空白可打印 ASCII；只配令牌不配 URL、同时设置变量与 `_FILE`、任一值非法均以 `EVENTS_CONFIG_INVALID` 失败关闭，投递循环改用启动时校验并去空白的端点与令牌，两者都留空仍表示关闭（事件保留在 `bridge.outbox`）。此前的实现只在每次投递时校验，生产环境误配 `http://` 或畸形地址不会阻止启动，outbox 事件会静默耗尽重试预算并转为死信。回归位于 `backend/events_outbox_wbtest.mbt`（1 项）。
- 远程扫描 Worker 启动期配置校验与 Compose 秘密文件透传：`backend/remote_scan.mbt` 新增 `remote_worker_endpoint_config()`，API `serve()` 与 Worker `worker()` 在启动阶段解析并校验 `MB_REMOTE_WORKER_URL` 与 `MB_REMOTE_WORKER_TOKEN`（支持 `MB_REMOTE_WORKER_TOKEN_FILE` 并沿用 `env_secret` 的互斥与末尾换行去除规则）：URL 复用 `remote_worker_url_valid`（HTTPS 拒绝回环、链路本地、云元数据等，或内部 `http://remote-worker:3211` 与显式端口回环地址；新增拒绝 userinfo、查询串与片段），令牌须为 32–512 个无空白可打印 ASCII；只配 URL 不配令牌、变量与 `_FILE` 同时设置、URL 或令牌非法均以 `REMOTE_WORKER_CONFIGURATION` 失败关闭，URL 与令牌都未配置仍保持关闭（调用远程扫描时返回同一错误），仅配置令牌时保留原有 `http://127.0.0.1:3211` 回环默认，远程请求路径复用启动期同一校验函数与去空白 URL。`deploy/compose.yaml` 为 API/Worker 显式透传全部 12 个秘密变量及 `MB_VAULT_TOKEN`、`MB_MODEL_CONFIG_KEY_WRAPPED` 的 `_FILE` 伴生变量（`MB_REMOTE_WORKER_URL` 默认内部服务地址并可由环境覆盖），`deploy/.env.example` 列出对应 `_FILE` 键，`scripts/check-source.mjs` 解析 Compose YAML 校验每个服务中已配置的秘密变量都有伴生 `_FILE` 透传且 `.env.example` 完整记录，避免文件注入在各服务漏项；`remote-worker` Node 容器仍直接接收 `MB_REMOTE_WORKER_TOKEN`。回归位于 `backend/remote_worker_config_wbtest.mbt`（2 项，覆盖默认关闭、URL 去空白与默认回环、Compose 内部 http 地址、非法 URL/令牌、只配 URL、变量与 `_FILE` 冲突与令牌文件读取）。
- Worker 周期维护独立调度与单连接事务串行化约束：`backend/worker_schedule.mbt` 提供 `maintenance_due()` 与维护周期常量，Worker 的审计链封链、出站共享状态清理、心跳过期清理、告警历史清理与逾期通知迁移至独立后台调度协程（每 250ms 检查到期任务，封链约每秒一次），不再位于任务主循环中，长任务（远程扫描最长 300 秒、编排/规划最长 60 秒）执行期间仍持续封链与清理，避免 `AUDIT_CHAIN_LAG` 误报与过期数据延迟清理；`backend/base.mbt` 的 `transaction()` 增加 `transaction_enter()`/`transaction_leave()` 嵌套守卫并用 `defer` 保证异常路径释放，`backend/postgres.c` 同步校验 `BEGIN`/`COMMIT`/`ROLLBACK` 状态（嵌套事务或非活动事务提交返回 `TRANSACTION_NESTED`/`TRANSACTION_INACTIVE`，不再静默加入外层事务），并在源码注释中固化“单连接事务闭包内不得 async 挂起”的约束；API `serve()` 启动阶段补充校验 `MB_ALERT_*` 阈值、`MB_WORKER_HEARTBEAT_TTL_SECONDS` 与已配置的 `MB_OIDC_JWKS_URL` 配置，畸形值不再等到 `/api/v1/metrics` 或 MCP 请求时才失败。回归位于 `backend/worker_schedule_wbtest.mbt` 与 `backend/transaction_guard_wbtest.mbt`（3 项）。
- 启动期凭据与 MCP 内省配置失败关闭：`backend/transit.mbt` 的 `credential_key_load()` 与 `backend/model_config.mbt` 的 `model_config_key()` 对显式 `MB_MODEL_CONFIG_KEY`/`_FILE` 执行 32–128 个可打印 ASCII、无空白/控制字符与非 ASCII 字符校验，变量与 `_FILE` 互斥；生产模式缺失密钥或任意模式配置非法均以 `MODEL_CONFIG_KEY_REQUIRED` 失败关闭，Transit 封装密钥仍按 `KMS_CONFIG_INVALID`/`KMS_UNAVAILABLE`/`KMS_RESPONSE_INVALID` 处理，避免弱密钥或空密钥加密数据库凭据。`backend/oauth.mbt` 新增 `oauth_introspection_config()` 并在 API 启动时校验：未配置时保持禁用；一旦配置了 `MB_INTROSPECT_URL`、`MB_INTROSPECT_ID` 或 `MB_INTROSPECT_SECRET`/`_FILE` 任一变量，则要求 `MB_ISSUER` 为 HTTPS、内省 URL 通过出站地址策略（拒绝 userinfo/查询串/片段/回环/链路本地/元数据与保留地址）、客户端 ID 非空且无控制字符、密钥至少 16 字符且无控制字符，变量与 `_FILE` 互斥，部分或非法配置以 `OAUTH_CONFIG_INVALID` 失败关闭；运行时未配置或内省传输失败仍返回 `OAUTH_UNAVAILABLE` 并保留 `server.mbt` 的 MCP 错误语义。回归位于 `backend/transit_wbtest.mbt`（新增“explicit credential key is validated at startup”）与 `backend/oauth_wbtest.mbt`（新增“oauth introspection configuration fails closed at startup”）；`apps/console/verify.mjs` 的生产 MCP 故障夹具改为静态合法但不可解析的 IdP 域名，继续断言运行时 `OAUTH_UNAVAILABLE` 503。
- 环境变量模型回退启动期失败关闭：`backend/model_config.mbt` 新增 `model_env_flag()` 与 `model_env_validate()` 并在 API `serve()` 与 Worker `worker()` 启动时调用。`MB_MODEL_ENABLED` 仅接受未设置/`false`/`true`（允许首尾空白），其他拼写以 `MODEL_CONFIGURATION` 失败关闭；启用时 `MB_MODEL_URL` 须通过与运行时一致的地址策略（远程 OpenAI 兼容端点仅公网 HTTPS，回环 HTTP 仅作为 Ollama）、`MB_MODEL_NAME` 须去空白非空且不超过 190 字符并不得含控制字符，远程端点还需 24–4096 个无空白可打印 ASCII 令牌（回环 Ollama 可省略令牌，但非空令牌仍需合法）；`/api/v1/me` 无论开关都会读取 `MB_MODEL_TOKEN`，因此 `MB_MODEL_TOKEN` 与 `_FILE` 互斥冲突、不可读秘密文件即使模型关闭也在启动时失败，避免此后每个会话请求都返回 `MODEL_CONFIGURATION`。环境模型视图与运行时配置同步使用同一开关解析，回归 1 项位于 `backend/model_env_wbtest.mbt`。
- 写入契约与请求日志开关启动期失败关闭：`backend/config_flags.mbt` 新增 `write_contract()`/`write_contract_verified()` 与 `http_log_enabled()`。`MB_WRITE_CONTRACT` 仅接受 `manual`/`verified`（未设置或空白按 `manual`，允许首尾空白），其他拼写（笔误、大小写错误、`true`/`1` 等）使 API 与 Worker 启动以 `WRITE_CONTRACT_INVALID` 失败关闭，业务预检、提交校验、控制台 `writes` 展示与 Worker 独立写凭证校验统一改用同一解析函数，避免已处于 verified 的部署被静默降级为人工处理；`MB_HTTP_LOG` 仅接受 `true`/`false`（未设置或空白按 false），其他值使 API 启动以 `HTTP_LOG_INVALID` 失败关闭，且 API 启动时一次性解析并在请求处理中复用，不再逐请求读取环境变量。回归 2 项位于 `backend/config_flags_wbtest.mbt`。
- 启动期浏览器源、MCP 签发者与本地演示配置校验：`backend/startup_config.mbt` 在 API 启动时校验 `MB_ORIGIN` 必须为精确的 HTTPS 源（拒绝路径、末尾斜线、查询串、片段、userinfo 与回环/链路本地/元数据主机，test 模式仅额外允许显式端口回环 HTTP 夹具；非法值以 `ORIGIN_CONFIGURATION_INVALID` 失败关闭）；配置后的 `MB_ISSUER` 须为安全 HTTPS URL（拒绝凭据、查询串、片段、回环/链路本地/元数据主机，`ISSUER_CONFIGURATION_INVALID`），未配置时保持原有 MCP 不可用语义；`MB_LOCAL_DEMO` 仅接受空/`0`/`1`，且仅可在 test 模式、回环 `PGHOST` 与 `moonbridge_local` 数据库下启用，启用时要求 `MB_LOCAL_ADMIN`/`MB_LOCAL_SALES`/`MB_LOCAL_FINANCE` 为互不相同的 32–512 字符可打印 ASCII 令牌、`MB_LOCAL_PASSWORD` 为 8–128 字符可打印 ASCII 且 `MB_ORIGIN` 非空（否则以 `LOCAL_DEMO_CONFIGURATION` 失败关闭），生产模式禁止启用演示标志；`MB_BUILD_VERSION` 与 `MB_WORKER_ID` 未配置或空白时分别回落 `1.0.0` 与自动生成实例标识，配置值须为 1–64 个无空白可打印 ASCII 字符（允许首尾空白并规范化），否则以 `BUILD_VERSION_INVALID` / `WORKER_ID_INVALID` 失败关闭，避免异常元数据进入健康响应、心跳主键、指标快照或 OTLP 属性；`MB_OIDC_ISSUER` 覆盖值无论 MCP 与交互登录是否启用都按同一共享 HTTPS 地址策略（拒绝 userinfo、查询串、片段与回环/链路本地/元数据主机）和 512 字符上限校验（`ISSUER_CONFIGURATION_INVALID`），MCP JWT 校验、原生交互登录与资源元数据共用该判定，避免绕过共享策略。回归 5 项位于 `backend/startup_config_wbtest.mbt`。
- 剩余 OIDC 调优与 Vault Transit 悬挂配置启动期失败关闭：`backend/oidc.mbt` 抽出共享调优解析 `oidc_tuning_config()` 并在 API `serve()` 启动时无条件校验 `MB_OIDC_AUDIENCE`（无控制字符且 ≤512）、`MB_OIDC_SCOPE`（空白规范化后非空、≤128 且无控制字符）、`MB_OIDC_CLIENT_CLAIM`/`MB_OIDC_SUBJECT_CLAIM` 声明名，以及 `MB_OIDC_CACHE_SECONDS`（30–3600）与 `MB_OIDC_STALE_IF_ERROR_SECONDS`（不小于缓存且 ≤86400），即使未配置 `MB_OIDC_JWKS_URL` 也以 `OAUTH_CONFIG_INVALID` 失败关闭，避免畸形调优被静默忽略到启用本地 JWT 验证后才暴露；`backend/transit.mbt` 新增 `transit_stray_config()`，未配置 `MB_VAULT_TRANSIT_KEY` 但保留非默认 `MB_VAULT_TRANSIT_MOUNT` 时 API/Worker 启动以 `KMS_CONFIG_INVALID` 失败关闭（模板默认 `transit` 保持有效）。回归 2 项位于 `backend/oidc_wbtest.mbt` 与 `backend/transit_wbtest.mbt`。
- ERP 连接器与代理共享秘密启动期失败关闭：`backend/startup_config.mbt` 新增 `erp_worker_config_validate()` 与 `proxy_secret_validate()`。Worker 在所有模式下校验自己的 `MB_ERP_URL`（生产仅 HTTPS、test 仅回环 HTTP 夹具，非法时 `ERP_HTTPS_REQUIRED`），非本地演示模式要求 `MB_ERP_ID` 与合法读令牌（`ERP_NOT_CONFIGURED`），`verified` 写契约要求三个令牌均 ≥24 字符且互不相同（`SEPARATE_WRITE_KEYS_REQUIRED`），`manual` 模式下已配置的写/查证令牌或冲突/不可读秘密来源同样在启动时以 `ERP_CONFIGURATION_INVALID` 失败关闭，避免切换写契约或首次提交时才暴露；API 对生产模式缺少/过短或任意模式已配置但冲突/不可读/过短的 `MB_PROXY_SECRET` 以 `PROXY_CONFIGURATION_REQUIRED` 失败关闭，不再等到代理请求才返回 `INVALID_PROXY`。回归 2 项位于 `backend/erp_config_wbtest.mbt` 与 `backend/startup_config_wbtest.mbt`。
- 监听地址与远程扫描 Worker 启动期配置校验：`backend/startup_config.mbt` 新增 `listen_config_validate()` 并在 API `serve()` 启动时调用，要求 `MB_LISTEN`（未配置默认 `127.0.0.1:8321`）为规范化的 IP:端口字面量（`Addr::parse` 成功且规范化结果与配置完全一致，拒绝主机名、空白/控制字符、前导零、未加方括号的 IPv6、端口 0 与越界端口，非法值以 `LISTEN_CONFIGURATION_INVALID` 失败关闭；test 模式仍只允许 `127.0.0.1:<port>`，否则 `TEST_LOOPBACK_ONLY`），本地演示 Host 校验复用同一已校验监听地址，避免默认值或非规范写法与实际绑定地址不一致。`apps/remote-worker/index.mjs` 新增并导出 `remoteWorkerStartConfig()`，启动前校验 `MB_REMOTE_WORKER_PORT`（未设置或为空为 3211，否则须为 1–65535 的十进制整数）与 `MB_REMOTE_WORKER_TOKEN`（32–512 个无空白可打印 ASCII 字符），非法配置在监听前以非零状态退出，`createRemoteWorker()` 复用同一令牌校验。回归 1 项位于 `backend/startup_config_wbtest.mbt`，远程 Worker 配置断言位于 `apps/console/qa-regression.mjs`。
- T100 只读适配器启动期配置校验：`examples/t100-adapter/index.mjs` 新增并导出 `t100AdapterStartConfig()` 与 `createT100AdapterServer()`，启动前校验 `T100_ADAPTER_PORT`（未设置或为空为 3212，否则须为 1–65535 的十进制整数）、`T100_ALLOW_DEMO`（仅接受空、`0`、`1`）、`T100_ADAPTER_TOKEN`（非演示模式必填，任意模式已配置值须为 32–512 个无空白可打印 ASCII 字符，不再回退内置演示令牌）与 `T100_PUBLIC_URL`（默认 `http://127.0.0.1:<port>`；须为 http(s) URL，拒绝凭据、查询串、片段、空白/控制字符、云元数据主机与非回环 HTTP，演示模式下仅允许回环地址），非法配置在监听前输出明确错误并以非零状态退出；模块仅在作为主脚本运行时启动监听，便于导入校验。回归断言位于 `apps/console/qa-regression.mjs`。
- 报表中心数据集保留期启动期失败关闭：`backend/report_run.mbt` 统一解析 `MB_REPORT_DATASET_TTL_SECONDS`（60–86400，默认 3600），非法或越界值在 API 与 Worker 启动时以 `REPORT_DATASET_TTL_INVALID` 失败关闭，并在报表完成写入数据集时再次校验，不再静默回退默认窗口；`deploy/.env.example` 与 Compose 透传同一配置。回归 1 项位于 `backend/report_wbtest.mbt`。
- 报表异常任务按接收人隔离基线：多接收人定时异常任务不再共享 `report_schedules.last_state`，迁移版本 049（原文件 `049_report_schedule_states.sql`，现位于 `migrations/baseline_bundle.sql`）按 `(schedule_id,binding)` 保存各接收人自己的上次指标值，`report_schedule_after_run` 使用当前运行绑定读取与更新基线，定时任务`lastState` 列表仅返回当前查看者自己绑定的基线；仅任务类型、冻结模板/`spec` 或异常规则（指标/比较器/阈值/级别）变化时清空基线重新观察，仅修改名称、接收人、周期/时间或启用状态等元数据时保留既有基线，避免正常运维操作导致环比/阈值告警漏报。回归 2 项位于 `backend/report_wbtest.mbt`（比较器语义与基线重置条件）与 `apps/console/report-smoke.mjs`（多接收人基线隔离及改名保留/规则变更清空断言）。
- 报表定时任务模板状态门禁：`report_scheduler_tick` 在触发前校验绑定模板当前状态，停用、归档、待审核或缺失模板时记录 `report.schedule.skipped` 事件并跳过全部接收人，不再生成新运行；`report_queue_run` 在统一运行创建入口再次校验 `ACTIVE` 模板，防止并发状态变更或其他调用路径绕过。`REPORT_TEMPLATE_INACTIVE` 映射为明确中文提示。回归 1 项位于 `backend/report_wbtest.mbt`。
- 报表定时任务模板快照一致性与历史数据集字段权限复核：迁移版本 050（原文件 `050_report_schedule_template_snapshot.sql`，现位于 `migrations/baseline_bundle.sql`）为 `report_schedules` 增加保存时的 `template_version` 与 `template_name` 快照，`report_scheduler_tick` 使用保存快照生成运行元数据（历史行版本为 0 时仍回退当前 `ACTIVE` 模板元数据），不再把旧 `spec` 快照与模板更新后的版本号拼在一起；模板仍须为 `ACTIVE` 才触发，保存/更新任务时仍记录当前模板版本。历史数据集在详情预览、分页、钻取下钻、导出创建与导出下载时按当前解析上下文重新过滤：只保留当前 `allowedFields` 与已选指标/维度键，移除已撤权字段（无上下文时失败关闭），迁移 `050` 同时为 `report_exports` 保存导出列清单，下载时校验导出列仍全部授权，旧导出无列清单时回退校验源数据集不包含未授权列。回归 2 项位于 `backend/report_wbtest.mbt`（定时任务模板元数据快照/回退、数据集字段过滤与撤权拒绝）。
- 报表模板生命周期与保存报表快照一致性：模板发布接口按显式状态机执行 `submit`/`publish`/`disable`/`enable`/`archive` 转换，`ARCHIVED` 为终态不可重新启用、发布、停用或再次归档，`PENDING_REVIEW` 不可直接启用绕过审核，非法转换统一返回 `409 REPORT_TEMPLATE_STATE_CONFLICT`；迁移版本 051（原文件 `051_report_template_name_snapshot.sql`，现位于 `migrations/baseline_bundle.sql`）为 `bridge.reports` 增加保存时的 `template_name` 快照，保存报表创建/更新时记录当前模板名称，刷新时复用保存时的模板版本与名称（历史行缺失字段回退当前 `ACTIVE` 模板元数据），不再把旧 `spec` 快照与模板改名后的新名称配对；`report_notification_read` 的存在性校验补齐部门条件，与更新条件保持一致，跨部门通知返回 404。回归 2 项位于 `backend/report_wbtest.mbt`。
- 报表模板使用权限在定时任务与执行期强制复核：`report_scheduler_tick` 在按接收人触发前调用 `report_schedule_template_recipient_skip_reason`，仅拥有者/显式授权用户/同部门部门模板或管理员可通过，无模板 `USE` 权限的接收人记录 `report.schedule.skipped`（`TEMPLATE_FORBIDDEN`）且不创建运行与通知；`report_queue_run` 统一改用 `report_template_require_usable` 同时校验 `ACTIVE` 状态与 `USE` 权限，`execute_report_run_job` 在执行前再次校验绑定模板状态与权限（模板停用、归档或撤权时以 `PERMISSION_DENIED` 失败关闭），避免创建者有权而接收人无权时通过定时任务或排队竞态生成/分发数据。`REPORT_TEMPLATE_FORBIDDEN` 映射为明确中文提示。回归 1 项位于 `backend/report_wbtest.mbt`（接收人模板门禁语义），`apps/console/report-smoke.mjs` 补充未授权运行拒绝与定时接收人跳过断言。
- 报表保存报表绑定与受限视图字段边界：`backend/report_run.mbt` 新增 `report_saved_report_row`，预览、正式生成与统一运行创建入口对客户端传入的 `reportId` 一律校验存在且属于当前用户与部门，即使同时提供完整 `spec` 也不再跳过，避免将他人保存报表关联到新运行或覆盖其最后运行引用；非所有者/审计查看的运行详情不再返回原始历史数据集 `schema` 字段键。字段解析侧统一通过 `report_add_allowed_field` 为实体归属字段、指标字段/时间字段/表达式、维度与筛选来源字段执行安全标识与敏感字段拒绝，可见数据集键再次防御性过滤敏感字段名。回归 1 项位于 `backend/report_wbtest.mbt`（敏感字段名排除与受限 schema 隐藏），`apps/console/report-smoke.mjs` 补充跨用户/未知 `reportId` 拒绝与受限视图 schema 为空断言。
- 报表保存报表与定时任务的模板绑定一致性：`report_saved_template_binding` 统一约定——引用保存报表的运行、预览、定时任务与再次保存均继承该报表冻结的模板绑定（未传 `templateId` 时），显式传入不同模板时以 `422 REPORT_TEMPLATE_MISMATCH` 拒绝并映射中文提示；`report_queue_run` 对绑定模板的保存报表自动采用其冻结的模板版本/名称快照并强制 `ACTIVE` 与 `USE` 权限，使预览、正式生成与刷新走同一道模板门禁，无法通过省去 `templateId` 绕过；`report_my_save` 编辑保存报表时再校验绑定模板的 `ACTIVE` 状态与 `USE` 权限并重新冻结模板版本/名称，无模板绑定或未传模板时不再接受客户端提供的 `templateVersion`（统一为 0 与空名称），避免旧快照与新 `spec` 错配；`report_schedule_save` 从保存报表创建定时任务时继承其模板绑定并拒绝冲突模板。控制台打开保存报表时同步清空/回填模板选择避免遗留旧选择。回归 2 项位于 `backend/report_wbtest.mbt`（绑定继承/冲突拒绝与保存快照元数据），`apps/console/report-smoke.mjs` 补充运行冲突拒绝、绑定继承快照、编辑重冻结与定时任务绑定断言。
- 报表部门模板审批后的管理权限收敛：`report_template_decision` 在模板审核通过转为 `DEPARTMENT` 归属后，不再把 `created_by` 历史提交人视为可编辑/发布拥有者；个人模板仅本人可管理，部门模板的 `EDIT`/`PUBLISH` 仅授予同部门负责人、管理员或显式授权（`USE`/`COPY` 仍按同部门 `ACTIVE` 规则），避免普通员工在提交模板获批后继续修改、停用、归档、删除共享部门模板或管理其授权。回归 1 项位于 `backend/report_wbtest.mbt`（部门模板管理权限），`apps/console/report-smoke.mjs` 补充审批通过后提交人越权编辑/停用/删除 403 与负责人改名断言。
- 报表数据范围收窄时历史数据集失败关闭：`backend/report_resolver.mbt` 新增 `report_data_scope_covers`，把运行时保存的 `data_scope_snapshot`（`rowPolicy`、`permittedSubjects`、部门与身份）与按当前身份重新解析的 `dataScope` 比较：仅当当前范围仍覆盖快照覆盖的全部行（同部门本人、下级集合超集或更宽的部门范围）时才允许继续访问；下级集合减少、部门或身份变化、策略未知或快照缺失一律视为已收窄。`report_check_run_access` 在解析后执行该校验并以 `403 REPORT_SCOPE_CHANGED` 失败关闭，运行详情（`PERMISSION_DENIED`/`accessRevoked`）、数据集分页、钻取、导出创建、导出下载（数据范围收窄时同样为 `403 REPORT_SCOPE_CHANGED`，其余导出权限或列撤权失败仍为 `REPORT_EXPORT_DENIED`）、对比与 Worker 执行期复用同一道门禁，已生成的敏感行不会被撤权后的身份继续读取，需按当前权限重新生成。`REPORT_SCOPE_CHANGED` 映射为明确中文提示并在控制台错误字典登记。回归 2 项位于 `backend/report_wbtest.mbt`（范围覆盖、失败关闭语义与导出下载错误码契约）。
- 报表模板生命周期完整性与报表交互边界：`report_template_content_locked` 冻结 `PENDING_REVIEW` 与 `ARCHIVED` 模板内容，`report_template_save` 在编辑前返回 `409 REPORT_TEMPLATE_STATE_CONFLICT`，模板动作列表不再向审批中或已归档模板暴露 `EDIT`，审核人看到的提交版本与最终发布版本一致；`report_template_decision` 对 `SYSTEM` 模板的 `EDIT`/`PUBLISH` 强制要求管理员，显式授权不能提权改写系统模板。`report_template_delete` 新增 `report_template_delete_guard`，被保存报表或定时任务引用的模板拒绝删除（`409 REPORT_TEMPLATE_IN_USE`），迁移 `052` 将 `bridge.reports.template_id` 与 `bridge.report_schedules.template_id` 外键改为 `ON DELETE RESTRICT`，避免删除模板后 `ON DELETE SET NULL` 静默清空绑定并绕过 `ACTIVE`/`USE` 模板门禁。报表目录、运行详情、数据集分页、运行对比与模板版本读取统一要求交互式控制台会话（`console_only`），阻止 MCP/Agent 令牌读取历史报表数据集。`REPORT_TEMPLATE_IN_USE` 与控制台错误字典同步映射中文提示，模板列表隐藏审批中/已归档模板的编辑按钮，删除确认文案说明引用约束。回归 3 项位于 `backend/report_wbtest.mbt`（锁定状态与删除引用守卫、系统模板显式授权提权拒绝、报表读取交互式边界），`apps/console/report-smoke.mjs` 补充待审核模板编辑 409、定时任务/保存报表引用模板删除 409 与解除引用后删除断言。
- 报表定时任务按配置周期与业务时区对齐：`backend/report_schedule.mbt` 新增 `report_schedule_next_epoch` 及其公历日期换算辅助函数，保存与启用任务时按 `Asia/Shanghai` 时区的 `hour` 与 `dayOfWeek`（0=周日）/`dayOfMonth`（1–28）计算严格晚于当前时间的下一次触发，而不是在创建时间上加固定间隔；`report_scheduler_tick` 在单个事务内用 `FOR UPDATE SKIP LOCKED` 原子领取到期任务并按同一函数更新 `next_run_at` 与 `last_run_at`，使每日、每周、每月设置的时间字段真正生效，同时保持多 Worker 并发领取互斥与不补跑历史堆积。回归 1 项位于 `backend/report_wbtest.mbt`（跨 UTC 零点的上海本地日边界、每周/每月对齐与公历日期往返）。
- 报表定时任务触发原子性：`backend/report_schedule.mbt` 的 `report_scheduler_tick` 把到期任务领取（`FOR UPDATE SKIP LOCKED`）、`next_run_at`/`last_run_at` 推进以及按接收人创建运行（含拒绝时的终态失败运行）全部放入同一个事务，Worker 崩溃或任一语句失败时整轮回滚并保持到期状态等待下一轮重试，不再出现“先提交 next_run_at、后排队运行”崩溃窗口导致的触发永久丢失；失败通知改为事务提交后最佳努力发送，避免通知写入异常污染调度事务；绑定解析仅将 `401 INVALID_IDENTITY` 视为接收人缺失并跳过，数据库错误等异常向上抛出触发整轮回滚重试，非预期内部错误不再被吞掉后推进任务。回归 1 项位于 `apps/console/report-smoke.mjs`（注入运行插入失败验证回滚后保持到期、无残留运行、故障清除后重试成功并原子推进 `next_run_at`）。
- 报表行级部门数据范围失败关闭：`backend/report_dataset.mbt` 的 `report_row_in_scope` 在 `CURRENT_DEPARTMENT` 策略下要求每行带可验证的部门值且与当前部门一致，缺字段、`null` 或空值的行不再被默认为本部门数据；显式配置的部门字段缺失时仍按既有规则拒绝。数据抓取阶段在部门范围下遇到缺失部门字段的来源行时以 `502 REPORT_SCOPE_MISMATCH` 停止展示，避免把无法校验来源的数据静默当作空结果或部分结果。回归 1 项位于 `backend/report_wbtest.mbt`（隐式/显式部门字段缺失、空值、跨部门拒绝与本人范围回归）。
- 报表导出列表按有效状态筛选与分页：`backend/report_export.mbt` 将导出有效状态（`READY` 且已过期或缺失到期时间视为 `EXPIRED`，其余保留原状态）抽为统一语义，`report_export_list` 的列表查询与计数查询共用同一 SQL 谓词，并在同一条语句中返回 `__expired` 供 `report_export_public_with_expired` 生成与筛选一致的状态视图，移除了先 SQL `limit/offset` 再按实时过期状态后过滤造成的页内条目数与 `total` 偏移。回归 1 项位于 `backend/report_wbtest.mbt`（有效状态矩阵与列表谓词一致性）。
- 报表取消与完成竞态失败关闭：`backend/report_run.mbt` 新增 `report_run_active_state` 与 `report_run_active_sql_predicate`，Worker 执行报表仅允许在 `QUEUED`/`RUNNING` 状态内迁移：启动时条件更新为 `RUNNING` 并检查确实命中，权限拒绝/执行失败/汇总失败与最终完成写回均携带活动状态条件；最终结果在单个事务内以 `FOR UPDATE` 锁定运行行并复核状态后才写入数据集与 `COMPLETED`/`PARTIAL`，若期间已被用户取消或进入其他终态则跳过数据集写入、完成事件与定时任务后续通知，避免已取消运行被复活或遗留孤儿数据集。回归 1 项位于 `backend/report_wbtest.mbt`（活动状态与终态守卫）。
- 保存报表更新强制乐观锁：`backend/report_run.mbt` 的 `report_my_save` 不再忽略 `If-Match`，新增 `report_my_save_expected_rev` 要求修改已有保存报表时携带与当前 `rev` 一致的版本头（缺失返回 `428 IF_MATCH_REQUIRED`，不一致返回 `412 REVISION_CHANGED`），并将 `rev` 条件写入更新 SQL 的 `where` 子句并复核返回行，避免并发或跨进程写入静默覆盖较新数据；创建新报表仍无需版本头。`apps/console/report-smoke.mjs` 为保存报表更新补充缺失版本头 428、过期版本 412、正确版本头成功后 `rev` 递增断言；回归 1 项位于 `backend/report_wbtest.mbt`（版本头校验与错误码矩阵）。
- 报表定时任务更新强制乐观锁：`backend/report_schedule.mbt` 的 `report_schedule_save` 更新路径新增 `report_schedule_save_expected_rev`，修改已有定时/异常任务时必须携带与当前 `rev` 一致的 `If-Match` 版本头（缺失返回 `428 IF_MATCH_REQUIRED`，不一致返回 `412 REVISION_CHANGED`），更新 SQL 增加 `rev` 条件并复核返回行以避免跨进程并发覆盖；创建新任务仍无需版本头。控制台 `ReportCenter.tsx` 编辑与启停任务时携带当前 `rev`，`apps/console/report-smoke.mjs` 补充缺失版本头 428、过期版本 412 与更新成功后 `rev` 递增断言；回归 1 项位于 `backend/report_wbtest.mbt`（版本头校验与错误码矩阵）。
- 报表 COUNT/DISTINCT_COUNT 聚合与明细指标值语义：`backend/report_dataset.mbt` 的 `report_metric_group_values` 与 `report_aggregate_all_rows` 将 `COUNT` 恢复为统计符合条件的行/非空字段值数量，仅 `DISTINCT_COUNT` 按字段值去重，避免带字段的 `COUNT` 指标被误算为去重计数；`DISTINCT_COUNT` 未声明字段时按整行内容去重。`report_project_detail_rows` 在投影明细的指标列时同样应用指标级 `rowFilter` 与字段存在性检查，`report_metric_value` 对 `COUNT`/`DISTINCT_COUNT` 返回每行贡献 `1` 而非把字段值（如订单编号）解析为数值，使明细表与导出中的订单量等计数列不再恒为 0。回归 1 项位于 `backend/report_wbtest.mbt`（重复字段值、行过滤、分组与明细投影一致性）。
- 报表受限查看者历史字段键隔离与未读通知归属：`backend/report_run.mbt` 新增 `report_restricted_spec_view`，受限查看者（非所有者/审计查看）的运行详情 `spec`/`resolvedSpec` 仅保留 `schemaVersion`/`name`/`description`/`dataScope` 等安全元数据并剔除 `filters`/`dimensions`/`metrics`/`visualizations`/`agentBindings` 等历史字段键，补齐历史数据集 `schema` 隐藏之外的 Spec 泄露面；`report_run_view` 改为通过 `report_run_spec_view(spec, owner)` 按查看者是否为所有者投影，非所有者的运行详情无论运行状态（排队/运行/失败/拒绝/取消/过期）、是否已生成数据集都只返回受限安全元数据；`backend/report_metrics.mbt` 的 `unreadNotifications` 通过 `report_metrics_unread_predicate` 增加 `binding` 条件，仅统计当前身份未读通知，避免把同部门其他用户未读计入本人指标。回归 3 项位于 `backend/report_wbtest.mbt`（受限运行 Spec 字段键剥离、非所有者任意状态运行 spec 投影与未读通知谓词绑定当前用户），`apps/console/report-smoke.mjs` 补充受限运行（含无数据集的非终态/失败运行）`resolvedSpec` 字段键隐藏、所有者保留完整 `resolvedSpec` 与管理员未读数等于本人未读通知断言。
- MCP 运行时工具目录与委派/动态工具调用边界：`backend/dynamic_tools.mbt` 新增 `dynamic_tool_mcp_name`、`dynamic_tool_mcp_input_schema`、`dynamic_tool_mcp_tool_id`、`dynamic_tool_mcp_catalog` 与 `dynamic_tool_mcp_call`，`backend/routes.mbt` 的 `tool_catalog` 把内置能力与已归档动态工具合并为同一份权限目录，因此 `POST /mcp` 的 `tools/list`/`tools/call` 与内置能力共用同一套 scope、契约和参数校验。运行时目录只暴露 `PROJECT_ACTIVE` 部门通用工具（名称 `tool_<uuid>`，uuid 为主键，不可由客户端伪造），每次列出和调用都重新校验契约哈希、全部依赖接口只读状态、当前调用者 scope 上限与闭合 `requestSchema`，授权撤销或契约漂移会把工具移出目录。工具调用复用既有 `dynamic.tool` 执行链路、用量统计与 `tool.mcp.invoke.queued` 审计事件；生成、审核、停用和重新验证仍仅限控制台。内置目录保持为不依赖存储的纯函数；运行时目录仅在 API/Worker 完成启动校验并被标记为存储可用后才查询，避免无存储单元测试触达存储，也避免 libpq 不可用时 C 桥接层的进程级中止。回归 2 项位于 `backend/domain_wbtest.mbt`（MCP 名称仅由合法 uuid 生成，拒绝伪造前缀、路径分隔符、空值与非 uuid id；运行时 schema 收敛为闭合 object，拒绝 array、缺失 properties 与非 object），端到端验收位于 `apps/console/advanced-smoke.mjs`（归档工具进入目录、伪造名与错误参数被拒、未知工具 id 不入队、真实调用返回 runId、停用后移出目录并拒绝调用）。
- 报表筛选值域比较、时间变量空白解析与敏感来源字段拒绝：`backend/report_dataset.mbt` 的 `report_compare_values` 不再对日期与数字字符串使用 MoonBit `String.compare`（短字典序/长度优先），新增严格数字解析与 ISO 日期时间（含 UTC 偏移，缺省按 `Asia/Shanghai`）解析，日期按时间线、数字字符串与 JSON 数字按数值、其余文本按普通字典序比较，修正 `GTE`/`GT`/`LT`/`BETWEEN` 对 `YYYY-MM-DD` 边界、UTC 与 `+08:00` 同一时刻及 ERP 十进制字符串金额的误判；`backend/report_spec.mbt` 的 `report_resolve_variables` 按与 `report_variables_ok` 一致的 `{{ name }}` 空白容忍方式解析全部变量并保留未知/畸形占位符，`report_resolve_filter_value` 对带空白的 `{{ authorizedSubordinates }}` 同样生效；能力声明校验对指标字段/时间字段/表达式/行过滤字段、维度与筛选的 `sourceField`/`sourceFields` 复用 `report_sensitive_field` 拒绝敏感来源字段（`422 REPORT_AGENT_CAPABILITY_INVALID`），维度/指标取值与筛选匹配在运行期再次失败关闭，避免历史或手写能力声明把凭据类字段值投影到报表列。回归 3 项位于 `backend/report_wbtest.mbt`（日期/数字/文本比较矩阵、带空白时间变量与下属变量解析、敏感来源字段校验与运行期拒绝），MoonBit 自动化回归更新为 native 431 项（kernel 40、backend 342、catalog 12、connector 8、definition-migrate 5、connector-sdk 2、audit-verify 11、core-demo 2、backup-drill 9）。
- 报表通知与模板授权的控制台接线：后端 `report-notifications/read`、`report-notifications/subscription` 与模板显式授权（`report_template_grant_save`/`report_template_grant_delete`，见设计文档 08 §9.4）此前均无控制台入口——通知面板的两个操作按钮因父组件未传 handler 而恒不渲染，模板授权则完全没有 UI。现在 `apps/console/ReportCenter.tsx` 补齐标记已读与订阅开关（订阅覆盖按 schedule 维度生效，故同一 schedule 的通知一起翻转；`schedule_id` 可空的通知不提供开关），并新增模板授权面板：授权对象从 `org/roles` 的人员与角色列表选取而非自由输入，按模板 `canPublish` 与后端 `report_template_can(row, a, "PUBLISH")` 一致地开放入口，保存与撤销都携带模板 `rev` 并以服务端返回刷新，避免乐观并发下用陈旧 If-Match 覆盖他人修改；编辑既有授权时锁定对象，因为该端点按（模板,对象类型,对象,部门）upsert，换对象会变成新增而非更新。`apps/console/report-browser-smoke.mjs` 以管理员账号端到端驱动新增授权、确认提示与撤销。反向对照已验证回归有效：移除入口或 handler 后分别以等待超时与“an unread notification must offer the mark-read action”失败。
- 当前 MoonBit 自动化回归：`moon test --target wasm kernel catalog apps/core-demo` 54 项（kernel 40、catalog 12、core-demo 2）、`moon test --target native kernel backend catalog connector apps/definition-migrate apps/connector-sdk apps/audit-verify apps/core-demo apps/backup-drill` 403 项（kernel 40、backend 314、catalog 12、connector 8、definition-migrate 5、connector-sdk 2、audit-verify 11、core-demo 2、backup-drill 9）；出站 DNS 解析校验与地址钉扎的 6 项回归位于 `backend/outbound_dns_wbtest.mbt`，OAuth introspection 地址策略与钉扎及启动配置校验回归 2 项位于 `backend/oauth_wbtest.mbt` 与 `backend/url_policy_wbtest.mbt`，AI/RAG/MCP 红队基线 10 项位于 `backend/ai_redteam_wbtest.mbt`（含 Unicode Tags/变体选择符/注释符清洗、业务编号与计划备注隐形字符拒绝、附件元数据强制类型收敛避免嵌套 JSON 注入、MCP 非法方法/缺失参数与超大 metrics 参数在访问存储前拒绝），运行告警与 traceparent 回归 8 项位于 `backend/alerts_wbtest.mbt` 与 `backend/trace_context_wbtest.mbt`，外部告警 Webhook 配置、载荷、退避与投递回归 3 项位于 `backend/alert_dispatch_wbtest.mbt`，OpenTelemetry OTLP 配置、span 归一化与有界缓冲、指标载荷与钉扎投递回归 4 项位于 `backend/otel_export_wbtest.mbt`，能力契约兼容分类、指标增删、状态顺序、未知字段失败关闭、确定性排序与审计摘要回归 7 项位于 `backend/contract_compat_wbtest.mbt`，OIDC 登录编排回归 9 项位于 `backend/oidc_login_wbtest.mbt`（RFC 7636 PKCE 向量与授权 URL 编码、回调参数与 Cookie 解析失败关闭、重定向路径限制、配置边界与生产 HTTPS 策略、ID Token 声明校验（nonce/aud/azp/过期/登录声明）、经本地 JWKS 夹具的签名验证、地址钉扎令牌交换与畸形响应拒绝、随机令牌格式），Vault KV v2 秘密引导配置、白名单、响应校验、显式配置优先与钉扎投递回归 5 项位于 `backend/vault_wbtest.mbt`，Vault Transit 封装凭据加密密钥配置/格式校验、启动解封、冲突与失败关闭、流转发与版本轮换回归 2 项及显式密钥启动校验 1 项位于 `backend/transit_wbtest.mbt`，任务重试状态/能力类型/输入保留与归属授权回归 4 项位于 `backend/run_recovery_wbtest.mbt`，模型成本治理配置失败关闭、usage 严格解析/估算、成本舍入与预算告警回归 4 项位于 `backend/cost_governance_wbtest.mbt`，审计事件查询默认值/筛选校验/非法参数拒绝、游标分页、导出查询边界与 CSV 转义回归 7 项位于 `backend/audit_view_wbtest.mbt`，出站服务级并发舱壁、失败熔断与限流回归 10 项位于 `backend/outbound_guard_wbtest.mbt`（含共享每分钟配额原子窗口、跨键隔离、跨实例共享舱壁租约回收、存储失败关闭与配置/快照断言），跨平台备份恢复自动演练工具 `apps/backup-drill` 的 9 项回归位于 `apps/backup-drill/backup_drill_wbtest.mbt`（参数与回环守卫、迁移序列校验、临时库命名、演练命令计划、迁移输出与恢复校验解析、备份头与摘要、报告与秘密脱敏），连接器清单脚手架与后端导入规范化一致性回归 1 项位于 `backend/document_import_scaffold_wbtest.mbt`，原生审计链哈希规范化、跨批续链与篡改/删除/断链重放回归 3 项位于 `backend/audit_chain_wbtest.mbt`，远程扫描 Worker 配置启动期校验、地址策略与令牌文件回归 2 项位于 `backend/remote_worker_config_wbtest.mbt`，Worker 维护调度与事务嵌套守卫回归 3 项位于 `backend/worker_schedule_wbtest.mbt` 与 `backend/transaction_guard_wbtest.mbt`，写入契约与请求日志开关解析回归 2 项位于 `backend/config_flags_wbtest.mbt`，监听地址启动校验回归 1 项位于 `backend/startup_config_wbtest.mbt`，报表中心回归 88 项位于 `backend/report_wbtest.mbt`（含多 Agent 明细投影按主指标来源隔离与字段白名单复核、同 Agent 多实体/筛选与维度来源字段的明细白名单隔离、数据集保留期默认值、边界与非法配置失败关闭，异常比较器按接收人基线语义与仅规则变化才重置基线，模板停用/归档/待审核状态不得被显式授权或管理员身份绕过用于生成与复制，模板生命周期状态机禁止归档模板重新启用/发布及待审核绕过审核，模板审批中/归档内容冻结与删除引用守卫，系统模板显式授权不能提权编辑/发布，报表读取端点仅限交互式控制台会话，保存报表刷新保留模板版本/名称快照与旧行回退，定时任务触发时跳过停用/归档/待审核或缺失模板、保存的模板版本/名称快照与旧行回退，历史数据集字段按当前权限重过滤、数据范围收窄时历史数据集失败关闭与导出下载撤权拒绝，以及敏感字段名排除与受限 schema 隐藏、行级部门范围缺少部门字段时拒绝并停止展示、导出列表按有效状态筛选与分页一致、保存报表与定时任务更新版本头缺失/不匹配拒绝、模板内容写入 If-Match 与生命周期/审核并发状态守卫、删除/授权操作 If-Match 版本守卫、同比/环比按精确日历基准期选择与多分组安全聚合、定时任务编辑保留既有模板绑定并拒绝静默解绑/切换模板、编辑任务省略 reportId 保留保存报表引用、保存报表上次运行摘要按归属隔离、读取与导出路径任务终态同步条件与未就绪错误码矩阵、列表与保存报表 `lastRun` 批量任务终态同步映射），远程 Worker 启动配置规则断言位于 `apps/console/qa-regression.mjs`。

- 报表取消与运行详情任务状态同步终态保护：`backend/report_run.mbt` 新增 `report_run_cancelable_state`、`report_run_cancelable_sql_predicate`、`report_run_cancel_sql` 与 `report_run_job_sync_sql`。显式取消不再先查询状态再无条件更新，而是以 `state in ('QUEUED','RUNNING','DRAFT','VALIDATING')` 作为同一条 `UPDATE` 的并发守卫并通过 `returning to_jsonb(id)` 判断是否命中，未命中（另一进程已完成、失败或已取消）返回 `409 REPORT_RUN_STATE_CONFLICT`，不取消任务、不写取消事件，避免迟到的取消请求覆盖 `COMPLETED`/`PARTIAL` 等终态。运行详情读取时对任务取消/失效/失败状态的同步同样只在 `QUEUED`/`RUNNING` 上生效，未命中时回读当前状态，避免陈旧的任务行把已完成运行降级为 `CANCELLED`/`FAILED`。回归 1 项位于 `backend/report_wbtest.mbt`（可取消状态矩阵、取消与同步 SQL 守卫断言），`apps/console/report-smoke.mjs` 补充已完成运行取消返回 409 且状态与数据集保持不变的断言。同时收紧历史导出下载的列边界回退：`backend/report_export.mbt` 新增 `report_export_legacy_columns_within_context`，迁移 `050` 之前未记录 `column_keys` 的旧导出在源数据集已被保留期清理或缺失时不再跳过列校验，而是失败关闭（`403 REPORT_EXPORT_DENIED`），避免数据集过期后以旧导出继续获取已撤权字段；回归 1 项位于 `backend/report_wbtest.mbt`（缺失数据集、越权列与越权行均拒绝，合法数据集通过）。
- 报表模板并发写入与状态机守卫：`backend/report_template.mbt` 为模板内容更新新增 `report_template_save_expected_rev`（`If-Match` 缺失 428、不匹配 412）与 `report_template_content_write_predicate`，更新 SQL 在库内重新校验 `rev` 且 `status not in ('PENDING_REVIEW','ARCHIVED')`，未命中时按最新状态返回 `409 REPORT_TEMPLATE_STATE_CONFLICT` 或 `412 REVISION_CHANGED`，避免并发保存覆盖较新版本或复活被冻结内容；`submit`/`publish`/`enable`/`disable`/`archive` 统一改为按观察到的状态条件更新（`report_template_transition_predicate`），审核决定按 `report_template_review_predicate`（`status='PENDING_REVIEW'`）条件更新并在未命中时返回 409，避免并发转换覆盖 `ARCHIVED` 终态或并发审核重复写入版本记录。回归 1 项位于 `backend/report_wbtest.mbt`。
- 报表中心删除与授权并发守卫：`backend/report_template.mbt` 新增共享 `report_write_expected_rev`（`If-Match` 缺失 `428 IF_MATCH_REQUIRED`、不匹配 `412 REVISION_CHANGED`）与 `report_revision_guard_predicate`，将模板删除、模板授权保存/删除、保存报表删除与定时/异常任务删除纳入乐观并发：模板删除、授权增删与保存报表/定时任务删除在事务内先以 `FOR UPDATE` 锁定目标行并复核权限、引用约束与 `rev`（授权增删原子递增模板 `rev`，模板删除仍受 `409 REPORT_TEMPLATE_IN_USE` 与迁移 `052` 外键约束保护），避免陈旧页面或跨进程并发删除覆盖较新修改、绕过引用保护或静默覆盖他人授权决定。控制台 `ReportCenter.tsx` 删除操作携带当前 `rev`，`apps/console/report-smoke.mjs` 补充缺失版本头 428、过期版本 412、正确版本删除成功及授权增删后模板 `rev` 递增断言；回归 1 项位于 `backend/report_wbtest.mbt`（删除/授权 If-Match 契约与 SQL 谓词断言）。

- 报表同比/环比基准期与多分组聚合语义修正：`backend/report_dataset.mbt` 新增 `report_period_parse`、`report_period_key`、`report_comparison_base_key`、`report_comparison_aggregation` 与 `report_comparison_period_value`，将对比改为按精确日历周期匹配：环比固定取上一个自然月（1 月回退到上年 12 月），同比固定取上一年的同一月份，年度维度仅支持同比；上一周期缺失、标签格式不可解析或存在多个非时间分组维度且聚合为 `AVG`/`DISTINCT_COUNT`（无法从分组结果可靠还原）时返回不可用原因，不再从任意相邻行猜测基准或取到更早年份。`SUM`/`COUNT`/`MAX`/`MIN` 跨非时间分组按聚合语义合并，避免多维度报表只取单行造成错误涨跌。回归 3 项位于 `backend/report_wbtest.mbt`（精确基准期与最近年份、多分组加权与不安全聚合失败关闭、年度维度仅同比）。
- 报表定时任务编辑保留模板绑定：`backend/report_schedule.mbt` 新增 `report_schedule_template_binding`，并将 `report_schedule_save` 更新路径的既有任务模板 `template_id` 纳入模板绑定解析：未传 `templateId` 时继承已有绑定，显式传入不同模板或 `reportId` 指向的保存报表模板与原任务绑定冲突时失败关闭为 `422 REPORT_TEMPLATE_MISMATCH`；合并后的绑定模板重新执行 `report_template_require_usable`，避免通过重新保存已有任务静默清空 `template_id` 绕过模板 `ACTIVE` 与 `USE` 门禁。`backend/report_wbtest.mbt` 新增 1 项纯函数回归覆盖新建/继承/编辑保留与解绑、切换、保存报表冲突拒绝，`apps/console/report-smoke.mjs` 补充编辑任务省略 `templateId`/`reportId` 保留原绑定以及显式切换模板 422 断言；`report_schedule_saved_report_owner` 按任务所有者解析既有 `reportId` 的保存报表引用，使部门负责人无需拥有原保存报表即可编辑/启停他人的保存报表型定时任务，新指定或更换保存报表仍限调用人所有，畸形 `reportId` 返回 `404 REPORT_NOT_FOUND`（回归 1 项位于 `backend/report_wbtest.mbt`）。
- 报表保存报表引用继承与上次运行归属隔离：`backend/report_schedule.mbt` 新增 `report_schedule_effective_report_id`，编辑已有定时/异常任务时省略或留空 `reportId` 与省略 `templateId` 一样继承原绑定，并按任务所有者解析既有保存报表继续带入其模板门禁，避免部分更新静默解除保存报表引用或丢失模板绑定；显式更换保存报表仍限调用人所有。`backend/report_run.mbt` 新增 `report_my_last_run_predicate`，`report_my_list` 的 `lastRun` 查询同时约束 `requested_by` 与 `department`，确保陈旧或被篡改的 `last_run_id` 不会向保存报表所有者返回其他身份的运行摘要。回归 2 项位于 `backend/report_wbtest.mbt`（上次运行归属谓词、定时任务省略 reportId 继承），`apps/console/report-smoke.mjs` 补充编辑任务保留保存报表引用与跨身份 `last_run_id` 不返回摘要断言。

- 报表时间变量与任务配置校验：`backend/report_spec.mbt` 补齐模型规划器提示词承诺的 `{{currentMonthEnd}}` 变量（加入白名单、业务时区 `Asia/Shanghai` 时间上下文与筛选值解析），使模型生成的“本月/当月”时间范围不再因未知变量被拒绝并降级为规则规划；`backend/report_schedule.mbt` 在保存定时/异常任务时拒绝异常规则引用未在 `spec.metrics` 中声明的指标（避免运行完成后静默永不触发通知）与重复接收人（避免同一周期重复生成运行和通知）；`backend/report_dataset.mbt` 将数据抓取缓存键扩展为 `interfaceId|entityCode|agentId`，避免同一接口下不同 Agent 报表能力的默认输入与行级范围被另一个 Agent 复用。回归 3 项位于 `backend/report_wbtest.mbt`，`apps/console/report-smoke.mjs` 补充未知异常指标与重复接收人 422 断言，`apps/console/report-model-smoke.mjs` 校验模型规划输入包含当月起止边界。

- 报表助手生成幂等与模型调用期间身份复核：`backend/report_run.mbt` 的 `report_assistant_generate_api` 对非模板 AI 生成改为在模型规划前通过 `idempotency_begin` 预留幂等键、失败时释放、完成后 `idempotency_finish`，同一幂等键的并发请求不会重复调用模型或创建多个运行，已完成重放直接返回原响应；模型调用结束后重新认证并校验 Binding、授权 epoch 与部门未变化（`report_assistant_identity_matches`，变化返回 `409 IDENTITY_CHANGED`），避免规划期间权限或身份变化仍以旧权限排队。回归 1 项位于 `backend/report_wbtest.mbt`，`apps/console/report-model-smoke.mjs` 校验同键并发仅调用一次模型、重放复用同一运行。控制台 `apps/console/main.tsx` 的 `request()` 按身份、路径、请求体与 `If-Match` 复用同一逻辑提交的幂等键（失败保留以便重试、成功释放、容量上限 64），`apps/console/ReportCenter.tsx` 对并发操作计数维护 busy 状态并在重复 AI 生成返回 `IN_PROGRESS` 时安全提示，`apps/console/report-browser-smoke.mjs` 校验并发重复提交复用同一幂等键且仅创建一个报表运行。

- 报表运行对比缺失指标失败关闭：`backend/report_run.mbt` 新增 `report_compare_metric_value` 与 `report_compare_metrics`，`report_run_compare` 不再通过 `report_json_double` 把缺失或非数值的基准指标当作 0 参与变化值与变化率计算。对当前 KPI 与基准 KPI 逐项对比时，任一侧缺失或值非数值均返回 `available:false` 与稳定原因（`BASE_METRIC_MISSING`、`BASE_METRIC_INVALID`、`CURRENT_METRIC_MISSING`），对应基准值/当前值/变化值为 `null`、变化率为空；基准运行独有的历史指标也会列出并标记当前指标缺失，避免部分成功或 Spec 变化的对比被误读为真实零值或完整结果。控制台对比弹窗对不可用项显示“无法对比/不可用”。回归 1 项位于 `backend/report_wbtest.mbt`（缺失基准、非数值基准、当前缺失、零值基准与正常对比矩阵）。

- 报表定时任务局部更新字段继承：`backend/report_schedule.mbt` 为 `report_schedule_save` 更新路径新增 `report_schedule_request_has` 与 `report_schedule_effective_text`/`_int`/`_bool`/`_recipients`/`_anomaly`/`_spec` 解析：省略或留空的 `kind`/`cadence`、省略的 `hour`/`dayOfWeek`/`dayOfMonth`/`recipients`/`enabled`/`anomaly` 均继承已存任务值而非回落创建默认值，显式 `0`/`false`/`[]`/`null` 仍按前端意图覆盖（避免停用任务在局部更新时被静默重新启用或周期/接收人被重置）；未绑定模板与保存报表的任务省略 `spec` 时继承原 `spec`。回归 1 项位于 `backend/report_wbtest.mbt`（字段继承与显式假值覆盖矩阵），`apps/console/report-smoke.mjs` 补充局部更新保持停用状态与其余字段的断言。

- 报表验收脚本隔离与 CI 接入：`apps/console/report-ci.mjs` 默认创建一次性临时根目录、动态端口和隔离 PostgreSQL 实例，启动独立 `local.mjs` 后依次执行 API、浏览器与模型规划验收，并在成功或失败时停止临时数据库、回收子进程和删除临时目录；设置 `MB_REPORT_BASE` 时改为针对外部实例执行。`apps/console/report-model-smoke.mjs` 使用 `MB_REPORT_BASE`/`MB_REPORT_ORIGIN`、`MB_LOCAL_ROOT` 与 `MB_LOCAL_PG_PORT`，不再硬编码 3210 或用户数据库 55439；`apps/console/report-browser-smoke.mjs` 仅在显式设置 `MB_REPORT_SCREENSHOT_DIR` 时写出截图，默认不改动仓库证据目录，并按 `CHROME_PATH` 或本机可用浏览器启动。
- 报表定时任务接收人保存期校验：`backend/report_schedule.mbt` 新增 `report_schedule_missing_recipients` 与 `report_schedule_active_recipient_subjects`，创建或修改任务显式传入 `recipients` 时校验每个接收人在任务部门内存在启用且未过期的控制台绑定（`client='console'`、`agent=''`），缺失时返回 `422 REPORT_SCHEDULE_RECIPIENT_INVALID` 并映射中文提示，不再让拼写错误或跨部门用户名在每次触发时被静默跳过；局部更新省略 `recipients` 时保留既有列表，避免接收人后续离职/停用阻断任务改名、停用或删除，触发期 `BINDING_MISSING` 跳过保护保持不变。回归 1 项位于 `backend/report_wbtest.mbt`，`apps/console/report-smoke.mjs` 补充创建与更新显式传入未知接收人的 422 断言。
- 报表运行详情任务状态同步响应一致性：`backend/report_run.mbt` 新增 `report_run_job_sync_transition`，将终态任务状态 `INVALIDATED`/`EXPIRED`/`CANCELLED`/`FAILED` 映射为运行终态 `PERMISSION_DENIED`/`CANCELLED`/`FAILED` 与稳定错误码，`report_run_view` 在同步任务终态后重新读取运行行，使详情摘要与 `evidence` 中的 `state`/`errorCode`/`errorMessage`/`completedAt`/`generatedAt` 反映同步后的持久化结果，修复同步成功但响应仍使用同步前排队快照导致错误码、错误说明与完成时间为空的问题。回归 1 项位于 `backend/report_wbtest.mbt`，`apps/console/report-smoke.mjs` 新增排队运行关联失败任务行后详情同步返回终态、错误码、错误说明、完成时间与数据库落库断言。
- 报表运行读取与导出路径统一任务终态同步：`backend/report_run.mbt` 新增 `report_run_sync_required`、`report_run_not_ready_code` 与共享的 `report_run_sync_job_state`，`report_run_view`、`report_run_dataset_page`、`report_run_drilldown`、`report_run_compare` 与 `report_export_create` 在确认可见性与归属后统一同步关联任务的终态并回读运行行，避免任务已失败/取消/失效时详情显示终态而数据集分页、下钻、对比或导出仍返回误导性的 `409 REPORT_RUN_NOT_READY`；未就绪响应按持久化状态返回 `REPORT_EXECUTION_FAILED`/`REPORT_CANCELLED`/`REPORT_PERMISSION_CHANGED`/`REPORT_EXPIRED`，且非所有者读取不会触发跨用户状态写入。回归 1 项位于 `backend/report_wbtest.mbt`（同步条件与未就绪错误码矩阵），`apps/console/report-smoke.mjs` 补充数据集分页、下钻、对比与导出在排队运行关联失败任务时返回稳定终态错误码并落库终态与完成时间的断言。
- 报表运行列表与保存报表摘要统一任务终态同步：`backend/report_run.mbt` 新增 `report_run_batch_sync_sql` 与 `report_run_batch_sync_messages`，`report_run_list` 在按当前身份可见范围（部门 + 本人或审计）查询前、`report_my_list` 在读取保存报表 `lastRun` 前，以单条 `update ... from bridge.resources` 批量把活动运行关联的终态任务同步为 `PERMISSION_DENIED`/`CANCELLED`/`FAILED` 并写入稳定错误码、中文错误消息与 `completed_at`，沿用 `r.state in ('QUEUED','RUNNING')` 活动守卫避免陈旧任务行降级已完成结果，且只更新调用人可见/拥有的运行。回归 1 项位于 `backend/report_wbtest.mbt`（批量同步终态映射、活动守卫与消息映射），`apps/console/report-smoke.mjs` 补充运行列表与保存报表 `lastRun` 在排队运行关联失败任务时同步返回 `FAILED`/`REPORT_EXECUTION_FAILED` 并落库完成时间的断言。

- 报表终态失败运行保留触发来源与定时任务关联：`backend/report_run.mbt` 新增 `report_terminal_run_links`，`report_terminal_run` 支持 `trigger`/`schedule_id`/`report_id` 并在排队前失败的终态运行中保留；助手模板生成失败记为 `TEMPLATE`、助手规划失败记为 `ASSISTANT`、预览规划失败记为 `PREVIEW`、定时任务触发失败记为 `SCHEDULE` 且写入 `scheduleId`，不再把所有失败运行误记为手动 `USER` 或丢失定时任务来源。回归 1 项位于 `backend/report_wbtest.mbt`。
- 定时与异常任务执行失败站内通知：`backend/report_notification.mbt` 新增 `report_schedule_failure_notification_create` 与 `report_schedule_notify_failure`，在调度器排队前拒绝（`report_schedule.mbt` 触发期调用 `report_terminal_run`）及 Worker 执行期权限拒绝/模板失效/来源失败/汇总失败等全部终态失败路径，为对应接收人创建站内通知（沿用任务类型 `SCHEDULE`/`ANOMALY` 复用既有订阅与 `(run_id,recipient,kind)` 去重约束，标题区分“定时报表未完成/异常检查未完成”，正文使用中文错误说明，`payload` 保留 `scheduleId`/`runId`/`status=FAILED`/`errorCode`/`errorMessage`）；失败通知为最佳努力，写入异常仅记录 `report.schedule.failure_notify.error` 事件，不掩盖已落库的运行失败。控制台通知列表对带 `errorCode` 的通知标注“未完成”。回归 1 项位于 `backend/report_wbtest.mbt`。
- 报表规则规划排行图维度与声明维度一致：`backend/report_planner.mbt` 新增 `report_planner_rank_dimension` 与 `report_planner_include_dimension`，规则规划器生成排行图时优先使用问题中明确匹配的非月份维度（如“按业务员排名”“按供应商排名”），不再固定优先客户维度；仅请求趋势与排名时把回退维度补入 `ReportSpec.dimensions`，确保 BAR 的 `x` 轴始终属于已声明维度并通过 `report_validate_spec_shape` 校验，避免常见自然语言请求在规划后以 `422 REPORT_SPEC_INVALID` 失败或按错误维度排行。回归 1 项位于 `backend/report_wbtest.mbt`。

- 报表规则规划器尊重维度 `groupable` 与筛选声明运算符：`backend/report_planner.mbt` 新增 `report_dimension_groupable`/`report_planner_groupable_dimensions` 与 `report_filter_allows_operator`/`report_planner_filter_for`，规则规划器（含 Agent 打分、问题匹配、趋势/排行轴回退、默认维度与模型提示词）只选择 `groupable` 不为 `false` 的维度，且只为支持 `BETWEEN`/`EQ`/`IN` 的能力筛选生成时间范围、客户、供应商与状态筛选，修复维度标记 `groupable:false` 或筛选 `operators` 未包含对应运算符时规划出的 ReportSpec 被 `422 REPORT_DIMENSION_NOT_GROUPABLE`/`REPORT_FILTER_INVALID` 拒绝的问题（模型提示词同步只列出可分组维度）。回归 2 项位于 `backend/report_wbtest.mbt`（不可分组维度匹配/回退/提示词矩阵与筛选运算符白名单矩阵）。
- 报表时间变量白名单与解析保持一致：`backend/report_spec.mbt` 将时间上下文与解析器已支持的 `{{previousMonthStart}}` 补入 `report_variables` 白名单并在 `report_resolve_variables` 中解析，修复使用“上月”范围（`{{previousMonthStart}}`/`{{currentMonthStart}}`）的模型或高级模板定义被 `422 REPORT_SPEC_INVALID` 拒绝或以字面量下传的问题；`backend/report_planner.mbt` 新增 `report_planner_variable_hint` 从同一白名单生成模型提示词的允许变量列表，避免提示词承诺、校验白名单与解析器再次漂移。回归 1 项位于 `backend/report_wbtest.mbt`（上月范围校验与解析、全部白名单变量均被解析且包含在提示词中）。
- 报表多 Agent 明细投影源隔离：`backend/report_dataset.mbt` 新增 `report_metric_source_key` 与 `report_detail_source_fields`，`report_project_detail_rows` 只计算与主指标同 Agent、同接口、同实体来源的指标值，并按主指标所属 Agent 能力重新计算明细字段白名单（能力与实体字段、所属人/部门字段、同源指标字段、已授权维度与筛选映射字段），不再复用跨 Agent 合并的 `allowedFields`；修复多 Agent 报表中明细表把另一 Agent 的指标同名计算到主来源行、或其他 Agent 声明的字段暴露主来源未声明行字段的问题。回归 1 项位于 `backend/report_wbtest.mbt`。
- 报表同 Agent 多实体明细来源隔离：`backend/report_dataset.mbt` 新增 `report_detail_entity_matches`、`report_detail_dimension_matches` 与 `report_primary_desc_source_field`，`report_detail_source_fields` 只纳入主指标所属实体的字段、负责人/部门字段及映射到该实体/接口的维度与筛选源字段，`report_project_detail_rows` 的维度投影也跳过其他 Agent/实体来源的维度，避免同 Agent 其他实体声明的字段、`ownerField`/`departmentField` 或 `sourceFields` 映射解锁主来源行中未声明的字段；回归 1 项位于 `backend/report_wbtest.mbt`（同 Agent 兄弟实体字段、筛选映射与维度源字段均不进入主来源明细投影）。
- 报表分页参数溢出失败关闭：`backend/report_template.mbt` 新增 `report_page_offset` 与 `report_page_count`，将 `page`/`pageSize` 偏移计算改为先钳制再乘法、页数改用 `(total - 1) / pageSize + 1`，避免 `page=2147483647` 等极端值使 Int32 偏移回卷为负（SQL `OFFSET` 负数报错 500）或回卷到首页返回整页数据；`report_page_items` 对越界/溢出页直接返回空数组，`report_template_list`、`report_run_list`、`report_my_list`、`report_notification_list`、`report_schedule_list`、`report_export_list` 与数据集分页/下钻统一使用安全偏移与页数。回归 1 项位于 `backend/report_wbtest.mbt`（极端页偏移、边界、页数与分页结果矩阵），`apps/console/report-smoke.mjs` 补充数据集、下钻及 6 个列表端点的极端页返回 200 空页断言。
- API 优雅停机与就绪摘除：`backend/shutdown.mbt` 与 `backend/server.mbt` 在 API 启动时安装原生 SIGTERM/SIGINT（Windows 控制台关闭事件）标记处理器并关闭运行时全局取消信号，轮询 `api.shutdown` 状态机：收到信号后 `/ready` 返回 503 `draining`，drain 窗口内现有请求继续正常处理，窗口结束后新请求收到 503 `SHUTTING_DOWN`（`Connection: close`），在途请求计数清零或 grace 到期后关闭监听器并记录 `api.shutdown`（`complete`/`forced`），不再由信号直接取消进行中的请求事务；后台 OTel 导出任务同时停止。`MB_SHUTDOWN_DRAIN_SECONDS`（0–30，生产默认 5、test 默认 0）与 `MB_SHUTDOWN_GRACE_SECONDS`（1–120，默认 30）经启动期校验，非法或越界值以 `SHUTDOWN_CONFIG_INVALID` 失败关闭；Compose API 服务透传两变量且默认窗口小于 `stop_grace_period: 45s`。回归 2 项位于 `backend/shutdown_wbtest.mbt`（配置默认值/边界/失败关闭与就绪 503、拒绝响应契约）；原生 release 构建验证 C 信号桩与 API/Worker 编译通过。
- MCP 运行时动态工具目录参数校验闭合且兼容可选字段：`backend/routes.mbt` 新增 `validate_mcp_tool_arguments`，内置工具继续按固定必填键拒绝多余字段，已归档动态工具（`tool_<uuid>`）改由 `backend/dynamic_tools.mbt` 的 `dynamic_tool_mcp_arguments` 按投影后的闭合 `requestSchema` 校验——输入 schema 补全 `additionalProperties:false`，允许 `properties` 中声明的可选字段，并在入队前拒绝缺失必填、未知字段、类型/枚举/长度/数组上限以及超过 16 KiB 的输入（`422 TOOL_INPUT_LIMIT`），不再因外层按 `required` 键精确比对而误拒可选参数；工具列表的部门隔离、契约哈希与 scope 上限校验保持不变。回归 1 项位于 `backend/ai_redteam_wbtest.mbt`。
- 报表中心遗留一致性与读取边界收紧：`backend/report_schedule.mbt` 新增 `report_schedule_save_template_meta`，定时任务保存时按冻结的 `spec` 快照保持模板版本/名称——创建时取当前模板（源自保存报表时沿用保存报表的冻结快照与旧行回退），仅改名/改接收人等元数据更新在模板绑定与冻结 `spec` 均未变化时保留任务自身的版本/名称快照，重写 `spec` 或重新绑定模板时才刷新为当前模板元数据；`backend/report_run.mbt` 的 `report_queue_run` 改为先创建任务资源再写入运行行（`jobId` 同事务写入），任务暂停/熔断等失败不再留下随请求一起提交的孤儿 `QUEUED` 运行，运行行插入失败时以 `errdefer` 取消已创建的临时任务；报表运行终态同步收紧为仅所有者（`report_run_owner_matches`）：`backend/server.mbt` 将身份解析拆为只读的 `resolve_identity`（`authenticate` 再加限流），请求事务前的已提交终态同步仅在只读身份解析确认调用人为该运行请求人且同部门时执行，`report_run_view` 与 `report_run_list` 批量同步同样仅更新调用人自己的运行，审计员读取他人运行只返回持久化快照，不再触发跨用户状态写入；`backend/report_template.mbt` 的 `report_template_summary` 仅向具备 `VIEW` 动作的调用人返回完整 `spec`（`report_template_summary_exposes_spec`），仅有 `USE` 授权时摘要 `spec` 为空，与详情端点 `VIEW` 门禁一致；`backend/report_notification.mbt` 新增 `report_notification_subscription_enabled`，订阅更新缺少或传入非布尔 `enabled` 返回 `422 REPORT_SUBSCRIPTION_INVALID`（控制台错误字典同步中文提示），不再静默当作退订。回归 4 项位于 `backend/report_wbtest.mbt`（定时任务保存模板快照、运行所有者判定、模板摘要 `spec` 可见性、订阅显式布尔状态）。
- 报表中心历史模板证据、只读边界与任务元数据编辑：迁移版本 053（原文件 `053_report_run_template_snapshot.sql`，现位于 `migrations/baseline_bundle.sql`）移除 `bridge.report_runs.template_id` 外键（保留 `ON DELETE RESTRICT` 的保存报表/定时任务引用守卫仍由迁移 `052` 保护），删除模板不再通过 `ON DELETE SET NULL` 清空历史运行的模板编号，运行摘要与证据的 `templateId` 持续可追溯，执行期模板门禁对已删除模板继续失败关闭；`report_run_view` 与 `report_export_view` 的过期状态持久化改为仅所有者执行，审计员/同部门非所有者读取他人过期运行或导出时只返回计算的 `EXPIRED` 视图而不写入他人行（与终态同步的所有者门禁一致，过期清理仍由 Worker 维护任务兜底）；定时任务保存新增 `report_schedule_requires_template_usable`：仅新建、更换模板绑定、重写冻结 `spec` 或从停用重新启用时要求绑定模板 `ACTIVE` 且调用人具备 `USE`，模板停用/归档或撤权后仍可改名、改接收人、改周期或停用任务（执行期仍按接收人重新复核）；回归 2 项位于 `backend/report_wbtest.mbt`（定时任务元数据编辑模板门禁矩阵、运行/导出所有者判定）。
- 报表运行列表与保存报表摘要按有效过期状态统一：`backend/report_run.mbt` 新增 `report_run_effective_state`、`report_run_effective_state_sql` 与 `report_run_list_predicate`，`report_run_list` 与保存报表列表的 `lastRun` 摘要按与运行详情/导出列表一致的规则把“最新数据集已过期”的 `COMPLETED`/`PARTIAL` 运行计算为 `EXPIRED`，状态筛选、分页计数与返回项使用同一有效状态，维护任务清理前不再显示陈旧完成状态或漏掉 `EXPIRED` 筛选；`report_run_view` 在运行已为 `EXPIRED` 但数据集已被清理时仍保持 `expired=true` 且不重复解析权限上下文；回归 1 项位于 `backend/report_wbtest.mbt`。

- 报表运行质量指标按有效运行状态统计：`backend/report_metrics.mbt` 新增 `report_metrics_summary_sql`，`GET /api/v1/reports/metrics` 的 `totalRuns`/`completedRuns`/`partialRuns`/`failedRuns`/`permissionDeniedRuns` 改为在复用 `report_run_effective_state_sql` 的结果集上聚合，并新增 `expiredRuns` 字段——最新数据集已过期的 `COMPLETED`/`PARTIAL` 运行与运行列表、详情、导出列表一致地按 `EXPIRED` 计数，不再因维护任务落库过期转换前后的时序差异导致成功率自行变化。回归 1 项位于 `backend/report_wbtest.mbt`。
- 报表过期状态在拒绝读/导出路径上的持久化：`backend/report_run.mbt` 新增 `report_run_should_persist_expired`、`report_run_expire_sql`、`report_run_expire_state_committed`、`report_run_expire_before_request` 与 `report_run_compare_base_id`，`backend/server.mbt` 在请求事务开启前对 `/api/v1/reports/runs/{id}/...`（含对比查询的 `baseRunId`）执行仅所有者的过期状态落库——数据集分页、下钻、运行对比和导出创建随后返回 `409 REPORT_EXPIRED` 时，请求事务回滚不再撤销 `EXPIRED` 状态更新；更新语句自带 `state in ('COMPLETED','PARTIAL')` 与最新数据集过期条件，避免覆盖并发取消/失败/刷新，非所有者和非法标识保持无操作。回归 1 项位于 `backend/report_wbtest.mbt`（所有者/状态矩阵、SQL 条件、对比基准标识解析与空身份/非法标识无操作）。
- 报表导出到期状态在拒绝下载路径上的持久化：`backend/report_export.mbt` 新增 `report_export_should_persist_expired`、`report_export_expire_sql`、`report_export_expire_state_committed`、`report_export_expire_before_request` 与 `report_export_download_path_id`，`backend/server.mbt` 在请求事务开启前对 `/api/v1/report-exports/{id}/download` 先做只读身份解析，仅当调用人即导出请求人且同部门时以独立已提交事务落库 `file_status='EXPIRED'`——随后下载路径返回 `410 REPORT_EXPORT_EXPIRED` 回滚请求事务时不再撤销到期状态更新；更新语句自带 `requested_by`/`department` 所有者条件、`file_status='READY'` 与 `expires_at is null or expires_at<=now()` 守卫，导出 GET 查看路径复用同一守卫条件，非所有者、非 `READY`、未到期与非法标识保持无操作，内容清理仍由 Worker 维护任务兜底。回归 1 项位于 `backend/report_wbtest.mbt`（到期判定矩阵、SQL 守卫条件、空身份/非法标识无操作与下载路径标识解析）。

- 报表取消双入口终态同步一致：`backend/report_run.mbt` 新增 `report_run_cancel_body_id`，`backend/server.mbt` 对 `POST /api/v1/reports/cancel` 从请求体解析运行编号并在请求事务开启前执行与 `/api/v1/reports/runs/{id}/cancel` 相同的所有者终态与过期同步，避免请求体取消入口绕过事务前已提交的任务终态同步；`report_run_cancel_sql` 增加关联任务非终态守卫（`job_id is null` 或不存在 `INVALIDATED`/`EXPIRED`/`CANCELLED`/`FAILED` 任务行），即使任务在事务前同步与取消事务之间进入终态，也不会把已失败/失效运行改写为 `CANCELLED` 而掩盖真实原因。回归 1 项位于 `backend/report_wbtest.mbt`（请求体编号优先级与非法值、取消 SQL 任务终态守卫），`apps/console/report-smoke.mjs` 补充两个取消入口在关联任务已失败时返回 `409 REPORT_RUN_STATE_CONFLICT` 且运行持久化为 `FAILED`/`REPORT_EXECUTION_FAILED`、任务保持 `FAILED` 的断言。
- 报表运行有效状态只读投影覆盖关联任务终态：`backend/report_run.mbt` 新增 `report_run_effective_job_state`、`report_run_job_effective_state_sql` 与 `report_run_projected_job_state`/`report_run_projected_job_view`，`report_run_effective_state_sql` 在“最新数据集已过期”之外对 `QUEUED`/`RUNNING` 运行投影关联任务终态（`INVALIDATED`/`EXPIRED`→`PERMISSION_DENIED`、`CANCELLED`→`CANCELLED`、`FAILED`→`FAILED`），运行列表与状态筛选、管理员质量指标共用含任务终态投影的有效状态表达式；保存报表 `lastRun` 摘要在所有者批量终态同步后继续使用过期状态投影（不引用未投影的 `job_id`）。审计员读取他人运行详情时通过只读投影得到相同的终态、错误码与中文错误消息而不写入他人行，运行列表/详情/指标对任务已终态的陈旧活动运行口径一致。回归 1 项位于 `backend/report_wbtest.mbt`。
- 报表对比基准运行事务前同步与数据库外键冲突语义：`backend/report_run.mbt` 新增 `report_run_pre_request_sync_ids` 统一计算请求事务开启前需以独立已提交事务执行终态与过期同步的运行集合（路径/请求体取消目标与对比 `baseRunId` 基准运行，去重且忽略非法标识），`backend/server.mbt` 对该集合逐一调用 `report_run_sync_before_request`——此前对比基准只做过期落库而未在事务前同步关联任务终态，基准运行任务已失败/取消/失效时对比返回 409 后同步会被请求事务回滚、持久化仍停留在排队快照；`backend/base.mbt` 抽出 `db_error_reject` 纯映射函数并将 PostgreSQL 外键约束冲突 SQLSTATE `23503`（如并发删除模板与新建保存报表/定时任务引用竞态）从 `503 STORE_UNAVAILABLE` 映射为 `409 CONFLICT`，其他冲突/事务/数据/存储错误契约保持不变。回归 2 项位于 `backend/report_wbtest.mbt` 与 `backend/transaction_guard_wbtest.mbt`。
- 报表定时/异常任务完成回调事务原子性：`backend/report_schedule.mbt` 的 `report_schedule_after_run` 改为在单个事务内锁定任务行并执行全部完成副作用（定时/异常站内通知、异常检测与通知相关事件、按接收人绑定 upsert 异常历史基线），不再以自动提交逐条写入；任一步失败时整体回滚，避免通知已生成但基线未更新导致后续重复告警或基线已推进但通知缺失，任务行锁串行化同一任务的并发完成回调。`apps/console/report-smoke.mjs` 注入异常基线 upsert 失败并断言运行仍为 `COMPLETED` 而通知、异常/通知事件与基线行均无残留。
- 报表失败通知与审计事件事务原子性：`backend/report_notification.mbt` 的 `report_schedule_failure_notification_create` 在单个事务内完成定时任务查询、运行查询、站内失败通知写入与 `report.notification.created` 事件写入，任一步失败整体回滚，避免“通知已落库但事件缺失”的半成品；`report_notification_create` 仅在 `insert ... on conflict(run_id,recipient,kind) do nothing returning to_jsonb(id)` 实际插入新行时记录审计事件，重复或重试回调不再追加重复的 `report.notification.created` 事件（`report_notification_should_emit_event` 回归 1 项位于 `backend/report_wbtest.mbt`）；定时/异常任务完成回调仍在原单事务内复用同一创建函数保持原子性。`apps/console/report-smoke.mjs` 新增失败通知事件写入故障注入回归：队列拒绝产生 `PERMISSION_DENIED` 运行后注入通知事件写入失败，断言通知与事件均回滚且失败运行保持已提交，清除故障重试后通知与事件各恰好一条。
- 助手澄清确认单次消费与旧回合终态：`backend/assistant_intent.mbt` 新增 `assistant_turn_confirmable` 与 `assistant_turn_confirm_sql`，`POST /api/v1/assistant/intent:confirm` 在最终事务内通过带所有者、部门与 `status='CLARIFICATION_REQUIRED'` 守卫的条件更新原子领取待澄清回合并落为 `CONFIRMED`，领取失败返回 `409 INTENT_CONFIRMATION_NOT_REQUIRED`，领取与后续对话执行同事务提交/回滚；重放或并发确认不再重复创建回合、重复执行查询/预检，失败的确认也不会把原回合置为已消费。回归 1 项位于 `backend/assistant_intent_wbtest.mbt`。
- 报表运行终态迁移与审计事件事务原子性：`backend/report_run.mbt` 新增 `report_run_failure_update_sql` 与 `report_run_record_failure`，Worker 执行期的权限拒绝、执行失败、来源失败与结果失败路径均在同一事务内完成活动状态守卫下的终态更新与 `report.run.permission_denied`/`report.run.failed` 审计事件写入，事件写入失败时整体回滚而不是留下“失败已落库但审计事件缺失”的半成品；成功完成路径的 `report.run.complete` 事件移入数据集写入与 `COMPLETED`/`PARTIAL` 写回所在事务，端到端完成结果与审计证据不再分离；`report.run.complete_skipped` 降级为最佳努力并记录 `report.run.complete_skipped.error`，避免审计写入失败反过来把已完成/已取消运行关联任务标记为失败。失败站内通知仍在终态事务提交后最佳努力发送。回归 1 项位于 `backend/report_wbtest.mbt`（失败迁移 SQL 活动状态守卫与 execution id 投影矩阵）。
- 模型调用事务外接口的幂等预留、提交原子性与身份复核：`backend/async_idempotency.mbt` 为异步幂等预留记录增加一次性 `ticket` 令牌，`idempotency_finish`/`idempotency_abort` 均以票根守卫，过期抢占只删除读取到的旧票根且限定 5 分钟超时，避免并发恢复误删新预留或旧请求覆盖新响应；`tools/generate`、`integration/document-import` 与 `reports/assistant:generate` 将资源创建与 `idempotency_finish` 放入同一事务，完成失败时整体回滚而不留下孤儿资源；`backend/base.mbt`/`server.mbt` 新增 `identical_actor`/`identity_revalidate`，在模型调用后以只读身份解析复核绑定、授权 epoch 与部门（失败返回 `409 IDENTITY_CHANGED`，且不重复消耗限流配额）。`/api/v1/assistant/respond`、`/api/v1/assistant/intent:confirm` 与 `/api/v1/assistant/chat-stream` 接入同一幂等预留与身份复核：聊天提交与幂等完成同一事务，流式失败回滚并释放预留，同键重放返回已提交结果、并发重复返回 `409 REQUEST_IN_PROGRESS`。回归 2 项位于 `backend/async_idempotency_wbtest.mbt`。
- 控制台聊天重试幂等复用：`apps/console/main.tsx` 为每次逻辑聊天发送（按身份、部门、会话、消息与附件指纹）缓存流式提交 `Idempotency-Key`、已创建的 `planningRunId`/计划和编排规划运行编号；`assistant/chat-stream` 失败后的“重试发送”复用同一幂等键与完全相同的请求体，不再每次随机生成键或重新创建规划任务，响应丢失后的重试由服务端幂等重放返回已提交结果，并发重复收到 `409 REQUEST_IN_PROGRESS` 时保留原键继续等待重放；仅在规划任务失效/不匹配/未就绪时轮换规划与提交键，完整成功后清除逻辑发送记录（上限 16 条，避免重复发送同一文本被错误重放）。`apps/console/model.ts` 补充 `REQUEST_IN_PROGRESS` 中文提示。浏览器回归位于 `apps/console/browser.mjs`（`verify.mjs` UI 流程）与 `apps/console/local-smoke.mjs`（断言重试复用同一 `Idempotency-Key` 与相同请求体/`planningRunId`，且仅创建一次规划任务）。

- 报表模板角色授权遵循组织角色停用语义：`backend/report_template.mbt` 抽出共享角色继承 SQL `report_template_role_closure_sql`，模板可见性列表与显式授权动作判定统一改用仅包含有效角色的 `active_roles`（停用的已分配根角色不授予任何权限，继承链中停用角色自身授权不生效，有效祖先仍可继承，遍历深度与 `role_closure` 一致受 `ROLE_HIERARCHY_MAX_ROLES` 限制）；`report-template-grants/save` 对 `ROLE` 授权统一经过 `assignable_role` 校验，管理员也不能保存停用角色授权；避免角色停用后其模板授权仍可被成员用于查看、复制或再授权。回归 1 项位于 `backend/report_wbtest.mbt`。

- 动态工具执行期生命周期复核：`backend/dynamic_tools.mbt` 抽出 `dynamic_tool_invocable` 并让队列准入与 Worker 执行共用同一判定（`PROJECT_ACTIVE` 部门通用，或创建者 binding 下的 `TEMPORARY_ACTIVE`/`PENDING_APPROVAL`）；`execute_dynamic_tool_job` 在 `invoke` 执行前重新读取并校验工具状态与归属，拒绝在排队后被停用、复核驳回或已离开可调用状态的工具（`409 TOOL_NOT_ACTIVE`），并在 `execute_tool_code` 的每个下游接口步骤前通过 `dynamic_tool_execution_guard` 再次校验工具生命周期与契约归属（沙箱模式校验 `SANDBOX_QUEUED`），避免运行中停用后继续发起后续 ERP 调用。回归 1 项位于 `backend/domain_wbtest.mbt`。
- 动态工具沙箱完成写回保持并发治理结果：`backend/dynamic_tools.mbt` 新增 `dynamic_tool_sandbox_success_sql`/`dynamic_tool_sandbox_failure_sql`，沙箱成功与失败状态迁移均以 `id`/`binding`/`department`/`version`/`status='SANDBOX_QUEUED'` 条件更新，成功路径再校验已存储契约哈希等于执行前契约哈希并写入 `execute_tool_code` 实际验证的契约，更新未命中时返回 `FAILED/TOOL_SANDBOX_STATE` 且不记录 `tool.sandbox.passed` 事件，避免沙箱运行期间被停用、驳回或重新验证后旧任务覆盖治理状态或产生失真的成功事件；`execute_tool_code` 在所有步骤结束后再次执行生命周期守卫，覆盖最后一步与收尾转换之间发生的停用/驳回。回归 1 项位于 `backend/domain_wbtest.mbt`。

- 异步幂等路由规范化与票根隔离：`backend/async_idempotency.mbt` 新增 `idempotency_public_response`，对外的重放与进行中响应统一移除内部预留票根 `ticket`，`authEpoch` 校验覆盖 `IN_PROGRESS` 分支，读取预留行丢失时重新预留而非误报 `KEY_CONFLICT`；`backend/assistant.mbt`、`assistant_intent.mbt`、`dynamic_tools.mbt`、`document_import.mbt`、`report_run.mbt`、`integration.mbt` 与 `rag.mbt` 的幂等/`once` 路由键统一改用 `api_path(req)`，不再随 `?query` 变化，避免同一 `Idempotency-Key` 更换查询串即可绕过幂等重复触发模型调用或资源创建。回归位于 `backend/async_idempotency_wbtest.mbt`。
- MCP 内置工具参数强制全部必填：`backend/routes.mbt` 的 `validate_mcp_tool_arguments` 在保留拒绝多余字段的同时逐项校验 `inputSchema.required`，缺字段直接返回 `422 INVALID_TOOL_CALL` 而不再流入下游解析或消耗幂等记录。回归位于 `backend/ai_redteam_wbtest.mbt`。
- 报表查询参数与通知边界修正：`backend/report_template.mbt` 的 `report_query_map` 按首个 `=` 切分并保留值中的其余等号，避免 `q=a=b` 或 `baseRunId` 被截断；`report_run_view` 的过期写回改用带最新数据集过期守卫的 `report_run_expire_sql`；`report_notification_create` 校验运行归属任务一致，`report_notification_subscription` 仅允许任务所有者、配置接收人或任务管理者写入订阅与审计。回归位于 `backend/report_wbtest.mbt`。

- 报表筛选与 MCP 动态工具边界修正：`backend/report_template.mbt` 新增 `report_keyword_pattern`（转义 `\`、`%`、`_` 后按字面匹配关键字，修复报表运行/我的报表/模板列表关键字的通配符误匹配与尾部反斜杠导致的数据库模式错误）与 `report_query_checked`（查询串超过 1024 字符时以 `414 QUERY_TOO_LONG` 失败关闭，不再静默丢弃分页和筛选），报表列表/导出/通知/定时/对比处理器统一使用；`backend/report_export.mbt` 新增 `report_export_download_rejection`，导出下载按有效状态分别返回 `410 REPORT_EXPORT_EXPIRED`、`409 REPORT_EXPORT_NOT_READY` 与 `409 REPORT_EXPORT_FAILED`，不再把待生成/失败导出误报为过期，控制台错误字典同步中文提示；`backend/routes.mbt` 的 `once` 在资源型重放发现资源已删除时返回 `404 NOT_FOUND` 而非陈旧成功响应，MCP `tools/call` 对动态工具支持可选 HTTP `Idempotency-Key` 请求头（路由 `mcp/tool/<name>`，未携带时保持兼容），并复用同一资源可见性与工具 scope 复核。回归位于 `backend/report_wbtest.mbt` 与 `backend/ai_redteam_wbtest.mbt`。

- 报表定时任务 spec 回退与模板快照对齐：`backend/report_schedule.mbt` 新增 `report_schedule_fallback_spec`，定时任务保存时显式 `spec` 仍优先，否则引用保存报表时先采用保存报表冻结的 `spec` 快照，再回退到绑定模板当前 `spec`（与报表预览/创建入口顺序一致），修复从绑定模板的保存报表创建定时任务且请求省略 `spec` 时误用模板当前定义、丢弃保存报表定义的问题；`report_schedule_save_template_meta` 仅在冻结 `spec` 仍等于保存报表 `spec` 时沿用保存报表的旧模板版本/名称，显式改写 `spec` 时改为刷新为当前模板元数据，避免旧模板版本号/名称与新定义错配。回归 1 项及模板快照矩阵扩展位于 `backend/report_wbtest.mbt`。

- 报表运行模板快照与执行 spec 对齐：`backend/report_run.mbt` 新增 `report_run_template_meta`，队列运行引用保存报表时仅在实际执行的 `spec` 仍等于保存报表冻结 `spec` 时沿用其冻结模板版本/名称；显式传入或与模板合并后的不同 `spec` 改为记录当前模板版本/名称，缺失版本的旧行仍按字段回退，避免运行定义与模板快照错配。回归 1 项位于 `backend/report_wbtest.mbt`。

- 报表定时任务重绑定保存报表的 spec 与模板快照对齐：`backend/report_schedule.mbt` 新增 `report_schedule_update_spec`，定时任务更新将 `reportId` 切换到另一份保存报表且请求省略 `spec` 时不再沿用旧任务 `spec`（回退到新保存报表冻结 `spec` 或绑定模板 `spec`），仅保留同一保存报表引用上的元数据局部更新继承；`report_schedule_save_template_meta` 更新路径在冻结 `spec` 匹配新保存报表冻结快照时沿用其模板版本/名称快照（缺失字段按字段回退），否则维持既有任务快照或刷新为当前模板元数据，避免旧定义与新报表/模板版本名称错配。回归 1 项位于 `backend/report_wbtest.mbt`（同一引用继承、重绑定采用新报表 spec、显式 spec 优先、重绑定沿用保存报表快照与元数据局部更新保留快照）。

- 报表定时任务触发运行保留保存报表关联：`backend/report_schedule.mbt` 新增 `report_schedule_report_link`，调度器为每个接收人创建运行以及排队前拒绝产生的终态失败运行都透传定时任务冻结的 `report_id`；`backend/report_run.mbt` 新增 `report_link`/`report_run_report_link`，调度运行只把该关联写入来源列，不额外要求接收人拥有保存报表，显式请求级保存报表引用仍优先且非法历史关联会被丢弃，避免定时及失败运行丢失保存报表来源链路或损坏 UUID 写入；`apps/console/report-smoke.mjs` 补充关联保存报表的定时任务触发运行 `reportId` 与模板快照断言。回归 1 项位于 `backend/report_wbtest.mbt`，MoonBit 自动化回归更新为 native 431 项（backend 342）。

- 报表定时运行回写保存报表最近运行与旧版模板元数据回退：`backend/report_run.mbt` 新增 `report_saved_last_run_update_sql` 与 `report_saved_last_run_link`，所有保存报表 `last_run_id` 写入统一要求 `owner` 与 `department` 同时匹配，`report_create_run`、`report_my_refresh` 与调度器共用该守卫；`backend/report_schedule.mbt` 的 `report_scheduler_tick` 在队列创建成功或排队前拒绝落终态失败运行后，仅当接收人正是所关联保存报表的所有者且同部门时回写 `last_run_id`，使所有者的保存报表列表 `lastRun` 摘要反映其定时运行，其他接收人的运行只保留 `reportId` 来源关联而不覆盖或暴露所有者指针；`report_schedule_run_template_meta` 改为与保存报表/运行一致的按字段回退，旧版定时任务仅缺失版本或名称时保留已有字段并仅回退缺失字段，避免部分快照行抛出空模板名称或配错版本。回归 2 项位于 `backend/report_wbtest.mbt`（定时任务模板快照按字段回退、保存报表最近运行更新归属守卫），`apps/console/report-smoke.mjs` 补充关联保存报表的定时任务完成运行成为所有者保存报表 `lastRun` 且状态一致的断言，MoonBit 自动化回归更新为 native 432 项（backend 343）。


- 报表数值格式化精度与聚合排序修正：`backend/report_spec.mbt` 的 `report_round_int`/`report_format_number` 改用 `Int64` 定点缩放，修复金额类 KPI 超过约 2147 万被 `Int32` 截断为 `21474836.47`、定时异常基线（6 位小数）超过约 2147 被持久化为错误值、同环比百分比被截断的问题，负数与大额非货币指标同步保持完整；`backend/report_dataset.mbt` 新增 `report_aggregate_sort_compare` 并让聚合行按第一维度 `defaultSort` 使用码点字典序而非 shortlex；`backend/report_schedule.mbt` 的 `report_schedule_save_template_meta` 识别保存报表引用变化，重绑到新保存报表时即使冻结 `spec` 与旧任务相同也采用新保存报表冻结的模板版本/名称，仅引用与 `spec` 均未变化时保留任务自身快照。回归 3 项位于 `backend/report_wbtest.mbt`（大数格式化、聚合排序、重绑快照），MoonBit 自动化回归更新为 native 435 项（backend 346）。
- 报表中心模板授权、复制与目录可见性收敛：`backend/report_template.mbt` 的 `report_template_decision` 要求 `COPY` 同时具备 `VIEW`（仅显式 `COPY` 授权不再泄露摘要已隐藏的 `spec`）；`report_template_copy` 改为锁定源模板行读取（`report_template_row`），使 `sourceVersion` 与复制 `spec` 来自同一修订；`report_template_grant_delete` 新增 `report_template_grant_delete_allowed`，非系统管理员只能删除本部门范围的授权，不能移除管理员创建的全局或跨部门授权；`report_template_all_rows` 补齐显式授权可见性分支（含角色闭包），使 AI 模板目录与模板列表在跨部门显式授权上遵循同一权限规则。
- 定时任务运行冻结定义与保存报表引用保护：迁移版本 058（原文件 `058_report_run_schedule_snapshot.sql`，现位于 `migrations/baseline_bundle.sql`）为 `report_runs` 增加 `schedule_snapshot` 列并将 `report_schedules.report_id` 外键改为 `ON DELETE RESTRICT`；`backend/report_schedule.mbt` 在调度触发运行与排队前拒绝的终态失败运行中保存任务 `kind`/`name`/`template_id`/`spec`/`anomaly` 快照，`report_schedule_after_run` 与 `report_schedule_failure_notification_create` 使用运行冻结定义，若运行在途期间任务基线相关定义已变化则跳过旧定义的告警/通知/基线写入（元数据修改仍保留基线）；`report_saved_report_template_meta`、`report_schedule_run_template_meta` 与 `report_template_meta_for_binding` 在无模板绑定时将遗留版本/名称规范化为 `0`/空串；`report_my_delete` 新增 `report_saved_report_delete_guard`，保存报表仍被定时任务引用时返回 `409 REPORT_IN_USE`。回归 4 项位于 `backend/report_wbtest.mbt`，MoonBit 自动化回归更新为 native 439 项（backend 350）。
- 报表导出详情按源运行当前权限复核：`backend/report_export.mbt` 的 `report_export_view` 在向所有者返回导出元数据与受控下载地址前，改为与下载路径复用同一 `report_export_source_context` 复核（运行归属、Agent/能力导出授权、数据范围快照覆盖、导出列清单或历史数据集字段边界），撤权或数据范围收窄分别以 `403 REPORT_SCOPE_CHANGED`/`REPORT_EXPORT_DENIED` 失败关闭，不再只凭部门与原始导出记录放行；同部门审计员读取他人导出仍走受限元数据分支，不触发所有者复核也不获得文件内容。回归 1 项位于 `backend/report_wbtest.mbt`，MoonBit 自动化回归更新为 native 443 项（backend 354）。
- 导出受限元数据不暴露不可用下载地址：`backend/report_export.mbt` 新增 `report_export_viewer_view`，导出详情与导出列表统一经其生成对外视图——仅所有者保留 `downloadUrl`/`fileRef`，同部门审计员保持受限元数据分支且两者为空字符串，新增 `canDownload` 仅在所有者且有效状态为 `READY` 时为 `true`，避免审计员拿到必然 `403 REPORT_EXPORT_FORBIDDEN` 的下载地址（控制台按 `downloadUrl` 为空禁用下载按钮）；回归 1 项位于 `backend/report_wbtest.mbt`（所有者/审计员/过期导出视图矩阵），`apps/console/report-smoke.mjs` 补充审计员导出接口与列表断言，MoonBit 自动化回归更新为 native 444 项（backend 355）。
- 导出非可下载状态清理残留文件引用：`backend/report_export.mbt` 的公开导出视图仅在有效状态为 `READY` 时返回 `fileRef`，`report_export_viewer_view` 统一按 `owner && fileStatus=='READY'` 判定可下载，仅此时保留 `downloadUrl`/`fileRef`；所有者导出过期或处于 `PENDING`/`FAILED` 等非 `READY` 状态时同样清空 `fileRef` 与 `downloadUrl`，避免在后台到期清理前返回已不可用的下载引用，`canDownload` 与下载门禁保持一致；回归 1 项扩展位于 `backend/report_wbtest.mbt`（所有者过期视图携带残留下载字段时清空），MoonBit 自动化回归保持 native 445 项（backend 356）。
- 导出列表所有者源权限复核：`backend/report_export.mbt` 新增 `report_export_list_needs_source_check` 与 `report_export_list_item_view`，导出列表对所有者名下有效状态为 `READY` 的导出行按运行编号与导出列缓存并复用 `report_export_source_context` 复核源运行当前权限与字段边界；撤权或列越界时清空 `downloadUrl`/`fileRef`、`canDownload=false` 并返回 `sourceAccessDenied=true` 受限元数据，避免列表继续向已撤权所有者展示必然 `403` 的下载地址，审计员分支与非 `READY` 导出行保持原受限行为且 `sourceAccessDenied=false`；回归 1 项位于 `backend/report_wbtest.mbt`（所有者允许/拒绝、审计员与过期视图矩阵），MoonBit 自动化回归更新为 native 446 项（backend 357）。
- 定时与异常任务统一管理权限：`backend/report_schedule.mbt` 新增 `report_schedule_manage_allowed` 与 `report_schedule_list_predicate`，列表、创建、修改与删除统一要求任务所属部门的部门负责人（`catalog`/`org.manage`）或系统管理员；移除保存/删除中因前置管理门禁而不可达的 owner 分支，并让撤销管理角色后的历史创建人不再能通过列表或删除接口读取/销毁任务（列表返回空页且不泄露任务配置）。回归 2 项位于 `backend/report_wbtest.mbt`（同部门负责人/管理员允许、普通创建人与跨部门负责人拒绝、列表谓词不含 owner 分支），MoonBit 自动化回归更新为 native 448 项（backend 359）。
- 报表聚合同 Agent 多实体与跨 Agent 维度来源隔离：`backend/report_dataset.mbt` 的 `report_dimension_value` 改用 `report_primary_desc_source_field` 解析主来源字段，`sourceFields` 仅映射到其他实体/接口的维度不再回退到未限定 `sourceField` 读取主来源行同名未声明字段；`report_dimensions_for_row` 改为接收指标上下文并复用 `report_detail_dimension_matches`，对其他 Agent 或其他实体的维度在聚合分组中固定输出空值（保持分组键与维度列完整）而不读取主来源行，`report_project_detail_rows` 的维度列收集同样改用主来源字段解析，修复聚合结果 `aggregatedRows` 绕过既有明细投影白名单泄露跨实体字段的问题。回归 2 项位于 `backend/report_wbtest.mbt`（未映射 `sourceFields` 维度投影失败关闭、跨 Agent/跨实体/未映射维度聚合分组矩阵），MoonBit 自动化回归更新为 native 450 项（backend 361）。

- 报表筛选与字段白名单权限隔离：`backend/report_dataset.mbt` 的 `report_filter_matches` 与 `report_fetch_scoped_rows` 改用 `report_primary_desc_source_field` 解析筛选列，`sourceFields` 仅映射其他实体/接口时不再回退公开字段名读取主来源行，空解析结果失败关闭而不再匹配全部行；`report_detail_source_fields` 将能力推导的明细字段与已解析 `allowedFields` 求交，`backend/report_resolver.mbt` 新增 `report_field_scope_allowed` 并按指标 `permissionScope`/`metric_allowed`、维度与筛选 `permissionScope` 决定是否把描述符来源字段加入 `allowedFields`，防止缺少描述符权限的调用人通过 TABLE 列或导出读取被拒绝字段；`report_register_filter_def` 当时以 `field` 去重多 Agent 同名字段（后续迭代已改为按 Agent + field 隔离，见下方记录）。`backend/report_template.mbt` 新增 `report_template_owner_visible_predicate`，模板列表与 AI 模板目录的 `created_by`/`owner_id` 可见性仅对 `owner_type='PERSONAL'` 生效，历史创建人不能跨部门看到已转为部门模板的元数据；`report_template_versions_view` 改为接收模板编号并先执行 `console_only` 再读取模板行，消除非交互式调用人的模板存在性探测。回归 4 项位于 `backend/report_wbtest.mbt`，MoonBit 自动化回归更新为 native 454 项（backend 365），wasm 54 项。

- 报表定时任务保存输入严格类型校验：`backend/report_schedule.mbt` 新增 `report_schedule_request_text`/`report_schedule_request_int`/`report_schedule_request_bool`/`report_schedule_request_recipients`，仅在实际传入字段时解析——`enabled` 必须是 JSON 布尔、`hour`/`dayOfWeek`/`dayOfMonth` 必须是整数、`recipients` 必须是字符串数组、文本字段必须是字符串、`spec`/`anomaly` 仅接受对象或 null，`report_validate_anomaly` 同时拒绝非对象与非字符串 `severity`；非法类型统一返回 `422 REPORT_SPEC_INVALID`，不再把字符串/数字/布尔/数组静默转换或回落为默认值/继承值，省略字段的局部更新继承与显式 `0`/`false`/`[]`/`null` 语义保持不变。回归 1 项位于 `backend/report_wbtest.mbt`（类型矩阵与异常规则校验），`apps/console/report-smoke.mjs` 补充创建/更新路径非法类型 422 与通知订阅非布尔 `enabled` 断言，MoonBit 自动化回归更新为 native 455 项（backend 366）。

- 报表与模板写入接口请求字段严格类型校验：新增 `backend/report_request.mbt` 共享解析器 `report_request_text`/`report_request_id`/`report_request_texts`，并在 `backend/report_run.mbt`（`reports/save`、`reports/delete`、`reports/refresh`、`reports/cancel`、`reports/preview`、`reports/runs`、`reports/assistant:generate`/`:plan`）、`backend/report_template.mbt`（保存、复制、删除、发布、审核、授权保存）、`backend/report_export.mbt`（导出创建）、`backend/report_notification.mbt`（通知已读）与 `backend/report_schedule.mbt`（任务删除，并复用共享解析器替换原 `report_schedule_request_text` 实现）统一使用：文本字段必须是 JSON 字符串；标识字段先取 `id`、为空再取别名（`reportId`/`templateId`/`runId`/`scheduleId`/`notificationId`），任一侧为非字符串都失败关闭；字符串数组字段（模板授权 `actions`）拒绝非字符串元素；非法类型返回 `422 REPORT_SPEC_INVALID`，模板内容与生命周期接口返回 `422 REPORT_TEMPLATE_INVALID`，`null` 仍表示未传入以保留局部更新继承语义。修复非字符串 `id` 被静默当作空串使 `reports/save` 与 `report-templates/save` 落入创建分支而重复新建记录，以及非字符串 `description`/`businessType`/`ownerType`/`changeNote`/`subjectType`/`department`/`fileType`/`note`/`question` 被静默丢弃或替换为默认值的问题。回归 1 项位于 `backend/report_wbtest.mbt`，MoonBit 自动化回归更新为 native 456 项（backend 367）。

- 报表钻取与分页请求严格类型校验：`backend/report_request.mbt` 新增 `report_request_int`/`report_request_object_or_null`；`backend/report_run.mbt` 的 `reports/runs/{id}/drilldown` 要求 `dimension`/`value`/`metric` 为 JSON 字符串、`filters` 仅接受对象或 `null`、`page`/`pageSize` 为整数（拒绝字符串/布尔/数组/对象/小数与超出 Int32 范围的值，`null` 与缺省沿用默认值），非法类型返回 `422 REPORT_SPEC_INVALID`，不再把非字符串折叠为 `""` 或把非法页码静默回落默认页；`backend/report_template.mbt` 的 `report_query_int` 对列表与数据集分页参数（`page`/`pageSize`，覆盖 `reports/runs`、`reports`、`report-templates`、`report-exports`、`report-schedules`、`report-notifications` 与 `reports/runs/{id}/dataset`）只接受 1–10 位十进制正整数，空值、非数字、0/负数、小数与溢出值返回 `422 REPORT_SPEC_INVALID`，不再静默回落默认值；既有分页上限截断（50/100）保持不变。回归 1 项位于 `backend/report_wbtest.mbt`（类型矩阵与查询参数矩阵），MoonBit 自动化回归更新为 native 457 项（backend 368）。

- 报表草稿与保存字段严格类型校验：`backend/report_request.mbt` 新增 `report_request_object`/`report_request_array_or_null`/`report_request_required_text`；`backend/report_run.mbt` 的 `reports/save` 要求 `spec` 仅对象或 `null`、`filters` 仅对象或 `null`、`templateVersion` 为整数、`name` 为非空字符串且长度受限，`reports/preview` 与 `reports/runs` 要求 `spec`、`filters`、`dataScope` 仅对象或 `null`，`metrics`/`dimensions`/`visualizations` 仅数组或 `null`，`name` 为字符串，`reports/refresh` 校验 `filters` 类型，`reports/assistant:generate` 在模型调用前校验 `templateId`/`conversationId`/`question` 类型；`report-templates/grants/*`、`report-schedules/save` 与通知订阅的必填文本字段统一走共享严格解析器并返回端点错误码。修复非对象 `spec` 在带模板时被静默替换为模板定义、非对象 `filters` 被静默替换为空对象、`assistant:generate` 非字符串 `templateId` 绕过模板分支、以及必填字段 `required()` 对非字符串返回 `INVALID_*` 错误码的问题。回归 1 项位于 `backend/report_wbtest.mbt`（对象/数组/必填文本类型矩阵），MoonBit 自动化回归更新为 native 458 项（backend 369）。
- 报表模板列表 SQL 与筛选边界修复：`backend/report_template.mbt` 抽出 `report_template_grant_exists_predicate`、`report_template_list_visibility_predicate`、`report_template_list_filter_predicate` 与 `report_template_list_visible_sql`，修复模板列表 `visible` CTE 多出一个右括号导致 PostgreSQL 语法错误（`422 INVALID_SQL`）以及 SQL 中 `AND` 优先级使 `ownerType`/`status`/`keyword` 仅作用于显式授权分支的问题；`backend/report_run.mbt` 新增 `report_run_detail_spec_view`，所有者在当前权限被撤销（`accessDenied`）时运行详情与受限审计员一样仅返回安全 spec 元数据，不再泄露历史指标/维度/筛选/可视化字段键。回归 2 项位于 `backend/report_wbtest.mbt`（列表 SQL 括号配平与过滤分组、所有者撤权 spec 投影矩阵），`apps/console/report-smoke.mjs` 补充模板列表执行与筛选断言，MoonBit 自动化回归更新为 native 460 项（backend 371）。

- ReportSpec 与 Agent 报表能力嵌套字段严格类型校验：`backend/report_spec.mbt` 新增 `report_spec_text`/`report_spec_required_text`/`report_spec_optional_int`，对 ReportSpec 的 `schemaVersion`/`name`/`description`/`agentBindings`（`agentId`/`capability`/`version`）/`dataScope.type`、筛选字段与运算符、指标 `code`/`aggregation`、图表 `type`/`x`/`y`/`limit`/`pageSize`/`title` 与对比项 `metric`/`type`，以及 Agent 报表能力的 `defaultDataScope`/`ownerField`/`departmentField`/`sourceExecution`（`type`/`kind`/`interfaceId`/`ownerField`/`departmentField`）、实体字段、指标字段/表达式/行过滤、维度与筛选（含 `permissionScope`/`sourceField`/`transform`/`operators`/`operator`/`operation`/`label`/`dataType`）执行严格 JSON 类型校验：非字符串或非整数类型返回 `422 REPORT_SPEC_INVALID`/`REPORT_AGENT_CAPABILITY_INVALID` 而不是经 `s()`/`required()`/`n_from_json()` 静默折叠为空串、默认作用域或截断整数；修复非字符串 `permissionScope` 退化为空作用域使维度/筛选字段权限门禁失效，以及非字符串指标 `field` 被静默清空后按 0 计算口径、非字符串 `name` 等返回 `INVALID_*` 错误码的问题；可选字段的缺省/`null` 继承语义保持不变。回归 2 项位于 `backend/report_wbtest.mbt`，MoonBit 自动化回归更新为 native 462 项（backend 373），wasm kernel 40 项。

- 定时任务日期与服务能力允许值输入校验：`report_schedule_request_int` 对定时字段先校验 Int32 数值范围再转换，超出范围/小数/非数值仍返回 `422 REPORT_SPEC_INVALID`；显式 `dayOfMonth: 0` 不再静默改写为 `1`，按 `1–28` 范围返回 `422 REPORT_SPEC_INVALID`（省略该字段的局部更新对历史遗留 `day_of_month=0` 行仍归一化为 1）；Agent 报表能力维度 `allowedValuesSource` 仅接受 `null`、最长 200 字符文本或最多 100 个非空字符串（每项最长 120 字符）数组，非字符串元素或错误类型返回 `422 REPORT_AGENT_CAPABILITY_INVALID`，文本禁止内容沿用 `REPORT_SPEC_FORBIDDEN`。回归 1 项新增、2 项扩展位于 `backend/report_wbtest.mbt`，MoonBit 自动化回归更新为 native 467 项（backend 378），wasm 62 项。

- 多 Agent 同名字段权限隔离：`backend/report_resolver.mbt` 的筛选定义改为按 `agentId + field` 分别登记与查询（`report_find_filter_def`），解析阶段对每个被选定指标所属 Agent 校验筛选运算符与 `permissionScope`，执行阶段 `report_fetch_scoped_rows` 只使用当前来源 Agent 的描述符，修复低权限 Agent 的同名筛选定义以空作用域覆盖目标 Agent 描述符、进而按目标来源行筛选或投影被拒绝字段的问题；解析上下文为每个 Agent 维护独立授权字段清单并挂载到已解析指标的 `sourceAllowedFields`，`backend/report_dataset.mbt` 的 `report_detail_source_fields` 改按主指标来源 Agent 清单求交，`report_visible_dataset_keys` 与 `report_dataset_visible_unit_metadata` 对多指标来源取授权字段交集（无来源清单的旧上下文回退并集），避免另一 Agent 的同名字段授权把被拒绝字段带出明细、历史数据集或导出。回归 2 项新增、1 项改写位于 `backend/report_wbtest.mbt`（按 Agent 隔离的定义查询与跨 Agent 无回退、来源白名单阻止同名字段污染及多源历史字段交集），MoonBit 自动化回归更新为 native 469 项（backend 380），wasm kernel 40 项。

- 多 Agent 同名指标/维度编码歧义与历史畸形权限范围失败关闭：`backend/report_resolver.mbt` 不再按首个绑定 Agent 去重保留指标与维度定义，新增 `report_find_unique_by_code` 在解析阶段对选中的指标与维度编码要求跨绑定 Agent 唯一，重复定义返回 `422 REPORT_SPEC_INVALID`，避免首个 Agent 的定义遮蔽其他 Agent 的权限范围、分组/钻取门禁或来源映射；新增 `report_scope_allowed`/`report_descriptor_scope_allowed` 对读取路径的存储权限范围执行严格 JSON 类型判定，可选描述符缺省/`null`/空串仍按无额外范围处理，非字符串等历史畸形值（如数字、数组、对象）一律拒绝而不是经 `s()` 折叠为空作用域后放行，指标必填权限范围同样拒绝空值/非字符串。回归 2 项位于 `backend/report_wbtest.mbt`，MoonBit 自动化回归更新为 native 471 项（backend 382），wasm kernel 40 项。

- 报表目录与规则规划器权限范围失败关闭：`backend/report_planner.mbt` 的 `report_visible_agents` 不再在能力维度/筛选上以 `s(permissionScope)` 折叠非字符串历史畸形权限范围后因空串放行，改为复用 `report_descriptor_scope_allowed` 的可选描述符门禁（缺省/`null`/空串视为无额外范围，字符串按 `allowed`，其余类型拒绝）；指标目录改用非空字符串强校验的 `report_visible_metric_descriptor`，不再让系统管理员因 `allowed(a, "")` 命中而看到解析器会拒绝的畸形指标。回归 1 项位于 `backend/report_wbtest.mbt`，MoonBit 自动化回归更新为 native 472 项（backend 383），wasm kernel 40 项。
- ReportSpec KPI 指标引用白名单校验：`backend/report_spec.mbt` 的 `report_validate_spec_shape` 对 KPI 可视化逐项要求指标编码属于同一 spec 已选 `metrics`（并与 `LINE`/`BAR` 的 `y` 轴指标门禁一致），未选择或未知指标编码返回 `422 REPORT_SPEC_INVALID`，不再让模板或运行写入后在前端渲染空 KPI 卡片或绕过声明的指标边界。回归 1 项位于 `backend/report_wbtest.mbt`，MoonBit 自动化回归更新为 native 473 项（backend 384），wasm kernel 40 项。
- 报表筛选值形态与指标/维度编码互斥校验：`backend/report_spec.mbt` 新增 `report_filter_value_scalar` 与 `report_validate_filter_value_shape`，要求 ReportSpec 筛选与能力指标 `rowFilter` 的值形态与操作符一致——`BETWEEN` 精确两项标量边界、`IN` 为标量数组（保留 `{{ authorizedSubordinates }}` 动态变量字符串，解析后可为空数组）、其余标量操作符拒绝数组。此前 `CONTAINS`/范围比较等标量操作符接受数组后会在执行期按空文本比较（`CONTAINS` 对所有非空行恒真、范围比较放行全部行），现在分别以 `422 REPORT_SPEC_INVALID`/`422 REPORT_AGENT_CAPABILITY_INVALID` 失败关闭；`backend/report_dataset.mbt` 的 `report_filter_matches` 对历史遗留形态不匹配的筛选同样返回不匹配而非放行，变量解析后仍正常比较。同时禁止指标与维度编码冲突：能力声明拒绝 `metrics`/`dimensions` 同码（避免聚合行与明细投影的同名字段互相覆盖），ReportSpec 拒绝把同一编码同时选为指标与维度。回归 3 项位于 `backend/report_wbtest.mbt`，MoonBit 自动化回归更新为 native 476 项（backend 387），wasm kernel 40 项。

- 动态工具 DSL 队列前严格校验：`backend/dynamic_tools.mbt` 的 `validate_tool_code` 在生成/重验/沙箱与调用执行前统一拒绝畸形定义——`requestSchema` 复用闭合 MCP schema 规则提前校验（嵌套 `required` 必须为字符串数组、非字符串 `type` 失败关闭，错误码统一为 `422 TOOL_SCHEMA_INVALID`/`TOOL_SCHEMA_DEPTH_LIMIT`），`project.fields` 必须是 1–20 个非空安全字符串（此前 `strings()` 把非字符串元素折叠为空字段静默接受），`interface` 步骤的 `as` 别名不得重复（`422 TOOL_RESULT_DUPLICATE`），且 `project`/`limit` 必须出现在至少一个 `interface` 步骤之后（`422 TOOL_TRANSFORM_ORDER`），避免首个下游接口调用已发起后才因定义本身无效而失败；`dynamic_tool_mcp_schema` 同时拒绝非字符串 `type` 与非数组/非字符串元素的 `required`（此前 `arr()`/`strings()` 折叠为 `[]` 静默放行）。回归 1 项位于 `backend/domain_wbtest.mbt`（投影字段/步骤顺序/重复别名/畸形 schema 矩阵），MoonBit 自动化回归更新为 native 477 项（backend 388），wasm kernel 40 项。

</details>

## 身份、角色与绑定生命周期加固（迁移 063）

- `bridge.bindings.base_scopes` 单独保存登记时的基础授权，`base_scopes_initialized` 区分“未初始化”和“明确为空的基础授权”，避免空基线吸收旧角色权限。console 绑定的 `person_scopes`、`client_scopes`、`agent_scopes` 统一按“基础授权 + 当前 `org_assignments` 角色闭包”重算，角色升级、降级和角色定义编辑不再只更新其中一个数组。 `deploy/enroll.sql` 同步写入登记基线；历史外部绑定首次同步即使有效权限不变也会固化基线，仅元数据初始化不递增 epoch；后续无变化同步不再更新绑定，降级不会把旧角色权限残留为基线。
- `bridge.apply_console_role_binding` 只从当前授权和角色表计算闭包，不接受调用方提交任意权限数组；`activate_console_binding` 只允许显式授权后的外部 console 身份恢复访问；`revoke_console_binding` 与 `personnel_sync_console_state` 只停用绑定，不放大权限。撤权主部门授权时同样停用绑定，旧 Bearer/OIDC 身份不再可用。
- 根管理员身份为 `system_admin(a)`（console 且 `subject='admin'`），不再与 `catalog` 业务配置权限混同。非根配置管理员只能管理普通账号，不能修改 `admin` 或其他高权限账号，不能授予 `catalog`，也不能编辑超出自身委派上限的角色。部门负责人仍只能管理本部门普通成员。
- 密码修改/重置会轮换登录 token，并在同一事务中删除该用户的 `oidc_sessions`。生产模式人员密码由企业 SSO 管理，控制台不再提供无效的生产密码设置和重置入口；本地演示保留 bcrypt 密码登录。
- `personnel.subject` 保留 IdP 原始大小写并支持常见 `sub` 格式，长度 2–128、以字母或数字开头、不能包含空格或控制字符；`lower(subject)` 唯一索引避免本地登录别名歧义。OIDC 原生登录与 MCP JWT 默认均使用 `sub`，Compose 增加 `OAUTH2_PROXY_OIDC_USER_ID_CLAIM=sub`，代理的 `X-Auth-Request-User` 与原生登录主体保持一致。
- 已有外部 console 绑定可通过“人员管理”纳管；非 console（MCP/Agent）同名绑定不再阻止人员创建。仅 active 且未过期的 `catalog` 绑定参与受保护账号判定，失效历史绑定不会永久锁定普通员工。
- 人员保存后绑定同步改为集合查询加状态收敛两次数据库往返。人员/角色目录的特权计算使用轻量字段，部门负责人目录查询继续在 SQL 中限定本部门，避免为页面展示拉取全部完整授权行。
- 新增 `apps/console/security-lifecycle-smoke.mjs`，由 `npm run test:personnel` 在隔离实例中执行，覆盖非根 `catalog` 提权拒绝、主部门撤权、SSO 角色升级/降级/角色编辑、首次无变化同步的登记基线、显式空基线与后续降级、OIDC 会话撤销、失效绑定、外部身份纳管及大小写敏感主体。
- `/api/v1/me` 身份响应查询合并：新增 `backend/me.mbt` 的 `me_bundle_sql()` 与 `me_view()`，用单条 SQL 合并 `displayName`、console 部门列表、`settings`（保留 `for share` 锁）、`setup_state` 完成标记与当前模型供应商选择；`/api/v1/me` 由按分支 5–8 次 SELECT 降为固定 2 次（能力目录 `catalog` 保持独立查询以继续在进程内按权限过滤），`backend/model_config.mbt` 新增 `model_config_from_row()`/`model_current_row()`/`model_provider_list_sql()`，`/model-status` 由 1–3 次降为 1 次，`/model-config`（含供应商列表）由 2–4 次降为 1 次；供应商选择合并为 `order by (p.status='active') desc,p.is_default desc,p.created,p.id limit 1`，保持“优先 active、无 active 回退任意供应商、无供应商回落环境变量”的原语义与 `source`/`canManage`/`usable` 字段；回归 4 项位于 `backend/me_wbtest.mbt`，backend 测试总数更新为 490 项。
- `/api/v1/metrics` 运行监控读取合并：新增 `backend/metrics_bundle.mbt` 的 `metrics_endpoint_sql()`，用一条 SQL 将运行时快照、告警投递汇总、模型月度用量聚合与已持久化的告警 Webhook 状态合并为单次查询（内层复用现有 `metrics_snapshot_sql()`、`alert_delivery_summary_sql()`、`model_usage_sql()`，Worker 告警循环与独立读取不变），运行监控自动刷新（5–60 秒）每次由 4 次 SELECT 降为 1 次；`backend/alert_dispatch.mbt` 抽出 `alert_delivery_summary_sql()` 与纯函数 `alert_webhook_status_from_stored()`，`backend/cost_governance.mbt` 抽出 `model_usage_sql()` 与纯函数 `model_cost_view()`，保持 `alertDeliveries`、`modelBudgetMicros`、`modelCost`、`alertWebhook` 字段与回退规则不变；回归 4 项位于 `backend/metrics_bundle_wbtest.mbt`，backend 测试总数更新为 494 项。

- 外部接口契约现支持 `GET`、`POST`、`PUT`、`DELETE`，迁移 `064_expand_http_methods.sql` 同步放宽数据库约束；非 GET 请求保留 JSON 请求体，写操作仍必须经过预检与审批，不支持的方法继续返回 `METHOD_INVALID`。

- 服务目录新增可编辑 `description` 服务用途字段（迁移 `065_service_descriptions.sql`），服务卡片与接口清单同时展示业务名称、用途和技术路径；导入草稿保持技术契约不变。

- 模块目录不再直接展示 `ps`、`cs`、`pm` 等包名缩写，改为中文模块名称、业务用途和接口数量，并保留模块编码；接口清单标题同步使用中文模块名。

- 服务与接口目录新增服务、模块和接口三级模糊检索及固定窗口分页，支持跨服务接口结果跳转，以及按方法、动作、状态组合筛选；搜索在已加载目录内完成，不向 MES 发起额外请求。

- 服务目录分页窗口与三列卡片布局统一为每页 9 个服务，模块目录每页 8 个、跨服务接口结果每页 8 条、模块内接口每页 12 条。

- AI 业务规划新增 MES 来源系统隔离：当问题明确指向 MES 时，禁止用其他系统的订单指标代替；已发现但尚未启用的 MES 草稿接口会返回应用授权与参数审核提示，不再错误进入其他业务系统或通用编排。

- 服务认证新增 `oauth2-password`：在服务编辑页配置 Token 地址、客户端 ID/Secret、UAT 账号密码及 Basic/body 客户端认证方式，配置加密保存；MoonBridge 自动获取、缓存和刷新 Token，接口调用自动携带 Bearer Token，失败返回 `OAUTH2_CONFIG_INVALID` 或 `OAUTH2_TOKEN_FAILED`。

- 服务目录新增服务级授权配置：管理员在具体服务的“授权配置”中按业务模块维护业务人员权限、部门负责人追加权限和启停状态；后端在同一事务内生成或更新两个服务角色及任务协调、业务执行、结果汇总三个共享 Agent，并校验权限项必须属于当前服务、合并权限不超过 200 项。服务接入和角色生成均不会自动分配员工，成员授权仍在现有“组织与授权”页面完成；草稿接口只预授权，不自动发布。重复保存保留服务 Agent 的模型配置及角色显式拒绝规则。

- MES 网站账号认证新增 `mes-website`（迁移 `067_mes_website_auth.sql`）：服务编辑页只需配置 MES 网站地址、租户 ID、网站账号和密码，不再需要 OAuth2 Client Secret。后端按 MES 网页协议读取公钥与租户随机参数，使用 PostgreSQL bcrypt 和 RSA PKCS#1 v1.5 完成密码加密，自动获取 accessToken/refreshToken、缓存并在过期时刷新；凭据加密保存，目录与 AI 响应不返回秘密。网站认证地址与业务服务 Base URL 分离，认证失败不会保存为“已验证”状态。

- 正式 Agent 与自适应编排（迁移 `068_agent_entitlements.sql`）：管理员可在权限内生成临时只读编排，失败时最多自动修订两次并保留完整证据；成功任务可经“审核并发布”形成带业务分类、输入输出契约、执行预算和审批记录的正式 Agent。发布不自动授权，角色在“组织与授权”中按 Agent 而不是接口获得能力。普通员工的模型目录、规划输入和执行步骤均限定为已分配 Agent 的发布定义；历史接口权限按角色迁移为历史能力 Agent，避免升级后失去原能力。服务侧授权与文档导入同步生成能力 Agent，写操作仍须独立审批。

- Agent 执行内核补齐：正式 Agent 的固定步骤直接驱动运行，模型只能补充参数，不能替换接口、Agent、依赖或绑定；查询与写入步骤按任务动作分离。执行器按发布预算分页读取并校验页数、记录数、超时和修订次数，按输出契约计算 `count`、`distinctCount`、`sum`、`avg`，返回实际指标、页数、记录数与完整性。迁移 `069_agent_delegation_contracts.sql` 将 Agent ID 和接口 ID 写入短期委托凭证，使只有 Agent 授权、没有直接接口 scope 的用户也能通过 Worker、委托签发、接口执行和结果读取的完整链路。
