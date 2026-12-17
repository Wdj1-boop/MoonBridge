# MoonBridge 设计文档

> 基于 MoonBit 的低侵入 AI Agent 应用框架 · v1.0（生产实施设计草案）
> 定位：让存量业务系统以“声明能力”的方式接入，让开发者以“装配 Agent”的方式构建受控智能体应用。
> 文档状态：架构与协议基线；**不是生产上线证明**。GA 必须另有第 12 章要求的实现、测试与演练证据。
> 规范用语：“必须/禁止”为强制要求，“应”为生产默认要求，“可”为可选项。实现与本文冲突时须先评审并修订本文，禁止各模块自行解释。

---

## 1. 目标、边界与交付范围

### 1.1 核心目标

| 目标 | 具体含义 | 验证方式 |
|---|---|---|
| 低侵入接入 | 通过能力契约与 Adapter 接入存量系统，不修改其核心业务逻辑 | 以实际系统测量接入工时；配置式 Sidecar 仅对支持的协议宣称低代码 |
| 受控授权 | Agent 不持有业务真实凭证，调用经过网关并按用户、Agent、任务与能力交集授权 | 跨主体、跨租户、字段/行越权、撤权、重放测试全部按预期拒绝 |
| 受控写入 | 写能力默认关闭；按风险采用预检、条件提交、幂等、审批、状态追踪和补偿 | 并发、超时、崩溃、重复提交与补偿失败演练通过，无未处置的未知操作 |
| 装配 Agent | 经授权的能力描述映射为 LLM function schema 或 MCP tool | 能力发现、权限过滤、Mock 与端到端契约测试通过 |
| 可追责与可运营 | 操作有委托链、状态、证据与处置入口，不依赖提示词约束权限 | 审计恢复、证据导出、人工平账、kill switch 演练通过 |

“可证明的边界”指用强制校验、对抗测试与可审计证据证明指定边界，不代表形式化证明整个系统绝对安全。除非明确支持，平台不承诺任意老系统一天内接入或所有业务操作均可回滚。

### 1.2 非目标

- 不做通用 RPA、任意 SQL/URL 执行器或业务数据库直写工具；Agent 只能调用声明的业务接口。
- 不做 LLM 推理引擎；模型调用由上层 Agent 或批准的模型网关负责。
- 不替代企业 IAM、KMS/Vault、API 网关；通过标准协议集成。
- 不承诺跨系统强一致、补偿必成功或不可逆业务可自动回滚。
- 首版不自研密码学、不做多地域双主、不允许 LLM 直接生成并发布生产授权策略。

### 1.3 首版交付边界

首版优先支持 HTTP/HTTPS Adapter、OIDC/OAuth 2.1 身份集成、单区域多故障域、Postgres 持久化、只读能力和满足第 6 章条件的受限写能力。其他协议、多语言 SDK、边缘部署、K8s Operator 和策略形式化验证属于扩展项，不能阻塞最小安全闭环，也不得未经独立验收进入生产。

---

## 2. 架构、信任边界与模块职责

### 2.1 总体架构

```text
用户 / 外部调用方
       | OIDC 用户身份与委托
       v
Agent 应用 -> Agent Tool Runtime [无业务凭证，仅能访问 Gateway]
                       |
                       v
             Capability Gateway [PDP/PEP，实例无本地权威状态]
                 |       |        |
                 |       |        +--> Policy / Token / Registry / Approval（控制面）
                 |       +-------------> Operation / Idempotency / Quota Stores
                 |       +-------------> Audit Ingest -> WORM Archive / Evidence Index
                 v
       Adapter Runtime / Sidecar [独立信任域、最小权限业务凭证]
                       |
                       v
                登记的存量业务系统（仍执行自身业务授权）
```

- **唯一入口**：Agent 对业务数据的访问必须经过 Gateway；网络策略同时阻断 Agent Runtime 直连 Adapter、业务系统、数据库和任意外网。
- **契约先行**：能力先声明、测试、发布、授权后才可发现和调用。未声明接口默认不可见、不可调用。
- **双沙箱隔离**：Agent Tool Runtime 与 Adapter Runtime 不共享凭证、文件系统、网络命名空间或任意出站能力。即使 Adapter 使用 Wasm，也不因此获得 Agent Runtime 的信任。
- **权威状态外置**：Gateway 实例无本地权威状态，可水平扩展；操作、幂等、配额、审批、策略版本和审计状态由明确的持久化服务负责。多活副本不得依赖内存去重或单机锁保证正确性。
- **管理面隔离**：管理 API 与数据面使用独立认证、MFA 和 RBAC；数据面令牌无权修改能力、策略、审批、审计或 kill switch。

### 2.2 模块职责

