# 03 · 数据设计、API 与 MCP 契约

[返回方案总览](README.md) · [状态机](02-execution.md)

本章定义首版研发边界和关键报文，路径为目标设计。实施时将字段类型、枚举、鉴权和错误固化为 OpenAPI、JSON Schema 和数据库迁移。旧版路由不作为新协议别名。

REST 和 MCP 适配器均使用 MoonBit，分别解析协议后转换为相同的用例输入。复用内核的严格 JSON 解析与边界检查，独立定义 v1 业务报文和 MCP 协议结构。明确区分字段缺失、显式空值和零。金额以十进制字符串传输，数据库整数与时间戳在 MoonBit 适配层做范围检查。用同一批正确与错误报文验证 Schema、MoonBit 解码器和前端类型的兼容性。

## 1. 数据模型

每个部署绑定唯一企业，环境独立数据库和密钥。业务记录带 `tenant_id`，复合外键同时验证企业归属。服务端从已验证上下文注入企业，不接受用户切换。以下表省略通用主键、企业、创建时间、创建人和更新时间。可变对象带单调递增的 `revision`，时间按 UTC 存，业务时区另存。

| 领域与表 | 关键字段 | 约束或索引 |
|---|---|---|
| principals / clients / agents | issuer、subject、client_id、owner、active、auth_epoch | 身份源与主体组合唯一，应用和 Agent 分开吊销 |
| delegations / grants | actor、client、agent、action、resource、effect、row_predicate、fields、valid_until | 按主体、资源、到期时间查，版本变化使授权缓存失效 |
| connections | environment、origin_ref、credential_ref、connector_type、write_enabled | 同名连接按环境隔离，禁止明文凭证 |
| definitions / definition_versions | kind、code、version、spec、digest、status、owner | 定义编码和版本唯一，发布内容不可变 |
| dependencies / releases | from_version、to_version、environment、cohort、active_version | 依赖无环，每个发布范围一个活动版本 |
| plans | actor_ref、normalized_goal、coverage、steps、versions、expires_at | 归属身份组合，过期禁止执行 |
| runs / run_steps | plan_id、status、step_key、checkpoint、snapshot、lease_epoch、result_ref | 每次运行步骤键唯一，按状态和租约索引 |
| operations | initiator、capability_version、target、base_version、digest、preview_ref、state、expiry、parent_id | 按状态和发起人查询，补偿关联原操作 |
| approvals | operation_id、reviewer_person_id、digest、role、decision、reason | 每个自然人每张单只决定一次 |
| commands | operation_id、command_id、connection_id、target_key、state、receipt_ref | 操作 ID 唯一，连接与外部命令号唯一 |
| target_locks | connection_id、entity、record_id、operation_id | 同一目标最多一张活动提交，查证期间不释放 |
| reconciliation_cases / observations | command_id、owner、due_at、source、outcome、proof_ref、reviewer | 查询尝试追加，按责任人和到期时间索引 |
| manual_tickets | target、reason、assignee、external_ref、state | 人工办理与自动命令分表，不能升级为自动提交 |
| request_keys | actor_scope、action、target、key、request_digest、resource_id、expires_at | 前四项组合唯一，原子登记和创建资源 |
| jobs / outbox / inbox | kind、dedup_key、next_at、lease_until、epoch、event_id、consumer | 任务键唯一，消费者与事件 ID 组合唯一 |
| audit_events / artifacts | trace_id、sequence、subject、action、decision、versions、content_ref、digest | 事件只追加，附件权限和保留期独立 |

```text
发布版本 ──→ 计划 ──→ 查询运行 ──→ 步骤与只读证据
    └────→ 操作 ──┬─→ 审批记录（多条）
                  ├─→ 提交命令（至多一条）→ 观察记录与人工复核
                  └─→ 补偿申请（新操作）
身份、版本、授权决策、事件与证据由 traceId 和资源 ID 关联
```

### 一致性要求

- 所有状态迁移采用预期状态和 revision 做条件更新。审批事务锁定操作行后检查重复审批、计数并更新状态。提交事务锁定目标，登记入口请求键、操作、任务、审计与 outbox 后一起提交。
- 冲突写锁作用于同一环境和业务对象。任务取消、失效或已证实的终态才释放。人工超时不能释放。ERP 的原生版本前置条件仍必需，防止 ERP 界面或其他系统并发修改。
- Worker 在短事务内领取并递增租约代次，外部调用不持有数据库事务。写入结果必须匹配代次。轮询与消息重复到达不得创建第二个命令。
- 入口幂等记录试点至少保留 7 天，未决操作不清理。过期键不保证去重，业务命令号和目标版本提供独立约束。清理期限按企业最大重试期和下游保留期配置。

