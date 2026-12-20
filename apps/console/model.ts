export type Cap = {
  code: string;
  name: string;
  risk: string;
  subject: string;
  metrics: string[];
  version: number;
};
export type Actor = {
  name: string;
  department: string;
  capabilities: Cap[];
  rights: string[];
  writes: boolean;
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
  WRITE_PAUSED: "写入已暂停",
  KEY_CONFLICT: "请求与已有操作冲突",
};
export const label = (k: string) => titles[k] || k;
export const fmt = (x: string) =>
  x === "infinity"
    ? "长期有效"
    : !Number.isFinite(Date.parse(x))
      ? "—"
      : new Date(x).toLocaleString("zh-CN", { hour12: false });
