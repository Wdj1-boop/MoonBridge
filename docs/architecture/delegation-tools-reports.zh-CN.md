# 委派令牌、动态工具与双模报表

本文描述 Native 主实现，不适用于 `apps/web` 存档原型。

## 1. 调用身份与 MoonBit 拦截器

`backend/delegation.mbt` 负责签发和内省，`backend/service_client.mbt` 是所有业务 HTTP 调用的统一入口。每次调用执行以下顺序：

1. 根据当前 Binding、部门、audience 和 scope 生成随机 `mbd_` 令牌，数据库仅保存 SHA-256。
2. 有效期最长 60 秒，且不得超过 Binding 自身的有效期。
3. 自动注入 `X-MoonBridge-Delegation` 与 `X-MoonBridge-Delegation-Jti`。
4. 下游使用服务 ID 和目录凭证调用 `/api/v1/delegation/introspect`。
5. 内省重新检查 token hash、audience、有效期、撤销标记、Binding active/epoch 和当前有效 scope。
6. 响应行仍按部门和字段映射复核；委派令牌不能扩大权限。

旧系统继续使用目录中的 Authorization 服务凭证。MoonBridge-aware 下游必须同时验证委派头，不得把服务账号当成最终用户。`/api/v1/token/exchange` 供已认证客户端显式获取委派令牌；业务 Worker 不需要保存原始用户 Token。

交换端点同时兼容项目原有 `{audience, scopes}` JSON 和 RFC 8693 风格请求。标准字段为 `grant_type=urn:ietf:params:oauth:grant-type:token-exchange`、`subject_token`、`subject_token_type`、`requested_token_type`、`audience`、`scope`，可使用 JSON 或 `application/x-www-form-urlencoded`。`subject_token` 必须与当前 Authorization Bearer 完全一致，且先通过现有认证和 Binding 校验；响应包含 `access_token`、`issued_token_type`、`token_type`、`expires_in` 和空格分隔的 `scope`。重复表单字段直接拒绝，原始 subject token 不写日志。

`examples/moonbridge-service-sdk/index.mjs` 提供下游参考拦截器。它在读取业务数据前调用内省，检查 audience、scope、subject 和部门；不缓存令牌，因此 `/api/v1/delegation/revoke` 和 Binding epoch 变化会在下一请求生效。`examples/t100-adapter` 已使用该拦截器，并以 claims.department 过滤返回行。

Genero SOAP 的 `departmentField` 支持点路径，嵌套条目最多 16 层，重复字段输出数组。MoonBit 在返回普通 JSON 或 SOAP 结果前都会逐行复核该路径与当前部门是否一致，不能通过把越权部门藏入嵌套对象绕过行级校验。

`backend/mtom.mbt` 处理有界 `multipart/related`：MIME 头最多 8 KiB、最多 16 个 part、总响应 1 MiB、单附件 256 KiB，支持 binary 和 Base64 transfer encoding。附件返回 CID、Content-Type、实际字节数和真实内容 SHA-256；默认仅返回元数据，只有响应映射显式设置 `includeAttachments:true` 时才返回不超过 64 KiB 的 Base64 内容。私有压缩、加密、签名和流式大附件不在通用适配器范围内。

## 2. 动态工具生命周期

```text
现有能力不足
  → 模型生成 moonbridge-tool/v1
  → 全接口静态权限与只读预检
  → Worker 沙箱真实调用
  → TEMPORARY_ACTIVE（仅创建 Binding）
  → 成功调用达到阈值
  → PENDING_APPROVAL
  → 非创建者且拥有 publish 权限的审核人复核
  → PROJECT_ACTIVE（部门通用工具池）
  → SUSPENDED（负责人或授权管理员停用，后续调用拒绝）
```

每个工具还保存依赖接口的版本契约哈希和工具版本号。接口 definition 升级后，调用入队、Worker 执行和人工审核都会拒绝旧契约。`/api/v1/tools/revalidate` 会递增工具版本并重新执行真实沙箱；原 `PROJECT_ACTIVE` 或 `PENDING_APPROVAL` 工具即使重新验证通过，也只能回到 `PENDING_APPROVAL`，必须再次独立审核才能恢复通用调用。沙箱执行期间发生契约漂移同样失败。

DSL 示例：

```json
{
  "language": "moonbridge-tool/v1",
  "name": "客户订单摘要",
  "description": "最多返回两条订单",
  "requestSchema": {
    "type": "object",
    "properties": { "customerId": { "type": "string" }, "month": { "type": "string" } },
    "required": ["customerId", "month"]
  },
  "steps": [
    { "op": "interface", "interfaceId": "demo.sales.orders", "input": { "customerId": "$input.customerId", "month": "$input.month" }, "as": "orders" },
    { "op": "project", "fields": ["orderId", "department"] },
    { "op": "limit", "count": 2 }
  ]
}
```

