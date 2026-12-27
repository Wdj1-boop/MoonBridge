# MoonBridge 生产运行手册

## 交付边界

已实现并验证：权限与字段交集、持久化 Worker、只读恢复、outbox、写操作预检/审批/提交/对账、通用语义编排、HTTP Dry Run、OIDC、审计哈希链和运行指标。

本地启动器与演示账号仅用于回环开发环境。生产部署使用 `deploy/compose.yaml`、独立 PostgreSQL 数据库和企业身份域，并通过 `deploy/.env.example` 中的 `MB_*`、`PG*` 与 OIDC 变量完成配置。高可用、KMS、备份恢复、渗透测试、容量和完整多租户迁移必须在目标环境另行验收，不能直接视为免验收 GA。

## 启动前

1. 按 `deploy/README.md` 构建 MoonBit API、Worker、控制台和 Remote Worker。
2. 配置独立 PostgreSQL 17 数据库及受保护的 `PG*` 连接秘密。
3. 设置非默认 `MB_MODEL_CONFIG_KEY`，或按运行手册使用 Vault 托管秘密。
4. 配置企业 HTTPS/OIDC，禁用本地演示登录，不转发演示端口。
5. 写入保持默认关闭；仅在连接器契约、审批和对账验证完成后设置 `MB_WRITE_CONTRACT=verified`（仅接受 `manual`/`verified`，其他拼写使 API/Worker 启动失败 `WRITE_CONTRACT_INVALID`）。Worker 启动时校验 ERP URL 与读令牌（`ERP_HTTPS_REQUIRED`/`ERP_NOT_CONFIGURED`），`verified` 要求写/查证令牌合法且互异（`SEPARATE_WRITE_KEYS_REQUIRED`），`manual` 下已配置的写/查证令牌来源同样校验（`ERP_CONFIGURATION_INVALID`）。
6. 外部业务系统使用 HTTPS origin，并按连接器契约配置独立的预览、提交和查证端点。
7. 代理共享秘密 `MB_PROXY_SECRET`/`_FILE` 生产模式至少 32 字符，任意模式已配置值须来源清晰且满足长度，否则 API 启动失败 `PROXY_CONFIGURATION_REQUIRED`。

## OIDC

OIDC 通过 `MB_ISSUER`、`MB_OIDC_JWKS_URL`、`MB_OIDC_AUDIENCE`、`MB_OIDC_SUBJECT_CLAIM` 等环境变量配置，机器客户端可使用 RFC 7662 introspection 或本地 RS256/JWKS 验证。用户必须预先登记，JWT 不自动创建账号或权限；租户、部门与身份版本必须和本地授权记录一致。API 启动时校验 `MB_ORIGIN` 为精确 HTTPS 源（无路径、末尾斜线与查询串/片段/userinfo，test 模式仅额外允许显式端口回环 HTTP 夹具）且配置的 `MB_ISSUER` 为安全 HTTPS URL（拒绝凭据、查询串、片段、回环/链路本地/元数据主机），非法值分别以 `ORIGIN_CONFIGURATION_INVALID`/`ISSUER_CONFIGURATION_INVALID` 失败关闭；本地演示模式启用时另校验回环 `PGHOST`、`moonbridge_local` 数据库、非空 `MB_ORIGIN`、互不相同的 32–512 字符可打印 ASCII `MB_LOCAL_ADMIN`/`MB_LOCAL_SALES`/`MB_LOCAL_FINANCE` 令牌与 8–128 字符可打印 ASCII `MB_LOCAL_PASSWORD`（`LOCAL_DEMO_CONFIGURATION`）。

