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
  department: string;
  capabilities: Cap[];
  rights: string[];
  writes: boolean;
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
  };
};
export type Definition = {
  code: string;
  version: number;
  status: string;
  spec: Record<string, unknown>;
  author: string;
};
const titles: Record<string, string> = {
  DRAFT: "草稿",
  VALIDATED: "已校验",
  REVIEWED: "已审核",
  PUBLISHED: "已发布",
  SUSPENDED: "已停用",
  validate: "校验",
  review: "审核",
  publish: "发布",
  suspend: "停用",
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
  LOGIN_REQUIRED: "请先登录",
  RATE_LIMITED: "操作过于频繁，请稍后重试",
  STORE_UNAVAILABLE: "暂时无法连接数据库，请稍后重试",
  AMBIGUOUS_OR_MISSING: "未找到唯一匹配的业务对象，请核对编号",
  NOT_FOUND: "记录不存在或不可见",
  SESSION_EXPIRED: "会话已过期，请重新登录",
  POLICY_CHANGED: "权限或写入策略已变化，请重新预检",
  MANUALLY_COMPLETED: "人工已办理",
  order_count: "有效订单",
  shipment_count: "出货单",
  posted_gross_profit: "已入账毛利",
  purchase_count: "采购单",
  READY: "可执行",
  PENDING_APPROVAL: "待审批",
  PREVIEWED: "预检完成",
  PREVIEW_REQUIRED: "需要预检",
  ORCHESTRATE_REQUIRED: "待编排",
  ANSWERED: "已回答",
  active: "启用",
  disabled: "停用",
  ready: "可检索",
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
  NOT_AUTHORIZED: "当前身份无此权限",
  REVISION_CHANGED: "版本已变化，请刷新后重新核对",
  INVALID_IDENTITY: "请重新登录",
  INVALID_LOGIN: "账号或密码有误，请重新输入",
  MODEL_REQUIRED: "请先由管理员启用默认大模型",
  INTERFACE_ADAPTER_REQUIRED: "该 T100 接口需要 Genero SOAP 适配器和已验证地址，当前未执行调用",
  INTERFACE_HTTP_STATUS: "上游接口返回异常状态，请管理员核对地址、协议和授权",
  IMPORT_MODEL_INVALID: "大模型未返回有效的扫描文档，请调整文档后重试",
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
  REMOTE_SOURCE_NOT_FOUND: "远程项目配置不存在或不在当前部门",
  REMOTE_SOURCE_DISABLED: "远程项目配置已停用",
  REMOTE_SOURCE_TYPE_INVALID: "远程项目来源类型不受支持",
  REMOTE_PATH_INVALID: "项目目录包含不安全路径",
  REMOTE_REPOSITORY_INVALID: "Git SSH 仓库地址格式不正确",
  REMOTE_HOST_INVALID: "SSH 主机地址格式不正确",
  REMOTE_PORT_INVALID: "SSH 端口必须在 1 至 65535 之间",
  SSH_PRIVATE_KEY_AND_HOST_REQUIRED: "远程扫描必须配置 SSH 私钥和 known_hosts",
  LOCAL_SOURCE_DISABLED: "本地目录扫描仅在本地演示环境开放",
  REMOTE_PROJECT_EMPTY: "项目中没有找到可分析的接口或配置文件",
  REMOTE_SCAN_NOT_FOUND: "扫描任务不存在或不在当前部门",
  REMOTE_SCAN_CANCELLED: "扫描任务已取消",
  REMOTE_SCAN_STATE_CHANGED: "扫描任务状态已变化，请刷新后重试",
  WRITE_PAUSED: "写入已暂停",
  KEY_CONFLICT: "请求与已有操作冲突",
  CONFLICT: "操作冲突，请刷新后重试",
};
export const label = (k: string) => titles[k] || k;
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