| 模块 | 权威职责 | 非职责/约束 |
|---|---|---|
| Capability Gateway | 认证、可信上下文构建、Schema/策略校验、配额、路由、响应投影、协调写入状态机 | 不将客户端 context 当授权依据；不在本地保存唯一操作状态 |
| Agent Tool Runtime | 执行经签名固定的工具插件，限制 fuel、时长、内存、调用与输出大小 | 不持有业务凭证；默认无目录、socket 与网络权限，仅开放 Gateway |
| Adapter / Sidecar | 协议转换、条件提交与幂等映射、上游状态查询、最小权限访问老系统 | 不信任 Agent；不转发任意 URL/SQL；不得绕过自身持久化去重责任 |
| Registry | 能力/Agent 清单、版本、签名制品 digest、owner、环境和健康状态 | 不将自报健康或 metadata 当安全证明；健康检查不得触发真实写 |
| Policy Engine | 求值能力、字段、行、配额和动态风险；输出版本化 decision 与拒绝原因 | 策略求值独立于 LLM；策略包签名、模拟、审批和独立回滚 |
| Token Service | 基于用户委托和工作负载身份签发短期、受限、sender-constrained 令牌 | 首版使用标准 OIDC/OAuth token exchange，不自研 macaroon |
| Operation Store | 持久化操作状态、版本条件、审批绑定、上游关联、恢复租约和 fencing | 是写入协调的权威存储，不是可丢失缓存 |
| Idempotency Store | 唯一约束、参数指纹、终态/原响应关联与保留期 | 与 Adapter/上游幂等共同构成端到端去重 |
| Quota Store | 原子预留、提交、释放与对账，按租户/主体/能力限制速率、行数、金额和并发 | 不允许并发越过总量限制；失败释放不得重复 |
| Approval Service | 一次性、参数绑定、职责分离的审批与用户确认 | 审批通过不等于永久授权，不允许批量盲批 |
| Audit Ledger | 追加事件、WORM 归档、签名检查点、证据索引与授权导出 | “回放”仅指只读证据重建，绝不自动重放历史写请求 |

### 2.3 环境与凭证

dev/staging/prod 使用独立 Registry、身份域或明确隔离的 issuer、密钥、凭证和数据。制品按 digest 签名晋升；生产 endpoint 或权限变更须审批，测试 Agent 默认不能访问生产。秘密只在 manifest 中保存 `secretRef`，真实值放在 KMS/Vault，支持轮换、吊销和访问审计。

---

## 3. 能力契约与版本治理

### 3.1 Manifest 基线

Schema 使用 JSON Schema 2020-12，已有 OpenAPI 3.1 接口可生成初稿。所有输入对象默认 `additionalProperties: false`；金额采用最小货币单位整数和 ISO 4217 币种；时间采用带时区 RFC 3339；ID 使用字符串。数组、字符串、嵌套深度、请求/响应大小必须有上限。

```yaml
apiVersion: moonbridge/v1
kind: CapabilitySet
metadata:
  system: erp-order
  version: 1.4.0
  owner: order-team
  environment: prod
spec:
  adapterRef: order-sidecar-prod   # 指向登记的工作负载身份，不接受任意 URL
  protocol: http-envelope
  capabilities:
    - name: order.query
      type: read
      risk: R0
      dataClassification: internal
      inputSchema:
        type: object
        additionalProperties: false
        properties:
          orderId: { type: string, minLength: 1, maxLength: 64 }
        required: [orderId]
      outputSchema:
        type: object
        properties:
          status: { type: string }
          amountMinor: { type: integer }
          currency: { type: string, pattern: "^[A-Z]{3}$" }
      authz: { scope: order:read, rowPolicyRef: own-tenant-order }
      readableFields: [status, amountMinor, currency]
      masking: []                    # 在 readableFields 之后叠加，不是唯一边界
      pagination: { type: none, maxBytes: 65536 }
      sloRef: standard-read
    - name: order.refund.create
      type: write
      risk: R2
      dataClassification: confidential
      inputSchema:
        type: object
        additionalProperties: false
        properties:
          orderId: { type: string, maxLength: 64 }
          reason: { type: string, maxLength: 200 }
          amountMinor: { type: integer, minimum: 1, maximum: 5000000 }
          currency: { type: string, pattern: "^[A-Z]{3}$" }
        required: [orderId, reason, amountMinor, currency]
      authz: { scope: order:refund:create, rowPolicyRef: own-tenant-refundable-order }
      writableFields: [orderId, reason, amountMinor, currency] # 未列入的输入一律拒绝，不静默剥离
      writeGuarantees:
        dryRun: server-side
        conditionalCommit: upstream-version
        idempotency: end-to-end
        statusQuery: supported
        compensation: order.refund.cancel
      quotas: { maxRows: 1, dailyAmountMinor: 20000000, rpm: 20 }
      operationRetention: 90d
```

每个能力必须声明 owner、用途、数据密级、SLO、配额、错误语义、测试样例、Mock、上游依赖与数据驻留。读接口定义有界游标分页、稳定排序、查询成本上限与最大总量；大批量导出需要独立 scope、用途记录与专门审批。

### 3.2 生命周期与兼容性

状态固定为 `draft -> published -> deprecated -> retired`。`deprecated` 必须声明 `sunsetAt`（生产默认不少于 90 天）和替代能力；已发布契约不可原地修改。

- 新增可选输入字段、向后兼容地扩展输出属于 minor；删除字段、收窄输入、改变语义、权限或错误重试语义属于 major。
- Gateway 按 `environment + system + capability + majorVersion` 路由，Agent 固定审核过的合同主版本；小版本升级仍需消费者契约测试。
- 发布前执行 Schema 校验、Mock、权限矩阵、模糊测试和消费者驱动契约测试。老系统升级先验证所有在用消费者。
- 工具描述、样例、prompt 片段和 MCP 映射视为代码审查对象，防止工具描述投毒。MCP 只是交互适配，不替代鉴权与写入状态机。
- 契约同时定义 `reversible | compensatable | irreversible | manualOnly`。存在 `compensate()` 接口只证明有逆操作入口，不证明业务可逆。

