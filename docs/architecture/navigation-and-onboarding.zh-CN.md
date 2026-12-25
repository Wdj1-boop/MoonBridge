# 主导航与系统接入向导

## 菜单分组

1. **工作台**：工作概览、AI 会话、集成任务、写操作中心。承载高频核心业务。
2. **业务与知识**：业务信息、知识库。独立业务数据与文档，不参与接入步骤锁定。
3. **智能体资源**：Agent 协作、工具池。管理 Agent 注册和工具生命周期。
4. **接入与配置**：接入向导、运行环境、基础信息、接口接入、服务认证、模型供应商。配置项按依赖排序，模型供应商为可选增强。
5. **组织与治理**：组织与成员、权限策略。角色与成员作为组织工作区内部入口，不再重复设置一级菜单。

> 当前 Native 主导航共 5 组 14 项：工作空间（AI 助手、业务办理、审批与异常、知识库、任务编排）、接入与集成（接入向导、服务与接口、基础组件）、模型与能力（模型服务、能力契约）、组织与权限（组织与授权、授权诊断）、运行与审计（运行监控、审计中心）。

## 运行监控

- 展示运行指标与写入开关，并接入事务型发件箱运维：摘要显示死信、待投递与已投递数量，列表支持 `dead`/`pending`/`delivered` 状态切换与序号游标“加载更多”，已加载页数超过 1 页时写入地址栏 `outboxpages`（最多恢复 20 页），刷新或分享链接后按已加载页数携带游标逐页重新查询并恢复列表；状态筛选同步写入地址栏 query 参数 `outbox`（默认 `dead` 不写入，非法值回退为 `dead`），切换状态或刷新列表会重置回第一页；刷新、分享链接或浏览器后退后自动恢复，离开运行监控页签时清除 `outbox` 与 `outboxpages`。
- `GET /api/v1/outbox` 每次查看记录 `outbox.view` 审计事件；死信仅在确认弹窗后通过 `POST /api/v1/outbox/{eventId}/retry` 重新入队，并记录 `outbox.retry`。
- 列表区分加载中、空态、刷新失败保留上次结果与首次加载失败四种状态，避免把故障显示成空列表。
- 顶部展示运行告警：从 `GET /api/v1/metrics` 读取服务端按阈值评估的 `alerts` 与 `alertSummary`，显示正常/警告/严重状态、严重与警告数量，可按级别筛选并查看中文告警说明、当前指标值与阈值。
- 展示队列与未决时长：任务排队数与最早等待时长、未决操作数与持续时长、发件箱积压、Worker 心跳与陈旧数量（仅统计心跳保留窗口内的实例，窗口由 `MB_WORKER_HEARTBEAT_TTL_SECONDS` 配置，默认 600 秒，超过窗口的心跳行由 Worker 清理）、近 24 小时审计归档失败及最近一次结果、审计链已封链与未封链数量及最早等待时长。
- 展示告警 Webhook 投递摘要（活动、待投递、已通知、投递耗尽、近 24 小时已通知/失败/已解除、最近尝试与最近成功通知时间）与当前生效的告警阈值；刷新失败时保留上次结果并允许重试。
- 展示告警 Webhook 配置状态（`GET /api/v1/metrics` 的 `alertWebhook.configured/valid/reason`，不返回地址与令牌；状态由 Worker 持久化在 `bridge.settings.alert_webhook`，API 与 Worker 环境分离时仍可准确展示）：未配置时明确提示仅记录投递状态而不外发；配置无效时提示对应原因并说明 Worker 将失败关闭。
- 运行监控支持可配置自动刷新（关闭/5/15/30/60 秒，保存在浏览器会话中）：自动刷新仅重新读取 `/api/v1/metrics`，不重复写入 `outbox.view` 或 `alert.delivery.view` 审计事件；页面隐藏时暂停，恢复可见后立即刷新一次，并在页面顶部显示最近一次成功刷新时间与“完整刷新”入口。
- 告警投递明细通过 `GET /api/v1/alerts/deliveries`（需要 console 身份与 `operate` 权限）展示每个告警活动时段的严重级别、状态（待投递/已通知/投递耗尽/已解除）、尝试次数、活动时段、最后尝试时间、最近错误与通知编号；查看记录 `alert.delivery.view` 审计事件。活动告警经确认后可“重新通知”，调用 `POST /api/v1/alerts/deliveries/{code}/retry` 生成新的通知编号并重置重试次数，记录 `alert.delivery.requeue` 审计事件；投递中返回 409 `ALERT_DELIVERY_IN_FLIGHT`，已解除返回 409 `ALERT_DELIVERY_INACTIVE`，告警码非法或不存在返回 404。同一响应附带 `history`：24 个 UTC 整点小时桶（`buckets`，含 notified/failed/exhausted/resolved/requeued 计数，空小时补 0）、窗口汇总 `totals` 与按 `(at,id)` 降序游标分页的原始事件 `recent`（默认每页 50 条、`limit` 1–200，每行带 `cursor`，响应返回 `nextCursor`/`hasMore`/`recentLimit`，时间、告警码、事件、尝试次数、错误码与通知编号）；`history` 支持 `code` 与 `event` 查询参数按告警码和事件类型同时筛选趋势、汇总与原始事件，`before` 取上一页 `nextCursor` 继续加载更早记录；分页不影响 24 小时趋势与 `totals`；参数非法、重复或未知时返回 422 `ALERT_QUERY_INVALID`，响应 `filters` 回显实际筛选，`alert.delivery.view` 审计记录筛选与分页参数；控制台在趋势区域提供告警码与事件下拉筛选及清除入口、每页 50 条的“加载更多历史事件”按钮，空筛选结果给出明确提示；筛选条件同步写入地址栏 query 参数 `alertcode` 与 `alertevent`，已加载页数超过 1 页时写入 `alertpages`（最多恢复 20 页），切换筛选、刷新或重新通知会重置回第一页，非法值忽略，离开运行监控页签时清除；刷新、分享链接或浏览器后退后自动恢复并按页携带游标逐页重新查询；可将当前已加载的筛选事件（可包含多页）导出为带 UTF-8 BOM 的 CSV，单元格按 RFC 4180 转义并对以 `= + - @` 开头的内容加前缀中和表格公式注入。另提供 `GET /api/v1/alerts/deliveries/export`（接受 `code`、`event` 筛选及可选 `before` 游标与 `limit` 1–5000，默认 5000）由服务端按筛选分批导出全部匹配事件（每批响应返回 `csv`、`rowCount`、`maxRows`、`limit`、`nextCursor`、`hasMore`、`truncated`、`retentionDays` 与 `filters`，UTF-8 BOM、RFC 4180 转义与表格公式注入中和；`hasMore` 为 true 时以 `nextCursor` 作为下一批 `before` 继续），记录 `alert.delivery.export` 审计（含筛选、游标、条数与是否继续），控制台“导出全部 CSV”按钮会自动按游标分批续导并合并为单个文件。历史由 Worker 在每次投递结果与重新通知时写入 `bridge.alert_delivery_history`（迁移 043，保留 30 天，不保存 Webhook 地址、令牌或载荷正文）。当请求头 `Accept` 显式包含 `text/csv` 时，导出接口直接以 `text/csv; charset=utf-8` 分块返回 CSV 正文，并通过 `X-MB-Next-Cursor`、`X-MB-Has-More`、`X-MB-Row-Count`、`X-MB-Max-Rows`、`X-MB-Truncated` 与 `X-MB-Retention-Days` 响应头回显续导元数据，`Content-Disposition` 提供稳定文件名；未显式请求或使用通配符时保持原有 JSON 封装，错误响应仍为 JSON。控制台“导出全部 CSV”会显式发送 `Accept: text/csv`，流式读取 CSV 正文并依据 `X-MB-Next-Cursor`、`X-MB-Has-More`、`X-MB-Row-Count`、`X-MB-Max-Rows`、`X-MB-Truncated` 等响应头继续分批合并；若服务端返回 JSON 封装或代理忽略 `Accept`，则自动回退到原有 JSON 解析，错误响应始终按 JSON 处理。控制台全量导出时显示已导出条数与当前批次进度，可随时“取消导出”且不生成下载；失败时在原位保留错误提示与“重试导出”入口，重试仍沿用本次导出开始时的已应用筛选并从首批重新续导，筛选变更会清除旧的导出失败提示。

