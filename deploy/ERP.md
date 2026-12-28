# ERP 连接器契约 v1

本交付面向经企业授权的 HTTPS JSON 服务。ERP 厂商接口需要提供下列协议，或在企业内网部署转换层。系统不会探测任意 ERP 地址。测试中的 HTTP 服务只用于故障注入。生产端不能直接把地址指向旧版 Node 演示服务。

## 通用要求

- Worker 将固定路径拼接在 MB_ERP_URL 之后，使用 POST、UTF-8 JSON 和 Bearer 凭证。读取与预检用 MB_ERP_READ_TOKEN，提交和查证各用自己的令牌。生产仅接受 HTTPS，网关按环境限制域名、端口和出站网络。单次 6 秒，响应正文最多 1 MiB，成功协议均为 200。未验证的写入回执视为未知。
- 每次附带 department、target、capability、actor、binding、requestId。target 是客户或供应商主键，binding 是授权绑定，requestId 关联本地资源。同一资源多页读取共用 requestId。ERP 必须独立限制凭证的授权范围，拒绝跨部门请求。所有成功响应都要回显同一 department 与 target，任一不匹配会中止当前分支。以下 JSON 省略这些公共字段。
- 首版以既定部门、能力和聚合结果字段授权。企业必须确认来源数据具有可信部门归属。不要授权无法按部门划分的全员汇总接口。只在独立测试环境演练故障。

## 查询

1. POST /resolve 提交 subject 和 month，例如 customerId 与 2026-11。只允许唯一匹配。响应含 matches 数值 1、不可变 snapshot 和 RFC 3339 格式 asOf。客户存在多个同名记录时必须先取得唯一编号。按姓名返回候选列表的交互尚未接入。
2. POST /read 提交 source、month、snapshot、cursor。首个 cursor 为空字符串。返回 items、snapshot、complete，非最后页必须包含下一游标 next。最后页必须有 total，指分页传输的行数合计，包含重叠行。每项必须包含 department 和对应主体 ID。每指标不超过 100 页和 10000 行。页间快照必须一致，重复主键内容冲突则不能合计。
3. 日期必须返回带 +08:00 的时间戳。月度按上海自然月统计。财务金额必须是带符号十进制字符串，整数部分最多十二位，小数最多两位。币种接受 CNY、USD、EUR、GBP、HKD。零行与金额净额为零分别标记。每个指标单独聚合，失败指标不会用其他指标代替。

| 来源 | 主体 | 主键 | 日期 | 生效状态 | 公式 |
|---|---|---|---|---|---|
| orders | customerId | orderId | placedAt | CONFIRMED 或 SHIPPED | 去重计数 |
| shipments | customerId | shipmentId | shippedAt | SHIPPED | 去重计数 |
| postings | customerId | entryId | postedAt | POSTED | 分币种合计 netRevenue 减 cost |
| purchases | supplierId | purchaseId | orderedAt | CONFIRMED | 去重计数 |

内置配置见 `migrations/baseline_bundle.sql` 中的逻辑迁移版本 2（原 `002_catalog.sql` 节段）。新增查询可在能力管理中复制 JSON，按数据源已有字段调整主键、时间、状态与金额字段。新增物理来源须先更新白名单与连接器测试。改版前由业务负责人用独立报表确认口径。

## 备注变更

POST /preview 发送 input.customerId 与 input.note。成功响应示意如下。

```json
{"readOnly":true,"affected":1,"risk":"R2","before":{"version":7,"note":"每月末对账"},"after":{"note":"每周三对账"}}
```

预检不得写业务数据。基准版本是正整数，当前支持 32 位整数，最大基准值 2147483646。提交必须按对象当前版本原子更新，且变更后的版本精确加一。POST /commit 请求示意如下。

```json
{"commandId":"稳定的 UUID","expectedVersion":7,"digest":"服务端审批摘要","input":{"customerId":"C-102","note":"每周三对账"}}
```

要求 ERP 同一事务内登记 commandId 与业务变更。该命令号相同而参数不同须拒绝，重放相同请求只能返回原结果。响应必须来自权威交易流水。POST /lookup 只传 commandId 和公共字段，不执行变更。两者确定成功时返回相同格式。

```json
{"commandId":"原命令号","outcome":"SUCCEEDED","authoritative":true,"version":8,"note":"每周三对账","externalRef":"ERP流水号"}
```

仅在明确证明命令没有应用且今后也不可能再生效时，返回以下结果。

```json
{"commandId":"原命令号","outcome":"NOT_EXECUTED","authoritative":true,"terminal":true,"externalRef":"ERP拒绝凭据"}
```