---

## 4. 调用协议、错误语义与异步模型

### 4.1 可信 Envelope

Agent 提交的 `params` 和业务请求元数据均不可信。`tenant/user/agent/session/task/scope/authEpoch` 由 Gateway 从验证后的令牌、工作负载身份和持久化委托生成；客户端自报的 `context` 不参与授权。`onBehalfOf` 必须有真实用户委托，批处理显式标记 `serviceTask=true`，不得伪造用户。

```json
{
  "protocolVersion": "1.0",
  "requestId": "01J...",
  "capability": "order.refund.create",
  "contractVersion": "1.4.0",
  "mode": "dryrun",
  "idempotencyKey": "agentA-20261216-0001",
  "deadline": "2026-12-16T09:00:00+08:00",
  "params": {
    "orderId": "SO1001", "reason": "质量问题",
    "amountMinor": 19900, "currency": "CNY"
  },
  "traceparent": "00-...-...-01"
}
```

Gateway 向 Adapter 另发 audience 限定、sender-constrained 的调用凭证，携带服务端生成的 `IdentityContext`、`operationId`、策略版本、合同版本和 fence 信息。Adapter 必须验证 issuer、audience、签名、时效、工作负载身份与防重放信息，不得接受 Agent 原令牌或直接信任 HTTP header。

### 4.2 规范化与一致性

- `paramsHash` 对通过 Schema 和权限校验的参数按 RFC 8785（JCS）规范化后计算；文本按约定做 Unicode NFC。重复键、非有限数字、解析歧义和非法编码直接拒绝。
- Gateway、Adapter、校验器和各 SDK 对同一报文必须得到一致解释；路径字段统一使用 JSON Pointer。
- 正则只允许无灾难性回溯的实现；限制请求大小、嵌套、数组和字符串，防止 Schema 校验成为 DoS 入口。
- 上游错误清洗后映射，禁止透传堆栈、SQL、秘密、内网拓扑与敏感记录。
- 发布独立 OpenAPI/Proto 与兼容性测试包，明确 HTTP/gRPC 状态映射、deadline、取消、重试和分页规则，不以散文代替可执行协议。

### 4.3 统一响应与错误码

```json
{
  "protocolVersion": "1.0",
  "requestId": "01J...",
  "operationId": "op_...",
  "ok": false,
  "data": null,
  "error": {
    "code": "OPERATION_UNKNOWN",
    "message": "写入结果待确认，请查询操作状态",
    "retryable": false,
    "operationStatus": "UNKNOWN"
  },
  "auditId": "au_...",
  "traceId": "tr_..."
}
```

| code | 含义 | 调用方行为 |
|---|---|---|
| `OK` | 成功或幂等命中，响应含 `idempotentReplay` 标记 | 使用结果；不得重复执行业务副作用 |
| `AUTHZ_DENIED` | 无能力、字段、行或委托权限 | 终止，不重试；发现接口按权限隐藏资源 |
| `SCHEMA_INVALID` | 参数、未知字段或编码不合法 | 修正后作为新请求提交 |
| `QUOTA_EXCEEDED` | 速率、行数、金额、并发或预算超限 | 按返回的 `retryAfter` 降速或申请提额 |
| `PRECONDITION_FAILED` | 预检、上游版本或状态断言失效 | 重新 dry-run，不得强制提交 |
| `APPROVAL_REQUIRED` | 需要审批或用户确认 | 挂起并进入审批流 |
| `APPROVAL_MISMATCH` | 审批绑定字段变化、过期或已使用 | 重新预检和审批 |
| `IDEMPOTENCY_CONFLICT` | 同键对应不同参数或委托 | 停止并更换键；禁止覆盖原记录 |
| `OPERATION_PENDING` | 已接受但未达到终态 | 持久化 operationId 并查询/订阅事件 |
| `OPERATION_UNKNOWN` | 上游结果暂不能确定 | 仅查询和对账，不自动重试或补偿 |
| `COMPENSATION_FAILED` | 逆操作失败 | 转人工平账，不宣称已回滚 |
| `AUDIT_UNAVAILABLE` | 无法完成所需审计 | R2/R3 fail-close，不重试提交 |
| `UPSTREAM_ERROR` | 已清洗的上游明确失败 | 依据 `retryable/retryAfter` 处理；写超时不能视为明确失败 |

错误码不代替状态机。响应中的 `retryable=false` 禁止 SDK 自行覆盖；网络超时时客户端也禁止自动重放非幂等请求。

### 4.4 长任务、事件、批量与取消

长任务使用持久化 `operationId`、进度、终态查询、取消和过期规则。事件使用 CloudEvents，包含 `eventId/operationId/sequence/occurredAt`，签名、可重放验证；消费者持久化去重，处理乱序与重复，至少一次投递不等于业务恰好一次。通知采用 transactional outbox，后台 relay 可重发未发布事件。

批量请求逐项返回结果，默认部分成功；仅在上游确有原子保证时声明 `allOrNothing`。取消是协作式请求：Gateway 先阻止尚未开始的新副作用，再通知 Adapter；已进入 `COMMITTING/UNKNOWN` 的操作只能通过状态查询和对账收敛，不能把“取消成功”等同于“上游未执行”。

