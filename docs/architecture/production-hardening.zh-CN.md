# MoonBridge 生产化全量设计与实施路线

> 版本：Hardening Design 1.2 / MoonBridge 0.4.2  
> 日期：2026-12-20  
> 适用范围：Web P1 主应用、MoonBit P0 内核、连接器、Agent、RAG、集成任务与运行基础设施。

## 0. 文档目的与当前状态

本设计的目标不是继续增加演示功能，而是将 MoonBridge 演进为一个在真实企业数据环境中具备以下性质的系统：

1. **权限结论唯一**：所有入口使用一致的权限语义，异常时默认拒绝。
2. **写入结果可信**：高风险操作可预览、可审批、可追踪，超时后不会盲目重放。
3. **任务可以恢复**：进程重启、重复投递和 Worker  failover 不造成重复写入。
4. **租户真正隔离**：数据库、缓存、向量、对象、队列、会话和证据使用同一租户边界。
5. **能力可以配置扩展**：新增业务领域不依赖修改关键词路由或专用规划器。
6. **运行可以治理**：有可观测性、容量控制、备份恢复、发布门禁和审计保留机制。

### 本次已落地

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
- 当前共 95 项自动化测试，其中原有 53 项作为兼容基线。

### 尚未完成，不得视为生产能力

- OIDC、完整多租户数据模型和跨所有模块的租户查询改造。
- MoonBit 与 Web 的统一策略决策点及跨语言一致性测试。
- 更多外部业务系统的专用补偿契约与目标环境验证。
- 完整多租户数据面迁移、KMS/Vault 和目标环境高可用、渗透、容量与容灾验收。
- 通用语义规划器、KMS/Vault、审计防篡改、完整可观测性和生产部署验收。

## 1. 设计原则

### 1.1 Default deny

接口、主体、Agent、记录、字段、租户、策略版本或身份版本无法确认时，结果必须是拒绝，而不是降级为允许。

### 1.2 模型没有授权权力

模型可以提出计划，但不能直接授予权限、改变数据范围、选择绕过 Gateway 的执行路径或宣告写入成功。

### 1.3 不猜测现实状态

老系统超时后，如果无法区分“未执行”和“已执行但响应丢失”，状态只能是 `UNKNOWN`。恢复流程只能查询和对账，不能直接重放 Commit。

### 1.4 安全控制尽量靠近执行点

菜单隐藏和路由守卫用于用户体验，Gateway 才是最终执行边界。所有 Agent、MCP、会话和集成任务最终都必须经过 Gateway。

### 1.5 显式降级

降级必须可配置、可观测、可审计。影响数据一致性的组件不得以本地存储静默替代集群主存储。

## 2. 目标架构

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

### 2.1 模块职责

- **接口层**：协议解析和认证上下文，不实现业务权限。
- **业务层**：用例编排，不直接拼接下游业务响应。
- **安全层**：唯一权限语义，输出结构化决策。
- **操作层**：持久化任务和写操作状态机。
- **Gateway**：执行前、执行中、执行后的安全校验。
- **基础设施层**：数据库、队列、缓存、模型和对象存储适配。

## 3. 统一权限与身份设计

### 3.1 标准安全上下文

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

### 3.2 权限计算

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

空数组表示“不限制”，不表示“禁止所有字段”。如果用户和 Agent 都有明确白名单但交集为空，则返回 `FIELD_PERMISSION_DENIED`。

### 3.3 单一决策点实施策略

目标接口：

```text
authorizeCapability(context, capability, resource?)
authorizeInterface(context, interfaceCode, record?)
effectivePermissions(context)
```

短期以 Web 权限服务为数据面基线，逐步纳入管理面能力校验；MoonBit 内核保留高风险写操作参考语义。中期可编译为 WASM 作为统一 PDP，但在切换前必须运行共享测试向量。不能仅因两套实现各自测试通过就认定等价。

### 3.4 正式身份

- OIDC Authorization Code + PKCE；机器客户端使用 OAuth Client Credentials。
- 可选 SAML、MFA、SCIM。
- 会话保存租户、用户、认证 epoch、过期时间和撤销状态。
- 生产启动禁止默认账号、默认密码和演示免密入口。
- 权限、角色、部门或用户状态变化时递增 epoch，旧会话和长任务在下一执行步骤失效。

## 4. 多租户数据设计

### 4.1 边界

租户上下文必须覆盖：

