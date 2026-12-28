export const REPORT_SCHEMA_VERSION = "moonbridge.report/v1";

export type ReportBucket = {
  code: string;
  label: string;
  description?: string;
  unit?: string;
  currency?: string;
  timeField?: string;
  formulaVersion?: string;
  aggregation?: string;
  sourceAgentCapability?: string;
  permissionScope?: string;
  exportable?: boolean;
  entityCode?: string;
  field?: string;
  dataType?: string;
  sourceField?: string;
  sourceFields?: Record<string, string>;
  transform?: string;
  defaultSort?: string;
  groupable?: boolean;
  drilldownAllowed?: boolean;
  allowedValuesSource?: unknown;
  operators?: string[];
  operator?: string;
  required?: boolean;
  defaultValue?: unknown;
  agentId?: string;
  ownerField?: string;
  departmentField?: string;
  fields?: string[];
};

export type ReportAgent = {
  agentId: string;
  name: string;
  role: string;
  version: number;
  enabled: boolean;
  entities: ReportBucket[];
  metrics: ReportBucket[];
  dimensions: ReportBucket[];
  filters: ReportBucket[];
  fields?: string[];
  defaultDataScope: string;
  allowedDataScopes: string[];
  exportAllowed: boolean;
  scheduleAllowed: boolean;
  ownerField?: string;
  departmentField?: string;
  defaultInput?: Record<string, unknown>;
  sourceExecution?: unknown;
};

export type ReportCatalog = {
  agents: ReportAgent[];
  metrics: ReportBucket[];
  dimensions: ReportBucket[];
  filters: ReportBucket[];
  dataScopes: string[];
  chartTypes: string[];
  templates: ReportTemplateSummary[];
};

export type ReportFilter = {
  field: string;
  operator: string;
  value: unknown;
};

export type ReportVisualization = {
  type: string;
  metrics?: string[];
  x?: string;
  y?: string[];
  limit?: number;
  columns?: string[];
  title?: string;
  pageSize?: number;
};

export type ReportSpec = {
  schemaVersion: string;
  name: string;
  description: string;
  agentBindings: { agentId: string; capability?: string; version?: number }[];
  dataScope: { type: string };
  filters: ReportFilter[];
  metrics: { code: string; aggregation: string }[];
  dimensions: string[];
  visualizations: ReportVisualization[];
  comparisons?: { metric: string; type: string }[];
};

export type ReportTemplateSummary = {
  id: string;
  templateId: string;
  name: string;
  description: string;
  ownerType: "PERSONAL" | "DEPARTMENT" | "SYSTEM" | string;
  ownerId: string;
  department: string;
  status: string;
  version: number;
  rev: number;
  createdBy: string;
  reviewedBy?: string;
  reviewNote?: string;
  updatedAt?: string;
  usageCount?: number;
  actions?: string[];
  canEdit?: boolean;
  canUse?: boolean;
  canCopy?: boolean;
  canPublish?: boolean;
  spec?: ReportSpec;
  versions?: any[];
  grants?: any[];
};

export type ReportRun = {
  id: string;
  runId: string;
  templateId: string;
  templateVersion: number;
  templateName: string;
  reportId: string;
  scheduleId?: string;
  trigger?: string;
  requestedBy?: string;
  department?: string;
  question: string;
  state: string;
  status: string;
  originalState?: string;
  errorCode: string;
  errorMessage: string;
  message: string;
  createdAt: string;
  completedAt: string;
  updatedAt: string;
  expiresAt: string;
  agentExecutionIds?: string[];
  spec?: ReportSpec;
  resolvedSpec?: ReportSpec;
  dataScopeSnapshot?: any;
  policySnapshot?: any;
  dataset?: any;
  result?: any;
  evidence?: any;
  expired?: boolean;
  accessRevoked?: boolean;
  dataRestricted?: boolean;
  partial?: boolean;
  empty?: boolean;
  canExport?: boolean;
  canDrilldown?: boolean;
  plannerMode?: string;
  failureDetails?: any[];
  plannerMessage?: string;
  degraded?: boolean;
  degradationReason?: string;
};