---

## 5. 身份、授权、审批与动态风险

### 5.1 主体链与有效权限

每次调用保留：

```text
user -> userSession -> agent(workload + version + digest) -> task -> capabilityInvocation
```

上下文至少含 `userId/onBehalfOf、sessionId、agentId、taskId、tenant、authTime、userAuthEpoch、agentAuthEpoch、policyVersion`。有效权限强制取交集：

```text
effectiveScope = userScopes ∩ agentGrants ∩ capabilityScopes ∩ taskGrants
```

服务间使用 mTLS，生产优先 SPIFFE/SPIRE 工作负载身份。令牌使用 OIDC/OAuth 2.1 token exchange 的短期 JWT，包含 audience、主体链、capability、scope、jti、exp；通过 DPoP 或 mTLS 绑定发送方，默认 TTL 不超过 5 分钟。子任务通过重新签发更小子集令牌衰减权限。

撤销采用短 TTL、主体/策略 `revocationEpoch` 和必要的状态在线检查。R2/R3 的审批、commit 和高敏读取须检查用户、会话、Agent 与策略的当前状态；登出、离职、撤权、epoch 变化或风险升级后，旧委托不可继续使用。紧急 kill switch 通过在线检查、控制面强制失效和 Gateway/Adapter 本地 fail-close 共同实现；R2/R3 不得以“最长 30 秒后生效”为唯一阻断保证。

### 5.2 字段、行与响应授权

- 未声明字段、不可写字段、重复键直接返回 `SCHEMA_INVALID` 或 `AUTHZ_DENIED`，**禁止静默剥离后继续执行**。
- 响应采用默认拒绝的 `readableFields` 白名单投影，之后叠加脱敏；嵌套对象和数组均适用。敏感字段缺失按不存在处理，避免错误信息泄露结构。
- 行级策略编译为受审的 Adapter 查询/过滤条件或老系统业务授权输入，必须下推到数据访问处；禁止先取全量再在 Gateway 过滤。老系统仍执行自身授权，平台不取而代之。
- 数据库只读接入仅允许预登记、参数化查询和最小权限账号；限制表、列、行、成本和总量，不支持任意 SQL。只读数据库账号也不能读取未授权表。
- 能力发现、健康状态和错误详情按调用者权限过滤；健康检查不产生真实写副作用。
- 缓存键包含 tenant、user/delegation、agent、capability、参数摘要、策略/合同版本和行权限版本。R2/R3 数据默认不缓存；撤权立即使相关缓存失效。

### 5.3 风险分级与升级

| 等级 | 示例 | 最低控制 |
|---|---|---|
| R0 | 非敏感、单条只读 | 身份、Schema、限流、基础审计 |
| R1 | 敏感只读、低影响且可逆写 | 字段/行授权、投影、JIT、导出配额与状态追踪 |
| R2 | 财务/个人信息写、批量或外部副作用 | 服务端 dry-run、端到端幂等、条件提交、审批策略、完整审计 |
| R3 | 不可逆、高金额、跨租户、安全权限配置 | 双人审批、终端用户确认，默认禁止 Agent 自动化 |

风险由数据密级、可逆性、行数、金额、外部副作用和异常行为共同决定。批量放大、敏感字段、未审阅外部内容或异常行为必须动态升级。能力 owner 不得为绕过审批降级；不可逆能力必须 `manualOnly` 或禁止接入，不得用形式上的补偿函数伪装可逆。

### 5.4 审批与紧急止损

Approval 绑定 `{approvalId, operationId, dryRunId, paramsHash, diffHash, baseVersion, policyVersion, contractVersion, adapterVersion, tenant/user/agent/task, riskLevel, approver(s), userAuthEpoch, agentAuthEpoch, expiresAt}`。commit 重新匹配所有绑定字段并在线复核授权；任一变化返回 `APPROVAL_MISMATCH` 或 `PRECONDITION_FAILED`。

请求者与审批者分离；R3 双人审批与终端用户确认。审批 UI 展示服务端规范化参数和 diff，转义业务文本，防止 XSS、隐藏字符和视觉欺骗；高金额或权限变更可要求近期 step-up authentication。一次审批只能用于一个操作的一次 commit 授权，不允许批量盲批。

提供全局、租户、Agent、能力四级写 kill switch，以及独立的新预检停止开关。停止接收新写请求不能冒充撤销已在途副作用：已进入 `COMMITTING/UNKNOWN` 的操作必须继续查询、记录和处置。break-glass 仅限事故，双人控制、限时授权、完整审计和事后复盘，不得成为日常通道。

---

## 6. 写操作一致性、恢复与补偿

### 6.1 权威操作记录

每个写操作在 Operation Store 建立记录，至少包含：操作身份摘要、能力/合同/策略版本、参数与 diff 摘要、幂等记录、状态、版本/fence、dry-run 与审批、Adapter/上游关联 ID、配额预留、重试/恢复次数、deadline、时间线和最终处置。状态迁移用数据库条件更新和唯一约束完成，禁止依赖单 Gateway 内存。