- SQL 表主键、唯一键、外键和查询；
- Redis key、Qdrant collection/point、MinIO key；
- RabbitMQ exchange/routing key/message；
- 模型供应商、API key、知识库、记忆、会话和证据；
- Agent、任务、审批、操作、对账和审计。

### 4.2 数据模型迁移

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

### 4.3 隔离验收

两个租户创建相同本地 ID、接口编码、用户名和文档名，验证列表、直接读取、分页总数、搜索、缓存、导出、后台任务和异常消息均不泄露对方数据。

## 5. 高风险写操作状态机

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

### 5.1 Dry Run 输出

- `operationId`、`dryRunId`、`paramsHash`；
- 目标记录和 `baseVersion`；
- 规范化参数及字段差异；
- 风险等级、影响范围和审批要求；
- 过期时间、接口合同版本和策略版本。

### 5.2 审批绑定

审批至少绑定：租户、用户、Agent、任务、接口、合同版本、参数哈希、数据版本、Dry Run ID 和有效期。

任一绑定项变化后审批失效。R3 操作默认双人审批并禁止自审自批。Kill switch 分为停止新任务、停止 Dry Run、停止 Commit、停止指定能力。

### 5.3 对账和补偿

- `UNKNOWN` 禁止自动重放。
- 对账适配器只能调用状态查询，不得调用 Commit。
- 只有明确 `NOT_EXECUTED` 才允许重新进入新审批或按策略重试。
- 补偿是独立业务操作，需要独立权限、审计和状态机。
- 自动补偿不得用于结果未知的操作。

## 6. 持久化任务与 Worker

### 6.1 需要新增的持久化字段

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

### 6.2 领取与 fencing

1. Worker 在短事务内原子领取到期/排队任务。
2. 数据库递增 fencing token 并返回。
3. 每次状态更新、步骤写入和证据提交都检查 token。
4. 心跳只延长仍属于当前 Worker 且 token 匹配的租约。
5. 过期 Worker 即使网络恢复也不能继续写入。

### 6.3 重试矩阵

| 情况 | 默认动作 |
|---|---|
| 参数、Schema、权限错误 | 不重试 |
| 查询限流/临时不可用 | 有界指数退避 + jitter |
| 明确未执行的写入 | 按接口策略重试，沿用操作身份 |
| Commit 超时/连接中断 | UNKNOWN，只查询对账 |
| 审批或权限版本变化 | 停止并重新校验 |
| 超过重试预算 | Dead Letter + 人工处理 |

### 6.4 故障注入验收

在调用前、下游已写但响应前、响应后保存前、证据归档前分别终止进程；验证无重复业务写入，且任务最终进入可解释状态。

## 7. 通用能力语义与规划器

### 7.1 能力描述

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

### 7.2 规划流程

1. 提取业务目标、实体、指标和时间范围。
2. 仅使用当前用户与 Agent 权限交集内的能力。
3. 根据实体关系生成候选 DAG。
4. 静态校验输入解析、依赖、循环、基数、聚合和副作用。
5. 信息不足时提出澄清，不猜测客户、记录 ID 或金额。
6. 高风险写操作进入 Dry Run，不直接进入执行。
7. 保存计划版本、能力版本和权限快照。

### 7.3 通用性验收

新增“供应商—采购单—入库单”领域，只增加配置和映射，不修改规划器源码，即可生成查询 DAG。模型不可用时的确定性回退结果必须可解释。

## 8. 连接器与凭证安全

### 已有基础

origin allowlist、路径 origin 复核、权限头下传、响应行级复核、Schema 校验、超时和大小限制。

### 目标补充

- KMS/Vault、按租户密钥、密钥轮换、短期 OAuth Token。
- mTLS、私有 CA、出口代理、服务级网络策略。
- DNS/IP 策略覆盖 IPv4、IPv6、内网保留地址和 DNS 重绑定。
- 重定向逐跳校验或全部禁止。
- 流式响应限制、解压后大小限制、内容类型和 JSON 深度限制。
- 服务级并发、限流、熔断、舱壁隔离和故障恢复测试。
- `x-moonbridge-*` 只能由 Gateway 生成，自定义头不得覆盖。
- 秘密不得进入 URL、日志、模型上下文、异常详情和证据文件。

## 9. AI、RAG 与 MCP 安全

### 9.1 信任边界