原生 API 另提供可选的 OIDC Authorization Code + PKCE 交互登录编排：配置 `MB_OIDC_AUTHORIZE_URL`、`MB_OIDC_TOKEN_URL`、`MB_OIDC_LOGIN_CLIENT_ID`（可选 `MB_OIDC_LOGIN_CLIENT_SECRET`）、`MB_OIDC_ISSUER` 与 `MB_OIDC_JWKS_URL` 后，`GET /api/v1/auth/oidc/login?redirect=/` 发起登录、`GET /api/v1/auth/oidc/callback` 消费一次性 state 并签发 HttpOnly `mb_session` 会话 Cookie，`POST /api/v1/auth/oidc/logout` 撤销会话并清除 Cookie。state、nonce 与 PKCE verifier 保存在 `bridge.oidc_login_states`（迁移 `034`），会话仅以哈希保存于 `bridge.oidc_sessions`；授权/令牌/JWKS 端点必须 HTTPS 且经出站 DNS 校验与地址钉扎，配置不完整或越界使 API 启动失败 `OAUTH_CONFIG_INVALID`，未配置时端点返回 `OAUTH_LOGIN_DISABLED`。默认 Compose 仍由 oauth2-proxy 保护入口；切换原生会话前须允许 `/api/v1/auth/oidc/*` 公开访问并向 API 透传 Cookie，并在目标环境验证真实 IdP 登录与退出。
配置秘密可由 Vault KV v2 在启动时引导：设置 `MB_VAULT_ADDR`、`MB_VAULT_TOKEN`（或 `MB_VAULT_TOKEN_FILE`）与 `MB_VAULT_SECRET_PATH` 后，API/Worker 启动校验前读取一次 KV v2 秘密对象，仅注入白名单中的 `MB_*` 秘密变量；显式环境变量与 `*_FILE` 优先。配置或读取失败会阻止启动（`VAULT_CONFIG_INVALID`、`VAULT_UNAVAILABLE`、`VAULT_RESPONSE_INVALID`），不会部分生效，细节见 `deploy/README.md`。此机制不替代数据库凭据加密密钥的 KMS 托管/轮换与 mTLS（见下段）。
凭据加密密钥可由 Vault Transit 封装托管：配置 `MB_VAULT_ADDR`、`MB_VAULT_TOKEN`（或 `MB_VAULT_TOKEN_FILE`）、`MB_VAULT_TRANSIT_KEY`（可选 `MB_VAULT_TRANSIT_MOUNT`，默认 `transit`）与 `MB_MODEL_CONFIG_KEY_WRAPPED`（`vault:vN:<base64>`，或 `_FILE`）后，API/Worker 在启动校验前解出 `MB_MODEL_CONFIG_KEY`（32–128 个可打印 ASCII 字符），与显式明文密钥互斥；配置、传输或响应异常按 `KMS_CONFIG_INVALID`、`KMS_UNAVAILABLE`、`KMS_RESPONSE_INVALID` 失败关闭且不会部分生效。轮换分为两类：KEK 版本轮换先 `vault write -f transit/keys/<key>/rotate`，再用 `api vault-rewrap`（输出含 `ciphertext`、`fromVersion`、`toVersion` 的 JSON）得到新密文，更新 `MB_MODEL_CONFIG_KEY_WRAPPED` 并重启，Transit 兼容旧版本密文，可平滑回退；对称 DEK 轮换先停止 API/Worker，用当前密钥（`MB_MODEL_CONFIG_KEY`/`_FILE` 或 Transit 解出）与目标密钥 `MB_MODEL_CONFIG_KEY_NEXT`/`_FILE` 执行 `api credential-reencrypt --dry-run` 核对计数，再执行 `api credential-reencrypt` 在单事务内按批重加密 5 张凭据表（失败完整回滚并返回非零），成功后把运行时密钥（或 Transit 重新封装的新 `MB_MODEL_CONFIG_KEY_WRAPPED`）切换为目标 DEK 并重启。该机制已覆盖单活动 DEK 的 KEK 版本轮换与数据库重加密；按租户独立密钥与 mTLS 仍需后续实施，真实 Transit 环境需在目标环境验收。

## 探针与发布检查