export type ReportSaved = {
  id: string;
  reportId: string;
  name: string;
  description: string;
  businessType: string;
  templateId: string;
  templateVersion: number;
  spec: ReportSpec;
  status: string;
  rev: number;
  lastRunId: string;
  createdAt: string;
  updatedAt: string;
  lastRun?: ReportRun | null;
};

export type ReportSchedule = {
  id: string;
  scheduleId: string;
  name: string;
  kind: "SCHEDULE" | "ANOMALY" | string;
  templateId: string;
  reportId: string;
  spec: ReportSpec;
  recipients: string[];
  owner?: string;
  cadence: string;
  hour: number;
  dayOfWeek: number;
  dayOfMonth: number;
  enabled: boolean;
  nextRunAt: string;
  lastRunAt: string;
  anomaly?: any;
  lastState?: string;
  rev: number;
};

export const reportStateLabel = (state: string) => ({
  DRAFT: "草稿",
  VALIDATING: "校验中",
  QUEUED: "排队中",
  RUNNING: "生成中",
  COMPLETED: "已完成",
  PARTIAL: "部分成功",
  NEEDS_INPUT: "需要补充条件",
  PERMISSION_DENIED: "权限不足",
  FAILED: "生成失败",
  EXPIRED: "数据已过期",
  CANCELLED: "已取消",
  PENDING_REVIEW: "待审核",
  ACTIVE: "可使用",
  DISABLED: "已停用",
  ARCHIVED: "已归档",
  READY: "可下载",
  PENDING: "生成中",
} as Record<string, string>)[state] || state;

export const reportStateTone = (state: string) =>
  ["COMPLETED", "ACTIVE"].includes(state)
    ? "green"
    : ["FAILED", "PERMISSION_DENIED", "CANCELLED"].includes(state)
      ? "red"
      : ["PARTIAL", "NEEDS_INPUT", "PENDING_REVIEW", "EXPIRED", "DISABLED"].includes(state)
        ? "amber"
        : ["QUEUED", "RUNNING", "VALIDATING", "READY"].includes(state)
          ? "blue"
          : "grey";

export const reportOwnerLabel = (ownerType: string) =>
  ({ PERSONAL: "个人模板", DEPARTMENT: "部门模板", SYSTEM: "系统模板" } as Record<string, string>)[ownerType] || ownerType;

export const reportDataScopeLabel = (scope: string) =>
  ({
    CURRENT_USER: "本人数据",
    CURRENT_DEPARTMENT: "本部门数据",
    AUTHORIZED_SUBORDINATES: "我已获授权的下级",
  } as Record<string, string>)[scope] || scope;

export const reportChartLabel = (kind: string) =>
  ({
    KPI: "KPI 指标卡",
    LINE: "趋势折线图",
    BAR: "排名柱状图",
    TABLE: "明细表",
    AREA: "面积趋势图",
    PIE: "占比饼图",
  } as Record<string, string>)[kind] || kind;

export const reportTriggerLabel = (trigger: string) =>
  ({
    USER: "手动生成",
    ASSISTANT: "自然语言生成",
    TEMPLATE: "模板生成",
    PREVIEW: "配置预览",
    REFRESH: "刷新报表",
    SCHEDULE: "定时任务",
  } as Record<string, string>)[trigger] || trigger || "手动生成";

export const reportFileTypeLabel = (type: string) => (type === "CSV" ? "CSV 表格" : type);

export const reportFilterOperators = [
  "BETWEEN",
  "EQ",
  "NE",
  "IN",
  "GTE",
  "LTE",
  "GT",
  "LT",
  "CONTAINS",
];

export const reportOperatorLabel = (op: string) =>
  ({
    BETWEEN: "介于",
    EQ: "等于",
    NE: "不等于",
    IN: "包含任一",
    GTE: "大于等于",
    LTE: "小于等于",
    GT: "大于",
    LT: "小于",
    CONTAINS: "包含文本",
  } as Record<string, string>)[op] || op;