查不到、处理中、超时和流水冲突均保持 UNKNOWN。随后按 5、30、120 秒间隔查证，仍不明确转 MANUAL_REQUIRED。人工核对必须取得下游依据并由另一名有权限人员复核。未决操作的目标禁止再次自动提交。非自动办理的 tickets 只能结案为 MANUALLY_COMPLETED 或 NOT_EXECUTED。补偿使用同一个 /preview 与 /commit 契约，另立申请并核对原版本。严禁对未决操作尝试恢复。

## 应用接口

- 基地址 /api/v1。工作台经身份代理注入可信登录，POST 要求同源 Origin、application/json 和 Idempotency-Key。变更已有资源要求 If-Match 包含带双引号的 revision。重试须复用相同键、请求体和原 If-Match。超时后优先 GET 原资源核对。
- GET me、capabilities、history、definitions、metrics。history 返回近期 100 条，按当前权限再过滤。GET plans/{id}、runs/{id}、jobs/{id}、operations/{id}、tickets/{id}、evidence/{id}。
- POST plans 接收 capability、input。取得 READY 后 POST runs 传 planId。中断可 POST runs/{id}/cancel。建议轮询间隔至少一秒。状态 PARTIAL 不能用于整体结算。
- POST operations 创建异步预检，GET jobs/{id} 取得 result.operationId。人工模式直接生成 tickets。POST operations/{id}/submit、decisions、commit、cancel、reconcile、compensations。送审和提交传 expectedDigest，审批额外传 decision 和 reason。决定值 APPROVE 或 REJECT。人工处理在对应资源追加 claim、proposals、reviews。提议传 outcome 和 externalRef，复核传相同 externalRef。
- POST definitions 统一以 action 区分 draft、validate、review、publish、canary、promote、cancel、suspend、rollback。draft 传 code、spec，其他传 code、version（rollback 的 version 为要恢复的目标版本）。draft、validate、publish 的响应附带 compatibility 与 impact：前者将候选 spec 与当前已发布版本逐字段比较（仅 name 变更为兼容；公式、时间字段、过滤条件、主键、来源、主体、类型/风险、指标增删与任何未知字段差异均为破坏性变更，states 忽略顺序），后者列出引用该能力的活跃绑定/Agent 数量、在途计划/运行/操作与待审批操作（各最多 20 条，含 byKind/byState 汇总）。破坏性变更须以新版本发布，发布前应据此处理或确认在途引用；发布后旧版本立即 RETIRED，引用旧版本的未决资源将返回 VERSION_CHANGED。rollback 需要 publish 权限，仅接受目标版本状态为 RETIRED（此前发布过且已被新版本替换）且不同于当前活动版本的版本；服务端重新校验规格后在事务内把当前活动版本置为 RETIRED、把目标版本切换为 PUBLISHED，并记录 rollback 审计事件、返回 compatibility、impact 与 rolledBackFrom，其他目标状态返回 409 REVIEW_OR_STATE_REQUIRED。canary 需要 publish 权限和 1–20 个不重复的 departments（非法返回 422 INVALID_DEPARTMENTS），仅允许 REVIEWED 版本；进入 CANARY 后保留当前 PUBLISHED 稳定版本作为其他部门的回退，匹配部门的目录与执行解析到灰度版本，同一能力同时仅允许一个 CANARY（冲突返回 409 CANARY_ACTIVE）。promote 将 CANARY 版本转为 PUBLISHED 并将旧 PUBLISHED 置为 RETIRED，cancel 将 CANARY 版本置为 RETIRED 并恢复稳定版本；PUBLISHED 停用、接口同步或重新发布均会退役遗留 CANARY 并清空灰度部门；canary、promote、cancel 均记录带 departments、compatibility 与 impact 的审计事件。POST controls 传 writes 布尔值，切换使旧预检失效。POST policy/evaluate 传 scope，返回本人当前身份的权限交集。POST suggestions 传 capability、question、allowModel 和可选 design，结果只填充候选表单。
- MCP 在 /mcp 使用 JSON-RPC HTTP，兼容目标 2025-11-25。支持 initialize、notifications/initialized、ping、tools/list、tools/call。工具仅限 sales_customer_month、run_status、customer_note_preview、preview_status、operation_status。有状态调用需 requestKey。没有通用转发、批准或提交工具。只配置已注册的 OAuth 客户端。
- 具体样例、输入输出检查与错误处理以 apps/console/verify.mjs 和 backend 下的路由为准。设计稿中的路径和返回值有部分变化，不能把草案直接当作 SDK。