- `GET /api/health`：基本信息。
- `GET /api/ready`：数据库就绪；API 收到 SIGTERM/SIGINT 进入优雅停机后返回 503 `draining`。
- API 优雅停机：通过 `MB_SHUTDOWN_DRAIN_SECONDS`（0–30 秒，生产默认 5、test 默认 0）与 `MB_SHUTDOWN_GRACE_SECONDS`（1–120 秒，默认 30）配置。停机时 `/ready` 先返回 503 供负载均衡摘除，现有请求继续完成；drain 窗口结束后新请求返回 503 `SHUTTING_DOWN`，在途请求清零或 grace 到期后关闭监听器并退出，避免信号直接中断请求事务。非法配置使 API 启动失败 `SHUTDOWN_CONFIG_INVALID`；总窗口须小于 Compose `stop_grace_period`（默认 45s）。
- `GET /api/metrics`：Worker、任务、写操作、outbox 和审计指标，需要 `middleware.read`。原生 `/api/v1/metrics` 同时返回容量年龄字段、`alerts`、`alertSummary`、`alertThresholds` 与告警投递状态 `alertDeliveries`；阈值通过 `MB_ALERT_STALE_WORKERS`、`MB_ALERT_OUTBOX_BACKLOG`、`MB_ALERT_DEAD_LETTERS`、`MB_ALERT_UNRESOLVED`、`MB_ALERT_QUEUE_AGE_SECONDS`、`MB_ALERT_UNKNOWN_AGE_SECONDS`、`MB_ALERT_AUDIT_ARCHIVE_FAILURES` 配置，非法值返回 `ALERT_CONFIG_INVALID` 且不静默放宽监控。配置 `MB_ALERT_WEBHOOK_URL` 与 `MB_ALERT_WEBHOOK_TOKEN` 后 Worker 通过持久化投递状态（迁移 `033`）向外部 Webhook 推送 firing 告警，按活动期去重并重试；配置 `MB_ALERT_WEBHOOK_URL` 与 `MB_ALERT_WEBHOOK_TOKEN` 后 Worker 通过持久化投递状态（迁移 `033`）向外部 Webhook 推送 firing 告警，按活动期去重并重试；地址/Token 非法使 Worker 启动失败 `ALERT_WEBHOOK_CONFIG_INVALID`。Worker 心跳保留窗口通过 `MB_WORKER_HEARTBEAT_TTL_SECONDS`（60–86400，默认 600）配置；超过窗口的心跳行由 Worker 清理并停止计入 `workers`/`staleWorkers`，重启或缩容后的旧实例不会永久触发 `STALE_WORKERS`（非法值 `WORKER_HEARTBEAT_TTL_INVALID`）。报表临时数据集保留窗口通过 `MB_REPORT_DATASET_TTL_SECONDS`（60–86400，默认 3600）配置，非法或越界值使 API/Worker 启动失败 `REPORT_DATASET_TTL_INVALID`。
- 模型成本治理：配置 `MB_MODEL_COST_INPUT_MICROS_PER_MILLION`、`MB_MODEL_COST_OUTPUT_MICROS_PER_MILLION`（微美元/百万 token）与 `MB_MODEL_MONTHLY_BUDGET_MICROS`（微美元，0 不限制）后，模型调用写入 `bridge.model_usage`（迁移 `035`），`/api/v1/metrics` 返回 `modelCost` 与 `modelMonthly*`，达到 80% 产生 `MODEL_BUDGET_WARNING`，达到/超过预算产生 `MODEL_BUDGET_EXCEEDED` 并阻断新模型调用（调用方自动回退本地规划或静态草稿）；非法配置使 API/Worker 启动失败 `COST_CONFIG_INVALID`。成本按配置单价估算，供应商未返回 `usage` 时标记 `estimated`，不保存任何提示词或回答内容。
- API 响应头 `traceparent` 按 W3C Trace Context 传播：合法上游上下文沿用 trace-id 并签发新 span-id，非法或缺失时生成新的 root 上下文，供 OpenTelemetry 兼容采集器串联。
- 配置 `MB_OTLP_ENDPOINT` 后，API 将每个已完成 JSON 请求的 SERVER span 导出至 `<endpoint>/v1/traces`，Worker 按 `MB_OTLP_INTERVAL_SECONDS`（默认 60 秒）将运行指标与告警评估以 OTLP gauge 导出至 `<endpoint>/v1/metrics`；可选 `MB_OTLP_TOKEN` 作为 Bearer 头发送，`MB_OTLP_SERVICE_NAME` 默认 `moonbridge`。地址须 HTTPS 且经出站 DNS 校验与地址钉扎，非法配置使进程启动失败 `OTLP_CONFIG_INVALID`。
- `GET /api/v1/audit/events`：按序号倒序返回审计事件，需要 console 身份与 `audit` 权限；可选查询参数 `action`（动作前缀）、`actor`（操作账号）、`ref`（关联资源）、`before`（上一页最后一条序号游标）与 `limit`（1–200，默认 50），查询串先按 `application/x-www-form-urlencoded` 解码再校验，过滤值仅允许 `A-Za-z0-9._-`（账号与关联资源可含 `@`），非法编码或参数返回 `AUDIT_QUERY_INVALID`（422）。每次读取会记录 `audit.view` 事件（仅含筛选条件与返回条数），Native 控制台“审计中心”页签提供同一查询与“加载更多”翻页。审计数据仍通过归档与 `apps/audit-verify` 做离线完整性校验。
- `GET /api/v1/audit/integrity`：原生审计哈希链在线校验，需要 console 身份与 `audit` 权限。Worker 在任务轮询中每秒（空闲轮询间隔 200ms，长任务期间顺延到任务轮次之间）将已提交事件按序号封入 `bridge.audit_chain_entries`（迁移 `039`，SHA-256 链接上一条哈希并覆盖规范化事件字段），接口重放整条链并与当前 `bridge.events` 行比较，返回 `moonbridge-audit-chain-report/1` 的 `verify`、`entries`、`checked`、`events`、`unsealed`、`lastHash`、`error`、`failedChainSeq` 与 `complete`；每次调用记录 `audit.chain.verify` 事件。封链后的事件被修改/删除返回 `FAIL`（`AUDIT_ENTRY_TAMPERED`/`AUDIT_EVENT_MISSING` 等）。本地链不能阻止同时改写事件与链表的特权管理员，外部 WORM/异地归档仍需单独配置。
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