## 审计中心

- 仅具备 `audit` 权限的控制台身份可见（直接访问无权限页签时展示明确的无权限提示）。
- 页面顶部展示审计链完整性校验：调用 `GET /api/v1/audit/integrity` 重放哈希链，展示校验通过/失败、全部已封链/未封链条数、已封链与已核对条目、审计事件总数、链头哈希以及失败链序号与错误码；每次校验本身记录 `audit.chain.verify`。
- 调用 `GET /api/v1/audit/events` 按动作前缀、操作账号、关联资源或 UTC 日期区间（`from`/`to`，`YYYY-MM-DD`，含首尾日期，非法日期或起始晚于结束返回 422）筛选，默认每页 50 条（最大 200），使用序号游标“加载更多”，避免新事件插入导致重复。提交查询后已应用的筛选条件同步写入地址栏 query 参数 `auditaction`、`auditactor`、`auditref`、`auditfrom`、`auditto`（输入中的未提交草稿不写入，超长值按输入上限截断，非法日期忽略，离开审计中心页签时清除），已加载页数（超过 1 页时写入 `auditpages`，最多恢复 20 页）也同步写入；刷新、分享链接或浏览器后退后自动恢复并按页重新查询。
- 支持将当前已加载的审计事件导出为 CSV：带 UTF-8 BOM、RFC 4180 转义，并对以 `= + - @` 开头的单元格做表格公式注入中和；文件名包含时间戳与已应用筛选（仅保留安全字符）；导出内容仅包含当前审计列表已展示的序号、时间、动作、账号、关联资源与详情。另提供 `GET /api/v1/audit/events/export`（`audit` 权限）按动作前缀、操作账号、关联资源或 UTC 日期区间（`from`/`to`，`YYYY-MM-DD`，含首尾日期）筛选在服务端分批导出全部匹配事件（可选 `before` 游标与 `limit` 1–5000，默认 5000；响应返回 `csv`、`rowCount`、`maxRows`、`limit`、`nextCursor`、`hasMore`、`truncated` 与 `filters`，UTF-8 BOM、RFC 4180 转义与表格公式注入中和），记录 `audit.export` 审计（含筛选、游标、批次大小、条数与是否继续）；控制台“导出全部 CSV”按钮会自动按游标分批续导并合并为单个文件，重复游标或非法参数会失败关闭。当请求头 `Accept` 显式包含 `text/csv` 时，导出接口直接以 `text/csv; charset=utf-8` 分块返回 CSV 正文，并通过 `X-MB-Next-Cursor`、`X-MB-Has-More`、`X-MB-Row-Count`、`X-MB-Max-Rows` 与 `X-MB-Truncated` 响应头回显续导元数据，`Content-Disposition` 提供稳定文件名；未显式请求或使用通配符时保持原有 JSON 封装，错误响应仍为 JSON。控制台“导出全部 CSV”会显式发送 `Accept: text/csv`，流式读取 CSV 正文并依据 `X-MB-Next-Cursor`、`X-MB-Has-More`、`X-MB-Row-Count`、`X-MB-Max-Rows`、`X-MB-Truncated` 等响应头继续分批合并；若服务端返回 JSON 封装或代理忽略 `Accept`，则自动回退到原有 JSON 解析，错误响应始终按 JSON 处理。控制台全量导出时显示已导出条数与当前批次进度，可随时“取消导出”且不生成下载；失败时在原位保留错误提示与“重试导出”入口，重试仍沿用本次导出开始时的已应用筛选并从首批重新续导，筛选变更会清除旧的导出失败提示。
- 覆盖加载、空态、错误重试与详情展示；读取行为本身记录 `audit.view` 审计事件。