```text
INIT -> PREPARING -> PREPARED -> APPROVAL_PENDING -> APPROVED
     -> COMMITTING -> SUCCEEDED | FAILED
                   -> UNKNOWN -> SUCCEEDED | FAILED | MANUAL_REVIEW
FAILED（且按策略需要逆操作）-> COMPENSATING -> COMPENSATED | COMPENSATION_FAILED
任意非终态 -> CANCEL_REQUESTED -> CANCELLED | 原主状态（仅表示请求取消，不抹除已发生副作用）
```

无需人工审批时，`PREPARED -> APPROVED` 仅表示系统提交前校验通过，不记录虚假的人工审批人。`CANCEL_REQUESTED` 必须保存 `resumeState`：尚未发起提交的操作可进入 `CANCELLED`；已进入 `COMMITTING/UNKNOWN` 的操作恢复原主状态并继续查询、对账，不能仅标记取消后停止追踪。`SUCCEEDED/FAILED/CANCELLED/COMPENSATED/COMPENSATION_FAILED` 是需持久化的业务处置状态；`MANUAL_REVIEW` 是未解决状态，不得当作完成。`COMPENSATED` 不抹除原写已发生的事实。`UNKNOWN` 不是失败，不允许自动重试提交或直接补偿。

### 6.2 Dry-run 与原子提交授权

`dryrun` 由服务端或可信 Adapter 生成 `{dryRunId, baseVersion, paramsHash, normalizedDiff, diffHash, expiresAt}`，默认有效 5 分钟；敏感 diff 不得由 Agent 自行描述。dry-run 不预留真实业务对象，临时 ID 不得返回为真实退款/订单 ID。

commit 必须携带 `dryRunId + expectedVersion + paramsHash + idempotencyKey`。在 Operation Store 的一个权威事务中完成：校验操作状态与过期、在线授权结果、审批绑定、风险等级、配额预留，原子占用幂等记录并递增 `fenceToken`，写 `COMMIT_STARTED` 审计/outbox 记录。随后只有持有当前 fence 的 Adapter 调用可被接受。

Adapter 将 `expectedVersion` 映射为老系统乐观锁、条件更新或业务状态断言，并再次校验 fence 与审批授权。无法提供条件提交的 R2/R3 能力禁止自动写，只能转人工。缓存快照不能作为条件提交的唯一依据。

### 6.3 端到端幂等

幂等记录键至少为 `(tenant, agentId, capability, idempotencyKey)`，并绑定用户委托、参数摘要、合同和操作策略版本；同键不同请求返回 `IDEMPOTENCY_CONFLICT`。保留期不得短于最大重试、异步操作和对账窗口，首版建议不少于 7 天，财务类按业务对账周期延长。

- Gateway 负责第一次协调去重；`idempotencyKey + operationId` 必须传到 Adapter。
- 老系统支持幂等时，使用其稳定幂等键与结果查询；不支持时，Adapter 必须以持久化唯一约束去重并提供可查询的上游关联 ID。
- Adapter 无法保证去重、老系统又无法查询或去重的写能力，不得开放自动化写。
- 相同键的进行中请求返回同一 `operationId`；已完成请求返回经当前响应权限重新过滤的原业务结果或结果引用，不绕过新授权。
- 灾备切换后禁止自动重放结果未知的写请求；跨系统 Saga 按环节记录、补偿和对账，不声称强一致。

### 6.4 超时、崩溃与对账恢复

1. Gateway/Adapter 超时或响应丢失，操作进入或保持 `UNKNOWN`，启动状态查询，不重新 commit。
2. 恢复器通过带 fencing 的短租约接管 `PREPARING/APPROVED/COMMITTING/UNKNOWN`；旧实例恢复后不得继续提交或覆盖新状态。
3. 优先用上游幂等键/关联 ID 查询最终结果。明确未执行才可按原状态机重试；已成功记为 `SUCCEEDED`；仍不能确定则保持 `UNKNOWN` 并升级人工对账。
4. 只有确认原操作未成功、且业务策略需要时，才进入补偿；已成功或状态未知的操作不得盲目执行逆操作。
5. 提供自动对账任务，比较 Operation、Adapter 和老系统记录；超阈值、无上游关联或矛盾结果进入人工平账队列。
6. 恢复过程不能重放历史审计事件为业务调用。审计重放仅用于只读证据重建。

### 6.5 补偿边界

补偿是可能失败或产生副作用的业务逆操作，不是数据库回滚。每个可补偿能力声明操作状态查询、补偿幂等、重试上限、超时和人工处置 owner。补偿失败必须告警并进入未平账队列；UI、API 和文档不得宣称“100% 可回滚”。不可逆业务只能人工处理或禁止自动化。

---

## 7. Agent、Adapter 与注册供应链安全

### 7.1 不可信内容与 Agent 约束

工具输出、网页、业务备注和用户附件全部标记为不可信数据，不得改变系统指令或授权策略。建立来源标签与 taint 传播：含未审阅外部内容的任务不能直接触发 R2/R3 写，必须展示服务端 diff 后确认。模型出站仅允许批准的模型网关，秘密不得进入 prompt、工具返回值或普通日志。

每个任务限制 `maxSteps/maxDepth/maxDuration/maxCost/maxCalls`，检测循环和异常导出；读操作也限制频率、范围、数据量和成本。物理删除不开放给 Agent，删除只能映射为取消、作废或归档等有业务语义的操作。