## 2. REST 资源

统一前缀 `/api/v1`。创建、决策和其他有状态命令使用 `Idempotency-Key`。修改已有资源另传 `If-Match`，取上次响应的 ETag。重放先验证主体与访问权，再匹配幂等记录，最后才处理新命令的版本条件。读取使用游标分页，先鉴权再排序和计数。

| 方法和相对路径 | 语义 | 典型响应 |
|---|---|---|
| GET /capabilities | 当前可见目录及输入、风险、版本 | 200 |
| POST /plans | 解析条件并编译，禁止写入 | 201 READY、NEEDS_INPUT 或 BLOCKED |
| POST /runs | 只接收 READY 的 planId | 202 + runId |
| GET /runs/{id} | 进度、逐项结果、缺口、证据索引 | 200 |
| POST /runs/{id}/cancel | 停止可取消步骤 | 202 |
| POST /operations | 提交草案并调度异步预检 | 202 + jobId |
| GET /jobs/{id} | 返回预检进度及 operationId 或错误 | 200 |
| GET /operations/{id} | 当前差异、版本、期限、允许的下一步 | 200 + ETag |
| POST /operations/{id}/submit | 交互式送审 | 200 PENDING_APPROVAL |
| POST /operations/{id}/decisions | 审批或驳回当前摘要 | 200 |
| POST /operations/{id}/commit | 发起人最终确认，登记提交任务 | 202 QUEUED |
| POST /operations/{id}/cancel | 仅未发送操作可取消 | 200 或 409 |
| POST /operations/{id}/reconcile | 只调度查询命令状态 | 202 |
| POST /operations/{id}/compensations | 根据原回执重新预检 | 202 + jobId |
| POST /cases/{id}/proposals、/cases/{id}/reviews | 提交人工依据、独立复核 | 201 或 409 |
| GET /evidence/{id} | 按当前权限查看与导出 | 200 |
| POST /definitions、/definitions/{id}/versions | 新建定义、保存新草稿 | 201 |
| POST /versions/{id}/validate、/review、/publish、/suspend | 完整路径均以 /versions/{id} 开始，分别校验、评审、发布、停用 | 202 或 200 |
| POST /policy/evaluate | 返回脱敏的权限模拟结果，不创建授权 | 200 |

创建操作与预检之间使用 jobId，预检成功才产生 PREVIEWED 操作。jobId、runId、operationId 和 commandId 互不替代。202 只表示服务端已接受处理。前端从 Location 或资源链接读取后续状态。

### 示例 A · 无法满足期间条件

```json
{
  "capability": "sales.customer_month",
  "input": {"customerId": "C-102", "month": "2026-11", "metrics": ["posted_gross_profit"]}
}
```

使用只有全量利润的旧连接时，POST /plans 返回以下业务结果，绝不执行无日期的替代请求。切换到验收过的连接后需创建新计划。

```json
{
  "planId": "pl-901",
  "status": "BLOCKED",
  "issues": [{
    "code": "UNSUPPORTED_FILTER",
    "field": "month",
    "message": "财务来源无法按入账月核对，请改选已支持的统计范围。"
  }],
  "executable": false
}
```

### 示例 B · 已完成查询

```json
{
  "runId": "run-902",
  "status": "COMPLETED",
  "scopeLabel": "华东销售部可见数据",
  "period": {"from": "2026-11-01T00:00:00+08:00", "untilExclusive": "2026-12-01T00:00:00+08:00"},
  "asOf": "2026-12-01T00:00:00+08:00",
  "metrics": [
    {"code": "order_count", "version": 1, "status": "COMPLETE", "value": 2, "unit": "笔", "evidenceId": "ev-11"},
    {"code": "shipment_count", "version": 1, "status": "COMPLETE", "value": 1, "unit": "笔", "evidenceId": "ev-12"},
    {"code": "posted_gross_profit", "version": 1, "status": "COMPLETE", "amounts": {"CNY": "650.00"}, "evidenceId": "ev-13"}
  ]
}
```

### 示例 C · 送审与提交

```http
POST /api/v1/operations
Idempotency-Key: draft-401
Content-Type: application/json

{"capability":"crm.customer_note_update","input":{"customerId":"C-102","note":"每周三对账"}}
```

预检成功后由发起人在可信工作台确认。工作台通过受限交接记录维持原业务主体，登录用户必须与原发起人一致。外部应用本身没有提交权限。审批人以自己的身份和独立会话提交决定。