系统指令、用户输入、知识文档、工具输出、远程网页和 MCP 元数据必须分别标记。后五类均按不可信数据处理，不得修改策略或授权新工具。

### 9.2 数据生命周期

文档导入、切分、向量、缓存、记忆、上下文快照和证据下载使用同一租户与数据范围。文档删除、权限收窄、向量模型变化时必须同步失效或重建。

### 9.3 评测集

- 任务、工具和参数选择准确率；
- 数字汇总与真实接口结果一致率；
- 权限和跨租户拦截率；
- 提示词注入与数据外泄拦截率；
- RAG 召回、引用正确性和无答案拒答率；
- 模型超时、错误 Schema 和不可用时的降级行为。

## 10. 审计与证据

每条操作证据关联：`requestId`、`runId`、`stepId`、`operationId`。

保存用户、Agent、任务、接口、策略、模型和映射版本，以及规范化输入、决策、结果摘要和错误分类。秘密只保留引用 ID，敏感字段只保存脱敏值或哈希。

目标存储：

- 追加写审计 + 哈希链或外部 WORM；
- 证据文件 SHA-256、签名和可信时间；
- 保留策略、归档、法律保全、到期删除；
- 导出证据的离线完整性校验工具。

## 11. 可观测性与降级矩阵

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

## 12. API 与兼容性规划

本轮已新增前四个写操作 API；对账、任务重试和时间线仍为后续规划：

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

## 13. 测试与发布门禁

### 必测类别

1. 现有 API 与浏览器回归。
2. 权限属性测试：主体、规则、范围、字段和租户随机组合。
3. 跨租户隔离：SQL、缓存、向量、对象、队列和证据。
4. 并发：重复请求、重复消息、双 Worker、审批与撤销竞态。
5. 故障注入：进程终止、超时、网络分区、响应损坏和队列重复。
6. 安全：SSRF、重定向、身份头覆盖、提示词注入、恶意 MCP、凭证泄露。
7. 迁移：备份、升级、回滚、恢复演练。
8. 容量：大响应、长任务、知识库规模、分页、限流和多实例。

### 阶段门禁

- 所有安全与故障注入测试通过。
- 无默认秘密和高危依赖。
- 备份恢复达到既定 RPO/RTO。
-  UNKNOWN 有明确处理人和处理时限。
- 发布产物具有 SBOM、漏洞扫描和完整性校验。

## 14. 分阶段实施清单

### 阶段 A：安全基线（本次开始）

- [x] 生产配置失败关闭。
- [x] 认证服务内部禁止非演示环境免密。
- [x] 字段权限并集/交集与 Gateway 投影。
- [x] 核心权限对象租户一致性检查。
- [x] 身份头防篡改、重定向阻断、流式响应限长。
- [x] 对应安全测试。
- [ ] 管理面与数据面统一 Security Facade。
- [ ] OIDC 与完整租户迁移。
- [ ] MoonBit/Web 共享权限测试向量。

### 阶段 B：可靠写入与恢复

- [x] 内部 Repository Web Dry Run/Approval/Commit 状态机。
- [x] 持久化 Worker、原子领取、租约和 fencing。
- [x] HTTP 写入 Dry Run 契约、outbox 和只读步骤级恢复。
- [x] 内部写操作 UNKNOWN 对账器与写操作中心。
- [x] 内部 CRUD 契约化补偿与冲突测试。
- [ ] Kill switch 和更多跨进程故障注入测试。

### 阶段 C：企业试点

- [ ] KMS/Vault、mTLS、DNS/IP 网络策略。
- [x] 审计哈希链与在线完整性验证。
- [ ] 审计归档、保留策略与离线校验。
- [ ] OpenTelemetry、告警、容量、备份恢复。
- [ ] AI/RAG/MCP 专项评测与红队测试。

### 阶段 D：规模化与产品化

- [x] 通用能力语义目录与动态 DAG。
- [ ] 连接器 SDK、合同兼容检查和迁移工具。
- [ ] 审批、对账、运维和审计角色工作台。
- [ ] 多实例高可用、灰度发布和成本治理。

## 15. 完成定义

只有阶段 A、B、C 的未完成任务全部通过验收，才能将系统标记为“企业生产候选版本”。配置外部 provider、存在管理页面或单次演示成功，都不能替代故障恢复、安全隔离和运维验收。


工业权限模型详见[组织与权限模型](industrial-iam.zh-CN.md)。