## 连接器 SDK 离线校验

在导入或升级连接器接口文档前，可用发布包内的 `connector-sdk validate <service-import.json> [--mode production|test]` 离线检查 `moonbridge.service-import/v1` 文档：复用 `catalog/` 语义规划校验并镜像后端服务/接口/导入规则，报告包含 `sourceDigest`、摘要与带路径的 `errors`/`warnings`，通过退出 0、失败退出 1。默认 `production` 要求 HTTPS 且拒绝回环/链路本地/云元数据地址；`--mode test` 仅额外允许带显式端口的回环 HTTP 夹具。工具不连接数据库或网络，校验通过后仍需在管理员控制台按导入预览、复核和发布流程提交，真实环境端到端迁移验收仍需在目标环境完成。

## 分级停写（Kill switch）

原生控制台“运行监控 → 写入控制”或 `POST /api/v1/controls`（需要 `operate` 权限并携带幂等键）可分别控制：

- `writes`：暂停或恢复提交（Commit），暂停时提交返回 `WRITE_PAUSED`。
- `stopNewTasks`：停止创建新的查询、索引、编排与助手规划任务，返回 `TASKS_PAUSED`。
- `stopNewDryrun`：停止创建新的变更预检（Dry Run），返回 `DRYRUN_PAUSED`。
- `capabilityWriteKills`：按能力编码列表停写，仅阻止该能力的预检与提交，返回 `CAPABILITY_PAUSED`。

四个开关互相独立，可在同一次请求中提交任意字段组合；状态保存在 `bridge.settings`（迁移 `032`），每次变更都会写入审计事件。

## 备份恢复自动演练

`apps/backup-drill`（发布包内为 `backup-drill` / `backup-drill.exe`）提供跨平台、隔离的备份恢复自动演练：要求 `PGHOST` 为回环地址，创建两个随机临时库，对源库连续迁移两次并核对幂等，注册 reviewer 并开启写入，生成 custom 格式备份并校验 `PGDMP` 头与 SHA-256，验证归档可读后以单事务还原并核对 `bindings`、`events`、`definitions`、迁移台账与 `writes=false`，最后始终尝试删除临时库和临时备份文件。