```http
POST /api/v1/operations/OP-401/submit
If-Match: "1"
Idempotency-Key: submit-401
Content-Type: application/json

{"expectedDigest":"example-digest-401"}

POST /api/v1/operations/OP-401/decisions
If-Match: "2"
Idempotency-Key: review-401
Content-Type: application/json

{"decision":"APPROVE","expectedDigest":"example-digest-401","reason":"已核对客户约定"}

POST /api/v1/operations/OP-401/commit
If-Match: "3"
Idempotency-Key: commit-401
Content-Type: application/json

{"expectedDigest":"example-digest-401"}
```

审批人和发起人均从各自的 GET 响应获取 ETag。示意摘要不能用于真实签核。提交接口拒绝多余参数。外部工具生成的预览若转入工作台，仍带原应用和 Agent 的权限上限，额外校验第一方交互权限与委派有效性，不能改换发起主体。

### 状态与错误

| 条件 | HTTP / 代码 | 客户端行为 |
|---|---|---|
| 身份失效、权限不足、对象不可见 | 401 / 403 / 404 | 重登或申请权限，避免泄露对象存在性 |
| 同幂等键不同参数、状态变化、目标被占用 | 409 KEY_CONFLICT / STATE_CONFLICT / TARGET_BUSY | 读取已有资源，禁止自动生成新键提交 |
| ETag 变化、条件缺失 | 412 / 428 | 重新读取并让用户核对差异 |
| 尝试执行被阻止的计划 | 422 PLAN_NOT_EXECUTABLE | 回到条件表单 |
| 到达并发上限或依赖不可用 | 429 / 503 | 按响应提示限速，已提交写入先查原单 |
| 已有命令结果未知 | GET 返回 200，state 为 UNKNOWN | 只读查证，禁止再次发命令 |

所有错误返回 code、用户可读 message、traceId、nextAction 和可选字段问题。接口不返回内部堆栈、密钥、任意下游原文或未授权的能力名。

## 3. MCP 接入

目标提供一个受保护的 HTTP MCP 端点 `/mcp`。首版只提供工具，按目标客户实际客户端验证版本与传输兼容性。实现遵循 [MCP HTTP 授权规范](https://modelcontextprotocol.io/specification/2026-07-28/basic/authorization)、[工具规范](https://modelcontextprotocol.io/specification/2026-07-28/server/tools) 和 [传输绑定](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports)。在兼容性测试完成前不宣称支持所有客户端。

| 工具名 | 可接受的业务输入 | 返回 |
|---|---|---|
| sales_customer_month | 客户 ID、月份、授权指标、请求标识 | READY 时创建只读运行并返回 runId，否则返回缺失条件 |
| run_status | runId | 已授权的结构化结果和证据引用 |
| customer_note_preview | 客户 ID、新备注、请求标识 | 预检 jobId，后续转入工作台 |
| preview_status | jobId | 处理状态、允许展示的差异、工作台链接 |
| operation_status | operationId | 已授权状态、是否需要人工处理 |

- HTTP 入口要求访问令牌，发布受保护资源元数据，验证签发方、目标资源、有效期及授权范围。禁止把发给 MoonBridge 的令牌透传给 ERP。应用绑定与用户委派必须同时有效。
- tools/list 以当前权限即时过滤，tools/call 重新验证参数与权限。协议请求 ID 不能用作业务幂等键。有状态工具要求稳定请求标识，重复请求返回原资源。
- 不发布通用 HTTP 转发、自由 SQL、任意工具调用、批准、提交、补偿和管理动作。链接只含不透明资源标识，用户必须独立登录。链接不携带执行权。
- 受限工具与 REST 共享用例层。业务拒绝与协议错误分别映射，结果中保留机器可读状态和人类可读原因。MCP 客户端不能把 PARTIAL 或 UNKNOWN 呈现为完整成功。
- 出站 MCP 是另一类连接器。首版默认关闭，待通过契约注册、输入输出验证、权限复核和异常测试后逐个开启。

## 4. 证据与保留

每次操作关联 traceId、请求标识、原主体、实际执行主体、契约与指标版本、策略决策、输入摘要、步骤时点、下游流水和最终结论。读取证据时重新检查业务对象、字段及导出权限。权限收窄后不能借历史结果、缓存或导出恢复敏感字段。

审计事实与明文附件分离。普通日志不保存令牌、原始提示、完整请求或个人明细。脱敏结果与加密附件分别设置保留期，未结案证据暂停清理。归档策略由企业数据负责人批准。若需要抵抗特权篡改，增加企业独立控制的只写归档和定期外部校验，本地摘要链仅作为一致性检查。