`interface` 只能引用 active 服务和 active 只读接口；`project` 只能投影返回字段（1～20 个非空字符串，拒绝非字符串元素）；`limit` 只接受 1～100；`project`/`limit` 必须位于至少一个 `interface` 步骤之后，`as` 别名在同一工具内不得重复；`requestSchema` 在入队前按闭合 MCP schema 规则校验（`required` 仅接受字符串数组，`type` 必须为字符串）。这些规则在生成、重验与执行前统一失败关闭。沙箱失败不会进入临时可用状态。调用失败、拒绝和成功均写入 `bridge.dynamic_tool_events`。

### 2.1 运行时 Agent 调度（MCP 工具目录）

`POST /mcp` 的 `tools/list` 与 `tools/call` 现在共用同一份权限目录：内置能力（`sales_customer_month`、`run_status`、`preview_status`、`operation_status`、`customer_note_preview`）加上通过全部校验的已归档动态工具。动态工具在机器目录中的名称为 `tool_<uuid>`，其中 uuid 即工具主键，因此不需要客户端额外传递可伪造的工具标识。

只有 `PROJECT_ACTIVE` 的部门通用工具才会出现在运行时目录中：

- 沙箱草稿、沙箱失败、`TEMPORARY_ACTIVE` 和 `PENDING_APPROVAL` 工具仍只在控制台可见。
- 已停用工具会被移出目录，调用直接拒绝。
- 每次列出和调用都会重新校验接口契约哈希、全部依赖接口的只读状态、当前调用者的 scope 上限，以及 `requestSchema` 闭合对象结构。授权撤销或契约漂移会把工具从目录中移除，而不是暴露过期定义。
- `tools/call` 要求参数与 `requestSchema.required` 完全一致，再通过既有的 `dynamic.tool` 执行链路入队，复用同一 Worker 沙箱、用量统计、审计事件与 `tool.mcp.invoke.queued` 审计标记；不存在绕过控制台的第二条执行路径。
- 动态工具 `tools/call` 支持可选的 HTTP `Idempotency-Key` 请求头：携带时以 `mcp/tool/<name>` 为路由复用资源型 `once` 幂等记录，同键重试返回原运行并重新校验资源可见性与当前工具 scope；未携带时保持兼容行为。
- 生成、审核、停用和重新验证仍仅限控制台治理接口，MCP 不能触达。

内置目录保持为不依赖存储的纯函数；运行时目录仅在 API/Worker 完成启动校验并被标记为存储可用后才查询，无存储的单元测试因此不会触达存储，目录只返回内置能力。

## 3. 与双模报表中心的关系

主分支的 `backend/report_*.mbt` 与 `apps/console/Report*.tsx` 是唯一报表实现，提供模板库、手动设计、AI 对话生成、真实数据预览、定时与异常任务、导出和通知。委派与动态工具能力复用同一 Binding 和权限体系，但不引入第二套 `report_templates` 表或简易报表路由。

- 固定模板由报表中心保存版本化 `ReportSpec`，按当前用户与 Agent 权限执行。
- AI 动态生成由 `/api/v1/reports/assistant:generate` 和 `/api/v1/reports/preview` 进入统一规划器，服务端复核指标、维度、字段和数据范围。
- 财务、客户、订单及已连接的其他业务维度均来自授权 Agent 元数据，不内置物料演示接口或数据。
- 报表导出、定时执行和历史数据集读取仍会重新校验当前权限。

动态工具主要 API：

| API | 用途 |
|---|---|
| `POST /api/v1/tools/generate` | 模型生成工具并进入沙箱 |
| `POST /api/v1/tools/invoke` | 调用已验证工具 |
| `POST /api/v1/tools/revalidate` | 契约变化后重新沙箱验证 |
| `POST /api/v1/tools/review` | 独立审核归档或驳回 |
| `POST /api/v1/tools/suspend` | 停用工具 |
| `GET /api/v1/tools` | 工具、沙箱报告与用量 |

`npm run test:advanced` 在隔离数据库中覆盖委派内省、真实下游头、错误 audience/服务凭证、20 次调用触发审核、独立归档、契约漂移、SOAP/MTOM 正反例和浏览器入口。`npm run test:local` 同时执行旧回归和上述专项验收；主分支报表中心继续由 `npm run test:report`、`npm run test:report:model`、`npm run test:report:browser` 和 `npm run test:report:ci` 验证。

异步 AI 生成使用“预留—完成—失败释放”幂等状态机，覆盖动态工具、文档扫描导入与报表助手 AI 生成；报表运行仍沿用其自身已验证的异步任务与幂等机制。预留发生在模型调用之前，相同 Binding、路由和 Idempotency-Key 的重试返回同一任务、`importId` 或报表运行；同键不同输入返回 `KEY_CONFLICT`。进行中请求返回 `IN_PROGRESS`，超过 5 分钟的遗留预留允许安全恢复，普通失败会释放预留。`055_async_idempotency.sql` 仅为 `bridge.requests` 增加完成更新与失败释放权限。