```powershell
$env:PGHOST='127.0.0.1'
# 设置 PGPORT/PGUSER，并通过受保护的 PGPASSFILE 或进程环境提供密码
backup-drill.exe --root . --migrate apps/console/migrate.mjs --enroll deploy/enroll.sql
```

工具只输出一行 `moonbridge-backup-drill-report/1` JSON 报告，报告与失败摘要不包含密码等已知秘密值；`verify=PASS` 且退出码 0 表示演练与清理均成功，清理失败也视为失败。每个命令步骤默认 600 秒超时，可用 `--step-timeout-seconds`（30–3600）调整。该工具用于在隔离测试集群或 CI 定期执行并留存证据，不能替代生产环境的加密备份、WAL 归档、异地保存与 RPO/RTO 验收。

## 运行注意事项

- outbox 是至少一次投递，消费者按 `eventId` 去重。
- dead_letter 必须人工处理，不能直接清空或直接改库：先用 `GET /api/v1/outbox?status=dead` 核对，再在修复下游后通过 `POST /api/v1/outbox/{eid}/retry` 重放，并保留 `outbox.view`/`outbox.retry` 审计。
- API 启动时校验 `MB_LISTEN` 为规范化 IP:端口（默认 `127.0.0.1:8321`，非法值 `LISTEN_CONFIGURATION_INVALID`；test 模式仅允许 `127.0.0.1:<port>`，否则 `TEST_LOOPBACK_ONLY`）；remote-worker 启动时校验 `MB_REMOTE_WORKER_PORT`（1–65535，默认 3211）与 32–512 个无空白可打印 ASCII 令牌，非法配置在监听前非零退出；T100 只读适配器启动时校验 `T100_ADAPTER_PORT`（1–65535，默认 3212）、`T100_ALLOW_DEMO`（仅 `0`/`1`）、`T100_ADAPTER_TOKEN`（非演示模式必填，32–512 个无空白可打印 ASCII 字符）与 `T100_PUBLIC_URL`（非回环地址须 HTTPS，拒绝凭据/查询串/片段/云元数据主机，演示模式仅允许回环地址），非法配置在监听前非零退出。
- 审计链验证失败时停止依赖相关证据自动决策。
- 上线前还需 IdP/JWKS 故障演练、KMS 密钥轮换、数据库与队列高可用、在目标环境按计划执行 `apps/backup-drill` 备份恢复演练并记录 RTO/RPO、容量压测、SSRF/提示词注入测试，以及完整多租户隔离验收。


组织层级、岗位角色、批量授权和审批的操作说明见[工业级组织与权限模型](industrial-iam.zh-CN.md)。生产敏感授权必须执行审批流程，并由后端校验部门范围、角色层级和显式拒绝规则。角色保存时拒绝缺失上级、循环继承与超过 12 层的继承链（`ROLE_PARENT_INVALID`、`ROLE_HIERARCHY_CYCLE`、`ROLE_HIERARCHY_DEPTH`）；成员授权与撤销按目标部门解析成员绑定，多部门成员在任一已授权部门都可正常管理。角色作用域列表拒绝空值、通配符、空白/控制字符、超长与重复项（`INVALID_ROLE_SCOPE`、`DUPLICATE_ROLE_SCOPE`），角色标识仅允许字母、数字及 `. _ - :`（`INVALID_ROLE_ID`）；角色保存与授权变更只更新实际作用域变化的绑定，避免无变化的角色编辑递增无关成员授权 epoch 而使会话、计划或待批单失效；`GET /api/v1/org/roles` 返回当前可管理的 `members` 列表，部门负责人仅能看到本部门成员、授权与组织变更记录；部门负责人可见角色仅包含其授权上限内的可委派角色、本部门已分配角色及其继承祖先，且 `org/changes` 仅返回本部门授权变更；`org/assignments/save` 同时校验角色允许与显式拒绝权限不超过负责人自身有效权限（`ROLE_GRANT_EXCEEDS_MANAGER`），拒绝分配已停用角色（`ROLE_DISABLED`），角色保存与删除通过事务级咨询锁串行化，避免并发修改父角色提交循环继承。