## 步骤依赖

```text
运行环境
  → 基础信息
  → 接口与能力
  → 服务认证
  → 集成验证
```

- 运行环境：数据库和本地组件可用。
- 基础信息：业务类型、风险等级、接口动作和 HTTP 方法可用。
- 接口与能力：至少一个接口启用集成编排。
- 服务认证：凭证已配置且连接测试通过。
- 集成验证：真实任务完成且证据可查询。

未完成步骤显示锁定状态及原因。已完成步骤可以返回修改。锁仅用于存在依赖的配置流程，业务信息、知识库、Agent、工具、写操作和组织治理等独立功能始终按原权限直接访问。

## 变更影响

- 基础信息晚于接口合同更新：接口步骤标记需要复核。
- 接口晚于认证测试更新：服务认证标记需要重新测试，集成任务暂时锁定。
- 认证或接口晚于最近验证任务更新：集成验证标记需要重新验证。
- 服务认证通过前点击集成任务，会进入接入向导的认证步骤，而不是展示空白或失败页面。

## 状态与接口

`GET /api/setup/progress` 由服务端根据数据库、接口、凭证测试和真实运行记录实时计算：

- `steps[].status`：complete/current/locked/stale。
- `completed/total/percent/currentStep`：整体进度和当前位置。
- `readiness.integration`：是否允许进入集成任务。
- `readiness.verification`：验证任务是否已完成且未过期。

前端每次路由渲染都会刷新该状态，侧栏进度卡、步骤标记和向导保持一致。

## 验证

- 后端测试覆盖默认锁定、认证解锁、完成验证及接口变更后的过期状态。
- 浏览器覆盖锁定原因、返回修改、认证后解锁、执行验证、5/5 完成状态和 390px 移动端布局。