### 7.2 沙箱与出站安全

Agent Tool Runtime 默认无网络/文件系统权限，唯一出口为 Gateway；Wasm 设置 CPU fuel、执行时间、内存、调用次数、实例数和输出上限。Adapter 独立部署，只接受 Gateway 工作负载身份，出站仅到登记的特定老系统，使用每能力或每系统最小权限凭证。自定义 hook、策略和 Adapter 均需签名、审查和资源限制；签名仅证明来源，不证明业务行为安全。

注册 endpoint 使用 `adapterRef + 服务身份`，禁止任意 URL、重定向、link-local/loopback/云 metadata 地址；DNS 解析前后都校验目标，出口防火墙/mTLS 做第二道限制。不得仅依赖字符串黑名单防 SSRF。适配器错误、健康检查和探测接口均不得泄露内部网络或触发真实写。

### 7.3 制品治理

Agent、Wasm、Adapter 和策略固定 digest 并签名，发布保留来源证明、SBOM、依赖漏洞与许可证扫描。Registry 保存的镜像 digest、合同和工具描述需一致；部署时再次验签。GA 前按实际使用的 MoonBit 工具链、运行时和依赖完成许可证及分发义务评审，不能笼统假设某组件许可证。

---

## 8. 审计、隐私与证据

### 8.1 审计事件而非单条“成功日志”

所有调用含 `traceId/requestId/operationId` 和完整主体链。写操作至少记录：

```text
REQUESTED -> PREPARED -> APPROVED/REJECTED -> COMMIT_STARTED
          -> COMMIT_OBSERVED | OPERATION_UNKNOWN
          -> COMPENSATION_STARTED -> COMPENSATED/COMPENSATION_FAILED
          -> MANUAL_REVIEW/RESOLVED
```

`COMMIT_STARTED` 与提交授权在同一权威事务中记录；它证明允许发起，不证明老系统已成功。`COMMIT_OBSERVED` 记录观察到的上游结果。无法落所需审计时 R2/R3 fail-close；审计恢复后通过 outbox、Adapter 记录和对账补齐证据，不伪造已经发生的时间线。

### 8.2 完整性与访问控制

审计采用追加存储与 WORM/对象锁归档，哈希链之外增加定期签名检查点，防止整库替换。证据索引与不可变归档分离，可按 tenant/traceId/operationId 检索和授权导出。审计读取、导出、保留策略修改本身也需授权和留痕。

不将令牌、密钥、完整 prompt、完整个人信息或不必要的敏感 diff 明文写入日志。敏感参数按用途选择字段级加密、带受控密钥的 HMAC 或安全引用；可枚举的手机号/身份证等不使用无密钥普通哈希充当匿名化。明文证据如确需保留，应租户级加密、严格授权、短期保存并支持按策略销毁密钥；WORM 中优先只留最小化证明和安全引用。

### 8.3 隐私与保留

数据 owner 与法务按业务地区、合同和适用法规决定保留期、删除权、驻留和跨境规则。提供数据清单、处理目的、租户保留策略、合法删除/匿名化流程和证据导出。不可变存储与删除权的冲突必须在上线前形成书面方案，不能仅写“符合隐私要求”。

---

## 9. 可靠性、容量、缓存与升级

### 9.1 初始 SLO 与故障策略

以下为待压测验证的初始工程目标，不是未经验证的性能承诺：

| 项目 | 初始目标 | 故障/降级规则 |
|---|---|---|
| Gateway 附加延迟 | p95 ≤ 20 ms（不含外部服务） | 告警、扩容；不跳过鉴权或审计 |
| Policy 求值 | p99 ≤ 5 ms | 只读短 TTL 缓存；高风险在线复核 |
| Gateway 月可用性 | ≥ 99.9% | 无状态多副本、跨故障域；SLI 排除规则公开 |
| Token/Policy/Approval/Operation | 分别定义可用性和 p95/p99 | 按风险 fail-close；不能只看 Gateway 健康 |
| 审批与异步操作 | 定义等待、进度和终态延迟 SLO | 超时升级，不重复产生副作用 |
| 审计持久化 | 目标 RPO=0；RTO ≤ 1 h | R2/R3 停写；恢复补账与对账 |
| Registry | RPO ≤ 5 min；RTO ≤ 30 min | 已授权读可短时缓存，明确 stale |

99.9% 的统计边界、维护窗口、上游故障是否计入和错误预算必须写入服务说明。审计 RPO=0 与恢复期间写不可用并存，意味着恢复较慢时高风险写持续停止，不能通过跳审计恢复可用性。

### 9.2 降级与负载保护

- 老系统调用设置 deadline、超时、熔断、指数退避、抖动、并发与背压；仅明确的幂等读自动重试，写超时先查状态。
- 按租户、Agent、能力设置速率、并发、队列、数据量、金额和预算；原子预留配额，终态后提交或释放，防止失败重试重复扣减。
- 过载优先保护身份、策略、审计、kill switch 和高优先级读；队列有界，低优先级任务拒绝或延期。
- 降级缓存带 `stale=true`、生成时间和绝对过期；过期拒绝，策略撤销同步失效。dry-run 和条件提交不得依赖降级缓存。

### 9.3 容量与升级