export const formatReportValue = (value: unknown, unit = "", currency = "") => {
  const number = typeof value === "number" ? value : Number(value);
  if (!Number.isFinite(number)) return value == null ? "—" : String(value);
  const text = new Intl.NumberFormat("zh-CN", {
    minimumFractionDigits: currency ? 2 : Number.isInteger(number) ? 0 : 2,
    maximumFractionDigits: currency ? 2 : 2,
  }).format(number);
  return [text, currency || unit].filter(Boolean).join(" ");
};

export const formatReportCell = (value: unknown) => {
  if (value == null) return "";
  if (typeof value === "number") {
    return Number.isInteger(value) ? value.toLocaleString("zh-CN") : value.toLocaleString("zh-CN", { maximumFractionDigits: 2 });
  }
  if (typeof value === "boolean") return value ? "是" : "否";
  if (typeof value === "object") return JSON.stringify(value);
  return String(value);
};

export const reportAgentById = (catalog: ReportCatalog | undefined, agentId: string) =>
  catalog?.agents.find(agent => agent.agentId === agentId);

export const reportBucketByCode = (items: ReportBucket[] | undefined, code: string) =>
  (items || []).find(item => item.code === code);

export const reportFilterByField = (agent: ReportAgent | undefined, field: string) =>
  agent?.filters.find(item => item.field === field);

export const reportFilterOperatorsFor = (agent: ReportAgent | undefined, field: string) => {
  const found = reportFilterByField(agent, field);
  const operators = found?.operators || (found?.operator ? [found.operator] : []);
  return operators.length ? operators : reportFilterOperators;
};

export const defaultReportSpec = (agent?: ReportAgent): ReportSpec => {
  const metric = agent?.metrics[0];
  const dimension = agent?.dimensions.find(item => item.groupable !== false);
  const fields = (agent?.fields || []).filter(field => !/password|secret|token|credential|key/i.test(field)).slice(0, 6);
  const spec: ReportSpec = {
    schemaVersion: REPORT_SCHEMA_VERSION,
    name: metric ? `${agent?.name || "报表"} · ${metric.label}` : "新建报表",
    description: "",
    agentBindings: agent ? [{ agentId: agent.agentId, capability: "agent.report", version: agent.version }] : [],
    dataScope: { type: agent?.defaultDataScope || "CURRENT_USER" },
    filters: [],
    metrics: metric ? [{ code: metric.code, aggregation: metric.aggregation || "COUNT" }] : [],
    dimensions: dimension ? [dimension.code] : [],
    visualizations: metric
      ? [
          { type: "KPI", metrics: [metric.code] },
          ...(dimension
            ? [{ type: "LINE", x: dimension.code, y: [metric.code] }, { type: "TABLE", columns: [...(dimension ? [dimension.code] : []), ...fields, metric.code].filter((item, index, all) => all.indexOf(item) === index).slice(0, 10) }]
            : [{ type: "TABLE", columns: [...fields, metric.code].slice(0, 10) }]),
        ]
      : [],
  };
  return spec;
};

export const sanitizeReportSpec = (spec: ReportSpec): ReportSpec => ({
  schemaVersion: REPORT_SCHEMA_VERSION,
  name: (spec.name || "未命名报表").trim().slice(0, 120) || "未命名报表",
  description: (spec.description || "").slice(0, 1000),
  agentBindings: (spec.agentBindings || []).slice(0, 8),
  dataScope: spec.dataScope || { type: "CURRENT_USER" },
  filters: (spec.filters || []).filter(item => item && item.field).slice(0, 20),
  metrics: (spec.metrics || []).slice(0, 20),
  dimensions: (spec.dimensions || []).slice(0, 10),
  visualizations: (spec.visualizations || []).slice(0, 10),
  ...(spec.comparisons?.length ? { comparisons: spec.comparisons.slice(0, 6) } : {}),
});

export const reportFilterSummary = (filters: ReportFilter[] | undefined) =>
  (filters || [])
    .map(filter => {
      const value = Array.isArray(filter.value) ? filter.value.map(String).join(" ~ ") : String(filter.value ?? "");
      return `${filter.field} ${reportOperatorLabel(filter.operator)} ${value}`;
    })
    .join("；");
