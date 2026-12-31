export type Cap = {
  code: string;
  name: string;
  risk: string;
  subject: string;
  metrics: string[];
  version: number;
};
export type ModelProvider = {
  id: string;
  name: string;
  enabled: boolean;
  providerType: "openai-compatible" | "ollama";
  baseUrl: string;
  defaultModel: string;
  allowedModels: string[];
  availableModels: string[];
  apiKeyConfigured: boolean;
  status: "active" | "disabled";
  isDefault: boolean;
  healthStatus: "unknown" | "ready" | "error";
  healthError: string;
  healthAt: string;
  updatedAt: string;
  source?: "database" | "environment" | "none";
};
export type ModelConfig = ModelProvider & {
  source: "database" | "environment" | "none";
  canManage: boolean;
  usable: boolean;
  providers?: ModelProvider[];
  healthy?: boolean;
  savedProviderId?: string;
  testedProviderId?: string;
  apiKey?: string;
  clearApiKey?: boolean;
};
export type DepartmentIdentity = {
  id: string;
  name: string;
  role?: string;
};
export type Actor = {
  name: string;
  displayName?: string;
  department: string;
  capabilities: Cap[];
  rights: string[];
  writes: boolean;
  controls?: {
    writes: boolean;
    stopNewTasks: boolean;
    stopNewDryrun: boolean;
    capabilityWriteKills: string[];
    revision: number;
  };
  setupRequired?: boolean;
  departments?: DepartmentIdentity[];
  model: ModelConfig;
};
export type Metric = {
  code: string;
  value?: number;
  amounts?: Record<string, string>;
  status: string;
  source: string;
  error?: string;
  dateField: string;
  empty?: boolean;
};
export type Item = {
  id: string;
  kind: string;
  owner_name: string;
  target: string;
  capability: string;
  version: number;
  rev: number;
  state: string;
  created: string;
  digest: string;
  expires: string;
  command: string;
  input: { month?: string; note?: string; metrics?: string[] };
  result: {
    risk?: string;
    assignee?: string;
    operationId?: string;
    before?: { note: string; version: number };
    after?: { note: string };
    metrics?: Metric[];
    error?: string;
    asOf?: string;
    proposal?: { ref: string; by: string; outcome: string };
    reason?: string;
    version?: number;
    externalRef?: string;
    input?: Record<string, unknown>;
    interfaceId?: string;
    interfaceName?: string;
    method?: string;
    path?: string;
    previewOnly?: boolean;
    httpStatus?: number;
    responseDigest?: string;
    outcome?: string;
  };
};
export type Definition = {
  code: string;
  version: number;
  status: string;
  spec: Record<string, unknown>;
  author: string;
  canary?: { departments?: string[] };
};
export type AuditEvent = {
  seq: number;
  cursor?: string;
  at: string;
  actor: string;
  ref: string;
  action: string;
  details?: unknown;
};
export type AuditPage = {
  events: AuditEvent[];
  nextCursor: string;
  hasMore: boolean;
  limit: number;
};
export type AuditExport = {
  csv: string;
  rowCount: number;
  maxRows: number;
  limit?: number;
  nextCursor?: string;
  hasMore?: boolean;
  truncated: boolean;
  filters: { action: string; actor: string; ref: string; from?: string; to?: string };
};
export type OutboxStatus = "dead" | "pending" | "delivered";
export type OutboxItem = {
  seq: number;
  cursor: string;
  eventId: string;
  actor: string;
  ref: string;
  action: string;
  at: string;
  attempts: number;
  due: string;
  lease: string | null;
  dead: boolean;
  delivered: string | null;
};
export type OutboxSummary = {
  pending: number;
  dead: number;
  delivered: number;
};
export type OutboxPage = {
  items: OutboxItem[];
  nextCursor: string;
  hasMore: boolean;
  limit: number;
  status: OutboxStatus;
  summary: OutboxSummary;
};
export type AuditIntegrityReport = {
  format: string;
  verify: "PASS" | "FAIL";
  entries: number;
  checked: number;
  events: number;
  unsealed: number;
  lastHash: string;
  error: string;
  failedChainSeq: string;
  complete: boolean;
};
const titles: Record<string, string> = {
  DRAFT: "草稿",
  VALIDATED: "已校验",
  REVIEWED: "已审核",
  CANARY: "灰度中",
  PUBLISHED: "已发布",
  SUSPENDED: "已停用",
  RETIRED: "已退役",
  validate: "校验",
  review: "审核",
  publish: "发布",
  canary: "灰度发布",
  promote: "转正发布",
  suspend: "停用",
  rollback: "回滚",
  submit: "送审",
  commit: "提交变更",
  cancel: "取消申请",
  compensations: "申请恢复旧值",
  reconcile: "只读查证",
  claim: "认领处理",
  reviews: "独立复核结案",
  proposals: "提交核对提议",
  plans: "查询预览",
  runs: "查询执行",
  operations: "变更申请",
  jobs: "预检任务",
  tickets: "人工办理",
  LOGIN_REQUIRED: "登录状态已失效，请重新登录",
  RATE_LIMITED: "当前操作过于频繁，请稍后重试",
  REQUEST_IN_PROGRESS: "相同请求正在处理中，请稍候查看结果后再重试",
  STORE_UNAVAILABLE: "系统暂时无法保存或读取数据，请稍后重试；若持续出现请联系管理员",
  AMBIGUOUS_OR_MISSING: "未找到唯一匹配的业务对象，请核对编号",
  NOT_FOUND: "未找到该记录，可能已删除或不在当前权限范围内",
  SESSION_EXPIRED: "会话已过期，请重新登录",
  POLICY_CHANGED: "权限或写入策略已变化，请重新预检",
  CANARY_ACTIVE: "该能力已有灰度中的版本，请先转正或取消",
  INVALID_DEPARTMENTS: "灰度部门无效，请填写 1 至 20 个不重复的部门标识",
  INTERFACE_CHANGED: "接口或服务配置已变化，请重新预检",
  INTERFACE_UNAVAILABLE: "接口或服务已停用，当前不能提交",
  TARGET_BUSY: "该业务对象有待核对或正在提交的写入，请先处理原申请",
  WRITE_PREVIEW_REQUIRED: "写操作需要先生成预检",
  MANUALLY_COMPLETED: "人工已办理",
  order_count: "有效订单",
  shipment_count: "出货单",
  posted_gross_profit: "已入账毛利",
  purchase_count: "采购单",
  READY: "可执行",
  OPEN: "待上传",
  PENDING: "待处理",
  PROCESSING: "处理中",
  REVOKED: "已撤销",
  CONSUMED: "已使用",
  PENDING_APPROVAL: "待审批",
  PREVIEWED: "预检完成",
  PREVIEW_REQUIRED: "需要预检",
  ORCHESTRATE_REQUIRED: "待编排",
  ORCHESTRATION_REQUIRED: "待编排",
  CLARIFICATION_REQUIRED: "需要补充信息",
  EVIDENCE_INSUFFICIENT: "证据不足",
  UNSUPPORTED: "暂不支持",
  CAPABILITY_OR_INPUT_REQUIRED: "缺少可执行的接口能力或必要参数，请补充信息后重试",
  PLANNING_RUN_INVALID: "任务计划标识无效，请重新发送问题",
  PLANNING_RUN_NOT_READY: "任务计划尚未完成，请稍后重试",
  PLANNING_RUN_MISMATCH: "任务计划与当前问题不一致，请重新发送",
  INTENT_MODEL_INVALID: "模型返回的意图格式无效，已切换为本地规则",
  INTENT_CAPABILITY_DENIED: "意图包含未授权能力，已阻止执行",
  INTENT_THRESHOLD_INVALID: "阈值需满足：自动执行 ≥ 检索评估 ≥ 澄清，且均在 0 至 100 之间",
  INTENT_SUBTASK_LIMIT: "子任务数量只能设置为 1 至 3",
  INTENT_CONFIRMATION_NOT_REQUIRED: "该轮次无需澄清确认，或已由其他请求处理",
  FEEDBACK_OWNER_REQUIRED: "只能反馈当前账号自己的助手回答",
  FEEDBACK_RATING_INVALID: "反馈评分无效",
  FEEDBACK_CATEGORY_INVALID: "反馈分类无效",
  FEEDBACK_COMMENT_INVALID: "反馈内容不能超过 1000 字，且不能包含控制字符",
  EVALUATION_CASE_LIMIT: "每次评测需包含 1 至 50 条用例",
  EVALUATION_INTENT_INVALID: "评测用例的期望意图无效",
  EVALUATION_ROUTE_INVALID: "评测用例的期望路由无效",
  ANSWERED: "已回答",
  active: "启用",
  disabled: "停用",
  draft: "草稿",
  validated: "已校验",
  reviewed: "已复核",
  ready: "可检索",
  processing: "处理中",
  pending: "待处理",
  failed: "失败",
  revoked: "已撤销",
  error: "连接失败",
  unknown: "未测试",
  configured: "配置有效",
  COMPLETED: "已完成",
  APPROVED: "待提交",
  REJECTED: "已驳回",
  SUCCEEDED: "已写入",
  NOT_EXECUTED: "确认未执行",
  COMMITTING: "提交中",
  RUNNING: "执行中",
  QUEUED: "排队中",
  MANUAL_REQUIRED: "需人工处理",
  UNKNOWN: "待核对",
  FAILED: "失败",
  PARTIAL: "部分完成",
  CANCELLED: "已取消",
  INVALIDATED: "已失效",
  EXPIRED: "已过期",
  BLOCKED: "不支持该条件",
  NEEDS_INPUT: "请补全条件",
  UNSUPPORTED_FILTER: "存在不支持的筛选条件",
  NOT_AUTHORIZED: "当前账号没有执行此操作的权限，请联系部门负责人调整授权",
  REVISION_CHANGED: "版本已变化，请刷新后重新核对",
  INVALID_IDENTITY: "请重新登录",
  INVALID_LOGIN: "账号或密码有误，请重新输入",
  MODEL_REQUIRED: "请先由管理员启用默认大模型",
  INTERFACE_ADAPTER_REQUIRED: "该 T100 接口需要 Genero SOAP 适配器和已验证地址，当前未执行调用",
  INTERFACE_HTTP_STATUS: "上游接口返回异常状态，请管理员核对地址、协议和授权",
  IMPORT_MODEL_INVALID: "大模型未返回有效的扫描文档，请调整文档后重试",
  IMPORT_DESCRIPTION_LIMIT: "接口描述内容超过长度限制",
  IMPORT_SCHEMA_VERSION: "扫描文档版本不受支持，请下载最新规则",
  IMPORT_INTERFACE_LIMIT: "扫描文档必须包含 1 至 100 个接口",
  IMPORT_INTERFACE_DUPLICATE: "扫描文档包含重复接口，请检查后重试",
  IMPORT_SCOPE_INVALID: "接口权限 scope 格式不正确",
  IMPORT_ROLE_INVALID: "角色模板仅支持业务人员或部门负责人",
  IMPORT_STEP_LIMIT: "每个编排应用最多允许 8 个步骤",
  IMPORT_STEP_INVALID: "编排步骤引用了无效接口或参数结构",
  IMPORT_ALREADY_APPLIED: "该文档已发布，请重新导入后再修改",
  IDENTITY_CHANGED: "当前身份已变化，请重新解析文档",
  BODY_LIMIT: "请求内容过大，请拆分文档或减少附件",
  DOCUMENT_CONTENT_NOT_FOUND: "未找到可预览的文档内容",
  REMOTE_WORKER_CONFIGURATION: "远程扫描 Worker 尚未正确配置",
  REMOTE_WORKER_FAILED: "远程扫描 Worker 执行失败，请检查日志后重试",
  REMOTE_WORKER_TIMEOUT: "远程扫描 Worker 响应超时，请稍后重试",
  REMOTE_WORKER_UNAVAILABLE: "远程扫描 Worker 暂不可用，请稍后重试",
  REMOTE_TOOL_UNAVAILABLE: "远程扫描主机缺少所需命令或工具",
  REMOTE_COMMAND_TIMEOUT: "远程扫描命令执行超时",
  REMOTE_COMMAND_FAILED: "远程扫描命令执行失败，请检查连接和项目内容",
  REMOTE_ROOT_NOT_FOUND: "远程项目目录不存在或无权限访问",
  GIT_SSH_KEY_REQUIRED: "Git SSH 扫描必须使用私钥认证，请配置 SSH 私钥",
  REMOTE_REF_INVALID: "Git 分支或标签名称格式不正确",
  T100_ENDPOINT_INVALID: "T100 服务接口地址格式不正确，请使用 HTTPS 地址",
  REMOTE_WORKER_RESPONSE_LIMIT: "远程扫描 Worker 返回内容超过大小限制",
  REMOTE_WORKER_BODY_INVALID: "远程扫描 Worker 请求内容格式不正确",
  REMOTE_WORKER_BODY_LIMIT: "远程扫描 Worker 请求内容超过大小限制",
  REMOTE_WORKER_UNAUTHORIZED: "远程扫描 Worker 身份认证失败，请检查令牌配置",
  REMOTE_WORKER_METHOD_NOT_ALLOWED: "远程扫描 Worker 不支持当前请求方式",
  REMOTE_WORKER_NOT_FOUND: "远程扫描 Worker 接口不存在",
  REMOTE_SNAPSHOT_INCOMPLETE: "项目快照不完整，请重新扫描",
  REMOTE_USERNAME_INVALID: "SSH 用户名格式不正确",
  T100_SQLPLUS_DISABLED: "当前未启用 T100 数据库直连，请改用 T100 适配器或 WebService",
  T100_SCHEMA_INVALID: "T100 连接模式仅支持大写字母、数字和下划线",
  T100_CONNECTION_PARAMETER_INVALID: "T100 连接参数格式不正确，请检查用户名、密码、主机和端口",
  T100_CONNECTION_FAILED: "无法连接 T100 元数据服务，请检查地址和网络",
  T100_CONNECTION_TIMEOUT: "T100 元数据服务连接超时",
  T100_METADATA_LIMIT: "T100 元数据内容超过大小限制",
  T100_METADATA_INVALID: "T100 元数据格式不正确",
  T100_METADATA_QUERY_FAILED: "T100 元数据查询失败，请检查账号权限",
  T100_METADATA_CONNECTION_FAILED: "T100 元数据连接失败，请检查连接参数",
  T100_HTTPS_REQUIRED: "生产环境必须使用 HTTPS 访问 T100 服务",
  T100_URL_INVALID: "T100 服务地址无效，请使用 HTTP 或 HTTPS 地址",
  REMOTE_SOURCE_NOT_FOUND: "远程项目配置不存在或不在当前部门",
  REMOTE_SOURCE_DISABLED: "远程项目配置已停用",
  REMOTE_CONFIG_EXISTS: "相同来源的远程项目配置已存在",
  REMOTE_RULE_LIMIT: "包含或排除规则最多各 20 条",
  REMOTE_CREDENTIAL_LIMIT: "SSH 私钥或 known_hosts 内容超过长度限制",
  REMOTE_SOURCE_TYPE_INVALID: "远程项目来源类型不受支持",
  REMOTE_PATH_INVALID: "项目目录包含不安全路径",
  REMOTE_REPOSITORY_INVALID: "Git SSH 仓库地址格式不正确",
  REMOTE_HOST_INVALID: "SSH 主机地址格式不正确",
  REMOTE_PORT_INVALID: "SSH 端口必须在 1 至 65535 之间",
  SSH_PRIVATE_KEY_AND_HOST_REQUIRED: "请配置连接凭据，并先获取、确认服务器主机指纹后再扫描",
  REMOTE_HOST_KEY_SOURCE_UNSUPPORTED: "当前连接方式不支持自动获取 SSH 主机指纹",
  REMOTE_HOST_KEY_SCAN_UNAVAILABLE: "远程扫描 Worker 缺少 ssh-keyscan，请安装 OpenSSH 客户端或改用手动导入",
  REMOTE_HOST_KEY_SCAN_TIMEOUT: "获取服务器主机指纹超时，请检查主机、端口和网络后重试",
  REMOTE_HOST_KEY_SCAN_FAILED: "未能获取服务器主机指纹，请检查连接或改用手动导入",
  REMOTE_HOST_KEY_NOT_FOUND: "服务器未返回可用的主机公钥，请检查 SSH 服务配置",
  REMOTE_HOST_KEY_RESPONSE_INVALID: "主机指纹响应未通过安全校验，请重新获取",
  REMOTE_HOST_KEY_RESPONSE_LIMIT: "服务器返回的主机密钥数量超过安全限制",
  LOCAL_SOURCE_DISABLED: "本地目录扫描仅在本地演示环境开放",
  REMOTE_PROJECT_EMPTY: "项目中没有找到可分析的接口或配置文件",
  REMOTE_SCAN_NOT_FOUND: "扫描任务不存在或不在当前部门",
  REMOTE_SCAN_CANCELLED: "扫描任务已取消",
  REMOTE_SCAN_STATE_CHANGED: "扫描任务状态已变化，请刷新后重试",
  REMOTE_RESULT_NOT_FOUND: "远程扫描结果不存在或不在当前部门",
  REMOTE_RESULT_ACTION_INVALID: "扫描结果仅支持启用或停用操作",
  WRITE_PAUSED: "写入已暂停",
  DRYRUN_PAUSED: "变更预检已暂停，请联系管理员确认后再试",
  TASKS_PAUSED: "新的查询与执行任务已暂停，请稍后再试或联系管理员",
  CAPABILITY_PAUSED: "该能力的预检与提交已被停写，请联系管理员",
  AGENT_OR_INTERFACE_DENIED: "当前 Agent 或接口未获得访问授权，请联系部门负责人或系统管理员",
  ORCHESTRATION_NO_MATCH: "当前权限内没有可完成该任务的能力，请联系部门负责人配置接口和 Agent",
  ORCHESTRATION_INVALID_STEP: "任务步骤配置不完整或已失效，请重新生成任务编排",
  AGENT_FLOW_INVALID: "Agent 协作图生成失败，请重新生成任务编排",
  AGENT_FLOW_AGENT_MISSING: "任务步骤缺少执行 Agent，请重新生成任务编排",
  AGENT_FLOW_STEP_LINK_INVALID: "Agent 调用关系无效，请重新生成任务编排",
  AGENT_FLOW_SNAPSHOT_MISMATCH: "Agent 图与任务步骤不一致，请刷新后重试；若持续出现请联系管理员",
  INVALID_DATA: "提交的数据格式不正确，请检查后重试",
  INVALID_SQL: "系统数据处理失败，请联系管理员",
  INVALID_CONTROL: "控制参数无效，请检查开关或能力编码",
  KEY_CONFLICT: "请求与已有操作冲突",
  CONFLICT: "当前数据已被其他操作更新，请刷新后重试",
  OUTBOX_QUERY_INVALID: "发件箱查询条件无效",
  OUTBOX_ALREADY_DELIVERED: "该事件已投递，无需重放",
  OUTBOX_NOT_DEAD: "该事件当前不是死信，无法重放",
  AUDIT_CHAIN_SEQUENCE: "审计哈希链序号不连续",
  AUDIT_CHAIN_PREVIOUS_HASH: "审计哈希链前后哈希不衔接",
  AUDIT_EVENT_MISSING: "哈希链引用的审计事件已缺失",
  AUDIT_ENTRY_TAMPERED: "审计事件内容与哈希链不一致，疑似被篡改",
  AUDIT_CHAIN_STATE_MISMATCH: "审计链条目数与链头状态不一致",
  AUDIT_CHAIN_STATE_HASH: "审计链头哈希与重放结果不一致",
  AUDIT_CHAIN_EVENT_COUNT: "审计事件总数与链覆盖范围不一致",
  AUDIT_CHAIN_UNAVAILABLE: "审计链状态暂不可用，请稍后重试",
  AUDIT_CHAIN_HASH_FAILED: "审计链哈希计算失败",
  AUDIT_CHAIN_BATCH_INVALID: "审计链批次参数无效",
  REQUEST_FAILED: "本次请求未完成，请检查网络后重试",
  SERVICE_URL_INVALID: "服务地址无效，请输入合法的 HTTPS 地址，本地演示可使用回环 HTTP 地址",
  SERVICE_AUTH_INVALID: "服务认证方式不受支持",
  OAUTH2_CONFIG_INVALID: "OAuth2 配置不完整或无效，请检查 Token 地址、客户端 ID、账号和密码",
  OAUTH2_TOKEN_FAILED: "服务应用认证失败，请联系管理员检查 OAuth2 客户端和账号配置",
  MES_WEBSITE_CONFIG_INVALID: "MES 网站认证配置不完整，请检查网站地址、租户 ID、账号和密码",
  MES_WEBSITE_AUTH_FAILED: "MES 网站认证失败，请核对网站地址、租户、账号密码或联系 MES 管理员",
  MES_WEBSITE_PASSWORD_CHANGE_REQUIRED: "MES 要求先修改初始密码，请由管理员登录 MES 网站完成修改后再配置",
  SERVICE_IN_USE: "该服务仍包含接口，请先移除相关接口",
  SERVICE_ACCESS_EMPTY: "请至少选择一项业务权限；如需停用，可保留配置并选择停用状态",
  SERVICE_ACCESS_SCOPE_INVALID: "所选权限不属于当前服务，请刷新服务目录后重试",
  SERVICE_ACCESS_SCOPE_LIMIT: "角色与 Agent 的合并权限不能超过 200 项，请按业务职责拆分授权",
  SERVICE_ACCESS_IN_USE: "该服务仍有成员授权、角色继承或任务编排引用，请先解除关联",
  ROLE_INTERFACE_SCOPE_REQUIRES_AGENT: "请通过正式 Agent 为角色授权，不能直接新增接口权限",
  ROLE_AGENT_GRANT_CONFLICT: "同一 Agent 不能同时允许和显式拒绝",
  AGENT_NOT_PUBLISHED: "只能选择已发布的 Agent",
  AGENT_CATEGORY_INVALID: "Agent 分类信息不正确",
  AGENT_LIFECYCLE_INVALID: "Agent 生命周期状态不正确",
  AGENT_IN_USE: "该 Agent 已被角色或任务引用，不能删除，请先解除关联",
  AGENT_PUBLISH_REQUIRES_SUCCESS: "只有执行成功的临时编排才能发布为正式 Agent",
  AGENT_DATA_SCOPE_INVALID: "Agent 数据范围目前仅支持当前部门",
  AGENT_RISK_INVALID: "Agent 风险等级不正确",
  AGENT_BUDGET_INVALID: "Agent 执行预算超出允许范围",
  AGENT_CONTRACT_INVALID: "Agent 输入输出契约必须是 JSON 对象",
  AGENT_BUDGET_EXCEEDED: "任务超出 Agent 允许的页数或记录数上限，请缩小查询范围",
  AGENT_TIMEOUT: "任务执行超过 Agent 允许的时间，请缩小查询范围或稍后重试",
  PAGINATION_LOOP: "接口分页游标异常，已停止读取，请管理员检查分页配置",
  CREDENTIAL_REQUIRED: "请输入至少 24 个字符的访问凭证",
  CREDENTIAL_LIMIT: "访问凭证长度超出限制",
  INTERFACE_PATH_INVALID: "接口路径无效，请以 / 开头并避免查询参数和不安全路径",
  CONTRACT_INVALID: "接口契约格式不正确，请检查请求 Schema 和响应映射",
  REQUEST_OBJECT_REQUIRED: "请求 Schema 的顶层类型必须是 object",
  INVALID_STATUS: "当前状态不受支持，请刷新后重试",
  INVALID_MODEL_URL: "模型服务地址无效，请检查协议、主机和路径",
  INVALID_MODEL_PROVIDER: "模型供应商类型不受支持",
  INVALID_MODEL_LIST: "模型列表包含空值或超长模型名称",
  INVALID_MODEL_TOKEN: "模型 API 密钥格式不正确",
  MODEL_TOKEN_REQUIRED: "请输入至少 24 个字符的模型 API 密钥",
  MODEL_PROVIDER_NOT_FOUND: "模型供应商不存在或已被删除",
  MODEL_PROVIDER_UNAVAILABLE: "该模型供应商未启用，无法设为默认",
  MIDDLEWARE_URL_INVALID: "组件连接地址无效，请检查协议和主机",
  MIDDLEWARE_TLS_REQUIRED: "远程组件连接必须使用加密连接（TLS），请修改地址后重试",
  MIDDLEWARE_KIND_INVALID: "组件类型不受支持",
  MIDDLEWARE_SECRET_LIMIT: "组件密钥长度超出限制",
  EMBEDDING_MODEL_INVALID: "所选向量模型不存在、已停用或已被删除，请在基础组件中启用该模型或重新选择",
  EMBEDDING_UPSTREAM: "向量模型服务调用失败，请检查向量模型地址、API Key 与模型名称（如 bge-m3）后重试",
  EMBEDDING_UPSTREAM_LIMIT: "向量模型返回内容超出大小限制，请检查模型服务配置",
  EMBEDDING_COUNT: "向量模型返回的向量数量与文档分块数量不一致",
  EMBEDDING_RESPONSE_INVALID: "向量模型返回的向量格式无效（非数值数组或维度不一致）",
  EMBEDDING_CONFIGURATION: "向量模型地址配置无效，远程向量模型需使用 HTTPS（本机回环地址可用 HTTP）",
  VECTOR_STORE_INVALID: "所选向量库配置不存在、已停用或参数无效，请在基础组件中检查向量库配置",
  VECTOR_STORE_UPSTREAM: "向量库服务暂不可用，请检查向量库连接与权限",
  VECTOR_STORE_LIMIT: "向量库响应超出大小限制",
  VECTOR_STORE_TIMEOUT: "向量库写入超时",
  RAG_INDEX_FAILED: "知识索引失败，请检查向量模型服务与文档内容后重试",
  OUTBOUND_CIRCUIT_OPEN: "外部服务连续失败进入熔断保护，请稍后重试",
  DOCUMENT_STATE_CHANGED: "文档状态已变化，请刷新列表后重试",
  CHUNK_LIMIT: "文档切分块数超出上限或为空，请调整文档内容",
  CHUNK_METHOD_INVALID: "不支持的切分方式",
  ROLE_IN_USE: "该角色仍被成员或其他角色引用，无法删除",
  ROLE_PARENT_INVALID: "上级角色无效，请重新选择",
  ROLE_HIERARCHY_BROKEN: "角色继承关系不完整，请检查上级角色",
  ROLE_HIERARCHY_CYCLE: "角色继承关系存在循环，请重新设置上级角色",
  ROLE_HIERARCHY_DEPTH: "角色继承层级超过最大深度 12 层",
  INVALID_ROLE_ID: "角色标识不合法，仅支持字母、数字及 . _ - : 字符且不超过 128 个字符",
  INVALID_ROLE_SCOPE: "角色权限编码不合法，不能为空、含空白或通配符，且不超过 160 个字符",
  DUPLICATE_ROLE_SCOPE: "角色权限列表中包含重复项，请去重后再保存",
  ROLE_DISABLED: "该角色已停用，无法分配给成员",
  ROLE_GRANT_EXCEEDS_MANAGER: "所选角色超出你的授权范围，请联系系统管理员",
  ORG_SCOPE_DENIED: "无权管理该部门的组织与授权",
  ACCOUNT_DISABLED: "该人员账号已停用，请联系系统管理员或部门负责人启用",
  PERSONNEL_SUBJECT_INVALID: "登录账号需为 2～128 位，以字母或数字开头，且不能包含空格或控制字符",
  PERSONNEL_NAME_INVALID: "请填写有效的人员姓名（1～60 个字符）",
  PERSONNEL_DEPT_INVALID: "请选择或输入有效的所属部门（2～60 个字符）",
  PERSONNEL_PASSWORD_INVALID: "登录密码需为 8～128 位，且同时包含字母和数字",
  PERSONNEL_PROTECTED_ACCOUNT: "内置系统管理员主账号受保护，不能停用、降级或用该标识新建账号",
  PERSONNEL_SCOPE_DENIED: "只能管理本部门范围内的人员，跨部门调整请联系系统管理员",
  PERSONNEL_ADMIN_PROTECTED: "系统管理员或高权限账号受保护，请联系系统管理员调整",
  PERSONNEL_SELF_DISABLE: "不能停用当前正在登录的本人账号",
  PERSONNEL_SUBJECT_EXISTS: "该登录账号已存在于组织中，请直接编辑现有人员",
  PERSONNEL_QUERY_INVALID: "人员筛选或分页参数不正确，请重置筛选条件后重试",
  PERSONNEL_TOKEN_INIT_FAILED: "登录令牌初始化未成功，请稍后重试或联系系统管理员",
  PERSONNEL_STATUS_INVALID: "账号状态只能是启用或停用",
  PERSONNEL_PASSWORD_SSO_MANAGED: "生产环境密码由企业 SSO 管理，请在身份提供方中重置，无需在 MoonBridge 中设置",
  UNEXPECTED_FIELDS: "提交内容包含无效字段，请刷新表单后重新填写",
  INTERNAL: "系统暂时无法完成操作，请稍后重试；若持续出现请联系管理员",
  INTERNAL_ERROR: "系统暂时无法完成操作，请稍后重试；若持续出现请联系管理员",
  OAUTH_UNAVAILABLE: "企业身份认证服务暂不可用，请稍后重试",
  AUTH_JWKS_UNAVAILABLE: "企业身份认证服务暂不可用，请稍后重试",
  AUTH_CHANGED: "登录状态已变化，请重新登录",
  MODEL_STREAM_BROKEN: "模型回答连接中断，请重新发送；若持续出现请联系管理员",
  HISTORY_BACKEND_DOWN: "任务历史记录服务暂不可用，请稍后重试",
  MODEL_UNAVAILABLE: "模型服务暂不可用，请稍后重试",
  MODEL_RESPONSE: "模型返回内容无法解析，请重试",
  MODEL_CONFIGURATION: "模型服务配置不完整，请联系管理员检查默认模型和 API 密钥",
  MODEL_UPSTREAM_STATUS: "模型服务暂时返回异常，请稍后重试；若持续出现请联系管理员",
  MODEL_UPSTREAM_LIMIT: "模型服务请求过于频繁，请稍后重试",
  MODEL_BUDGET_EXCEEDED: "本月模型调用额度已用完，请联系管理员调整预算或使用本地能力",
  COST_CONFIG_INVALID: "模型成本治理配置无效，请联系管理员",
  AUDIT_QUERY_INVALID: "审计查询条件无效，请检查筛选内容（仅支持字母、数字和 . _ - @）",
  SOURCE_UNAVAILABLE: "业务系统暂时无法访问，请稍后重试；若持续出现请联系管理员",
  CONNECTOR_CONFIGURATION: "业务系统连接配置不完整，请联系管理员",
  UPSTREAM_STATUS: "业务系统返回异常，请稍后重试；若持续出现请联系管理员",
  UPSTREAM_LIMIT: "业务系统请求过于频繁，请稍后重试",
  METHOD_NOT_ALLOWED: "当前操作方式不受支持",
  REQUEST_TIMEOUT: "请求超时，请稍后重试",
  ALERT_DELIVERY_INACTIVE: "该告警已解除，无法重新通知",
  ALERT_DELIVERY_IN_FLIGHT: "该告警正在投递中，请稍后重试",
  ALERT_EXPORT_CURSOR_INVALID: "续导游标已失效，请从头重新导出",
  ACTIVE: "可使用",
  DISABLED: "已停用",
  ARCHIVED: "已归档",
  PENDING_REVIEW: "待审核",
  REPORT_NO_AGENT: "当前账号没有可用于报表的 Agent，请联系部门负责人授权",
  REPORT_AGENT_DENIED: "当前账号无权使用该报表 Agent，请联系部门负责人确认授权",
  REPORT_METRIC_DENIED: "当前账号无权查看所选指标，请联系部门负责人确认指标权限",
  REPORT_DIMENSION_DENIED: "当前账号无权使用所选分析维度，请联系部门负责人确认权限",
  REPORT_FILTER_DENIED: "当前账号无权按所选字段筛选，请调整筛选条件或联系部门负责人",
  REPORT_DATA_SCOPE_DENIED: "当前账号的数据范围不支持该报表请求，请改为本人范围或申请授权",
  REPORT_METRIC_UNAVAILABLE: "当前已授权的 Agent 缺少所需指标能力，请联系部门负责人调整 Agent 报表能力",
  REPORT_DIMENSION_UNAVAILABLE: "当前已授权的 Agent 缺少所需维度能力，请联系部门负责人调整 Agent 报表能力",
  REPORT_SPEC_FORBIDDEN: "报表定义包含不允许的内容（SQL、URL、脚本或未知表达式），已拒绝执行",
  REPORT_SPEC_INVALID: "报表定义不完整或字段不受支持，请检查后重试",
  REPORT_INPUT_MISSING: "报表缺少必要的查询条件，请补充业务对象或时间范围后重试",
  REPORT_SCOPE_MISMATCH: "来源数据未通过部门隔离校验，已停止展示",
  REPORT_SCOPE_CHANGED: "数据范围权限已变化，原报表数据不可继续查看，请重新生成报表",
  REPORT_FILTER_FIELD_MISSING: "部分来源数据缺少筛选所需字段，已停止统计以避免错误结果，请检查接口字段映射",
  REPORT_SOURCE_UNAVAILABLE: "来源 Agent 暂时无法返回数据，请稍后重试",
  REPORT_EXECUTION_FAILED: "报表生成失败，请稍后重试或联系部门负责人",
  REPORT_PERMISSION_DENIED: "当前权限不足或授权已变化，无法继续查看该报表数据",
  REPORT_PERMISSION_CHANGED: "权限或组织授权已变化，请重新生成报表",
  REPORT_EXPIRED: "报表数据集已过期，请重新生成",
  REPORT_RUN_NOT_READY: "报表尚未生成完成，请稍后重试",
  REPORT_RUN_NOT_FOUND: "报表运行记录不存在或不可见",
  REPORT_RUN_FORBIDDEN: "当前账号无权访问该报表运行记录",
  REPORT_RUN_STATE_CONFLICT: "报表当前状态不支持该操作，请刷新后重试",
  REPORT_CANCELLED: "报表生成已取消",
  REPORT_NOT_FOUND: "我的报表不存在或不在当前账号下",
  REPORT_TEMPLATE_NOT_FOUND: "报表模板不存在或已被删除",
  REPORT_TEMPLATE_FORBIDDEN: "当前账号无权执行该模板操作",
  REPORT_TEMPLATE_INACTIVE: "该模板未启用，无法用于生成报表",
  REPORT_TEMPLATE_INVALID: "模板内容或类型无效，请检查后重试",
  REPORT_TEMPLATE_STATE_CONFLICT: "模板当前状态不支持该操作，请刷新后重试",
  REPORT_TEMPLATE_IN_USE: "该模板仍被保存报表或定时任务引用，请先解除引用或改为归档",
  REPORT_IN_USE: "该保存报表仍被定时任务引用，请先解除定时任务关联或删除定时任务",
  REPORT_SUBSCRIPTION_INVALID: "订阅设置缺少有效的启用状态，请刷新后重试",
  REPORT_TEMPLATE_MISMATCH: "保存报表与所选模板不一致，请重新选择对应模板或保存后再试",
  REPORT_TEMPLATE_REVIEW_REQUIRED: "个人模板需提交部门发布申请并由负责人审核后才能发布",
  REPORT_TEMPLATE_SELF_REVIEW: "不能审核自己提交的模板发布申请",
  REPORT_AGENT_CAPABILITY_INVALID: "Agent 报表能力配置格式不正确，请检查指标、维度和权限字段",
  REPORT_QUESTION_REQUIRED: "请输入报表需求",
  REPORT_EXPORT_TYPE_UNSUPPORTED: "当前仅支持 CSV、XLSX 和 PDF 导出",
  REPORT_EXPORT_STORAGE_INVALID: "所选的对象存储配置不可用，请改用自动存储或联系管理员检查 MinIO 配置",
  REPORT_EXPORT_STORAGE_UPSTREAM: "对象存储服务暂时未能响应，请稍后重试；系统会自动保留数据库副本",
  REPORT_EXPORT_STORAGE_LIMIT: "导出文件超过对象存储单次传输大小限制，已保留内置存储文件",
  REPORT_EXPORT_STORAGE_UNAVAILABLE: "导出文件所在的对象存储暂不可用或配置已停用，请稍后重试或联系管理员检查 MinIO 配置",
  REPORT_EXPORT_STORAGE_CORRUPT: "对象存储中的文件校验未通过（内容可能不完整），请重新生成导出文件或联系管理员处理",
  REPORT_EXPORT_DENIED: "当前权限不允许导出该报表或其中指标，请联系部门负责人",
  REPORT_EXPORT_LIMIT: "导出数据量超过上限，请缩小筛选范围",
  REPORT_EXPORT_NOT_FOUND: "导出文件不存在或已被清理",
  REPORT_EXPORT_FORBIDDEN: "当前账号无权下载该导出文件",
  REPORT_DRAFT_NOT_FOUND: "模板草案不存在或已过期",
  REPORT_DRAFT_FORBIDDEN: "当前账号无权访问该模板草案",
  REPORT_DRAFT_INVALID: "模板草案参数无效",
  REPORT_DRAFT_INPUT_REQUIRED: "请补充本轮修改要求",
  REPORT_DRAFT_NOT_READY: "模板草案尚未生成完成",
  REPORT_DRAFT_PREVIEW_INCOMPLETE: "预览未完整成功，不能作为正式模板应用",
  REPORT_DRAFT_SPEC_CHANGED: "草案内容已变化，请重新预览后再应用",
  REPORT_TEMPLATE_NAME_EXISTS: "同一归属范围下已存在同名有效模板",
  REPORT_EXPORT_EXPIRED: "导出文件已过期，请重新生成后导出",
  REPORT_EXPORT_NOT_READY: "导出文件仍在生成中，请稍后重试",
  REPORT_EXPORT_FAILED: "导出文件生成失败，请重新生成后导出",
  QUERY_TOO_LONG: "查询参数过长，请缩短筛选条件后重试",
  REPORT_SCHEDULE_NOT_FOUND: "定时 / 异常任务不存在",
  REPORT_FORBIDDEN: "当前账号无权查看报表运行指标",
  REPORT_SCHEDULE_FORBIDDEN: "仅部门负责人或管理员可维护定时与异常任务",
  REPORT_SCHEDULE_DENIED: "该 Agent 未开放定时报表能力，请联系部门负责人调整 Agent 报表能力",
  REPORT_SCHEDULE_RECIPIENT_INVALID: "定时任务接收人不存在、未启用或不在当前部门，请检查用户名后重试",
  REPORT_FIELD_DENIED: "报表明细包含未授权的字段，已停止展示",
  REPORT_FILTER_INVALID: "报表筛选条件不受支持，请调整字段或时间范围后重试",
  REPORT_DIMENSION_NOT_GROUPABLE: "所选维度不支持分组统计，请更换维度或指标后重试",
  REPORT_SOURCE_INVALID: "来源接口返回的数据格式不符合报表约定，请联系管理员检查接口字段映射",
  REPORT_INTERFACE_SCHEMA_INVALID: "来源接口的参数结构不符合报表约定，请联系管理员检查接口契约",
  REPORT_MODEL_INVALID: "报表规划模型返回内容无效，已拒绝生成，请调整需求后重试",
  REPORT_NOTIFICATION_NOT_FOUND: "报表通知不存在或不属于当前账号",
  REPORT_DATASET_TTL_INVALID: "报表临时数据保留窗口配置无效，请检查 MB_REPORT_DATASET_TTL_SECONDS（60–86400 秒）后重启",
};
export const label = (k: string) => titles[k] || k;
export const errorLabel = (k: string) => {
  const code = k.split(":")[0];
  if (titles[k]) return titles[k];
  if (titles[code]) return titles[code];
  if (code.startsWith("T100_HTTP_")) return "T100 服务返回异常状态，请检查地址和授权";
  return /^[A-Z][A-Z0-9_]*$/.test(code) ? "操作未成功，请稍后重试或联系管理员" : k;
};
export type ErrorInfo = { message: string; detail: string };
export const errorDetail = (reason: unknown) => {
  if (!reason || typeof reason !== "object") return "";
  const data = reason as Record<string, unknown>;
  const parts: string[] = [];
  if (data.code) parts.push(`错误码 ${String(data.code)}`);
  if (data.traceId) parts.push(`追踪编号 ${String(data.traceId)}`);
  if (data.requestId && data.requestId !== data.traceId) parts.push(`请求编号 ${String(data.requestId)}`);
  if (typeof data.status === "number" && data.status > 0) parts.push(`HTTP ${data.status}`);
  return parts.join(" · ");
};
const unsafeUserMessage = (message: string) => /(password|passwd|secret|api[_-]?key|access[_-]?token|select\s+\w+|insert\s+into|update\s+\w+\s+set|delete\s+from|https?:\/\/|[A-Za-z]:\\|\/home\/|SQLSTATE|ORA-\d+|stack\s?trace|\bat\s+\w+\()/i.test(message);
export const errorMessage = (reason: unknown): string => {
  if (reason instanceof SyntaxError) return "JSON 格式有误，请检查字段引号、逗号和括号";
  if (reason instanceof TypeError) return "请求失败或超时，请检查网络后重试";
  if (reason && typeof reason === "object" && !(reason instanceof Error)) {
    const candidate = (reason as Record<string, unknown>).message || (reason as Record<string, unknown>).code;
    if (candidate) return errorMessage(String(candidate));
  }
  const raw = reason instanceof Error ? reason.message : typeof reason === "string" ? reason : "操作失败，请检查后重试";
  const friendly = errorLabel(raw || "操作失败，请检查后重试");
  return friendly === raw && unsafeUserMessage(raw) ? "系统返回了无法识别的错误，请稍后重试或联系管理员" : friendly;
};
export const errorInfo = (reason: unknown): ErrorInfo => ({ message: errorMessage(reason), detail: errorDetail(reason) });
export const fmt = (x: string) =>
  x === "infinity"
    ? "长期有效"
    : !Number.isFinite(Date.parse(x))
      ? "—"
      : new Date(x).toLocaleString("zh-CN", { hour12: false });
export type ConversationSummary = {
  conversationId: string;
  title: string;
  updatedAt: string;
};
export type ChatAttachment = {
  id: string;
  name: string;
  type: string;
  size: number;
  kind: "image" | "document";
  content?: string;
  dataUrl?: string;
  previewUrl?: string;
  truncated?: boolean;
};
export type AssistantIntent = {
  schemaVersion?: string;
  primaryIntent: string;
  primaryLabel?: string;
  confidence?: number;
  confidencePercent?: number;
  route?: string;
  routeLabel?: string;
  status?: string;
  clarificationRequired?: boolean;
  clarificationQuestion?: string;
  plannerMode?: string;
  degraded?: boolean;
  answerability?: { status?: string; score?: number; gaps?: string[] };
};
export type AssistantSubtask = {
  id?: string;
  type: string;
  label?: string;
  text?: string;
  content?: string;
  status?: string;
  runId?: string;
  operationId?: string;
  errorCode?: string;
  needsKnowledge?: boolean;
  needsRealtime?: boolean;
  entities?: { type: string; value: string }[];
  timeRange?: { text?: string; month?: string };
  requestedMetrics?: string[];
};
export type AssistantMessage = {
  id: number;
  role: "user" | "assistant" | "system";
  content: string;
  createdAt: string;
  payload: {
    attachments?: ChatAttachment[];
    state?: string;
    plannerMode?: string;
    runId?: string;
    operationId?: string;
    orchestrationId?: string;
    steps?: { id: number; interface_id: string; agent_id: string; state: string }[];
    sharedState?: Record<string, unknown>;
    run?: Item;
    operation?: Item;
    knowledge?: { id: string; title: string; content: string; scope: string }[];
    turnId?: string;
    intent?: AssistantIntent;
    subtasks?: AssistantSubtask[];
    answerability?: AssistantIntent["answerability"];
    evidenceGaps?: string[];
  };
};

export const departmentLabel = (id: string) => ({
  "sales-east": "华东销售部",
  "finance-only": "财务隔离部门",
} as Record<string, string>)[id] || id;

export const actorLabel = (id: string) => ({
  bootstrap: "系统预置",
  admin: "系统管理员",
  sales: "业务员",
  finance: "审批员",
} as Record<string, string>)[id] || id;

export type RuntimeAlert = {
  code: string;
  severity: string;
  metric: string;
  value: number;
  threshold: number;
  message: string;
};
export type RuntimeAlertSummary = {
  status: string;
  critical: number;
  warning: number;
  total: number;
};
export type RuntimeAlertThresholds = {
  staleWorkers: number;
  outboxBacklog: number;
  deadLetters: number;
  unresolved: number;
  queueAgeSeconds: number;
  unknownAgeSeconds: number;
  auditArchiveFailures: number;
  auditChainLagSeconds: number;
  modelMonthlyBudgetMicros: number;
};
export type AlertDeliverySummary = {
  active: number;
  pending: number;
  delivered: number;
  exhausted: number;
  resolved24h?: number;
  delivered24h?: number;
  failed24h?: number;
  lastNotifiedAt?: string | null;
  lastAttemptAt?: string | null;
};
export type AlertWebhookStatus = {
  configured: boolean;
  valid: boolean;
  reason: string;
};
export const alertLabel = (code: string) =>
  (
    {
      DEAD_LETTERS: "发件箱存在未处理死信",
      UNKNOWN_AGE: "待核对操作超过时限",
      AUDIT_ARCHIVE_FAILURES: "近 24 小时存在审计归档失败",
      MODEL_BUDGET_EXCEEDED: "本月模型调用预算已用尽",
      STALE_WORKERS: "Worker 心跳超时",
      OUTBOX_BACKLOG: "发件箱待投递积压",
      UNRESOLVED_OPERATIONS: "未决操作数量过多",
      QUEUE_AGE: "最早排队任务等待超时",
      AUDIT_CHAIN_LAG: "审计事件封链延迟",
      MODEL_BUDGET_WARNING: "本月模型调用预算接近上限",
    } as Record<string, string>
  )[code] || "运行指标触发告警";
export type AlertDeliveryItem = {
  code: string;
  severity: string;
  active: boolean;
  state: "pending" | "delivered" | "exhausted" | "resolved";
  notificationId: string;
  firstSeen: string;
  lastSeen: string;
  attempts: number;
  due: string;
  lease: string | null;
  lastAttemptAt: string | null;
  notifiedAt: string | null;
  lastError: string | null;
  metric?: string;
  value?: number;
  threshold?: number;
  inFlight: boolean;
};
export type AlertDeliveryHistoryBucket = {
  hour: string;
  notified: number;
  failed: number;
  exhausted: number;
  resolved: number;
  requeued: number;
};
export type AlertDeliveryHistoryEvent = {
  cursor?: string;
  at: string;
  code: string;
  event: string;
  attempt: number;
  error: string | null;
  notificationId: string;
};
export type AlertDeliveryHistoryTotals = {
  notified: number;
  failed: number;
  exhausted: number;
  resolved: number;
  requeued: number;
};
export type AlertDeliveryHistory = {
  windowHours: number;
  retentionDays: number;
  recentLimit: number;
  nextCursor?: string;
  hasMore?: boolean;
  filters: { code: string; event: string; from: string; to: string };
  buckets: AlertDeliveryHistoryBucket[];
  recent: AlertDeliveryHistoryEvent[];
  totals: AlertDeliveryHistoryTotals;
};
export type AlertDeliveryPage = {
  items: AlertDeliveryItem[];
  summary: AlertDeliverySummary;
  history?: AlertDeliveryHistory;
  attemptLimit: number;
  maxItems: number;
};
export type AlertHistoryExport = {
  csv: string;
  rowCount: number;
  maxRows: number;
  limit?: number;
  nextCursor?: string;
  hasMore?: boolean;
  truncated: boolean;
  retentionDays: number;
  filters: { code: string; event: string; from: string; to: string };
};
export const alertHistoryEventLabel = (event: string) =>
  (
    {
      notified: "已通知",
      failed: "投递失败",
      exhausted: "投递耗尽",
      resolved: "已解除",
      requeued: "重新通知",
    } as Record<string, string>
  )[event] || event;
export const alertHistoryEvents = ["notified", "failed", "exhausted", "resolved", "requeued"];
export const alertHistoryCodeValid = (code: string) => /^[A-Z][A-Z0-9_]{0,63}$/.test(code);
export const alertHistoryHourLabel = (hour: string) => {
  const text = (hour || "").slice(5, 16);
  return text.includes("T") ? text.replace("T", " ") : text || "—";
};
export const alertDeliveryStateLabel = (state: string) =>
  ({ pending: "待投递", delivered: "已通知", exhausted: "投递耗尽", resolved: "已解除" } as Record<string, string>)[state] || state;
export const alertDeliveryErrorLabel = (error: string) => {
  if (!error) return "";
  if (error === "DELIVERY_EXHAUSTED") return "达到最大重试次数，自动投递已停止";
  if (error === "DELIVERY_UNREACHABLE") return "Webhook 连接失败或超时";
  if (error.startsWith("DELIVERY_HTTP_")) return `Webhook 返回 HTTP ${error.slice("DELIVERY_HTTP_".length)}`;
  return "Webhook 返回非成功状态";
};
const csvCell = (value: unknown) => {
  let text = value === null || value === undefined ? "" : String(value);
  // Neutralize spreadsheet formula injection before optional CSV quoting.
  if (/^[=+\-@\t\r]/.test(text)) text = "'" + text;
  return /[",\r\n]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
};
const alertHistoryCsvHeader = ["时间", "告警码", "告警名称", "事件", "事件说明", "尝试次数", "错误码", "错误说明", "通知编号"];
const alertHistoryCsvHeaderLine = alertHistoryCsvHeader.map(csvCell).join(",");
/**
 * Remove the UTF-8 BOM and header line from a server export chunk so chunks
 * can be concatenated into one CSV file without repeating the header.
 */
export const alertHistoryExportCsvBody = (csv: string) => {
  const text = csv.startsWith("\uFEFF") ? csv.slice(1) : csv;
  const header = alertHistoryCsvHeaderLine + "\r\n";
  return text.startsWith(header) ? text.slice(header.length) : text;
};
/**
 * Deterministic UTF-8 CSV (with BOM) for the alert delivery events currently
 * loaded for the active filters, including any pages fetched with the cursor.
 * Only metadata already returned by the audited view endpoint is used.
 */
export const alertHistoryCsv = (history: AlertDeliveryHistory) => {
  const rows = history.recent.map(item => [
    item.at,
    item.code,
    alertLabel(item.code),
    item.event,
    alertHistoryEventLabel(item.event),
    item.attempt,
    item.error || "",
    item.error ? alertDeliveryErrorLabel(item.error) : "",
    item.notificationId,
  ].map(csvCell).join(","));
  return "\uFEFF" + [alertHistoryCsvHeaderLine, ...rows].join("\r\n") + "\r\n";
};
export const alertHistoryCsvFilename = (history: AlertDeliveryHistory, now = new Date()) => {
  const stamp = now.toISOString().replace(/[-:]/g, "").slice(0, 13).replace("T", "-");
  const suffix = [history.filters?.code, history.filters?.event, history.filters?.from, history.filters?.to]
    .filter(Boolean)
    .map(value => String(value).replace(/[^A-Za-z0-9_-]/g, ""))
    .filter(Boolean);
  return ["alert-history", stamp, ...suffix].join("-") + ".csv";
};
export const alertHistoryExportFilename = (history: AlertHistoryExport, now = new Date()) => {
  const stamp = now.toISOString().replace(/[-:]/g, "").slice(0, 13).replace("T", "-");
  const suffix = [history.filters?.code, history.filters?.event, history.filters?.from, history.filters?.to]
    .filter(Boolean)
    .map(value => String(value).replace(/[^A-Za-z0-9_-]/g, ""))
    .filter(Boolean);
  return ["alert-history-all", stamp, ...suffix].join("-") + ".csv";
};
export type AuditFilter = { action?: string; actor?: string; ref?: string; from?: string; to?: string };
/**
 * Deterministic UTF-8 CSV (with BOM) for the currently loaded audit events.
 * Details use the same text shown in the audit list; every cell is quoted for
 * RFC 4180 and neutralized against spreadsheet formula injection.
 */
const auditEventsCsvHeader = ["序号", "时间", "动作", "操作账号", "关联资源", "详情"];
const auditEventsCsvHeaderLine = auditEventsCsvHeader.map(csvCell).join(",");
/**
 * Remove the UTF-8 BOM and header line from a server audit export chunk so
 * chunks can be concatenated into one CSV file without repeating the header.
 */
export const auditExportCsvBody = (csv: string) => {
  const text = csv.startsWith("\uFEFF") ? csv.slice(1) : csv;
  const header = auditEventsCsvHeaderLine + "\r\n";
  return text.startsWith(header) ? text.slice(header.length) : text;
};
export const auditEventsCsv = (events: AuditEvent[]) => {
  const rows = events.map(item => [
    item.seq,
    item.at,
    item.action,
    item.actor || "",
    item.ref || "",
    item.details == null ? "" : typeof item.details === "string" ? item.details : JSON.stringify(item.details),
  ].map(csvCell).join(","));
  return "\uFEFF" + [auditEventsCsvHeaderLine, ...rows].join("\r\n") + "\r\n";
};
export const auditEventsCsvFilename = (filter: AuditFilter = {}, now = new Date()) => {
  const stamp = now.toISOString().replace(/[-:]/g, "").slice(0, 13).replace("T", "-");
  const suffix = [filter.action, filter.actor, filter.ref, filter.from, filter.to]
    .filter(Boolean)
    .map(value => String(value).replace(/[^A-Za-z0-9_-]/g, ""))
    .filter(Boolean);
  return ["audit-events", stamp, ...suffix].join("-") + ".csv";
};
export const auditExportFilename = (filter: AuditFilter = {}, now = new Date()) => {
  const stamp = now.toISOString().replace(/[-:]/g, "").slice(0, 13).replace("T", "-");
  const suffix = [filter.action, filter.actor, filter.ref, filter.from, filter.to]
    .filter(Boolean)
    .map(value => String(value).replace(/[^A-Za-z0-9_-]/g, ""))
    .filter(Boolean);
  return ["audit-events-all", stamp, ...suffix].join("-") + ".csv";
};