按峰值 QPS、payload、并发任务、审计大小、保留周期、副本与老系统容量建模。生产验收至少覆盖 2 倍预计峰值、长稳、突发流量、上游慢响应、消息积压与存储水位；定义扩容阈值、归档和清理策略。

数据库采用 expand-migrate-contract；控制面、数据面与 Adapter 至少兼容 N-1。先灰度只读，再低风险写，最后高风险写；策略回滚与 Gateway 回滚独立执行。回滚、灾备切换和版本恢复禁止自动重放写请求。多副本、故障域切换、备份恢复和审计恢复至少每季度演练一次；重大版本后追加演练。

---

## 10. 用户产品、控制台与租户生命周期

### 10.1 控制台最小功能

正式对用户开放前，不能只提供后端 API，至少提供：

1. **接入向导**：Adapter 登记、契约导入、Schema 校验、Mock、契约测试、权限预览和发布/退役。
2. **授权中心**：Agent 申请、用户委托、职责分离审批、到期时间、授权 epoch、撤权和季度复核。
3. **审批中心**：服务端参数与 diff、风险原因、不可信来源标记、审批绑定信息、拒绝与升级；禁止展示未经转义的业务 HTML。
4. **操作中心**：按 operationId/traceId 查看时间线、异步进度、取消、`UNKNOWN`、补偿失败和人工平账；处置需双人权限与审计。
5. **审计中心**：证据检索、完整性校验、脱敏预览、授权导出；只读重建，不重新执行历史请求。
6. **安全运营**：四级 kill switch、凭证轮换、策略模拟/回滚、异常导出与预算告警。
7. **租户与用量**：成员 RBAC、客户端凭证、配额、用量、LLM 成本归集、保留策略和支持入口。

租户角色至少包括租户管理员、能力开发者、Agent owner、审批人、审计员和只读运维。能力开发者、授权审批人和生产审计人职责分离；平台超级管理员不能默认读取租户业务明文。

### 10.2 租户生命周期

覆盖申请/开通、身份域绑定、环境配置、白名单、配额、密钥轮换、暂停、恢复、数据导出、合同结束和删除。暂停租户立即阻断新委托和新写操作，在途操作继续按第 6 章追踪；注销不删除依法或合同必须保留的最小审计证据。

备份按租户可定位、访问控制与加密；跨租户恢复必须防止数据混写。审计、缓存、搜索索引、事件和对象存储都纳入保留与删除策略，而非只处理 Postgres。每个租户有独立限流与故障隔离，避免 noisy neighbor。

### 10.3 支持与服务说明

提供快速开始、能力接入指南、SDK 兼容矩阵、错误与重试手册、状态页、支持 SLA、已知限制、数据处理说明和漏洞报告渠道。明确区分 Alpha、Beta、受限生产和 GA，不将“框架已拦截”作为免除业务 owner 对账责任的理由。

---

## 11. 可观测性与运营责任

全链路使用 OpenTelemetry，trace 贯穿 Agent、Gateway、Adapter 与老系统；日志不包含秘密或不必要的个人信息。指标至少覆盖延迟、拒绝率、跨租户拒绝、令牌撤销、配额、重试、`UNKNOWN` 数量与年龄、审批时长、补偿失败、审计写入失败、outbox 积压和恢复租约冲突。

告警按安全、数据一致性、可用性和容量分级。`UNKNOWN` 超阈值、补偿失败、审计断链、跨租户异常和 kill switch 失效必须是高优先级告警。运营 Runbook 至少包括：凭证泄露、提示注入、错误批量写、控制面宕机、审计不可用、上游重复写、消息积压和版本回退。

| 角色 | 责任 |
|---|---|
| 能力 owner | 业务正确性、行/字段授权、预检、幂等、状态查询、补偿与对账 |
| 平台 owner | Gateway、Runtime、Operation/Quota 服务、部署与平台安全 |
| Agent owner | prompt、模型配置、工具白名单、预算与任务结果 |
| 授权审批人 | 权限必要性、期限与职责分离 |
| 审计员 | 只读核查与证据导出，不兼任生产授权审批 |
| 值班与支持 | 告警响应、客户沟通、事故升级、无责复盘与改进跟踪 |

---

## 12. 测试、生产准入与证据矩阵

### 12.1 必测场景

1. **身份权限**：跨用户、Agent、租户、字段和行；撤权、登出、重放、令牌 audience 混淆、伪造 context 均拒绝。
2. **契约协议**：非法类型、重复键、Unicode、超长/深层输入、额外字段、批量分页、Schema 演进、SDK 一致性。
3. **写一致性**：审批调包、预检后修改、双副本竞争 commit、重复/乱序事件、超时、响应丢失、Adapter/Gateway 崩溃、老系统已写但审计未写、补偿失败。
4. **Agent 红队**：工具描述投毒、业务文本提示注入、诱导导出、循环调用、预算耗尽、恶意 Wasm、SSRF 和视觉欺骗。
5. **故障恢复**：Operation/Quota/Registry/Token/Audit 故障、数据库切换、备份恢复、outbox 重放、kill switch、版本回退。
6. **性能容量**：2 倍峰值、长稳、上游慢响应、突发流量、队列/存储水位和 noisy neighbor。

### 12.2 GA 证据清单

以下每一项必须有可审阅的测试报告、演练记录、负责人、日期、环境与未解决例外；仅提供架构图、脚本或口头确认不算通过。

| 准入项 | 必需证据 | 通过标准 |
|---|---|---|
| 权限与委托 | 权限矩阵、撤权、重放、跨租户渗透报告 | 所有 P0 用例通过，无跨租户数据泄露 |
| 写入一致性 | 并发、崩溃、响应丢失与对账故障注入 | 不产生第二笔业务写；所有 UNKNOWN 有终态或人工处置 |
| 审批与止损 | 调包、审批后撤权、在途 kill switch 演练 | 未授权 commit 不到达老系统；在途副作用可追 |
| 性能与容量 | 2 倍峰值、长稳、上游劣化报告 | 达到公开 SLO，扩容阈值与容量余量明确 |
| 备份与容灾 | 数据库、审计、Registry 恢复及切换记录 | 达到 RPO/RTO，无写请求自动重放 |
| 隐私与安全 | 威胁建模、渗透、数据清单、保留/删除评审 | P0 问题清零；例外有期限、owner 和批准人 |
| 供应链 | SBOM、签名验证、漏洞与许可证报告 | Critical 清零；High 无正式风险接受不得上线 |
| 可运维性 | Dashboard、告警、Runbook、值班与支持演练 | 告警可发现、人员会处置、升级联系人有效 |
| 业务验收 | owner 验收、财务/业务对账、补偿演练 | 关键业务结果和差异处理获书面确认 |
| 发布与回滚 | N-1 兼容、迁移、回滚、灰度与自动暂停记录 | 可回退且不重放写，暂停条件真实生效 |

任何安全例外必须记录影响、补偿控制、责任人、批准人和到期日；到期未续审自动阻止相关能力扩大灰度或继续开放写。平台 GA 不代表每个新能力自动 GA，每个 R2/R3 能力还需独立业务验收。

### 12.3 分阶段发布

| 阶段 | 范围 | 退出标准 |
|---|---|---|
| P0 开发验证 | Mock、单环境、HTTP Adapter、只读、身份与基础审计 | 契约、权限、SSRF、重放和注入测试通过；不宣称生产可用 |
| P1 预发写验证 | Operation Store、条件提交、端到端幂等、状态查询、补偿与故障注入 | 第 6 章核心故障场景全部通过 |
| P2 受限生产试点 | 白名单租户/能力/额度、审批控制台、人工平账、值班与恢复演练 | 至少一个真实业务周期对账通过；仅开放验收过的 R0/R1 和少量 R2 |
| P3 GA | 多副本容灾、2 倍峰值、季度恢复、控制台、支持、合规与证据矩阵 | 第 12.2 节全部通过，按错误预算逐步放量；不一次性开放全部写能力 |

首发生产默认关闭 R3 自动写。灰度以租户、Agent、能力和风险为维度，自动暂停条件至少包括异常拒绝率、重复写、UNKNOWN 积压、审计失败、补偿失败与 SLO 错误预算耗尽。

---

## 13. 已知边界与后续演进

- MoonBit 用于数据面核心和 Wasm 插件可以发挥类型与沙箱优势，但控制面、SDK 和集成组件可按团队生态选择成熟技术，避免为语言统一牺牲可运维性。
- 强类型可以强制写能力实现预检、状态和补偿接口，但不能证明实现语义正确；必须配合契约测试和故障注入。
- 跨系统 Saga 只提供可追踪的最终一致性与人工对账路径，不提供跨系统 ACID 保证。
- 多地域、多协议、自定义策略证明、边缘离线运行和更多 SDK 应按真实需求单独评审，纳入各自威胁模型、兼容性与 GA 证据。
- 本文的实现完成度、性能数值、许可证结论和合规结论目前均未由仓库内代码或报告证明。达到“设计补齐”不等于达到“正式上线”。

---

## 附录 A：核心设计结论

- **低侵入**来自声明式契约、受控 Adapter 和老系统业务授权协作，而不是任意 SQL/URL 透传。
- **授权可信**来自 Gateway 生成的主体链、权限交集、字段/行下推和 commit 前在线复核，而不是 Agent 自报 context。
- **写安全**来自权威 Operation Store、条件提交、端到端幂等、审批绑定、fencing、UNKNOWN 恢复与人工对账，而不是仅靠 dry-run 或补偿函数。
- **两个沙箱**分别限制不可信 Agent 工具和持有业务凭证的 Adapter，避免信任域混淆。
- **可审计**来自完整事件时间线、WORM、签名检查点、隐私最小化和证据导出，而不是单条成功日志。
- **可上线**必须由第 12 章的可验证证据证明；本文档本身不是 GA 证明。

## 附录 B：实现前必须冻结的工程制品

1. 版本化 OpenAPI/Proto、JSON Schema、错误码和 SDK 重试一致性测试包。
2. Operation/Approval/Idempotency/Quota 数据模型、唯一约束、事务边界与 fencing 算法说明。
3. 用户委托、工作负载身份、token exchange、撤权与 kill switch 时序图及测试。
4. Gateway/Adapter/老系统超时、取消、状态查询、对账与恢复 Runbook。
5. 控制台原型、RBAC 矩阵、审计证据格式与隐私保留策略。
6. 第 12.2 节证据目录、测试报告模板、例外记录和灰度发布检查单。
