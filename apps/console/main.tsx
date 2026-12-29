import { Suspense, lazy, useState, useEffect, useLayoutEffect, useRef } from "react";
import { createRoot } from "react-dom/client";
import {
  Boxes,
  FileCode2,
  History,
  ChevronDown,
  Sparkles,
  ArrowRight,
  Check,
  ClipboardList,
  ShieldCheck,
  Activity,
  Eye,
  Download,
  X,
  Search,
  ChevronRight,
  ChevronLeft,
  LoaderCircle,
  FileSearch,
  Send,
  TriangleAlert,
  ChartNoAxesCombined,
  LockKeyhole,
  MessageSquareText,
  Plus,
  Paperclip,
  Trash2,
  Bot,
  User,
  BookOpen,
  BrainCircuit,
  Save,
} from "lucide-react";
import {
  SignIn,
  Frame,
  Empty,
  LoadingPanel,
  Modal,
  navigateTabs,
  Toast,
  Confirm,
  Raw,
  PanelError,
  PanelWarning,
  openFormHasUnsavedChanges,
  trackUnsavedEdits,
  type Confirmation,
} from "./elements";
import {
  type Actor,
  type Item,
  type Cap,
  type Definition,
  type ModelConfig,
  type ModelProvider,
  type ConversationSummary,
  type AuditEvent,
  type AuditPage,
  type AuditExport,
  type OutboxItem,
  type OutboxPage,
  type OutboxStatus,
  type OutboxSummary,
  type AuditIntegrityReport,
  type RuntimeAlert,
  type RuntimeAlertSummary,
  type RuntimeAlertThresholds,
  type AlertDeliverySummary,
  type AlertWebhookStatus,
  type AlertDeliveryItem,
  type AlertDeliveryPage,
  type AlertDeliveryHistory,
  type AlertHistoryExport,
  type AlertDeliveryHistoryEvent,
  type AssistantMessage,
  type ChatAttachment,
  type ErrorInfo,
  label,
  errorLabel,
  errorMessage,
  errorDetail,
  errorInfo,
  fmt,
  actorLabel,
  departmentLabel,
  alertLabel,
  alertDeliveryStateLabel,
  alertDeliveryErrorLabel,
  alertHistoryEventLabel,
  alertHistoryHourLabel,
  alertHistoryEvents,
  alertHistoryCodeValid,
  alertHistoryCsv,
  alertHistoryExportCsvBody,
  alertHistoryCsvFilename,
  alertHistoryExportFilename,
  auditEventsCsv,
  auditExportCsvBody,
  auditEventsCsvFilename,
  auditExportFilename,
} from "./model";
import { Brand } from "./Brand";
import { allowedTabs, isAuditTab, isCatalogTab, isOperateTab, pageNames } from "./navigation";
import { AttachmentList, AttachmentPreview, readChatAttachment, wireChatAttachments } from "./attachments";
import { AssistantInsight } from "./AssistantInsight";
import { IntentPolicyPanel } from "./IntentPolicyPanel";
import "./ui.css";
import "./refinements.css";
import "./assistant-intent.css";

const EnterprisePage = lazy(() =>
  import("./enterprise").then(module => ({ default: module.EnterprisePage })),
);
const ReportCenter = lazy(() =>
  import("./ReportCenter").then(module => ({ default: module.ReportCenter })),
);
const InnovationPage = lazy(() =>
  import("./InnovationPage").then(module => ({ default: module.InnovationPage })),
);

let bearer = "";
let localDemo = false;
const sessionKey = "moonbridge.native.local";
const conversationKey = (owner: string, department: string) =>
  `moonbridge.native.conversation.${owner}.${department}`;
type ConsoleUrlState = {
  tab: string;
  view: string;
  id: string;
  panel: string;
  defq: string;
  defstatus: string;
  defpage: number;
  taskq: string;
  taskstate: string;
  taskpage: number;
  alertcode: string;
  alertevent: string;
  alertfrom: string;
  alertto: string;
  alertpages: number;
  auditaction: string;
  auditactor: string;
  auditref: string;
  auditfrom: string;
  auditto: string;
  auditpages: number;
  outbox: OutboxStatus;
  outboxpages: number;
};
type AppliedAuditFilter = {
  action: string;
  actor: string;
  ref: string;
  from: string;
  to: string;
};
const clampUrlPages = (value: string | null) => {
  const pages = Number(value || 1);
  return Number.isInteger(pages) && pages >= 1 && pages <= 20 ? pages : 1;
};
const auditDateParam = (value: string | null) => {
  const text = (value || "").trim();
  if (!/^\d{4}-\d{2}-\d{2}$/.test(text)) return "";
  const year = Number(text.slice(0, 4));
  if (year < 1970 || year > 2100) return "";
  const date = new Date(text + "T00:00:00Z");
  if (Number.isNaN(date.getTime()) || date.toISOString().slice(0, 10) !== text) return "";
  return text;
};
const readUrlState = (): ConsoleUrlState => {
  const params = new URL(location.href).searchParams;
  const requested = params.get("tab") || "AI 助手";
  const alertcode = params.get("alertcode") || "";
  const alertevent = params.get("alertevent") || "";
  const outbox = params.get("outbox");
  return {
    tab: pageNames.includes(requested) ? requested : "AI 助手",
    view: params.get("view") === "records" ? "records" : "",
    id: params.get("id") || "",
    panel: params.get("panel") || "",
    defq: params.get("defq") || "",
    defstatus: params.get("defstatus") || "",
    defpage: Math.max(1, Number(params.get("defpage") || 1) || 1),
    taskq: params.get("taskq") || "",
    taskstate: params.get("taskstate") || "",
    taskpage: Math.max(0, Number(params.get("taskpage") || 0) || 0),
    alertcode: alertHistoryCodeValid(alertcode) ? alertcode : "",
    alertevent: alertHistoryEvents.includes(alertevent) ? alertevent : "",
    alertfrom: auditDateParam(params.get("alertfrom")),
    alertto: auditDateParam(params.get("alertto")),
    alertpages: clampUrlPages(params.get("alertpages")),
    auditaction: (params.get("auditaction") || "").trim().slice(0, 80),
    auditactor: (params.get("auditactor") || "").trim().slice(0, 128),
    auditref: (params.get("auditref") || "").trim().slice(0, 128),
    auditfrom: auditDateParam(params.get("auditfrom")),
    auditto: auditDateParam(params.get("auditto")),
    auditpages: clampUrlPages(params.get("auditpages")),
    outbox: outbox === "pending" || outbox === "delivered" ? outbox : "dead",
    outboxpages: clampUrlPages(params.get("outboxpages")),
  };
};
const writeUrlState = (state: ConsoleUrlState, push = false) => {
  const url = new URL(location.href);
  const set = (key: string, value: string) => {
    if (value) url.searchParams.set(key, value);
    else url.searchParams.delete(key);
  };
  set("tab", state.tab === "AI 助手" ? "" : state.tab);
  set("view", state.view);
  set("id", state.id);
  set("panel", state.panel);
  set("defq", state.defq);
  set("defstatus", state.defstatus);
  set("defpage", state.defpage > 1 ? String(state.defpage) : "");
  set("taskq", state.taskq);
  set("taskstate", state.taskstate);
  set("taskpage", state.taskpage > 0 ? String(state.taskpage) : "");
  set("alertcode", state.alertcode);
  set("alertevent", state.alertevent);
  set("alertfrom", state.alertfrom);
  set("alertto", state.alertto);
  set("alertpages", state.alertpages > 1 ? String(state.alertpages) : "");
  set("auditaction", state.auditaction);
  set("auditactor", state.auditactor);
  set("auditref", state.auditref);
  set("auditfrom", state.auditfrom);
  set("auditto", state.auditto);
  set("auditpages", state.auditpages > 1 ? String(state.auditpages) : "");
  set("outbox", state.outbox === "dead" ? "" : state.outbox);
  set("outboxpages", state.outboxpages > 1 ? String(state.outboxpages) : "");
  const next = url.pathname + url.search + url.hash;
  const current = location.pathname + location.search + location.hash;
  if (next === current) return;
  if (push) window.history.pushState({ tab: state.tab }, "", url);
  else window.history.replaceState({ tab: state.tab }, "", url);
};
const tabFromLocation = () => readUrlState().tab;
const canOpenTab = (tab: string, actor: Actor) =>
  pageNames.includes(tab) &&
  (isCatalogTab(tab)
    ? actor.rights.includes("catalog") || (tab === "组织与授权" && actor.rights.includes("org.manage"))
    : isOperateTab(tab)
      ? actor.rights.includes("operate")
      : isAuditTab(tab)
        ? actor.rights.includes("audit")
        : true);
type ApiFailure = Error & { code?: string; traceId?: string; status?: number };
const statusFailureMessage = (status: number) =>
  status === 400
    ? "请求内容不完整或格式不正确，请检查后重试"
    : status === 401
      ? "登录状态已失效，请重新登录"
      : status === 403
        ? "当前账号没有执行此操作的权限，请联系部门负责人调整授权"
        : status === 404
          ? "请求的内容不存在或当前不可见"
          : status === 409
            ? "当前数据已被其他操作更新，请刷新后重试"
            : status === 413
              ? "提交内容过大，请减少附件或拆分后重试"
              : status === 422
                ? "提交内容未通过校验，请检查后重试"
                : status === 429
                  ? "当前操作过于频繁，请稍后重试"
                  : status >= 500
                    ? "系统暂时无法完成操作，请稍后重试；若持续出现请联系管理员"
                    : "本次请求未完成，请检查网络后重试";
const apiFailure = (code: string, traceId = "", status = 0, message?: string) => {
  const error = new Error(message || errorLabel(code || "REQUEST_FAILED")) as ApiFailure;
  error.code = code;
  error.traceId = traceId;
  if (status) error.status = status;
  return error;
};
const statusFailure = (status: number) =>
  apiFailure(`HTTP_${status}`, "", status, statusFailureMessage(status));
type IdempotencyEntry = { key: string; inFlight: number; succeeded: boolean };
const idempotencyEntries = new Map<string, IdempotencyEntry>();
const idempotencyScope = (path: string, body: unknown, rev: number | undefined) => {
  const department = sessionStorage.getItem("moonbridge.native.department") || "";
  return [bearer, department, path, rev ?? "", JSON.stringify(body) ?? ""].join("\n");
};
const acquireIdempotencyEntry = (scope: string) => {
  let entry = idempotencyEntries.get(scope);
  if (!entry) {
    entry = { key: crypto.randomUUID(), inFlight: 0, succeeded: false };
    idempotencyEntries.set(scope, entry);
    if (idempotencyEntries.size > 64) {
      for (const [oldScope, oldEntry] of idempotencyEntries) {
        if (oldEntry.inFlight === 0) {
          idempotencyEntries.delete(oldScope);
          break;
        }
      }
    }
  }
  entry.inFlight += 1;
  return entry;
};
const settleIdempotencyEntry = (scope: string, entry: IdempotencyEntry, succeeded: boolean) => {
  if (succeeded) entry.succeeded = true;
  entry.inFlight = Math.max(0, entry.inFlight - 1);
  if (entry.succeeded && entry.inFlight === 0) idempotencyEntries.delete(scope);
};
type ChatAttempt = {
  streamKey: string;
  planningRunId: string;
  plan: any;
  planResolved: boolean;
  orchestrationRunId: string;
};
const chatAttempts = new Map<string, ChatAttempt>();
const chatAttemptScope = (conversationId: string, message: string, attachments: unknown) => {
  const department = sessionStorage.getItem("moonbridge.native.department") || "";
  return [bearer, department, conversationId, message, JSON.stringify(attachments) ?? ""].join("\n");
};
const acquireChatAttempt = (scope: string) => {
  let attempt = chatAttempts.get(scope);
  if (!attempt) {
    attempt = { streamKey: crypto.randomUUID(), planningRunId: "", plan: undefined, planResolved: false, orchestrationRunId: "" };
    chatAttempts.set(scope, attempt);
    if (chatAttempts.size > 16) {
      const oldest = chatAttempts.keys().next().value;
      if (oldest !== undefined) chatAttempts.delete(oldest);
    }
  }
  return attempt;
};
const settleChatAttempt = (scope: string, succeeded: boolean) => {
  if (succeeded) chatAttempts.delete(scope);
};
const resetChatPlanning = (attempt: ChatAttempt) => {
  attempt.planningRunId = "";
  attempt.plan = undefined;
  attempt.planResolved = false;
  attempt.orchestrationRunId = "";
  attempt.streamKey = crypto.randomUUID();
};
const CHAT_PLANNING_RETRY_CODES = ["PLANNING_RUN_INVALID", "PLANNING_RUN_MISMATCH", "PLANNING_RUN_NOT_READY"];
async function request<T>(
  path: string,
  body?: unknown,
  rev?: number,
  signal?: AbortSignal,
): Promise<T> {
  const headers: Record<string, string> = {
    "Content-Type": "application/json",
  };
  if (bearer) headers.Authorization = "Bearer " + bearer;
  const department = sessionStorage.getItem("moonbridge.native.department");
  if (department) headers["X-MoonBridge-Department"] = department;
  if (rev) headers["If-Match"] = '"' + rev + '"';
  let scope = "";
  let idempotency: IdempotencyEntry | undefined;
  if (body) {
    scope = idempotencyScope(path, body, rev);
    idempotency = acquireIdempotencyEntry(scope);
    headers["Idempotency-Key"] = idempotency.key;
  }
  let succeeded = false;
  try {
    const timeout = AbortSignal.timeout(["integration/document-import", "tools/generate"].includes(path) ? 75000 : path === "model-config/test" ? 15000 : path.startsWith("alerts/deliveries/export") || path.startsWith("audit/events/export") || path.startsWith("reports/") ? 30000 : 12000);
    const r = await fetch("/api/v1/" + path, {
      method: body ? "POST" : "GET",
      headers,
      body: body ? JSON.stringify(body) : undefined,
      signal: signal ? AbortSignal.any([timeout, signal]) : timeout,
    });
    const contentType = r.headers.get("content-type") || "";
    if (!contentType.includes("application/json")) throw statusFailure(r.status);
    let x: any;
    try {
      x = await r.json();
    } catch {
      throw statusFailure(r.status);
    }
    if (!r.ok) {
      console.warn("MoonBridge request error", x.code, x.traceId);
      throw apiFailure(x.code || "REQUEST_FAILED", x.traceId || "", r.status);
    }
    succeeded = true;
    return x;
  } finally {
    if (idempotency) settleIdempotencyEntry(scope, idempotency, succeeded);
  }
}

async function downloadReportExport(url: string): Promise<{ csv: string | Blob; filename: string }> {
  const headers: Record<string, string> = { Accept: "*/*" };
  if (bearer) headers.Authorization = "Bearer " + bearer;
  const department = sessionStorage.getItem("moonbridge.native.department");
  if (department) headers["X-MoonBridge-Department"] = department;
  const response = await fetch(url, { method: "GET", headers, signal: AbortSignal.timeout(30000) });
  const contentType = response.headers.get("content-type") || "";
  if (!response.ok) {
    let payload: any = {};
    if (contentType.includes("application/json")) payload = await response.json().catch(() => ({}));
    throw apiFailure(payload.code || "REQUEST_FAILED", payload.traceId || "", response.status);
  }
  const disposition = response.headers.get("content-disposition") || "";
  const match = disposition.match(/filename="([^"]+)"/);
  const filename = match?.[1] || "report.csv";
  if (contentType.includes("text/csv")) return { csv: await readCsvResponseBody(response), filename };
  return { csv: await response.blob(), filename };
}

type CsvExportResult = {
  csv: string;
  rowCount: number;
  maxRows: number;
  limit?: number;
  nextCursor?: string;
  hasMore?: boolean;
  truncated: boolean;
  retentionDays?: number;
};
const exportHeaderNumber = (headers: Headers, name: string, fallback = 0) => {
  const raw = headers.get(name);
  if (raw === null || raw.trim() === "") return fallback;
  const value = Number(raw);
  return Number.isFinite(value) && value >= 0 ? value : fallback;
};
async function readCsvResponseBody(response: Response): Promise<string> {
  if (!response.body) return response.text();
  const reader = response.body.getReader();
  const decoder = new TextDecoder("utf-8", { ignoreBOM: true });
  const chunks: string[] = [];
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    if (value) chunks.push(decoder.decode(value, { stream: true }));
  }
  const tail = decoder.decode();
  if (tail) chunks.push(tail);
  return chunks.join("");
}
async function requestCsvExport(path: string, signal?: AbortSignal): Promise<CsvExportResult> {
  const headers: Record<string, string> = { Accept: "text/csv" };
  if (bearer) headers.Authorization = "Bearer " + bearer;
  const department = sessionStorage.getItem("moonbridge.native.department");
  if (department) headers["X-MoonBridge-Department"] = department;
  const timeout = AbortSignal.timeout(30000);
  const r = await fetch("/api/v1/" + path, {
    method: "GET",
    headers,
    signal: signal ? AbortSignal.any([timeout, signal]) : timeout,
  });
  const contentType = r.headers.get("content-type") || "";
  if (r.ok && contentType.includes("text/csv")) {
    const csv = await readCsvResponseBody(r);
    const retention = r.headers.get("X-MB-Retention-Days");
    return {
      csv,
      rowCount: exportHeaderNumber(r.headers, "X-MB-Row-Count"),
      maxRows: exportHeaderNumber(r.headers, "X-MB-Max-Rows"),
      nextCursor: r.headers.get("X-MB-Next-Cursor") || "",
      hasMore: (r.headers.get("X-MB-Has-More") || "").toLowerCase() === "true",
      truncated: (r.headers.get("X-MB-Truncated") || "").toLowerCase() === "true",
      retentionDays: retention === null ? undefined : exportHeaderNumber(r.headers, "X-MB-Retention-Days"),
    };
  }
  if (!contentType.includes("application/json")) throw statusFailure(r.status);
  let x: any;
  try {
    x = await r.json();
  } catch {
    throw statusFailure(r.status);
  }
  if (!r.ok) {
    console.warn("MoonBridge request error", x.code, x.traceId);
    throw apiFailure(x.code || "REQUEST_FAILED", x.traceId || "", r.status);
  }
  if (typeof x.csv !== "string") {
    throw apiFailure("EXPORT_RESPONSE_INVALID", x.traceId || "", r.status);
  }
  return {
    csv: x.csv,
    rowCount: typeof x.rowCount === "number" ? x.rowCount : 0,
    maxRows: typeof x.maxRows === "number" ? x.maxRows : 0,
    limit: typeof x.limit === "number" ? x.limit : undefined,
    nextCursor: typeof x.nextCursor === "string" ? x.nextCursor : "",
    hasMore: x.hasMore === true,
    truncated: x.truncated === true,
    retentionDays: typeof x.retentionDays === "number" ? x.retentionDays : undefined,
  };
}

type BulkExportProgress = {
  rowCount: number;
  batchCount: number;
  hasMore: boolean;
};
const downloadCsvFile = (text: string, filename: string) => {
  const blob = new Blob([text], { type: "text/csv;charset=utf-8" });
  const url = URL.createObjectURL(blob);
  const anchor = document.createElement("a");
  anchor.href = url;
  anchor.download = filename;
  anchor.style.display = "none";
  document.body.appendChild(anchor);
  anchor.click();
  anchor.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
};
type TaskRecordTimeoutError = Error & { taskRecords?: boolean };
const taskRecordTimeout = (message: string) => {
  const error = new Error(message) as TaskRecordTimeoutError;
  error.taskRecords = true;
  return error;
};
async function waitForRun(id: string, timeoutMs = 65000): Promise<any> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const current = await request<Item>("runs/" + id);
    if (["COMPLETED", "PARTIAL", "FAILED", "INVALIDATED"].includes(current.state)) return current;
    await new Promise(resolve => setTimeout(resolve, 250));
  }
  throw taskRecordTimeout("规划任务仍在执行，请稍后从任务记录中查看");
}

async function waitForOrchestration(id: string, conversationId: string): Promise<AssistantMessage[]> {
  const deadline = Date.now() + 65000;
  while (Date.now() < deadline) {
    const runs = await request<any[]>("orchestrations");
    const current = runs.find(item => item.id === id);
    if (current && ["COMPLETED", "PARTIAL", "FAILED"].includes(current.state))
      return request<AssistantMessage[]>(`conversations/${conversationId}/messages`);
    await new Promise(resolve => setTimeout(resolve, 300));
  }
  throw taskRecordTimeout("编排任务仍在执行，请稍后从任务记录中查看");
}

const theme = (k: string) =>
  [
    "SUCCEEDED",
    "COMPLETED",
    "READY",
    "PUBLISHED",
    "APPROVED",
    "MANUALLY_COMPLETED",
  ].includes(k)
    ? "green"
    : ["FAILED", "REJECTED", "INVALIDATED", "UNKNOWN"].includes(k)
      ? "red"
      : [
            "PENDING_APPROVAL",
            "PARTIAL",
            "MANUAL_REQUIRED",
            "PREVIEWED",
            "BLOCKED",
          ].includes(k)
        ? "amber"
        : ["RUNNING", "COMMITTING", "QUEUED", "VALIDATED", "REVIEWED"].includes(
              k,
            )
          ? "blue"
          : "grey";
function Status({ value }: { value: string }) {
  return <span className={"badge " + theme(value)}>{label(value)}</span>;
}
async function streamChatRequest(
  body: unknown,
  idempotencyKey: string,
  handlers: {
    onStage: (stage: string, state?: string) => void;
    onDelta: (content: string) => void;
    onMessages: (messages: AssistantMessage[]) => void;
  },
) {
  const headers: Record<string, string> = { "Content-Type": "application/json", Accept: "application/x-ndjson" };
  if (bearer) headers.Authorization = "Bearer " + bearer;
  const department = sessionStorage.getItem("moonbridge.native.department");
  if (department) headers["X-MoonBridge-Department"] = department;
  headers["Idempotency-Key"] = idempotencyKey;
  const response = await fetch("/api/v1/assistant/chat-stream", { method: "POST", headers, body: JSON.stringify(body) });
  if (!response.ok) {
    if (!(response.headers.get("content-type") || "").includes("application/json")) throw statusFailure(response.status);
    const data = await response.json().catch(() => ({}));
    throw apiFailure(data.code || "REQUEST_FAILED", data.traceId || "", response.status);
  }
  if (!response.body) throw Error("当前浏览器不支持流式会话，请使用最新版本浏览器");
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let buffer = "", done: any = {};
  const consume = (line: string) => {
    if (!line.trim()) return;
    const event = JSON.parse(line);
    if (event.type === "stage") handlers.onStage(event.stage || "正在处理…", event.state);
    else if (event.type === "delta") handlers.onDelta(event.content || "");
    else if (event.type === "messages") handlers.onMessages(event.messages || []);
    else if (event.type === "done") done = event;
    else if (event.type === "error") throw apiFailure(event.code || "REQUEST_FAILED", event.traceId || "");
  };
  try {
    for (;;) {
      const { value, done: finished } = await reader.read();
      if (finished) break;
      buffer += decoder.decode(value, { stream: true });
      const lines = buffer.split("\n");
      buffer = lines.pop() || "";
      for (const line of lines) consume(line);
    }
    buffer += decoder.decode();
    if (buffer.trim()) consume(buffer);
  } finally {
    reader.releaseLock();
  }
  return done;
}

function ModelMultiSelect({
  models,
  selected,
  defaultModel,
  onChange,
}: {
  models: string[];
  selected: string[];
  defaultModel: string;
  onChange: (models: string[]) => void;
}) {
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState("");
  const root = useRef<HTMLDivElement>(null);
  const options = [...new Set([defaultModel, ...models, ...selected].filter(Boolean))];
  const visible = options.filter(model => model.toLowerCase().includes(query.trim().toLowerCase()));
  useEffect(() => {
    if (!open) return;
    const close = (event: PointerEvent) => {
      if (!root.current?.contains(event.target as Node)) setOpen(false);
    };
    document.addEventListener("pointerdown", close);
    return () => document.removeEventListener("pointerdown", close);
  }, [open]);
  const addCustom = () => {
    const additions = query.split(/[,，]/).map(item => item.trim()).filter(Boolean);
    if (!additions.length) return;
    onChange([...new Set([...selected, ...additions])]);
    setQuery("");
  };
  return (
    <div className="model-multiselect" ref={root}>
      <div className="model-multiselect-control">
        <div className="model-multiselect-values">
          {selected.map(model => (
            <span className="model-selected-chip" key={model}>
              <span title={model}>{model}</span>
              <button type="button" aria-label={`移除允许模型 ${model}`} onClick={() => onChange(selected.filter(item => item !== model))}><X /></button>
            </span>
          ))}
          <input
            aria-label="筛选或添加允许模型"
            maxLength={190}
            value={query}
            onFocus={() => setOpen(true)}
            onChange={event => { setQuery(event.target.value); setOpen(true); }}
            onKeyDown={event => {
              if (event.key === "Enter") { event.preventDefault(); addCustom(); }
              if (event.key === "Escape") setOpen(false);
            }}
            placeholder={selected.length ? "继续筛选或添加" : "选择模型，或输入自定义 ID 后回车"}
          />
        </div>
        <button type="button" aria-label="展开允许模型列表" aria-expanded={open} onClick={() => { setQuery(""); setOpen(!open); }}><ChevronDown /></button>
      </div>
      {open && (
        <div className="model-combobox-menu model-multiselect-menu" role="listbox" aria-multiselectable="true" aria-label="允许模型选项">
          {visible.map(model => {
            const checked = selected.includes(model);
            return <button type="button" role="option" aria-selected={checked} key={model} onClick={() => {
              onChange(checked ? selected.filter(item => item !== model) : [...selected, model]);
              setQuery("");
            }}><span>{model}</span>{checked && <Check />}</button>;
          })}
          {!visible.length && <span>无匹配模型，可回车添加当前输入</span>}
          {query.trim() && <button type="button" className="model-add-custom" onClick={addCustom}><Plus />添加“{query.trim()}”</button>}
          {selected.length > 0 && <div className="model-multiselect-summary"><span>已选择 {selected.length} 个</span><button type="button" onClick={() => onChange([])}>清空</button></div>}
        </div>
      )}
    </div>
  );
}
const pretty = (v: unknown) => JSON.stringify(v, null, 2);
function App() {
  const [connecting, setConnecting] = useState(true);
  const [me, setMe] = useState<Actor>(),
    [tab, setTab] = useState(tabFromLocation),
    [businessSection, setBusinessSection] = useState<"launch" | "records">(() => readUrlState().view === "records" ? "records" : "launch"),
    [busy, setBusy] = useState(false);
  const [denied, setDenied] = useState<{ tab: string; requirement: string }>();
  const pendingCount = useRef(0);
  const pendingRef = useRef<Set<string>>(new Set());
  const [pendingKeys, setPendingKeys] = useState<Set<string>>(new Set());
  const isPending = (key: string) => pendingKeys.has(key);
  const loadSeq = useRef(0);
  const itemsRef = useRef<Item[]>([]);
  const [items, setItems] = useState<Item[]>([]),
    [item, setItem] = useState<Item>(),
    [evidence, setEvidence] = useState("");
  const [code, setCode] = useState(""),
    [target, setTarget] = useState(""),
    [month, setMonth] = useState(""),
    [metrics, setMetrics] = useState<string[]>([]),
    [note, setNote] = useState("");
  const [reason, setReason] = useState(""),
    [question, setQuestion] = useState(""),
    [remote, setRemote] = useState(false),
    [defs, setDefs] = useState<Definition[]>([]),
    [defsLoading, setDefsLoading] = useState(true),
    [defsError, setDefsError] = useState<ErrorInfo>(),
    [historyError, setHistoryError] = useState<ErrorInfo>(),
    [modelConfig, setModelConfig] = useState<ModelConfig>(),
    [modelProviders, setModelProviders] = useState<ModelProvider[]>([]),
    [modelEditorOpen, setModelEditorOpen] = useState(false),
    [modelListOpen, setModelListOpen] = useState(false),
    [modelListQuery, setModelListQuery] = useState(""),
    [modelTestProvider, setModelTestProvider] = useState<ModelProvider>(),
    [spec, setSpec] = useState(""),
    [newCode, setNewCode] = useState(""),
    [report, setReport] = useState(""),
    [reportError, setReportError] = useState<ErrorInfo>(),
    [scope, setScope] = useState("");
  const [auditEvents, setAuditEvents] = useState<AuditEvent[]>([]);
  const [auditNextCursor, setAuditNextCursor] = useState("");
  const [auditLoading, setAuditLoading] = useState(false);
  const [auditError, setAuditError] = useState<ErrorInfo>();
  const [auditAction, setAuditAction] = useState(() => readUrlState().auditaction);
  const [auditActor, setAuditActor] = useState(() => readUrlState().auditactor);
  const [auditRef, setAuditRef] = useState(() => readUrlState().auditref);
  const [auditFrom, setAuditFrom] = useState(() => readUrlState().auditfrom);
  const [auditTo, setAuditTo] = useState(() => readUrlState().auditto);
  const [auditApplied, setAuditApplied] = useState<AppliedAuditFilter>(() => {
    const urlState = readUrlState();
    return { action: urlState.auditaction, actor: urlState.auditactor, ref: urlState.auditref, from: urlState.auditfrom, to: urlState.auditto };
  });
  const auditSeq = useRef(0);
  const [auditExportProgress, setAuditExportProgress] = useState<BulkExportProgress>();
  const [auditExportFailure, setAuditExportFailure] = useState<ErrorInfo>();
  const auditExportAbort = useRef<AbortController | undefined>(undefined);
  const [auditPages, setAuditPages] = useState(() => readUrlState().auditpages);
  const [outboxItems, setOutboxItems] = useState<OutboxItem[]>([]);
  const [outboxSummary, setOutboxSummary] = useState<OutboxSummary>();
  const [outboxStatus, setOutboxStatus] = useState<OutboxStatus>(() => readUrlState().outbox);
  const [outboxPages, setOutboxPages] = useState(() => readUrlState().outboxpages);
  const [outboxNextCursor, setOutboxNextCursor] = useState("");
  const [outboxLoading, setOutboxLoading] = useState(false);
  const [outboxError, setOutboxError] = useState<ErrorInfo>();
  const outboxSeq = useRef(0);
  const [alertDeliveryItems, setAlertDeliveryItems] = useState<AlertDeliveryItem[]>([]);
  const [alertDeliveryHistory, setAlertDeliveryHistory] = useState<AlertDeliveryHistory>();
  const [alertDeliveryCodeFilter, setAlertDeliveryCodeFilter] = useState(() => readUrlState().alertcode);
  const [alertDeliveryEventFilter, setAlertDeliveryEventFilter] = useState(() => readUrlState().alertevent);
  const [alertDeliveryFromFilter, setAlertDeliveryFromFilter] = useState(() => readUrlState().alertfrom);
  const [alertDeliveryToFilter, setAlertDeliveryToFilter] = useState(() => readUrlState().alertto);
  const [alertDeliveryPages, setAlertDeliveryPages] = useState(() => readUrlState().alertpages);
  const [alertDeliveryNextCursor, setAlertDeliveryNextCursor] = useState("");
  const [alertDeliveryAttemptLimit, setAlertDeliveryAttemptLimit] = useState(6);
  const [alertDeliveryLoading, setAlertDeliveryLoading] = useState(false);
  const [alertDeliveryError, setAlertDeliveryError] = useState<ErrorInfo>();
  const alertDeliverySeq = useRef(0);
  const [alertExportProgress, setAlertExportProgress] = useState<BulkExportProgress>();
  const [alertExportFailure, setAlertExportFailure] = useState<ErrorInfo>();
  const alertExportAbort = useRef<AbortController | undefined>(undefined);
  const [metricsUpdatedAt, setMetricsUpdatedAt] = useState("");
  const [monitorAutoRefresh, setMonitorAutoRefresh] = useState<number>(() => {
    const saved = Number(sessionStorage.getItem("moonbridge.native.monitorRefresh") || "0");
    return [0, 5, 15, 30, 60].includes(saved) ? saved : 0;
  });
  const metricsSeq = useRef(0);
  const [auditIntegrity, setAuditIntegrity] = useState<AuditIntegrityReport>();
  const [auditIntegrityLoading, setAuditIntegrityLoading] = useState(false);
  const [auditIntegrityError, setAuditIntegrityError] = useState<ErrorInfo>();
  const auditIntegritySeq = useRef(0);
  const [definitionFilter, setDefinitionFilter] = useState(() => readUrlState().defq);
  const [definitionStatus, setDefinitionStatus] = useState(() => readUrlState().defstatus);
  const [definitionPage, setDefinitionPage] = useState(() => readUrlState().defpage);
  const [canaryTarget, setCanaryTarget] = useState("");
  const [canaryDepartments, setCanaryDepartments] = useState("");
  const [historySearch, setHistorySearch] = useState(() => readUrlState().taskq);
  const [historyFilter, setHistoryFilter] = useState(() => readUrlState().taskstate);
  const [historyPage, setHistoryPage] = useState(() => readUrlState().taskpage);
  const [success, notify] = useState(""),
    [confirming, confirmWith] = useState<Confirmation>();
  const [killCode, setKillCode] = useState("");
  const [msg, setMsgState] = useState(""),
    [msgDetail, setMsgDetail] = useState("");
  const setMsg = (text: string, detail = "") => {
    setMsgState(text);
    setMsgDetail(detail);
  };
  const ask = (title: string, message: string, danger = false) =>
    new Promise<boolean>((resolve) =>
      confirmWith({ title, message, danger, resolve }),
    );
  useEffect(() => {
    if (success) {
      const t = setTimeout(() => notify(""), 3400);
      return () => clearTimeout(t);
    }
  }, [success]);
  useEffect(() => {
    document.title = (me ? tab : "登录工作台") + " · MoonBridge";
  }, [tab, me]);
  useEffect(() => {
    if (item?.id) {
      document
        .querySelector<HTMLElement>(".detail")
        ?.focus({ preventScroll: true });
      document.querySelector(".detail")?.scrollIntoView({ block: "nearest" });
    }
  }, [item?.id]);
  const caps = me?.capabilities || [],
    cap = caps.find((c) => c.code === code),
    write = cap?.risk === "R2";
  const [bindings, setBindings] = useState<
    {
      id: string;
      subject: string;
      client: string;
      agent: string;
      active: boolean;
      valid_until: string;
    }[]
  >([]);
  const [binding, setBinding] = useState("");
  const [conversationId, setConversationId] = useState("");
  const [conversations, setConversations] = useState<ConversationSummary[]>([]);
  const [messages, setMessages] = useState<AssistantMessage[]>([]);
  const [chatInput, setChatInput] = useState("");
  const [chatPhase, setChatPhase] = useState("");
  const [chatFailure, setChatFailure] = useState<{ text: string; detail: string; taskRecords?: boolean }>();
  const [chatAttachments, setChatAttachments] = useState<ChatAttachment[]>([]);
  const [previewAttachment, setPreviewAttachment] = useState<ChatAttachment>();
  const [conversationFilter, setConversationFilter] = useState("");
  const [contextOpen, setContextOpen] = useState(() => readUrlState().panel === "context");
  const messagePane = useRef<HTMLDivElement>(null);
  const attachmentInput = useRef<HTMLInputElement>(null);
  const right = (r: string) => !!me?.rights.includes(r);
  const contextDocuments = messages.flatMap(message => message.payload.knowledge || []).filter((document, index, all) => all.findIndex(item => item.id === document.id) === index);
  const choose = (c?: Cap) => {
    if (localDemo) {
      setTarget(c?.subject === "supplierId" ? "V-102" : "C-102");
      setMonth("2026-11");
    }
    setCode(c?.code || "");
    setMetrics(c?.metrics || []);
    setQuestion("");
    setNote("");
    setItem(undefined);
  };
  const open = (v?: Item, pushRecord = true) => {
    setItem(v);
    setEvidence("");
    setReason("");
    if (pushRecord && v) {
      const next = readUrlState();
      const wasOpen = !!next.id;
      next.id = v.id;
      next.panel = "";
      writeUrlState(next, !wasOpen);
    }
  };
  const openContext = () => {
    setContextOpen(true);
    const next = readUrlState();
    next.panel = "context";
    writeUrlState(next, true);
  };
  const closeContext = () => setContextOpen(false);
  const task = async (f: () => Promise<unknown>, key?: string) => {
    if (key && pendingRef.current.has(key)) return;
    if (key) {
      pendingRef.current.add(key);
      setPendingKeys(new Set(pendingRef.current));
    }
    pendingCount.current += 1;
    setBusy(true);
    notify("");
    setMsg("");
    try {
      await f();
    } catch (e) {
      if (e instanceof SyntaxError) setMsg("请检查 JSON 格式，包括字段引号和逗号");
      else if (e instanceof TypeError || (e instanceof DOMException && e.name === "TimeoutError"))
        setMsg("请求失败或超时，请检查网络并刷新任务，避免重复提交");
      else {
        const info = errorInfo(e);
        setMsg(info.message, info.detail);
      }
    } finally {
      pendingCount.current = Math.max(0, pendingCount.current - 1);
      if (pendingCount.current === 0) setBusy(false);
      if (key) {
        pendingRef.current.delete(key);
        setPendingKeys(new Set(pendingRef.current));
      }
    }
  };
  const refresh = async (nextTab = tab, alive: () => boolean = () => true) => {
    const data = await request<Actor>("me");
    if (!alive()) return data;
    setMe(data);
    sessionStorage.setItem("moonbridge.native.department", data.department);
    if (data.setupRequired) setTab("接入向导");
    try {
      const nextItems = await request<Item[]>("history");
      if (!alive()) return data;
      itemsRef.current = nextItems;
      setItems(nextItems);
      setHistoryError(undefined);
    } catch (e) {
      if (!alive()) return data;
      setHistoryError(errorInfo(e));
    }
    if (nextTab === "AI 助手" && alive()) await ensureConversation(data.name, data.department);
    if (alive() && !data.capabilities.some((c) => c.code === code))
      choose(
        (localDemo &&
          data.capabilities.find((c) => c.code === "sales.customer_month")) ||
          data.capabilities[0],
      );
    return data;
  };
  const loadConversationList = async () => {
    setConversations(await request<ConversationSummary[]>("conversations"));
  };
  const ensureConversation = async (
    owner = me?.name || "",
    ownerDepartment = me?.department || "",
    preserveMessages = false,
  ) => {
    if (conversationId) {
      if (!preserveMessages) setMessages(await request<AssistantMessage[]>(`conversations/${conversationId}/messages`));
      await loadConversationList();
      return conversationId;
    }
    const list = await request<ConversationSummary[]>("conversations");
    setConversations(list);
    const storageKey = conversationKey(owner, ownerDepartment);
    const saved = sessionStorage.getItem(storageKey);
    const existing = list.find(item => item.conversationId === saved) || list[0];
    if (existing) {
      sessionStorage.setItem(storageKey, existing.conversationId);
      setConversationId(existing.conversationId);
      if (!preserveMessages) setMessages(await request<AssistantMessage[]>(`conversations/${existing.conversationId}/messages`));
      return existing.conversationId;
    }
    const created = await request<{ conversationId: string }>("conversations", { title: "员工 AI 助手" });
    sessionStorage.setItem(storageKey, created.conversationId);
    setConversationId(created.conversationId);
    if (!preserveMessages) setMessages([]);
    await loadConversationList();
    return created.conversationId;
  };
  const selectConversation = async (id: string) => {
    if (!me) return;
    sessionStorage.setItem(conversationKey(me.name, me.department), id);
    setConversationId(id);
    setMessages(await request<AssistantMessage[]>(`conversations/${id}/messages`));
  };
  const newConversation = async () => {
    if (!me) return;
    const created = await request<{ conversationId: string }>("conversations", { title: "员工 AI 助手" });
    sessionStorage.setItem(conversationKey(me.name, me.department), created.conversationId);
    setConversationId(created.conversationId);
    setMessages([]);
    await loadConversationList();
  };
  const clearChatAttachments = () => {
    setChatAttachments(current => {
      for (const attachment of current) if (attachment.previewUrl?.startsWith("blob:")) URL.revokeObjectURL(attachment.previewUrl);
      return [];
    });
  };
  const removeChatAttachment = (target: ChatAttachment) => {
    if (target.previewUrl?.startsWith("blob:")) URL.revokeObjectURL(target.previewUrl);
    setChatAttachments(current => current.filter(attachment => attachment.id !== target.id));
    if (previewAttachment?.id === target.id) setPreviewAttachment(undefined);
  };
  const addChatAttachments = async (files: File[]) => {
    if (chatAttachments.length + files.length > 3) throw Error("每条消息最多添加 3 个附件");
    const added: ChatAttachment[] = [];
    try {
      for (const file of files) added.push(await readChatAttachment(file));
      setChatAttachments(current => [...current, ...added]);
    } catch (error) {
      for (const attachment of added) if (attachment.previewUrl?.startsWith("blob:")) URL.revokeObjectURL(attachment.previewUrl);
      throw error;
    }
  };
  const removeConversation = async (id: string, title: string) => {
    if (!id || !(await ask("删除会话", `确认删除“${title}”？会话将从列表中删除，相关任务证据仍保留用于审计。`, true))) return;
    await request(`conversations/${id}/delete`, {});
    if (id === conversationId && me) {
      sessionStorage.removeItem(conversationKey(me.name, me.department));
      setConversationId("");
      setMessages([]);
      await newConversation();
    } else {
      await loadConversationList();
    }
    notify(id === conversationId ? "会话已删除，已创建新会话" : "会话已删除");
  };
  const sendAssistantFeedback = async (turnId: string, rating: 1 | -1) => {
    await request("assistant/feedback", { turnId, rating, category: rating === 1 ? "ANSWER" : "OTHER", comment: "" });
    notify("感谢反馈，已用于后续意图与回答质量评测");
  };
  const sendChat = async () => {
    const message = chatInput.trim();
    if (!message) return;
    setChatFailure(undefined);
    const attachments = wireChatAttachments(chatAttachments);
    if (new Blob([JSON.stringify(attachments)]).size > 42000) throw Error("附件解析内容过多，请减少附件或缩短文档后重试");
    const optimisticUserId = -Date.now(), optimisticAssistantId = optimisticUserId - 1;
    const optimisticAttachments = chatAttachments;
    setMessages(current => [...current,
      { id: optimisticUserId, role: "user", content: message, createdAt: new Date().toISOString(), payload: { attachments: optimisticAttachments, state: "SENDING" } },
      { id: optimisticAssistantId, role: "assistant", content: "", createdAt: new Date().toISOString(), payload: { state: "PLANNING" } },
    ]);
    setChatInput("");
    setChatAttachments([]);
    setChatPhase("正在提交问题…");
    let id = conversationId;
    let succeeded = false;
    let attemptScope = "";
    try {
      id = await ensureConversation(me?.name || "", me?.department || "", true);
      setConversationId(id);
      attemptScope = chatAttemptScope(id, message, attachments);
      const chatAttempt = acquireChatAttempt(attemptScope);
      setChatPhase("正在理解问题并生成任务计划…");
      if (!chatAttempt.planResolved) {
        let pending: any = undefined;
        if (!chatAttempt.planningRunId) {
          pending = await request<any>("assistant/plan", { message, conversationId: id, attachments });
          chatAttempt.planningRunId = pending?.planningRunId || "";
        }
        if (chatAttempt.planningRunId) {
          const planned = await waitForRun(chatAttempt.planningRunId);
          if (planned.state !== "COMPLETED" || !planned.result?.plan) {
            resetChatPlanning(chatAttempt);
            throw Error("任务计划未能完成，请重新发送问题");
          }
          chatAttempt.plan = planned.result.plan;
        } else {
          chatAttempt.plan = pending;
        }
        chatAttempt.planResolved = true;
      }
      const planningRunId = chatAttempt.planningRunId;
      const plan = chatAttempt.plan;
      let result: any;
      try {
        result = await streamChatRequest(
          { conversationId: id, message, attachments, ...(planningRunId ? { planningRunId } : plan ? { plan } : {}) },
          chatAttempt.streamKey,
          {
            onStage: (stage, state) => {
              setChatPhase(stage);
              setMessages(current => current.map(item => item.id === optimisticAssistantId ? { ...item, payload: { ...item.payload, state: state || "STREAMING" } } : item));
            },
            onDelta: content => {
              setChatPhase("");
              setMessages(current => current.map(item => item.id === optimisticAssistantId ? { ...item, content: item.content + content, payload: { ...item.payload, state: "STREAMING" } } : item));
            },
            onMessages: next => setMessages(next),
          },
        );
      } catch (error) {
        const code = (error as ApiFailure)?.code || "";
        if (CHAT_PLANNING_RETRY_CODES.includes(code)) resetChatPlanning(chatAttempt);
        throw error;
      }
      setConversationId(result.conversationId || id);
      if (result.state === "ORCHESTRATE_REQUIRED") {
        setChatPhase("正在规划并执行权限内业务任务…");
        let queued: any;
        if (chatAttempt.orchestrationRunId) {
          queued = { planningRunId: chatAttempt.orchestrationRunId };
        } else {
          queued = await request<any>("assistant/orchestrate", { conversationId: id, goal: message });
          chatAttempt.orchestrationRunId = queued.planningRunId || "";
        }
        if (queued.planningRunId) {
          const planned = await waitForRun(queued.planningRunId);
          if (planned.result?.orchestrationId) {
            setMessages(await waitForOrchestration(planned.result.orchestrationId, id));
          } else if (planned.result?.messages) {
            setMessages(planned.result.messages);
          } else {
            setMessages(await request<AssistantMessage[]>(`conversations/${id}/messages`));
          }
        } else {
          setMessages(queued.messages);
        }
      }
      succeeded = true;
    } catch (error) {
      if (id) {
        const formal = await request<AssistantMessage[]>(`conversations/${id}/messages`).catch(() => undefined);
        if (formal) setMessages(formal);
        else setMessages(current => current.filter(item => item.id !== optimisticUserId && item.id !== optimisticAssistantId));
      } else {
        setMessages(current => current.filter(item => item.id !== optimisticUserId && item.id !== optimisticAssistantId));
      }
      setChatInput(current => (current.trim() ? current : message));
      setChatAttachments(current => (current.length ? current : optimisticAttachments));
      const detail = errorDetail(error);
      setChatFailure({ text: errorMessage(error), detail, taskRecords: !!(error as TaskRecordTimeoutError).taskRecords });
      return;
    } finally {
      if (attemptScope) settleChatAttempt(attemptScope, succeeded);
      if (succeeded) {
        for (const attachment of optimisticAttachments) {
          if (attachment.previewUrl?.startsWith("blob:")) URL.revokeObjectURL(attachment.previewUrl);
        }
      }
      setChatPhase("");
      void loadConversationList().catch(() => undefined);
    }
  };
  const copyDiagnostic = async (text: string) => {
    try {
      await navigator.clipboard.writeText(text);
      notify("诊断信息已复制");
    } catch {
      notify("复制失败，请手动选择错误信息");
    }
  };
  const applyModelConfig = (data: ModelConfig, preferredId = "") => {
    const list = data.providers || [];
    setModelProviders(list);
    const id = preferredId || data.savedProviderId || data.testedProviderId || data.id;
    const selected = list.find(provider => provider.id === id) || data;
    setModelConfig({
      ...selected,
      id: selected.source === "environment" ? "" : selected.id,
      source: selected.source || "database",
      canManage: true,
      usable: false,
      apiKey: "",
      clearApiKey: false,
    });
  };
  const loadModelProviders = async () => {
    applyModelConfig(await request<ModelConfig>("model-config"));
  };
  const newModelProvider = () => {
    setMsg("");
    setModelEditorOpen(true);
    setModelConfig({
      id: "",
      name: "新模型供应商",
      enabled: true,
      providerType: "openai-compatible",
      baseUrl: "",
      defaultModel: "",
      allowedModels: [],
      availableModels: [],
      apiKeyConfigured: false,
      status: "active",
      isDefault: modelProviders.length === 0,
      healthStatus: "unknown",
      healthError: "",
      healthAt: "",
      updatedAt: "",
      source: "database",
      canManage: true,
      usable: false,
      apiKey: "",
      clearApiKey: false,
    });
  };
  const saveModelConfig = async () => {
    if (!modelConfig) return;
    const saved = await request<ModelConfig>("model-config", {
      id: modelConfig.id,
      name: modelConfig.name,
      enabled: modelConfig.enabled,
      isDefault: modelConfig.isDefault,
      providerType: modelConfig.providerType,
      baseUrl: modelConfig.baseUrl,
      defaultModel: modelConfig.defaultModel,
      allowedModels: modelConfig.allowedModels,
      availableModels: modelConfig.availableModels,
      apiKey: modelConfig.apiKey || "",
      clearApiKey: !!modelConfig.clearApiKey,
    });
    applyModelConfig(saved);
    setModelEditorOpen(false);
    setMe(await request<Actor>("me"));
    notify("模型供应商已保存，员工将自动使用默认供应商");
  };
  const testModelProvider = async (id: string) => {
    const result = await request<ModelConfig>("model-config/test", { id });
    applyModelConfig(result, id);
    const tested = result.providers?.find(provider => provider.id === id);
    setModelTestProvider(tested);
    if (result.healthy) notify("模型目录已获取，默认模型可用");
  };
  const discoverModelProvider = async () => {
    if (!modelConfig) return;
    const result = await request<{ healthy: boolean; models: string[]; error: string }>("model-config/discover", {
      id: modelConfig.id,
      providerType: modelConfig.providerType,
      baseUrl: modelConfig.baseUrl,
      apiKey: modelConfig.apiKey || "",
    });
    setModelConfig({ ...modelConfig, availableModels: result.models });
    if (result.healthy) notify(`已获取 ${result.models.length} 个可用模型，可选择或手动输入`);
    else setMsg(errorMessage(result.error || "获取模型目录失败，请检查配置后重试"));
  };
  const defaultModelProvider = async (id: string) => {
    const result = await request<ModelConfig>("model-config/default", { id });
    applyModelConfig(result, id);
    setMe(await request<Actor>("me"));
    notify("默认模型供应商已切换");
  };
  const deleteModelProvider = async (provider: ModelProvider) => {
    setMsg("");
    setModelEditorOpen(false);
    if (!(await ask("删除模型供应商", `确认删除“${provider.name}”？默认供应商不能直接删除。`, true))) return;
    const result = await request<ModelConfig>("model-config/delete", { id: provider.id });
    applyModelConfig(result);
    setMe(await request<Actor>("me"));
    notify("模型供应商已删除");
  };

  const assistantMetric = (metric: any) => {
    if (metric.amounts) return Object.entries(metric.amounts).map(([currency, value]) => `${value} ${currency}`).join(" / ");
    return `${metric.value ?? "—"}${metric.unit || ""}`;
  };
  const auditQuery = (filter: AppliedAuditFilter, before = "") => {
    const params = new URLSearchParams();
    if (filter.action) params.set("action", filter.action);
    if (filter.actor) params.set("actor", filter.actor);
    if (filter.ref) params.set("ref", filter.ref);
    if (filter.from) params.set("from", filter.from);
    if (filter.to) params.set("to", filter.to);
    if (before) params.set("before", before);
    const query = params.toString();
    return query ? `audit/events?${query}` : "audit/events";
  };
  const fetchAudit = async (
    filter: AppliedAuditFilter,
    before = "",
    append = false,
  ) => {
    const seq = ++auditSeq.current;
    setAuditLoading(true);
    setAuditError(undefined);
    try {
      const page = await request<AuditPage>(auditQuery(filter, before));
      if (seq !== auditSeq.current) return undefined;
      setAuditEvents(prev => (append ? [...prev, ...page.events] : page.events));
      setAuditNextCursor(page.nextCursor || "");
      return page;
    } catch (e) {
      if (seq !== auditSeq.current) return undefined;
      setAuditError(errorInfo(e));
      if (!append) {
        setAuditEvents([]);
        setAuditNextCursor("");
      }
      return undefined;
    } finally {
      if (seq === auditSeq.current) setAuditLoading(false);
    }
  };
  const fetchAuditPages = async (
    filter: AppliedAuditFilter,
    wantedPages: number,
  ) => {
    const seq = ++auditSeq.current;
    setAuditLoading(true);
    setAuditError(undefined);
    const pageCount = Math.min(20, Math.max(1, Math.floor(wantedPages) || 1));
    let collected: AuditEvent[] = [];
    let cursor = "";
    let next = "";
    let loaded = 0;
    try {
      for (let index = 0; index < pageCount; index++) {
        const page = await request<AuditPage>(auditQuery(filter, cursor));
        if (seq !== auditSeq.current) return 0;
        const events = page.events || [];
        collected = collected.concat(events);
        next = page.nextCursor || "";
        if (events.length) loaded = index + 1;
        if (!next || !events.length) break;
        cursor = next;
      }
      setAuditEvents(collected);
      setAuditNextCursor(next);
      return Math.max(1, loaded);
    } catch (e) {
      if (seq !== auditSeq.current) return 0;
      setAuditError(errorInfo(e));
      setAuditEvents(collected);
      setAuditNextCursor(loaded > 0 ? next : "");
      return Math.max(1, loaded);
    } finally {
      if (seq === auditSeq.current) setAuditLoading(false);
    }
  };
  const searchAudit = async () => {
    setAuditExportFailure(undefined);
    const filter = {
      action: auditAction.trim(),
      actor: auditActor.trim(),
      ref: auditRef.trim(),
      from: auditFrom.trim(),
      to: auditTo.trim(),
    };
    setAuditApplied(filter);
    setAuditPages(1);
    await fetchAudit(filter);
  };
  const moreAudit = async () => {
    if (!auditNextCursor) return;
    const page = await fetchAudit(auditApplied, auditNextCursor, true);
    if (page && (page.events || []).length) setAuditPages(prev => Math.min(20, prev + 1));
  };
  const exportAuditCsv = () => {
    if (!auditEvents.length) return;
    downloadCsvFile(auditEventsCsv(auditEvents), auditEventsCsvFilename(auditApplied));
    notify(`已导出 ${auditEvents.length} 条审计事件`);
  };
  const exportAuditAllCsv = async () => {
    const abort = new AbortController();
    auditExportAbort.current = abort;
    setAuditExportFailure(undefined);
    setAuditExportProgress({ rowCount: 0, batchCount: 0, hasMore: true });
    const applied = { ...auditApplied };
    const chunks: string[] = [];
    const seenCursors = new Set<string>();
    let cursor = "";
    let rowCount = 0;
    let batchCount = 0;
    let last: AuditExport | undefined;
    try {
      for (;;) {
        if (abort.signal.aborted) break;
        const params = new URLSearchParams();
        if (applied.action) params.set("action", applied.action);
        if (applied.actor) params.set("actor", applied.actor);
        if (applied.ref) params.set("ref", applied.ref);
        if (applied.from) params.set("from", applied.from);
        if (applied.to) params.set("to", applied.to);
        if (cursor) params.set("before", cursor);
        const query = params.toString();
        const result = await requestCsvExport("audit/events/export" + (query ? "?" + query : ""), abort.signal);
        last = {
          csv: result.csv,
          rowCount: result.rowCount,
          maxRows: result.maxRows,
          limit: result.limit,
          nextCursor: result.nextCursor,
          hasMore: result.hasMore,
          truncated: result.truncated,
          filters: {
            action: applied.action,
            actor: applied.actor,
            ref: applied.ref,
            from: applied.from,
            to: applied.to,
          },
        };
        chunks.push(batchCount === 0 ? result.csv : auditExportCsvBody(result.csv));
        rowCount += result.rowCount;
        batchCount += 1;
        const next = result.nextCursor || "";
        const hasMore = Boolean(result.hasMore && next);
        setAuditExportProgress({ rowCount, batchCount, hasMore });
        if (!hasMore) break;
        if (seenCursors.has(next)) throw Error("导出游标重复，已中止以避免重复数据");
        seenCursors.add(next);
        cursor = next;
      }
      if (abort.signal.aborted) {
        notify("已取消导出");
        return;
      }
      if (!last) return;
      downloadCsvFile(chunks.join(""), auditExportFilename(last.filters));
      notify(batchCount > 1
        ? `已导出 ${rowCount} 条审计事件（分 ${batchCount} 批续导）`
        : `已导出 ${rowCount} 条审计事件`);
    } catch (e) {
      if (abort.signal.aborted) {
        notify("已取消导出");
        return;
      }
      setAuditExportFailure(errorInfo(e));
    } finally {
      if (auditExportAbort.current === abort) auditExportAbort.current = undefined;
      setAuditExportProgress(undefined);
    }
  };
  const outboxQuery = (status: OutboxStatus, before = "") => {
    const params = new URLSearchParams({ status, limit: "50" });
    if (before) params.set("before", before);
    return "outbox?" + params.toString();
  };
  const fetchOutbox = async (status: OutboxStatus = outboxStatus, before = "", append = false) => {
    const seq = ++outboxSeq.current;
    setOutboxLoading(true);
    if (!append) setOutboxError(undefined);
    try {
      const page = await request<OutboxPage>(outboxQuery(status, before));
      if (seq !== outboxSeq.current) return undefined;
      setOutboxStatus(status);
      setOutboxSummary(page.summary);
      setOutboxItems(prev => append ? [...prev, ...page.items] : page.items);
      setOutboxNextCursor(page.nextCursor || "");
      setOutboxError(undefined);
      return page;
    } catch (e) {
      if (seq !== outboxSeq.current) return undefined;
      setOutboxError(errorInfo(e));
      if (!append) {
        setOutboxItems([]);
        setOutboxNextCursor("");
      }
      return undefined;
    } finally {
      if (seq === outboxSeq.current) setOutboxLoading(false);
    }
  };
  const fetchOutboxPages = async (status: OutboxStatus, wantedPages: number) => {
    const seq = ++outboxSeq.current;
    setOutboxLoading(true);
    setOutboxError(undefined);
    const pageCount = Math.min(20, Math.max(1, Math.floor(wantedPages) || 1));
    let collected: OutboxItem[] = [];
    let cursor = "";
    let next = "";
    let loaded = 0;
    let summary: OutboxSummary | undefined;
    try {
      for (let index = 0; index < pageCount; index++) {
        const page = await request<OutboxPage>(outboxQuery(status, cursor));
        if (seq !== outboxSeq.current) return;
        const items = page.items || [];
        collected = collected.concat(items);
        summary = page.summary;
        next = page.nextCursor || "";
        if (items.length) loaded = index + 1;
        if (!next || !items.length) break;
        cursor = next;
      }
      setOutboxStatus(status);
      if (summary) setOutboxSummary(summary);
      setOutboxItems(collected);
      setOutboxNextCursor(next);
      setOutboxPages(Math.max(1, loaded));
    } catch (e) {
      if (seq !== outboxSeq.current) return;
      setOutboxError(errorInfo(e));
      setOutboxStatus(status);
      if (summary) setOutboxSummary(summary);
      setOutboxItems(collected);
      setOutboxNextCursor(loaded > 0 ? next : "");
      setOutboxPages(Math.max(1, loaded));
    } finally {
      if (seq === outboxSeq.current) setOutboxLoading(false);
    }
  };
  const refreshOutbox = async () => {
    setOutboxPages(1);
    await fetchOutbox(outboxStatus);
  };
  const moreOutbox = async () => {
    if (!outboxNextCursor) return;
    const page = await fetchOutbox(outboxStatus, outboxNextCursor, true);
    if (page && (page.items || []).length) setOutboxPages(prev => Math.min(20, prev + 1));
  };
  const selectOutboxStatus = async (status: OutboxStatus) => {
    setOutboxStatus(status);
    setOutboxPages(1);
    setOutboxItems([]);
    setOutboxNextCursor("");
    setOutboxError(undefined);
    await fetchOutbox(status);
  };
  const fetchMetrics = async () => {
    const seq = ++metricsSeq.current;
    setReportError(undefined);
    try {
      const next = await request("metrics");
      if (seq !== metricsSeq.current) return;
      setReport(pretty(next));
      setMetricsUpdatedAt(new Date().toISOString());
    } catch (e) {
      if (seq !== metricsSeq.current) return;
      setReportError(errorInfo(e));
    }
  };
  const verifyAuditIntegrity = async () => {
    const seq = ++auditIntegritySeq.current;
    setAuditIntegrityLoading(true);
    setAuditIntegrityError(undefined);
    try {
      const reportData = await request<AuditIntegrityReport>("audit/integrity");
      if (seq !== auditIntegritySeq.current) return;
      setAuditIntegrity(reportData);
    } catch (e) {
      if (seq !== auditIntegritySeq.current) return;
      setAuditIntegrity(undefined);
      setAuditIntegrityError(errorInfo(e));
    } finally {
      if (seq === auditIntegritySeq.current) setAuditIntegrityLoading(false);
    }
  };
  const retryOutbox = async (item: OutboxItem) => {
    if (!(await ask("重放死信", `确认将事件 ${item.action}（关联 ${item.ref || "—"}）重新加入投递队列？请先确认下游通知端点已恢复。`, true))) return;
    await request(`outbox/${item.eventId}/retry`, {});
    notify("死信已重新入队");
    await Promise.all([refreshOutbox(), fetchMetrics()]);
  };
  const alertDeliveryQuery = (code: string, eventFilter: string, fromFilter: string, toFilter: string, before = "") => {
    const params = new URLSearchParams({ limit: "50" });
    if (code) params.set("code", code);
    if (eventFilter) params.set("event", eventFilter);
    if (fromFilter) params.set("from", fromFilter);
    if (toFilter) params.set("to", toFilter);
    if (before) params.set("before", before);
    return "alerts/deliveries?" + params.toString();
  };
  const alertHistoryEventKey = (item: AlertDeliveryHistoryEvent) =>
    item.cursor || `${item.at}|${item.notificationId}|${item.event}|${item.attempt}`;
  const applyAlertDeliveryPage = (page: AlertDeliveryPage, append = false) => {
    setAlertDeliveryItems(page.items || []);
    setAlertDeliveryNextCursor(page.history?.nextCursor || "");
    if (page.history) {
      const history = page.history;
      setAlertDeliveryHistory(prev => {
        if (!append || !prev) return history;
        const seen = new Set(prev.recent.map(alertHistoryEventKey));
        const merged = [...prev.recent, ...(history.recent || []).filter(item => !seen.has(alertHistoryEventKey(item)))];
        return { ...history, recent: merged };
      });
    } else if (!append) {
      setAlertDeliveryHistory(undefined);
    }
    if (typeof page.attemptLimit === "number" && page.attemptLimit > 0) setAlertDeliveryAttemptLimit(page.attemptLimit);
  };
  const fetchAlertDeliveries = async (
    code = alertDeliveryCodeFilter,
    eventFilter = alertDeliveryEventFilter,
    fromFilter = alertDeliveryFromFilter,
    toFilter = alertDeliveryToFilter,
    before = "",
    append = false,
  ) => {
    const seq = ++alertDeliverySeq.current;
    setAlertDeliveryLoading(true);
    if (!append) setAlertDeliveryError(undefined);
    try {
      const page = await request<AlertDeliveryPage>(alertDeliveryQuery(code, eventFilter, fromFilter, toFilter, before));
      if (seq !== alertDeliverySeq.current) return undefined;
      applyAlertDeliveryPage(page, append);
      setAlertDeliveryError(undefined);
      return page;
    } catch (e) {
      if (seq !== alertDeliverySeq.current) return undefined;
      setAlertDeliveryError(errorInfo(e));
      if (!append) setAlertDeliveryNextCursor("");
      return undefined;
    } finally {
      if (seq === alertDeliverySeq.current) setAlertDeliveryLoading(false);
    }
  };
  const fetchAlertDeliveryPages = async (
    code: string,
    eventFilter: string,
    fromFilter: string,
    toFilter: string,
    wantedPages: number,
  ) => {
    const seq = ++alertDeliverySeq.current;
    setAlertDeliveryLoading(true);
    setAlertDeliveryError(undefined);
    const pageCount = Math.min(20, Math.max(1, Math.floor(wantedPages) || 1));
    let collected: AlertDeliveryHistoryEvent[] = [];
    let history: AlertDeliveryHistory | undefined;
    let next = "";
    let loaded = 0;
    let items: AlertDeliveryItem[] = [];
    let attemptLimit = 0;
    try {
      let cursor = "";
      for (let index = 0; index < pageCount; index++) {
        const page = await request<AlertDeliveryPage>(alertDeliveryQuery(code, eventFilter, fromFilter, toFilter, cursor));
        if (seq !== alertDeliverySeq.current) return 0;
        const recent = page.history?.recent || [];
        collected = collected.concat(recent);
        if (page.history) {
          history = { ...page.history, recent: collected };
          next = page.history.nextCursor || "";
        } else {
          next = "";
        }
        items = page.items || [];
        if (typeof page.attemptLimit === "number" && page.attemptLimit > 0) attemptLimit = page.attemptLimit;
        if (recent.length) loaded = index + 1;
        if (!next || !recent.length) break;
        cursor = next;
      }
      setAlertDeliveryItems(items);
      if (history) setAlertDeliveryHistory(history);
      setAlertDeliveryNextCursor(next);
      if (attemptLimit) setAlertDeliveryAttemptLimit(attemptLimit);
      setAlertDeliveryPages(Math.max(1, loaded));
      return Math.max(1, loaded);
    } catch (e) {
      if (seq !== alertDeliverySeq.current) return 0;
      setAlertDeliveryError(errorInfo(e));
      if (history) setAlertDeliveryHistory(history);
      setAlertDeliveryNextCursor(loaded > 0 ? next : "");
      setAlertDeliveryPages(Math.max(1, loaded));
      return Math.max(1, loaded);
    } finally {
      if (seq === alertDeliverySeq.current) setAlertDeliveryLoading(false);
    }
  };
  const refreshAlertDeliveries = async () => {
    setAlertDeliveryPages(1);
    await fetchAlertDeliveries(alertDeliveryCodeFilter, alertDeliveryEventFilter, alertDeliveryFromFilter, alertDeliveryToFilter);
  };
  const selectAlertDeliveryFilter = async (code: string, eventFilter: string, fromFilter: string, toFilter: string) => {
    setAlertExportFailure(undefined);
    setAlertDeliveryCodeFilter(code);
    setAlertDeliveryEventFilter(eventFilter);
    setAlertDeliveryFromFilter(fromFilter);
    setAlertDeliveryToFilter(toFilter);
    setAlertDeliveryPages(1);
    await fetchAlertDeliveries(code, eventFilter, fromFilter, toFilter);
  };
  const moreAlertHistory = async () => {
    if (!alertDeliveryNextCursor) return;
    const page = await fetchAlertDeliveries(alertDeliveryCodeFilter, alertDeliveryEventFilter, alertDeliveryFromFilter, alertDeliveryToFilter, alertDeliveryNextCursor, true);
    if (page && (page.history?.recent || []).length) setAlertDeliveryPages(prev => Math.min(20, prev + 1));
  };
  const retryAlertDelivery = async (item: AlertDeliveryItem) => {
    const stateText = alertDeliveryStateLabel(item.state);
    if (!(await ask("重新通知告警", `确认将告警「${alertLabel(item.code)}」（${stateText}，已尝试 ${item.attempts} 次）重新加入 Webhook 投递队列？将生成新的通知编号并重置重试次数。`, item.state !== "exhausted"))) return;
    await request(`alerts/deliveries/${encodeURIComponent(item.code)}/retry`, {});
    notify("告警投递已重新入队");
    await Promise.all([refreshAlertDeliveries(), fetchMetrics()]);
  };
  const exportAlertHistoryCsv = () => {
    if (!alertDeliveryHistory) return;
    downloadCsvFile(alertHistoryCsv(alertDeliveryHistory), alertHistoryCsvFilename(alertDeliveryHistory));
    notify(`已导出 ${alertDeliveryHistory.recent.length} 条告警投递事件`);
  };
  const exportAlertHistoryAllCsv = async () => {
    const abort = new AbortController();
    alertExportAbort.current = abort;
    setAlertExportFailure(undefined);
    setAlertExportProgress({ rowCount: 0, batchCount: 0, hasMore: true });
    const applied = {
      code: alertDeliveryCodeFilter,
      event: alertDeliveryEventFilter,
      from: alertDeliveryFromFilter,
      to: alertDeliveryToFilter,
    };
    const chunks: string[] = [];
    const seenCursors = new Set<string>();
    let cursor = "";
    let rowCount = 0;
    let batchCount = 0;
    let last: AlertHistoryExport | undefined;
    try {
      for (;;) {
        if (abort.signal.aborted) break;
        const params = new URLSearchParams();
        if (applied.code) params.set("code", applied.code);
        if (applied.event) params.set("event", applied.event);
        if (applied.from) params.set("from", applied.from);
        if (applied.to) params.set("to", applied.to);
        if (cursor) params.set("before", cursor);
        const query = params.toString();
        const result = await requestCsvExport("alerts/deliveries/export" + (query ? "?" + query : ""), abort.signal);
        last = {
          csv: result.csv,
          rowCount: result.rowCount,
          maxRows: result.maxRows,
          limit: result.limit,
          nextCursor: result.nextCursor,
          hasMore: result.hasMore,
          truncated: result.truncated,
          retentionDays: result.retentionDays ?? 30,
          filters: { ...applied },
        };
        chunks.push(batchCount === 0 ? result.csv : alertHistoryExportCsvBody(result.csv));
        rowCount += result.rowCount;
        batchCount += 1;
        const next = result.nextCursor || "";
        const hasMore = Boolean(result.hasMore && next);
        setAlertExportProgress({ rowCount, batchCount, hasMore });
        if (!hasMore) break;
        if (seenCursors.has(next)) throw Error("导出游标重复，已中止以避免重复数据");
        seenCursors.add(next);
        cursor = next;
      }
      if (abort.signal.aborted) {
        notify("已取消导出");
        return;
      }
      if (!last) return;
      downloadCsvFile(chunks.join(""), alertHistoryExportFilename(last));
      notify(batchCount > 1
        ? `已导出 ${rowCount} 条告警投递事件（分 ${batchCount} 批续导）`
        : `已导出 ${rowCount} 条告警投递事件`);
    } catch (e) {
      if (abort.signal.aborted) {
        notify("已取消导出");
        return;
      }
      setAlertExportFailure(errorInfo(e));
    } finally {
      if (alertExportAbort.current === abort) alertExportAbort.current = undefined;
      setAlertExportProgress(undefined);
    }
  };
  const load = async (t: string, pushHistory = false) => {
    const seq = ++loadSeq.current;
    setTab(t);
    setDenied(undefined);
    if (t !== "AI 助手") setContextOpen(false);
    if (t !== tab) {
      if (tab === "运行监控") {
        setOutboxStatus("dead");
        setOutboxPages(1);
        setAlertDeliveryCodeFilter("");
        setAlertDeliveryEventFilter("");
        setAlertDeliveryFromFilter("");
        setAlertDeliveryToFilter("");
        setAlertDeliveryPages(1);
        setAlertDeliveryNextCursor("");
      }
      if (tab === "审计中心") {
        setAuditAction("");
        setAuditActor("");
        setAuditRef("");
        setAuditFrom("");
        setAuditTo("");
        setAuditApplied({ action: "", actor: "", ref: "", from: "", to: "" });
        setAuditPages(1);
      }
    }
    if (pushHistory && t !== tab) {
      const next = readUrlState();
      next.tab = t;
      next.id = "";
      next.panel = "";
      next.view = "";
      writeUrlState(next, true);
    }
    if (t === tab) notify("");
    const pendingId = readUrlState().id;
    open();
    const actor = await refresh(t, () => seq === loadSeq.current);
    if (seq !== loadSeq.current) return;
    if (!canOpenTab(t, actor)) {
      setDenied({
        tab: t,
        requirement: isCatalogTab(t)
          ? (t === "组织与授权" ? "需要“系统配置管理（catalog）”或“组织授权管理（org.manage）”权限" : "需要“目录与配置”管理权限（catalog）")
          : isOperateTab(t)
            ? "需要“运行与操作”权限（operate）"
            : isAuditTab(t)
              ? "需要“审计查看”权限（audit）"
              : "当前角色没有访问该页面的权限",
      });
      return;
    }
    if (pendingId) {
      const found = itemsRef.current.find(v => v.id === pendingId);
      if (found) open(found, false);
    }
    if (t === "能力契约") {
      setDefsLoading(true);
      setDefsError(undefined);
      try {
        const nextDefs = await request<Definition[]>("definitions");
        if (seq !== loadSeq.current) return;
        setDefs(nextDefs);
      } catch (e) {
        if (seq !== loadSeq.current) return;
        setDefsError(errorInfo(e));
      } finally {
        if (seq === loadSeq.current) setDefsLoading(false);
      }
    }
    if (t === "模型服务") {
      const config = await request<ModelConfig>("model-config");
      if (seq !== loadSeq.current) return;
      applyModelConfig(config);
    }
    if (t === "授权诊断" && actor.rights.includes("audit")) {
      const nextBindings = await request<typeof bindings>("bindings");
      if (seq !== loadSeq.current) return;
      setBindings(nextBindings);
    }
    if (t === "运行监控") {
      const urlState = readUrlState();
      setOutboxStatus(urlState.outbox);
      setOutboxPages(urlState.outboxpages);
      setAlertDeliveryCodeFilter(urlState.alertcode);
      setAlertDeliveryEventFilter(urlState.alertevent);
      setAlertDeliveryFromFilter(urlState.alertfrom);
      setAlertDeliveryToFilter(urlState.alertto);
      setAlertDeliveryPages(urlState.alertpages);
      await Promise.all([
        fetchMetrics(),
        fetchOutboxPages(urlState.outbox, urlState.outboxpages),
        fetchAlertDeliveryPages(urlState.alertcode, urlState.alertevent, urlState.alertfrom, urlState.alertto, urlState.alertpages),
      ]);
    }
    if (t === "审计中心") {
      const urlState = readUrlState();
      const filter = { action: urlState.auditaction, actor: urlState.auditactor, ref: urlState.auditref, from: urlState.auditfrom, to: urlState.auditto };
      setAuditAction(filter.action);
      setAuditActor(filter.actor);
      setAuditRef(filter.ref);
      setAuditFrom(filter.from);
      setAuditTo(filter.to);
      setAuditApplied(filter);
      const loaded = await Promise.all([fetchAuditPages(filter, urlState.auditpages), verifyAuditIntegrity()]);
      if (seq === loadSeq.current) setAuditPages(Math.max(1, loaded[0] || 1));
    }
  };
  useEffect(() => trackUnsavedEdits(), []);
  useEffect(() => {
    void task(async () => {
      if (location.hostname === "127.0.0.1") {
        const info = await fetch("/health", {
          cache: "no-store",
          signal: AbortSignal.timeout(3000),
        })
          .then((r) => r.json())
          .catch(() => null);
        localDemo =
          info?.service === "MoonBridge" && info.localDemo === true;
      }
      if (localDemo) {
        bearer = sessionStorage.getItem(sessionKey) || "";
        if (!bearer) return;
      }
      await load(tab);
    }).finally(() => setConnecting(false));
  }, []);
  useEffect(() => {
    if (!me) return;
    const historyPanelVisible = tab === "审批与异常" || (tab === "业务办理" && businessSection === "records");
    writeUrlState({
      tab,
      view: tab === "业务办理" && businessSection === "records" ? "records" : "",
      id: item?.id || "",
      panel: tab === "AI 助手" && contextOpen ? "context" : "",
      defq: tab === "能力契约" ? definitionFilter.trim() : "",
      defstatus: tab === "能力契约" ? definitionStatus : "",
      defpage: tab === "能力契约" ? definitionPage : 1,
      taskq: historyPanelVisible ? historySearch.trim() : "",
      taskstate: historyPanelVisible ? historyFilter : "",
      taskpage: historyPanelVisible ? historyPage : 0,
      alertcode: tab === "运行监控" ? alertDeliveryCodeFilter : "",
      alertevent: tab === "运行监控" ? alertDeliveryEventFilter : "",
      alertfrom: tab === "运行监控" ? alertDeliveryFromFilter : "",
      alertto: tab === "运行监控" ? alertDeliveryToFilter : "",
      alertpages: tab === "运行监控" ? alertDeliveryPages : 1,
      auditaction: tab === "审计中心" ? auditApplied.action : "",
      auditactor: tab === "审计中心" ? auditApplied.actor : "",
      auditref: tab === "审计中心" ? auditApplied.ref : "",
      auditfrom: tab === "审计中心" ? auditApplied.from : "",
      auditto: tab === "审计中心" ? auditApplied.to : "",
      auditpages: tab === "审计中心" ? auditPages : 1,
      outbox: tab === "运行监控" ? outboxStatus : "dead",
      outboxpages: tab === "运行监控" ? outboxPages : 1,
    });
  }, [me, tab, businessSection, item?.id, contextOpen, definitionFilter, definitionStatus, definitionPage, historySearch, historyFilter, historyPage, alertDeliveryCodeFilter, alertDeliveryEventFilter, alertDeliveryFromFilter, alertDeliveryToFilter, alertDeliveryPages, auditApplied, auditPages, outboxStatus, outboxPages]);
  useEffect(() => {
    if (!me) return;
    const restore = () => {
      const next = readUrlState();
      setBusinessSection(next.view === "records" ? "records" : "launch");
      setDefinitionFilter(next.defq);
      setDefinitionStatus(next.defstatus);
      setDefinitionPage(next.defpage);
      setHistorySearch(next.taskq);
      setHistoryFilter(next.taskstate);
      setHistoryPage(next.taskpage);
      setContextOpen(next.panel === "context");
      const alertFiltersChanged = next.alertcode !== alertDeliveryCodeFilter || next.alertevent !== alertDeliveryEventFilter || next.alertfrom !== alertDeliveryFromFilter || next.alertto !== alertDeliveryToFilter;
      const alertPagesChanged = next.alertpages !== alertDeliveryPages;
      setAlertDeliveryCodeFilter(next.alertcode);
      setAlertDeliveryEventFilter(next.alertevent);
      setAlertDeliveryFromFilter(next.alertfrom);
      setAlertDeliveryToFilter(next.alertto);
      setAlertDeliveryPages(next.alertpages);
      const nextAudit = { action: next.auditaction, actor: next.auditactor, ref: next.auditref, from: next.auditfrom, to: next.auditto };
      const auditChanged = nextAudit.action !== auditApplied.action || nextAudit.actor !== auditApplied.actor || nextAudit.ref !== auditApplied.ref || nextAudit.from !== auditApplied.from || nextAudit.to !== auditApplied.to;
      setAuditAction(nextAudit.action);
      setAuditActor(nextAudit.actor);
      setAuditRef(nextAudit.ref);
      setAuditFrom(nextAudit.from);
      setAuditTo(nextAudit.to);
      setAuditApplied(nextAudit);
      const outboxChanged = next.outbox !== outboxStatus;
      const outboxPagesChanged = next.outboxpages !== outboxPages;
      setOutboxStatus(next.outbox);
      setOutboxPages(next.outboxpages);
      if (next.tab !== tab) {
        void task(() => load(next.tab));
        return;
      }
      if (tab === "运行监控" && (alertFiltersChanged || alertPagesChanged)) {
        void task(async () => {
          const loaded = await fetchAlertDeliveryPages(next.alertcode, next.alertevent, next.alertfrom, next.alertto, next.alertpages);
          setAlertDeliveryPages(Math.max(1, loaded));
        }, alertFiltersChanged ? "alert-delivery-filter" : "alert-history-pages");
      }
      if (tab === "运行监控" && (outboxChanged || outboxPagesChanged)) {
        if (outboxChanged) {
          setOutboxItems([]);
          setOutboxNextCursor("");
        }
        void task(() => fetchOutboxPages(next.outbox, next.outboxpages), outboxChanged ? `outbox-filter-${next.outbox}` : "outbox-pages");
      }
      if (tab === "审计中心" && (auditChanged || next.auditpages !== auditPages)) {
        setAuditPages(next.auditpages);
        void task(async () => {
          const loaded = await fetchAuditPages(nextAudit, next.auditpages);
          setAuditPages(Math.max(1, loaded));
        }, "audit-search");
      }
      if (next.id !== (item?.id || "")) {
        const found = next.id ? itemsRef.current.find(v => v.id === next.id) : undefined;
        open(found, false);
      }
    };
    window.addEventListener("popstate", restore);
    return () => window.removeEventListener("popstate", restore);
  }, [tab, me?.name, item?.id, alertDeliveryCodeFilter, alertDeliveryEventFilter, alertDeliveryFromFilter, alertDeliveryToFilter, alertDeliveryPages, auditApplied, auditPages, outboxStatus, outboxPages]);
  useLayoutEffect(() => {
    const pane = messagePane.current;
    if (pane) pane.scrollTop = pane.scrollHeight;
  }, [conversationId, messages.length, messages.at(-1)?.content, messages.at(-1)?.payload.state]);
  useEffect(() => {
    setPreviewAttachment(undefined);
    clearChatAttachments();
  }, [conversationId]);

  useEffect(() => {
    if (tab !== "AI 助手" || !conversationId) return;
    const pending = messages.some(message => ["QUEUED", "RUNNING", "COMMITTING"].includes(message.payload.state || ""));
    if (!pending) return;
    let active = true;
    const timer = setInterval(async () => {
      try {
        const next = await request<AssistantMessage[]>(`conversations/${conversationId}/messages`);
        if (active) setMessages(next);
      } catch { /* Keep the last authorized conversation state. */ }
    }, 1000);
    return () => { active = false; clearInterval(timer); };
  }, [tab, conversationId, messages]);

  useEffect(() => {
    if (!me || tab !== "运行监控" || !monitorAutoRefresh) return;
    const tick = () => {
      if (document.visibilityState === "visible") void fetchMetrics();
    };
    const timer = window.setInterval(tick, monitorAutoRefresh * 1000);
    const onVisibility = () => {
      if (document.visibilityState === "visible") tick();
    };
    document.addEventListener("visibilitychange", onVisibility);
    return () => {
      window.clearInterval(timer);
      document.removeEventListener("visibilitychange", onVisibility);
    };
  }, [me, tab, monitorAutoRefresh]);
  useEffect(() => {
    if (
      !item ||
      ![
        "PENDING_APPROVAL",
        "RUNNING",
        "QUEUED",
        "COMMITTING",
        "UNKNOWN",
      ].includes(item.state)
    )
      return;
    let live = true;
    const t = setInterval(async () => {
      try {
        const v = await request<Item>(item.kind + "/" + item.id);
        if (live && v.rev !== item.rev) {
          setItem(v);
          const fresh = await request<Item[]>("history");
          itemsRef.current = fresh;
          setItems(fresh);
        }
      } catch {
        if (live) {
          setMsg("权限或连接变化，请刷新任务记录");
          open();
        }
      }
    }, 1200);
    return () => {
      live = false;
      clearInterval(t);
    };
  }, [item]);
  const run = async () => {
    if (!cap) return;
    const input = write
      ? { customerId: target, note }
      : { [cap.subject]: target, month, metrics };
    open(
      await request<Item>(write ? "operations" : "plans", {
        capability: code,
        input,
      }),
    );
    await refresh();
  };
  const act = async (action: string, payload: object = {}) => {
    if (!item) return;
    const title =
      action === "decisions"
        ? "decision" in payload && payload.decision === "APPROVE"
          ? "批准此版本"
          : "驳回申请"
        : label(action);
    if (
      !(await ask(
        title,
        "目标 " +
          item.target +
          " · 当前修订 " +
          item.rev +
          "。请核对变更内容和当前状态。",
        ["取消申请", "驳回申请", "提交变更"].includes(title),
      ))
    )
      return;
    const v = await request<Item>(
      item.kind + "/" + item.id + "/" + action,
      payload,
      item.rev,
    );
    open(v);
    if (tab === "业务办理") setBusinessSection("records");
    await refresh();
    notify(title + "请求已处理");
  };
  const preview = async (design = false) => {
    const data = await request<{
      draft: { metrics: string[]; month: string } | null;
      issue: string;
      mode: string;
    }>("suggestions", {
      capability: design ? "sales.customer_month" : code,
      question,
      design,
      allowModel: remote,
    });
    if (!data.draft) {
      setMsg(label(data.issue) || "未生成候选，请手动填写");
      return;
    }
    if (design) setSpec(pretty(data.draft));
    else {
      setMonth(data.draft.month);
      setMetrics(data.draft.metrics);
    }
    notify(
      (data.mode === "model" ? "模型建议" : "本地规则或降级结果") +
        " · 请逐项确认条件后再预览",
    );
  };
  const suggest = (design: boolean) => (
    <details className="assistant">
      <summary>
        <Sparkles />
        {design ? "辅助生成指标映射" : "用自然语言填写条件"}
        <ChevronDown />
      </summary>
      <textarea
        aria-label="需求描述"
        value={question}
        onChange={(e) => setQuestion(e.target.value)}
        placeholder={design ? "输入已脱敏的字段说明" : "上月订单、出货和毛利"}
      />
      <label className="check">
        <input
          type="checkbox"
          checked={remote}
          onChange={(e) => setRemote(e.target.checked)}
        />
        允许使用已配置模型处理本次脱敏描述
      </label>
      <button
        type="button"
        disabled={!question.trim()}
        onClick={() => task(() => preview(design), "preview-business")}
      >
        生成候选
      </button>
    </details>
  );
  if (connecting)
    return (
      <main className="loading">
        <Brand />
        <LoaderCircle className="spin" />
        <span role="status">正在连接工作台…</span>
      </main>
    );
  if (!me)
    return (
      <SignIn
        demo={localDemo}
        busy={busy}
        error={msg}
        onLogin={(username, password) =>
          void task(async () => {
            bearer = "";
            sessionStorage.removeItem("moonbridge.native.department");
            const result = await request<{ token: string; department: string }>("local-login", {
              username,
              password,
            });
            bearer = result.token;
            sessionStorage.setItem("moonbridge.native.department", result.department);
            await load(tab);
            sessionStorage.setItem(sessionKey, bearer);
          })
        }
        onToken={(key) => {
          bearer = key;
          void task(() => load(tab));
        }}
      />
    );
  const controls = me.controls ?? {
    writes: me.writes,
    stopNewTasks: false,
    stopNewDryrun: false,
    capabilityWriteKills: [] as string[],
    revision: 0,
  };
  const mine = item?.owner_name === me.name;
  const bound = { expectedDigest: item?.digest };
  const op = item?.kind === "operations",
    manual = op || item?.kind === "tickets";
  const state = item?.state;
  const tabs = allowedTabs(right("catalog"), right("operate"), right("audit"), right("org.manage"));
  const records = items.filter((i) =>
    tab === "审批与异常"
      ? ["operations", "tickets"].includes(i.kind)
      : i.owner_name === me.name,
  );

  const filteredDefs = defs.filter(definition => {
    const matchesText = !definitionFilter.trim() || `${definition.spec.name || ""} ${definition.code}`.toLowerCase().includes(definitionFilter.trim().toLowerCase());
    return matchesText && (!definitionStatus || definition.status === definitionStatus);
  });
  const DEFINITION_PAGE_SIZE = 8;
  const definitionPageCount = Math.max(1, Math.ceil(filteredDefs.length / DEFINITION_PAGE_SIZE));
  const currentDefinitionPage = Math.min(definitionPage, definitionPageCount);
  const visibleDefs = filteredDefs.slice((currentDefinitionPage - 1) * DEFINITION_PAGE_SIZE, currentDefinitionPage * DEFINITION_PAGE_SIZE);
  const pending = items.filter(
    (v) =>
      v.state === "PENDING_APPROVAL" &&
      v.owner_name !== me.name &&
      right("approve"),
  ).length;
  return (
    <Frame
      name={me.name}
      displayName={me.displayName}
      department={me.department}
      departments={me.departments}
      onDepartmentChange={next => {
        if (next === me.department || !me.departments?.some(identity => identity.id === next)) return;
        const apply = () => {
          sessionStorage.setItem("moonbridge.native.department", next);
          location.reload();
        };
        if (openFormHasUnsavedChanges()) {
          void ask("放弃未保存的修改", "切换部门将清空当前表单内容，关闭后将无法恢复。", true).then(ok => { if (ok) apply(); });
          return;
        }
        apply();
      }}
      writes={me.writes}
      demo={localDemo}
      busy={busy}
      tab={tab}
      tabs={tabs}
      pending={pending}
      go={(t) =>
        void task(async () => {
          await load(t, t !== tab);
          if (t === tab) notify("已刷新当前页面");
        })
      }
      logout={() => {
        sessionStorage.removeItem(sessionKey);
        sessionStorage.removeItem("moonbridge.native.department");
        bearer = "";
        window.history.replaceState({}, "", location.pathname);
        location.reload();
      }}
    >
      {confirming && (
        <Confirm
          data={confirming}
          finish={(ok) => {
            confirmWith(undefined);
            confirming.resolve(ok);
          }}
        />
      )}
      {((!modelEditorOpen && !modelTestProvider && msg) || success) && (
        <Toast
          key={(msg || success) + msgDetail}
          text={msg || success}
          error={!!msg}
          detail={msg ? msgDetail : undefined}
          close={() => {
            setMsg("");
            notify("");
          }}
        />
      )}
      {denied ? (
        <div className="access-denied card" role="alert">
          <LockKeyhole />
          <h2>当前角色无权访问“{denied.tab}”</h2>
          <p>{denied.requirement}。请联系管理员在“组织与授权”中分配相应角色，或切换身份后重试。</p>
          <div className="actions">
            <button type="button" className="primary" onClick={() => void task(() => load("AI 助手", true))}>
              返回 AI 助手
            </button>
          </div>
        </div>
      ) : (
      <fieldset className="stack" aria-busy={busy}>
        {tab === "AI 助手" && (
          <section className="assistant-layout">
            <aside className="conversation-sidebar card">
              <div className="row"><h2><MessageSquareText />会话</h2><button className="icon" title="新建会话" aria-label="新建会话" onClick={() => task(newConversation, "new-conversation")}><Plus /></button></div>
              <input className="conversation-search" aria-label="搜索会话" value={conversationFilter} onChange={event => setConversationFilter(event.target.value)} placeholder="搜索当前账号的会话" />
              <div className="conversation-list">
                {(() => {
                  const query = conversationFilter.trim();
                  const visible = conversations.filter(conversation => conversation.title.toLowerCase().includes(query.toLowerCase()));
                  if (!visible.length) {
                    return (
                      <div className="conversation-empty" role="status">
                        <p>{query ? `未找到包含“${query}”的会话` : "暂无会话，点击右上角“新建会话”开始"}</p>
                        {query && (
                          <button type="button" className="ghost" onClick={() => setConversationFilter("")}>
                            清空搜索
                          </button>
                        )}
                      </div>
                    );
                  }
                  return visible.map(conversation => <div className="conversation-item" key={conversation.conversationId}>
                    <button className={conversation.conversationId === conversationId ? "conversation-link active" : "conversation-link"} onClick={() => task(() => selectConversation(conversation.conversationId), "select-conversation")}><strong>{conversation.title}</strong><small>{fmt(conversation.updatedAt)}</small></button>
                    <button className="conversation-delete" title={`删除会话 ${conversation.title}`} aria-label={`删除会话 ${conversation.title}`} onClick={() => task(() => removeConversation(conversation.conversationId, conversation.title), "delete-conversation")}><Trash2 /></button>
                  </div>);
                })()}
              </div>
            </aside>
            <article className="assistant-console card" data-conversation-id={conversationId}>
              <div className="assistant-console-head"><div><span className="eyebrow">权限内 AI 助手</span><h2><Bot />员工 AI 助手</h2><p>只使用当前员工与 Agent 交集权限内的知识、指标和接口。</p></div><div className="assistant-head-actions"><button className="ghost" onClick={openContext}><BookOpen />上下文与证据</button><span className={"badge " + (me.model?.usable ? "green" : "amber")}>{me.model?.usable ? `${me.model.defaultModel} · 模型已启用` : "本地规则 · 未启用模型"}</span></div></div>
              <div className="assistant-messages" aria-live="polite" ref={messagePane}>
                {!messages.length && <Empty title="直接告诉 AI 你的任务">例如“查询中兴公司上月的订单、出货和毛利”，或“把 C-102 的备注改为每周三对账”。</Empty>}
                {messages.map(message => <div key={message.id} className={"assistant-message " + message.role + (message.id < 0 && message.role === "assistant" ? " streaming" : "")}>
                  <div className="assistant-message-role">{message.role === "user" ? <User /> : <Bot />}<span>{message.role === "user" ? "你" : "AI 助手"}</span><small>{fmt(message.createdAt)}</small></div>
                  <div className="assistant-bubble"><AttachmentList attachments={message.payload.attachments || []} onPreview={setPreviewAttachment} /><p>{message.id < 0 && message.role === "assistant" && !message.content ? (chatPhase || "正在思考…") : message.content}</p>
                    {message.role === "assistant" && <small className="assistant-planner">{message.payload.plannerMode === "model" ? "默认模型规划" : message.payload.plannerMode === "orchestrator" ? "多 Agent 编排" : message.payload.plannerMode === "system" ? "系统状态" : "本地规则规划"}</small>}
                    {message.role === "assistant" && <AssistantInsight intent={message.payload.intent} subtasks={message.payload.subtasks} turnId={message.payload.turnId} onFeedback={sendAssistantFeedback} />}
                    {!!message.payload.knowledge?.length && <details className="assistant-knowledge"><summary><BookOpen />权限内知识引用（{message.payload.knowledge.length}）</summary>{message.payload.knowledge.map(document => <div key={document.id}><strong>{document.title}</strong><p>{document.content}</p></div>)}</details>}
                    {message.payload.runId && <div className="assistant-task"><div className="row"><Status value={message.payload.state || message.payload.run?.state || "QUEUED"} />{message.payload.run && <button className="ghost" onClick={() => open(message.payload.run)}>查看任务证据 <ArrowRight /></button>}</div>{!!message.payload.run?.result?.metrics?.length && <div className="assistant-metrics">{message.payload.run.result.metrics.map((metric: any) => <div key={metric.code}><small>{label(metric.code)}</small><strong>{assistantMetric(metric)}</strong></div>)}</div>}</div>}
                    {message.payload.orchestrationId && <div className="assistant-task"><div className="row"><Status value={message.payload.state || "COMPLETED"} /><span className="scope-chip">{message.payload.steps?.length || 0} 个步骤</span></div><details><summary>查看编排结果与共享状态</summary><pre>{pretty(message.payload.sharedState || {})}</pre></details></div>}
                    {message.payload.operationId && <div className="assistant-task"><div className="row"><Status value={message.payload.state || message.payload.operation?.state || "PREVIEWED"} />{message.payload.operation && <button className="ghost" onClick={() => open(message.payload.operation)}>查看预检差异 <ArrowRight /></button>}</div></div>}
                  </div>
                </div>)}
              </div>
              {chatFailure && (
                <div className="assistant-failure" role="alert">
                  <div>
                    <strong>{chatFailure.text}</strong>
                    {chatFailure.detail && <small>{chatFailure.detail}</small>}
                  </div>
                  <div className="actions">
                    {chatFailure.taskRecords && <button type="button" onClick={() => { setChatFailure(undefined); setBusinessSection("records"); void task(() => load("业务办理", true)); }}>查看任务记录</button>}
                    <button type="button" onClick={() => { setChatFailure(undefined); void task(sendChat, "chat"); }}>重试发送</button>
                    <button type="button" onClick={() => void copyDiagnostic(chatFailure.detail || chatFailure.text)}>复制错误详情</button>
                  </div>
                </div>
              )}
              <form className="assistant-composer" onSubmit={event => { event.preventDefault(); void task(sendChat, "chat"); }}>
                <div className="assistant-input-shell">
                  <AttachmentList attachments={chatAttachments} onPreview={setPreviewAttachment} onRemove={removeChatAttachment} />
                  <textarea aria-label="向 AI 提问或下发任务" required maxLength={3000} value={chatInput} onChange={event => setChatInput(event.target.value)} onKeyDown={event => { if ((event.ctrlKey || event.metaKey) && event.key === "Enter" && chatInput.trim()) { event.preventDefault(); void task(sendChat, "chat"); } }} placeholder="询问公司信息，或下发权限范围内的业务任务…" />
                  <div className="assistant-composer-foot"><div className="assistant-composer-tools"><input ref={attachmentInput} hidden type="file" multiple aria-label="添加会话附件" accept=".png,.jpg,.jpeg,.webp,.txt,.md,.markdown,.html,.htm,.json,.csv,.log,.pdf,.docx" onChange={event => { const files = Array.from(event.target.files || []); event.target.value = ""; void task(() => addChatAttachments(files)); }} /><button type="button" className="ghost attachment-add" disabled={chatAttachments.length >= 3} onClick={() => attachmentInput.current?.click()}><Paperclip />添加文件</button>{!messages.length && <div className="assistant-suggestions">{["你能做什么？", "查询中兴公司上月的订单、出货和毛利", "把 C-102 的备注改为每周三对账"].map(text => <button type="button" key={text} onClick={() => setChatInput(text)}>{text}</button>)}</div>}</div><button className="primary assistant-send" type="submit" disabled={!chatInput.trim()}><Send />发送</button></div>
                </div>
              </form>
            </article>
            {previewAttachment && <AttachmentPreview attachment={previewAttachment} close={() => setPreviewAttachment(undefined)} />}
            {contextOpen && <Modal title="AI 运行与引用证据" close={closeContext}>
              <div className="assistant-context-modal">
                <div className="context-summary"><div><small>当前模型</small><strong>{me.model?.usable ? me.model.defaultModel : "本地规则规划器"}</strong></div><div><small>会话消息</small><strong>{messages.length}</strong></div><div><small>知识引用</small><strong>{contextDocuments.length}</strong></div></div>
                <section><h3>权限与运行边界</h3><p>当前部门：{departmentLabel(me.department)}。仅可调用当前员工与 Agent 交集权限内的知识、指标和接口，写操作生成独立审批申请，需审批后提交。</p><div className="context-capabilities">{caps.map(capability => <span className="scope-chip" key={capability.code}>{capability.name}</span>)}</div></section>
                <section><h3>知识引用</h3>{contextDocuments.length ? contextDocuments.map(document => <details key={document.id}><summary>{document.title}</summary><p>{document.content}</p></details>) : <Empty title="当前会话暂无知识引用" />}</section>
                <section><h3>近期上下文</h3><div className="context-message-list">{messages.slice(-6).map(message => <div key={message.id}><strong>{message.role === "user" ? "你" : "AI 助手"}</strong><p>{message.content}</p>{message.payload.run && <button className="ghost" onClick={() => { closeContext(); open(message.payload.run); }}>查看任务证据</button>}{message.payload.operation && <button className="ghost" onClick={() => { closeContext(); open(message.payload.operation); }}>查看预检差异</button>}</div>)}</div></section>
              </div>
            </Modal>}
          </section>
        )}
        {tab === "模型服务" && modelConfig && (
          <div className="model-providers-page">
            <div className="model-provider-toolbar">
              <div><span className="eyebrow">模型服务</span><p>集中管理模型服务、密钥、连接状态和默认路由。</p></div>
              <button className="primary" onClick={newModelProvider}><Plus />新增供应商</button>
            </div>
            <div className="model-security-note"><ShieldCheck /><span>API 密钥在服务端加密保存，页面只显示配置状态，不返回明文。员工会话自动使用默认供应商。</span></div>
            {!modelProviders.length && <Empty title="尚未登记模型供应商">新增远程 API 或本地 Ollama，首个供应商会自动成为默认项。</Empty>}
            <section className="model-provider-grid" aria-label="模型供应商列表">
              {modelProviders.map(provider => <article key={provider.id} className="model-provider-card" data-provider-id={provider.id}>
                <div className="model-provider-head">
                  <span className="model-provider-icon"><BrainCircuit /></span>
                  <div><strong>{provider.name}</strong><small>{provider.providerType === "ollama" ? "本地 Ollama" : "OpenAI 兼容 API"} · {provider.id}</small></div>
                  <div className="provider-badges">{provider.isDefault && <span className="badge blue">默认供应商</span>}<span className={"badge " + (provider.enabled ? "green" : "grey")}>{provider.enabled ? "已启用" : "已停用"}</span></div>
                </div>
                <dl className="model-provider-details">
                  <div><dt>API 地址</dt><dd title={provider.baseUrl}>{provider.baseUrl}</dd></div>
                  <div><dt>默认模型</dt><dd>{provider.defaultModel}</dd></div>
                  <div><dt>允许模型</dt><dd>{provider.allowedModels.length ? provider.allowedModels.join("、") : provider.defaultModel}</dd></div>
                  <div><dt>连接状态</dt><dd><span className={"badge " + (provider.healthStatus === "ready" ? "green" : provider.healthStatus === "error" ? "red" : "grey")}>{provider.healthStatus === "ready" ? "连接正常" : provider.healthStatus === "error" ? "连接失败" : "尚未测试"}</span></dd></div>
                </dl>
                <div className="model-provider-actions">
                  <button onClick={() => { setMsg(""); setModelTestProvider(provider); void task(() => testModelProvider(provider.id), "test-model"); }}><Activity />测试连接</button>
                  <button onClick={() => { setMsg(""); setModelConfig({ ...provider, source: "database", canManage: true, usable: false, apiKey: "", clearApiKey: false }); setModelEditorOpen(true); }}>编辑</button>
                </div>
              </article>)}
            </section>
            <IntentPolicyPanel api={request} notify={notify} />
            {modelEditorOpen && <Modal title={modelConfig.id ? "编辑模型供应商" : "新增模型供应商"} close={() => { setModelEditorOpen(false); setMsg(""); }}>
              <form className="model-editor-form" onSubmit={event => { event.preventDefault(); void task(saveModelConfig, "save-model"); }}>
                {msg && <p role="alert" className="enterprise-error">{msg}</p>}
                <div className="model-form-grid">
                  <label>供应商名称
                    <input aria-label="供应商名称" required maxLength={100} value={modelConfig.name} onChange={event => setModelConfig({ ...modelConfig, name: event.target.value })} placeholder="生产 DeepSeek / 本地 Ollama" />
                  </label>
                  <label>供应商类型
                    <select aria-label="模型接入方式" value={modelConfig.providerType} onChange={event => setModelConfig({ ...modelConfig, providerType: event.target.value as ModelConfig["providerType"] })}>
                      <option value="openai-compatible">OpenAI 兼容 API</option>
                      <option value="ollama">本地大模型 · Ollama</option>
                    </select>
                  </label>
                </div>
                <label>模型服务地址（Base URL）
                  <input aria-label="模型服务地址" type="url" required maxLength={1000} value={modelConfig.baseUrl} onChange={event => setModelConfig({ ...modelConfig, baseUrl: event.target.value })} placeholder={modelConfig.providerType === "ollama" ? "http://127.0.0.1:11434/v1" : "https://api.example.com/v1"} />
                  <small>OpenAI 兼容端点，支持根地址、/v1 或完整 /chat/completions；本地 HTTP 仅允许回环地址。</small>
                </label>
                <div className="model-discovery-inline"><div><strong>从供应商获取模型目录</strong><small>{modelConfig.availableModels.length ? `已获取 ${modelConfig.availableModels.length} 个模型，可在下方选择或手动输入` : "填写地址和密钥后获取，无需先保存供应商"}</small></div><button type="button" onClick={() => task(discoverModelProvider, "discover-model")}><Activity />获取模型列表</button></div>
                <div className="model-form-grid">
                  <label>API 密钥（API Key）
                    <input aria-label="模型 API 密钥" type="password" autoComplete="new-password" maxLength={4096} value={modelConfig.apiKey || ""} onChange={event => setModelConfig({ ...modelConfig, apiKey: event.target.value, clearApiKey: false })} placeholder={modelConfig.apiKeyConfigured ? "已保存，留空保持不变" : modelConfig.providerType === "ollama" ? "本地模型可留空" : "输入供应商 API Key"} />
                    <small>只用于服务端调用，加密保存，不回显。</small>
                  </label>
                  <label>默认模型
                    <div className="model-combobox">
                      <input aria-label="默认模型名称" required maxLength={190} value={modelConfig.defaultModel} onFocus={() => { setModelListQuery(""); setModelListOpen(true); }} onChange={event => { setModelConfig({ ...modelConfig, defaultModel: event.target.value }); setModelListQuery(event.target.value); setModelListOpen(true); }} onBlur={() => setTimeout(() => setModelListOpen(false), 150)} placeholder={modelConfig.providerType === "ollama" ? "deepseek-r1:14b" : "gpt-4o-mini"} />
                      <button type="button" aria-label="展开模型列表" onClick={() => { setModelListQuery(""); setModelListOpen(!modelListOpen); }}><ChevronDown /></button>
                      {modelListOpen && <div className="model-combobox-menu" role="listbox">
                        {modelConfig.availableModels.filter(model => model.toLowerCase().includes(modelListQuery.toLowerCase())).map(model => <button type="button" role="option" aria-selected={model === modelConfig.defaultModel} key={model} onMouseDown={event => event.preventDefault()} onClick={() => { setModelConfig({ ...modelConfig, defaultModel: model }); setModelListOpen(false); }}>{model}</button>)}
                        {!modelConfig.availableModels.filter(model => model.toLowerCase().includes(modelListQuery.toLowerCase())).length && <span>无匹配模型，可继续手动输入</span>}
                      </div>}
                    </div>
                    <small>点击箭头查看全部模型，输入时用于筛选，也支持自定义模型 ID。</small>
                  </label>
                </div>
                <label>允许模型
                  <ModelMultiSelect models={modelConfig.availableModels} selected={modelConfig.allowedModels} defaultModel={modelConfig.defaultModel} onChange={allowedModels => setModelConfig({ ...modelConfig, allowedModels })} />
                  <small>可下拉多选，也可输入自定义 ID 后回车；不选择时仅使用默认模型。</small>
                </label>
                <div className="model-form-options">
                  <label className="check"><input type="checkbox" checked={modelConfig.enabled} onChange={event => setModelConfig({ ...modelConfig, enabled: event.target.checked })} />启用此供应商</label>
                  <label className="check"><input type="checkbox" disabled={modelConfig.isDefault} checked={modelConfig.isDefault} onChange={event => setModelConfig({ ...modelConfig, isDefault: event.target.checked })} />设为默认供应商</label>
                  <label className="check"><input type="checkbox" disabled={!modelConfig.apiKeyConfigured} checked={!!modelConfig.clearApiKey} onChange={event => setModelConfig({ ...modelConfig, clearApiKey: event.target.checked, apiKey: "" })} />清除已保存密钥</label>
                </div>
                {modelConfig.source === "environment" && <p className="model-form-notice">当前值来自环境变量，保存后会建立独立的供应商配置。</p>}
                <div className="model-editor-actions">
                  <div>{modelConfig.id && !modelConfig.isDefault && <button type="button" className="danger" onClick={() => task(() => deleteModelProvider(modelConfig), "delete-model")}><Trash2 />删除供应商</button>}</div>
                  <div className="actions end"><button type="button" onClick={() => { setModelEditorOpen(false); setMsg(""); }}>取消</button><button className="primary" type="submit" disabled={isPending("save-model")}><Save />{isPending("save-model") ? "保存中…" : modelConfig.id ? "保存修改" : "创建供应商"}</button></div>
                </div>
              </form>
            </Modal>}
            {modelTestProvider && <Modal title={`${modelTestProvider.name} · 连接测试`} close={() => { setModelTestProvider(undefined); setMsg(""); }}>
              <div className="model-test-result">
                {msg && <p role="alert" className="enterprise-error">{msg}</p>}
                {isPending("test-model") ? <div className="model-test-banner"><LoaderCircle className="spin" /><strong>正在验证模型连接</strong><small>正在获取模型目录并验证默认模型，最长约 6 秒</small></div> : <div className={"model-test-banner " + (modelTestProvider.healthStatus === "ready" ? "success" : "failure")}>
                  {modelTestProvider.healthStatus === "ready" ? <Check /> : <TriangleAlert />}
                  <strong>{modelTestProvider.healthStatus === "ready" ? "连接正常" : "连接失败"}</strong>
                  <small>{modelTestProvider.healthStatus === "ready" ? "模型目录已获取，默认模型可用" : errorMessage(modelTestProvider.healthError || "请检查配置后重试")}</small>
                </div>}
                <section><h3>配置模型</h3><div className="model-chip-list">{(modelTestProvider.availableModels.length ? modelTestProvider.availableModels : modelTestProvider.allowedModels.length ? modelTestProvider.allowedModels : [modelTestProvider.defaultModel]).map(model => <span key={model}>{model}</span>)}</div></section>
                <details className="model-test-details"><summary>查看供应商配置（已脱敏）</summary><dl><div><dt>类型</dt><dd>{modelTestProvider.providerType}</dd></div><div><dt>地址</dt><dd>{modelTestProvider.baseUrl}</dd></div><div><dt>凭据</dt><dd>{modelTestProvider.apiKeyConfigured ? "已配置" : "未配置"}</dd></div></dl></details>
                <div className="actions end"><button onClick={() => task(() => testModelProvider(modelTestProvider.id), "test-model")}><Activity />重新测试</button><button className="primary" onClick={() => { setModelTestProvider(undefined); setMsg(""); }}>完成</button></div>
              </div>
            </Modal>}
          </div>
        )}
        <Suspense fallback={<LoadingPanel text="正在加载工作区…" />}>
          {["接入向导", "服务与接口", "知识库", "任务编排", "组织与授权", "基础组件"].includes(tab) && me && <EnterprisePage tab={tab} api={request} me={me} demo={localDemo} navigate={target => void task(() => load(target, true))} />}
          {tab === "动态工具" && me && <InnovationPage tab={tab} api={request} me={me} />}
          {tab === "报表中心" && me && <ReportCenter api={request} me={me} downloadReportExport={downloadReportExport} />}
        </Suspense>
        {tab === "业务办理" && <div className="agent-subtabs" role="tablist" onKeyDown={navigateTabs} aria-label="业务办理工作区"><button role="tab" tabIndex={businessSection === "launch" ? 0 : -1} aria-selected={businessSection === "launch"} className={businessSection === "launch" ? "active" : ""} onClick={() => { setBusinessSection("launch"); open(); }}>发起业务</button><button role="tab" tabIndex={businessSection === "records" ? 0 : -1} aria-selected={businessSection === "records"} className={businessSection === "records" ? "active" : ""} onClick={() => setBusinessSection("records")}>最近任务 <span>{records.length}</span></button></div>}
        {tab === "业务办理" && businessSection === "launch" && (
          <div className="columns">
            <article className="composer">
              <div className="row">
                <h2>
                  <Boxes />
                  选择业务能力
                </h2>
                {cap && (
                  <span className={"badge " + (write ? "amber" : "blue")}>
                    {cap.risk} · {write ? "受控变更" : "只读查询"}
                  </span>
                )}
              </div>
              {!caps.length ? (
                <Empty title="暂无可用能力">
                  请联系管理员确认授权与发布状态
                </Empty>
              ) : (
                <form
                  onSubmit={(e) => {
                    e.preventDefault();
                    void task(run, "run-business");
                  }}
                >
                  <div className={"fields " + (write ? "writeFields" : "")}>
                    <label>
                      已发布能力
                      <select
                        value={code}
                        onChange={(e) =>
                          choose(caps.find((c) => c.code === e.target.value))
                        }
                      >
                        {caps.map((c) => (
                          <option key={c.code} value={c.code}>
                            {c.name} · v{c.version}
                          </option>
                        ))}
                      </select>
                    </label>
                    <label>
                      {cap?.subject === "supplierId"
                        ? "供应商编号"
                        : "客户编号"}
                      <input
                        required
                        maxLength={128}
                        value={target}
                        onChange={(e) => setTarget(e.target.value)}
                        placeholder="输入业务系统中的唯一编号"
                      />
                    </label>
                    {!write && (
                      <label>
                        统计月份
                        <input
                          type="month"
                          value={month}
                          required
                          onChange={(e) => setMonth(e.target.value)}
                        />
                      </label>
                    )}
                  </div>
                  {write ? (
                    <label>
                      拟修改的备注
                      <textarea
                        required
                        maxLength={500}
                        value={note}
                        onChange={(e) => setNote(e.target.value)}
                      />
                    </label>
                  ) : (
                    <>
                      <div className="checks">
                        <span>统计指标</span>
                        {cap?.metrics.map((k) => (
                          <label className="check" key={k}>
                            <input
                              type="checkbox"
                              checked={metrics.includes(k)}
                              onChange={() =>
                                setMetrics(
                                  metrics.includes(k)
                                    ? metrics.filter((x) => x !== k)
                                    : [...metrics, k],
                                )
                              }
                            />
                            {label(k)}
                          </label>
                        ))}
                      </div>
                      {suggest(false)}
                    </>
                  )}
                  <div className="row submit">
                    <small>
                      {localDemo
                        ? (cap?.subject === "supplierId"
                            ? "样例 · V-102"
                            : "样例 · C-102") + (write ? "" : " / 2026-11")
                        : write
                          ? "预检不会写入系统"
                          : "按上海时区统计"}
                    </small>
                    <button
                      className="primary"
                      disabled={isPending("run-business") || !cap || (!write && !metrics.length)}
                    >
                      {write ? "创建变更预检" : "预览查询条件"}
                      <ArrowRight />
                    </button>
                  </div>
                </form>
              )}
            </article>
            <Process
              cap={cap}
              item={item}
              target={target}
              month={month}
              write={write}
            />
          </div>
        )}
        {item && (
          <article className="detail" tabIndex={-1}>
            <div className="row">
              <h2>
                <FileSearch />
                {label(item.kind)} · {item.target} ·{" "}
                {item.input?.month || "业务变更"}
              </h2>
              <Status value={item.state} />
              <button
                className="icon ghost"
                title="关闭详情"
                aria-label="关闭详情"
                onClick={() => open()}
              >
                <X />
              </button>
            </div>
            <div className="detail-identity">
              <small className="mono" title={item.id}>
                编号 {(item.id || "").slice(0, 8)} · {item.owner_name} · v{item.version}
              </small>
              <button
                type="button"
                className="ghost detail-copy"
                aria-label="复制任务编号"
                onClick={() =>
                  void navigator.clipboard
                    .writeText(item.id)
                    .then(() => notify("任务编号已复制"))
                    .catch(() => notify("复制失败，请展开技术详情手动选择编号"))
                }
              >
                复制编号
              </button>
            </div>
            <details className="detail-technical">
              <summary>技术详情</summary>
              <p className="mono">{item.id}</p>
              <p>
                发起人 {item.owner_name} · 版本 v{item.version}
              </p>
            </details>
            {["RUNNING", "QUEUED", "COMMITTING"].includes(item.state) && (
              <div className="pending" role="status">
                <LoaderCircle className="spin" />
                正在处理，结果将自动更新
              </div>
            )}
            {item.input?.metrics && (
              <p>{item.input.metrics.map(label).join(" / ")} · 上海时区</p>
            )}
            {item.result?.metrics && (
              <div className="grid">
                {item.result.metrics.map((m) => (
                  <section key={m.code}>
                    <small>{label(m.code)}</small>
                    <strong>
                      {m.error
                        ? "数据不完整"
                        : m.empty
                          ? "无入账记录"
                          : m.amounts
                            ? Object.entries(m.amounts)
                                .map(([k, v]) => v + " " + k)
                                .join(" / ")
                            : m.value + " 笔"}
                    </strong>
                    <small>{m.error || m.source + " · " + m.dateField}</small>
                  </section>
                ))}
              </div>
            )}
            {item.result?.asOf && (
              <p>数据截止 {item.result.asOf} · 各指标独立统计</p>
            )}
            {item.result?.error && (
              <p role="alert">{label(item.result.error)}</p>
            )}
            {op && item.capability === "crm.customer_note_update" && (
              <>
                <div className="grid">
                  <section>
                    当前备注 · 版本 {item.result.before?.version}
                    <strong>{item.result.before?.note || "空"}</strong>
                  </section>
                  <section>
                    拟修改为<strong>{item.result.after?.note}</strong>
                  </section>
                </div>
                <p>
                  审批有效期至 {fmt(item.expires)} ·{" "}
                  {item.result?.risk === "R3"
                    ? "R3 沙箱双人审批"
                    : "R2 独立审批"}
                </p>
              </>
            )}
            {op && item.capability !== "crm.customer_note_update" && (
              <>
                <div className="grid">
                  <section>
                    写接口
                    <strong>
                      {item.result?.interfaceName || item.capability}
                    </strong>
                  </section>
                  <section>
                    业务对象<strong>{item.target}</strong>
                  </section>
                </div>
                <p>
                  {item.result?.method || "POST"} {item.result?.path || ""} ·
                  提交前请核对以下输入，审批通过后不可修改
                </p>
                <pre>
                  {JSON.stringify(item.result?.input ?? item.input, null, 2)}
                </pre>
                <p>
                  审批有效期至 {fmt(item.expires)} ·{" "}
                  {item.result?.risk === "R3"
                    ? "R3 沙箱双人审批"
                    : "R2 独立审批"}
                </p>
              </>
            )}
            {op && item.result.reason && <p>审批意见　{item.result.reason}</p>}
            {["UNKNOWN", "MANUAL_REQUIRED"].includes(item.state) && (
              <p role="alert">
                结果未确认，请勿重复提交。流水号 {item.command || "人工办理单"}
              </p>
            )}
            {manual &&
              ((state === "PENDING_APPROVAL" && !mine && right("approve")) ||
                (state === "MANUAL_REQUIRED" && right("resolve"))) && (
                <label>
                  审批意见或 ERP 核对凭据
                  <input
                    value={reason}
                    onChange={(e) => setReason(e.target.value)}
                  />
                </label>
              )}
            {manual && state === "MANUAL_REQUIRED" && right("resolve") && (
              <div>
                {item.result.assignee ? (
                  <p>处理人 {item.result.assignee}</p>
                ) : (
                  <button onClick={() => task(() => act("claim"), "act-claim")}>
                    认领处理
                  </button>
                )}
                {item.result.proposal && (
                  <p>
                    {item.result.proposal.by} 提议{" "}
                    {label(item.result.proposal.outcome)}
                    ，请独立核实并输入相同的凭据编号 {item.result.proposal.ref}
                  </p>
                )}
              </div>
            )}
            <div className="actions detailActions">
              {state === "READY" && (
                <button
                  className="primary"
                  onClick={() =>
                    task(async () => {
                      open(await request<Item>("runs", { planId: item.id }));
                      setBusinessSection("records");
                      await refresh();
                    }, "confirm-query")
                  }
                >
                  确认查询
                </button>
              )}
              {item.result?.operationId && (
                <button
                  className="primary"
                  onClick={() =>
                    task(async () =>
                      open(
                        await request<Item>(
                          "operations/" + item.result.operationId,
                        ),
                      ),
                    )
                  }
                >
                  查看变更差异
                </button>
              )}
              {state === "PREVIEWED" && mine && (
                <button
                  className="primary"
                  onClick={() => task(() => act("submit", bound), "act-submit")}
                >
                  确认送审
                </button>
              )}
              {state === "PENDING_APPROVAL" &&
                !mine &&
                right("approve") &&
                ["APPROVE", "REJECT"].map((d) => (
                  <button
                    key={d}
                    className={d === "APPROVE" ? "primary" : "danger"}
                    disabled={!reason.trim()}
                    onClick={() =>
                      task(
                        () => act("decisions", { ...bound, decision: d, reason }),
                        "act-decisions",
                      )
                    }
                  >
                    {d === "APPROVE" ? "批准此版本" : "驳回"}
                  </button>
                ))}
              {mine && state === "APPROVED" && (
                <button
                  disabled={!me.writes}
                  className="primary"
                  onClick={() => task(() => act("commit", bound), "act-commit")}
                >
                  提交变更
                </button>
              )}
              {mine &&
                [
                  "PREVIEWED",
                  "PENDING_APPROVAL",
                  "APPROVED",
                  "QUEUED",
                  "RUNNING",
                ].includes(item.state) && (
                  <button onClick={() => task(() => act("cancel"), "act-cancel")}>
                    取消申请
                  </button>
                )}
              {mine && state === "SUCCEEDED" && item.result.version && (
                <button onClick={() => task(() => act("compensations"), "act-compensations")}>
                  申请恢复旧值
                </button>
              )}
              {op &&
                ["MANUAL_REQUIRED", "UNKNOWN"].includes(item.state) &&
                right("resolve") && (
                  <button onClick={() => task(() => act("reconcile"), "act-reconcile")}>
                    只读查证
                  </button>
                )}
              {manual && state === "MANUAL_REQUIRED" && right("resolve") && (
                <>
                  {item.result.proposal ? (
                    <button
                      disabled={reason !== item.result.proposal.ref}
                      onClick={() =>
                        task(() => act("reviews", { externalRef: reason }), "act-reviews")
                      }
                    >
                      独立复核结案
                    </button>
                  ) : (
                    ["SUCCEEDED", "NOT_EXECUTED"].map((x) => (
                      <button
                        key={x}
                        disabled={!reason}
                        onClick={() =>
                          task(
                            () =>
                              act("proposals", {
                                outcome: x,
                                externalRef: reason,
                              }),
                            "act-proposals",
                          )
                        }
                      >
                        提议 · {label(x)}
                      </button>
                    ))
                  )}
                </>
              )}
              <button
                onClick={() =>
                  task(async () =>
                    setEvidence(pretty(await request("evidence/" + item.id))),
                  )
                }
              >
                <Eye />
                查看证据
              </button>
            </div>
            {evidence && (
              <>
                <a
                  href={
                    "data:application/json;charset=utf-8," +
                    encodeURIComponent(evidence)
                  }
                  download={item.id + ".json"}
                >
                  <Download />
                  导出证据
                </a>
                <pre tabIndex={0}>{evidence}</pre>
              </>
            )}
          </article>
        )}
        {(tab === "审批与异常" || (tab === "业务办理" && businessSection === "records")) && (
          <HistoryList
            key={tab}
            records={records}
            caps={caps}
            approval={tab === "审批与异常"}
            active={item?.id}
            open={open}
            error={historyError}
            onRetry={() => void task(() => load(tab))}
            search={historySearch}
            filter={historyFilter}
            page={historyPage}
            onSearch={(value) => { setHistorySearch(value); setHistoryPage(0); }}
            onFilter={(value) => { setHistoryFilter(value); setHistoryPage(0); }}
            onPage={setHistoryPage}
          />
        )}
        {tab === "能力契约" && (
          <div className="columns catalog">
            <article>
              <div className="row">
                <h2>
                  <Boxes />
                  定义与发布
                </h2>
                <small>{filteredDefs.length} / {defs.length} 个版本</small>
              </div>
              <div className="definition-filters">
                <label>搜索定义<input value={definitionFilter} onChange={event => { setDefinitionFilter(event.target.value); setDefinitionPage(1); }} placeholder="输入名称或能力编码" /></label>
                <label>发布状态<select aria-label="发布状态" value={definitionStatus} onChange={event => { setDefinitionStatus(event.target.value); setDefinitionPage(1); }}><option value="">全部状态</option>{["DRAFT", "VALIDATED", "REVIEWED", "CANARY", "PUBLISHED", "SUSPENDED", "RETIRED"].map(status => <option key={status} value={status}>{label(status)}</option>)}</select></label>
              </div>
              {defsError && defs.length > 0 && <PanelWarning message="能力定义刷新失败，当前显示上次加载结果" detail={defsError.detail} onRetry={() => void task(() => load("能力契约"))} />}
              {defsLoading && !defs.length && <LoadingPanel text="正在加载能力定义…" />}
              {defsError && !defs.length && <PanelError title="能力定义加载失败" message={defsError.message} detail={defsError.detail} onRetry={() => void task(() => load("能力契约"))} />}
              {!defsLoading && !defsError && !filteredDefs.length && (
                <Empty
                  title={defs.length ? "没有匹配的定义" : "暂无业务定义"}
                  actions={defs.length ? <button type="button" onClick={() => { setDefinitionFilter(""); setDefinitionStatus(""); setDefinitionPage(1); }}>清除筛选</button> : undefined}
                >
                  {defs.length ? "调整搜索内容或发布状态后重试，或清除当前筛选条件。" : "使用编辑器创建第一份草稿"}
                </Empty>
              )}
              {filteredDefs.length > 0 && <div className="definition-list" aria-label="能力定义列表">
                {visibleDefs.map((d) => (
                <section
                  key={d.code + d.version}
                  className={
                    "definition " + (newCode === d.code ? "chosen" : "")
                  }
                >
                  <div className="row">
                    <strong>{String(d.spec.name || d.code)}</strong>
                    <Status value={d.status} />
                  </div>
                  <small className="mono">
                    版本 {d.version} · <span title={d.code}>能力编码</span>
                  </small>
                  {d.status === "CANARY" && (
                    <small>灰度部门 · {d.canary?.departments?.join("、") || "未配置"}</small>
                  )}
                  <div className="row">
                    <small>创建人 · {actorLabel(d.author)}</small>
                    <div className="actions">
                      <button
                        onClick={() => {
                          setSpec(pretty(d.spec));
                          setNewCode(d.code);
                          document
                            .querySelector<HTMLElement>("#editor")
                            ?.focus();
                        }}
                      >
                        查看定义
                      </button>
                      {Object.entries({
                        DRAFT: "validate",
                        VALIDATED: "review",
                        REVIEWED: "publish",
                        PUBLISHED: "suspend",
                      }).map(
                        ([k, v]) =>
                          k === d.status &&
                          d.spec.type === "query" && (
                            <button
                              key={k}
                              className={v === "suspend" ? "danger" : "primary"}
                              onClick={() =>
                                task(async () => {
                                  if (
                                    await ask(
                                      label(v) + "能力",
                                      String(d.spec.name || d.code) +
                                        " · 版本 " +
                                        d.version +
                                        (v === "suspend"
                                          ? "。停用后，用户将无法发起新查询。"
                                          : "。请检查定义版本及指标映射。"),
                                      v === "suspend",
                                    )
                                  ) {
                                    await request("definitions", {
                                      code: d.code,
                                      version: d.version,
                                      action: v,
                                    });
                                    await load(tab);
                                    notify("能力已" + label(v));
                                  }
                                })
                              }
                            >
                              {label(v)}
                            </button>
                          ),
                      )}
                      {d.status === "REVIEWED" && d.spec.type === "query" && (
                        <button
                          key={"canary-start-" + d.version}
                          onClick={() => {
                            setCanaryTarget(d.code + "@" + d.version);
                            setCanaryDepartments(me.department);
                          }}
                        >
                          {label("canary")}
                        </button>
                      )}
                      {d.status === "CANARY" && d.spec.type === "query" && (
                        <>
                          <button
                            key={"promote-" + d.version}
                            className="primary"
                            onClick={() =>
                              task(async () => {
                                if (
                                  await ask(
                                    label("promote"),
                                    String(d.spec.name || d.code) +
                                      " · 版本 " +
                                      d.version +
                                      "。转正后当前发布版本将退役，所有部门切换到该版本。",
                                  )
                                ) {
                                  await request("definitions", {
                                    code: d.code,
                                    version: d.version,
                                    action: "promote",
                                  });
                                  await load(tab);
                                  notify("灰度版本已转正发布");
                                }
                              })
                            }
                          >
                            {label("promote")}
                          </button>
                          <button
                            key={"cancel-canary-" + d.version}
                            className="danger"
                            onClick={() =>
                              task(async () => {
                                if (
                                  await ask(
                                    "取消灰度",
                                    String(d.spec.name || d.code) +
                                      " · 版本 " +
                                      d.version +
                                      "。取消后该灰度版本退役，已列出的部门恢复使用当前发布版本。",
                                    true,
                                  )
                                ) {
                                  await request("definitions", {
                                    code: d.code,
                                    version: d.version,
                                    action: "cancel",
                                  });
                                  await load(tab);
                                  notify("已取消灰度发布");
                                }
                              })
                            }
                          >
                            取消灰度
                          </button>
                        </>
                      )}
                      {d.status === "RETIRED" && d.spec.type === "query" && (
                        <button
                          key={"rollback-" + d.version}
                          onClick={() =>
                            task(async () => {
                              if (
                                await ask(
                                  label("rollback") + "到此版本",
                                  String(d.spec.name || d.code) +
                                    " · 版本 " +
                                    d.version +
                                    "。当前活动版本将退役，回滚后新请求按该版本执行。",
                                  true,
                                )
                              ) {
                                await request("definitions", {
                                  code: d.code,
                                  version: d.version,
                                  action: "rollback",
                                });
                                await load(tab);
                                notify("已回滚到版本 " + d.version);
                              }
                            })
                          }
                        >
                          {label("rollback")}
                        </button>
                      )}
                    </div>
                  </div>
                  {canaryTarget === d.code + "@" + d.version && (
                    <form
                      className="row"
                      onSubmit={(event) => {
                        event.preventDefault();
                        void task(async () => {
                          const departments = canaryDepartments
                            .split(/[,，\s]+/)
                            .map((item) => item.trim())
                            .filter(Boolean);
                          if (!departments.length) return;
                          if (
                            await ask(
                              label("canary"),
                              String(d.spec.name || d.code) +
                                " · 版本 " +
                                d.version +
                                "。仅以下部门使用该版本：" +
                                departments.join("、") +
                                "；其他部门继续使用当前发布版本。",
                            )
                          ) {
                            await request("definitions", {
                              code: d.code,
                              version: d.version,
                              action: "canary",
                              departments,
                            });
                            setCanaryTarget("");
                            await load(tab);
                            notify("已开始灰度发布");
                          }
                        });
                      }}
                    >
                      <label>
                        灰度部门
                        <input
                          aria-label="灰度部门"
                          value={canaryDepartments}
                          onChange={(event) => setCanaryDepartments(event.target.value)}
                          placeholder="多个部门用逗号分隔，例如 sales-east,finance-only"
                        />
                      </label>
                      <div className="actions">
                        <button type="submit" className="primary" disabled={!canaryDepartments.trim()}>
                          确认灰度
                        </button>
                        <button type="button" onClick={() => setCanaryTarget("")}>
                          取消
                        </button>
                      </div>
                    </form>
                  )}
                </section>
                ))}
              </div>}
              {!defsLoading && filteredDefs.length > 0 && <div className="run-pagination definition-pagination" aria-label="能力定义分页"><button disabled={currentDefinitionPage <= 1} onClick={() => setDefinitionPage(currentDefinitionPage - 1)}><ChevronLeft />上一页</button><span>每页 {DEFINITION_PAGE_SIZE} 条 · 第 {currentDefinitionPage} / {definitionPageCount} 页 · 共 {filteredDefs.length} 个版本</span><button disabled={currentDefinitionPage >= definitionPageCount} onClick={() => setDefinitionPage(currentDefinitionPage + 1)}>下一页<ChevronRight /></button></div>}
            </article>
            <article>
              <h2>
                <FileCode2 />
                定义编辑器
              </h2>
              <form
                className="vert"
                onSubmit={(e) => {
                  e.preventDefault();
                  void task(async () => {
                    let parsed;
                    try {
                      parsed = JSON.parse(spec);
                    } catch {
                      throw Error("定义格式有误，请检查 JSON 引号、逗号及括号");
                    }
                    await request("definitions", {
                      code: newCode,
                      action: "draft",
                      spec: parsed,
                    });
                    await load(tab);
                    notify("新草稿已保存");
                  });
                }}
              >
                <label>
                  查询能力编码
                  <input
                    id="editor"
                    required
                    placeholder="例如 sales.customer_month"
                    value={newCode}
                    onChange={(e) => setNewCode(e.target.value)}
                  />
                </label>
                <label>
                  JSON 定义
                  <textarea
                    spellCheck={false}
                    required
                    className="mono"
                    rows={12}
                    placeholder="选择已有定义查看，或输入新的 JSON 定义"
                    value={spec}
                    onChange={(e) => setSpec(e.target.value)}
                  />
                </label>
                {suggest(true)}
                <div className="row">
                  <small>保存为新版本，审核后发布</small>
                  <button
                    className="primary"
                    disabled={!spec.trim() || !newCode.trim()}
                  >
                    <Send />
                    保存新草稿
                  </button>
                </div>
              </form>
            </article>
          </div>
        )}
        {tab === "授权诊断" && (
          <div className="columns policy">
            <article>
              <h2>
                <ShieldCheck />
                身份权限求值
              </h2>
              <form
                className="vert"
                onSubmit={(e) => {
                  e.preventDefault();
                  void task(async () => {
                    setReport("");
                    setReport(
                      pretty(
                        await request("policy/evaluate", { scope, binding }),
                      ),
                    );
                  });
                }}
              >
                {right("audit") && (
                  <label>
                    本部门委派
                    <select
                      value={binding}
                      onChange={(e) => {
                        setBinding(e.target.value);
                        setReport("");
                      }}
                    >
                      <option value="">当前身份 · {actorLabel(me.name)}（{me.name}）</option>
                      {bindings.map((v) => (
                        <option
                          key={v.id}
                          value={v.id}
                          disabled={
                            !v.active || Date.parse(v.valid_until) <= Date.now()
                          }
                        >
                          {actorLabel(v.subject)}（{v.subject}） · {v.client === "console" ? "企业工作台" : v.client} · {v.agent || "默认代理"} ·{" "}
                          {fmt(v.valid_until)}
                        </option>
                      ))}
                    </select>
                  </label>
                )}
                <label>
                  权限能力
                  <input
                    list="capcodes"
                    required
                    placeholder="选择业务能力或输入权限编码"
                    value={scope}
                    onChange={(e) => {
                      setScope(e.target.value);
                      setReport("");
                    }}
                  />
                </label>
                <datalist id="capcodes">
                  {caps.map((c) => (
                    <option key={c.code} value={c.code}>
                      {c.name}
                    </option>
                  ))}
                </datalist>
                <div className="actions">
                  {caps.map((c) => (
                    <button
                      type="button"
                      key={c.code}
                      className="chip"
                      aria-pressed={scope === c.code}
                      onClick={() => {
                        setScope(c.code);
                        setReport("");
                      }}
                    >
                      {c.name}
                    </button>
                  ))}
                </div>
                <button className="primary" disabled={!scope.trim()}>
                  <ShieldCheck />
                  检查权限交集
                </button>
              </form>
            </article>
            <article>
              <h2>
                <LockKeyhole />
                求值结果
              </h2>
              {report ? (
                <Evaluation value={report} />
              ) : (
                <Empty title="等待权限检查">
                  选择身份与能力，查看各层授权结果
                </Empty>
              )}
            </article>
          </div>
        )}
        {tab === "运行监控" && (
          <>
            <article className="card monitor-toolbar" aria-label="运行监控刷新设置">
              <div className="row">
                <div>
                  <h2><Activity />运行监控刷新</h2>
                  <p>自动刷新仅重新读取运行指标，不重复记录查看类审计事件；页面隐藏时暂停，恢复可见后立即刷新一次。</p>
                </div>
                <div className="monitor-refresh">
                  <label>
                    自动刷新间隔
                    <select
                      aria-label="自动刷新间隔"
                      value={monitorAutoRefresh}
                      onChange={event => {
                        const value = Number(event.target.value);
                        const next = [0, 5, 15, 30, 60].includes(value) ? value : 0;
                        setMonitorAutoRefresh(next);
                        sessionStorage.setItem("moonbridge.native.monitorRefresh", String(next));
                      }}
                    >
                      <option value={0}>关闭</option>
                      <option value={5}>每 5 秒</option>
                      <option value={15}>每 15 秒</option>
                      <option value={30}>每 30 秒</option>
                      <option value={60}>每 60 秒</option>
                    </select>
                  </label>
                  <button type="button" className="ghost" disabled={busy} onClick={() => void task(() => load("运行监控"))}>完整刷新</button>
                  <small className="monitor-updated">{metricsUpdatedAt ? `最近刷新 ${fmt(metricsUpdatedAt)}` : "尚未刷新"}</small>
                </div>
              </div>
            </article>
            {reportError && report && <PanelWarning message="运行指标刷新失败，当前显示上次加载结果" detail={reportError.detail} onRetry={() => void task(() => load("运行监控"))} />}
            {reportError && !report && <PanelError title="运行指标加载失败" message={reportError.message} detail={reportError.detail} onRetry={() => void task(() => load("运行监控"))} />}
            {report && <Monitor value={report} />}
           <article className="card outbox-panel" aria-label="发件箱运维">
             <div className="row">
               <div>
                 <h2><Send />发件箱运维</h2>
                 <p>查看事务型事件发件箱。仅在修复下游后重放死信；查看与重放都会写入审计事件。</p>
               </div>
               <button type="button" className="ghost" disabled={outboxLoading} onClick={() => void task(() => refreshOutbox(), "outbox-refresh")}>{outboxLoading ? "加载中…" : "刷新发件箱"}</button>
             </div>
             {outboxSummary && (
               <div className="outbox-summary" aria-label="发件箱摘要">
                 <span className="badge red">死信 {outboxSummary.dead}</span>
                 <span className="badge blue">待投递 {outboxSummary.pending}</span>
                 <span className="badge green">已投递 {outboxSummary.delivered}</span>
               </div>
             )}
             <div className="outbox-filters" role="group" aria-label="发件箱状态筛选">
               {(["dead", "pending", "delivered"] as const).map(status => (
                 <button key={status} type="button" className={outboxStatus === status ? "primary" : "ghost"} aria-pressed={outboxStatus === status} disabled={outboxLoading} onClick={() => void task(() => selectOutboxStatus(status), `outbox-filter-${status}`)}>
                   {status === "dead" ? "死信" : status === "pending" ? "待投递" : "已投递"}
                 </button>
               ))}
             </div>
             {outboxError && outboxItems.length > 0 && <PanelWarning message="发件箱列表刷新失败，当前显示上次加载结果" detail={outboxError.detail} onRetry={() => void task(() => refreshOutbox(), "outbox-refresh")} />}
             {outboxError && !outboxItems.length && <PanelError title="发件箱列表加载失败" message={outboxError.message} detail={outboxError.detail} onRetry={() => void task(() => refreshOutbox(), "outbox-refresh")} />}
             {outboxLoading && !outboxItems.length && <LoadingPanel text="正在加载发件箱…" />}
             {!outboxLoading && !outboxError && !outboxItems.length && (
               <Empty title={outboxStatus === "dead" ? "暂无死信" : outboxStatus === "pending" ? "暂无待投递事件" : "暂无已投递事件"}>
                 {outboxStatus === "dead" ? "所有事件均已投递或仍在重试预算内。" : "可切换状态查看其他投递记录。"}
               </Empty>
             )}
             {outboxItems.length > 0 && (
               <ol className="audit-list outbox-list">
                 {outboxItems.map(item => (
                   <li key={item.eventId} className="audit-item outbox-item">
                     <div className="audit-item-head">
                       <code>{item.action}</code>
                       <span>{fmt(item.at)}</span>
                     </div>
                     <small>事件 {item.eventId} · 账号 {item.actor || "—"} · 关联 {item.ref || "—"} · 尝试 {item.attempts} 次</small>
                     <div className="outbox-item-foot">
                       <span className={"badge " + (item.dead && !item.delivered ? "red" : item.delivered ? "green" : "blue")}>
                         {item.dead && !item.delivered ? "死信" : item.delivered ? "已投递" : "待投递"}
                       </span>
                       <small>
                         {item.delivered ? `投递于 ${fmt(item.delivered)}` : `计划于 ${fmt(item.due)}${item.lease ? ` · 租约至 ${fmt(item.lease)}` : ""}`}
                       </small>
                       {outboxStatus === "dead" && !item.delivered && item.dead && (
                         <button type="button" className="primary" disabled={isPending(`outbox-retry-${item.eventId}`)} onClick={() => void task(() => retryOutbox(item), `outbox-retry-${item.eventId}`)}>
                           {isPending(`outbox-retry-${item.eventId}`) ? "重放中…" : "重放死信"}
                         </button>
                       )}
                     </div>
                   </li>
                 ))}
               </ol>
             )}
             {outboxNextCursor && (
               <div className="audit-more">
                 <button type="button" className="ghost" disabled={outboxLoading} onClick={() => void task(() => moreOutbox(), "outbox-more")}>{outboxLoading ? "加载中…" : "加载更多"}</button>
               </div>
             )}
           </article>
           <article className="card monitor-deliveries-detail" aria-label="告警投递明细">
             <div className="row">
               <div>
                 <h2><Send />告警投递明细</h2>
                 <p>查看各告警活动时段的投递状态、尝试次数与最近错误。已解除的告警仅保留记录；重新通知会生成新的通知编号并重置重试次数。</p>
               </div>
               <button type="button" className="ghost" disabled={alertDeliveryLoading} onClick={() => void task(() => refreshAlertDeliveries(), "alert-delivery-refresh")}>{alertDeliveryLoading ? "加载中…" : "刷新告警投递"}</button>
             </div>
             {alertDeliveryHistory && (
                <section className="alert-history" aria-label="近 24 小时告警投递趋势">
                  <div className="alert-history-head">
                    <div>
                      <h3>近 {alertDeliveryHistory.windowHours} 小时投递趋势</h3>
                      <small>按 UTC 整点小时分桶，历史保留 {alertDeliveryHistory.retentionDays} 天；可按告警码、事件或 UTC 日期区间（含首尾日期）筛选；筛选条件与已加载页数会写入地址栏以便刷新或分享后恢复，可继续加载更早事件并导出当前已加载事件的 CSV，也可从服务端分批续导当前筛选下的全部事件；仅记录投递元数据，不含 Webhook 地址与令牌。</small>
                    </div>
                    <small className="alert-history-totals">
                      已通知 {alertDeliveryHistory.totals.notified} · 失败 {alertDeliveryHistory.totals.failed} · 耗尽 {alertDeliveryHistory.totals.exhausted} · 解除 {alertDeliveryHistory.totals.resolved} · 重新通知 {alertDeliveryHistory.totals.requeued}
                    </small>
                  </div>
                  <div className="alert-history-filters">
                  <label>告警码
                    <select
                      aria-label="按告警码筛选"
                      value={alertDeliveryCodeFilter}
                      disabled={alertDeliveryLoading}
                      onChange={event => {
                        const value = event.target.value;
                        void task(() => selectAlertDeliveryFilter(value, alertDeliveryEventFilter, alertDeliveryFromFilter, alertDeliveryToFilter), "alert-delivery-filter");
                      }}
                    >
                      <option value="">全部告警码</option>
                      {Array.from(new Set([
                        ...alertDeliveryItems.map(item => item.code),
                        ...(alertDeliveryCodeFilter ? [alertDeliveryCodeFilter] : []),
                      ])).sort().map(code => (
                        <option key={code} value={code}>{alertLabel(code)}（{code}）</option>
                      ))}
                    </select>
                  </label>
                  <label>事件
                    <select
                      aria-label="按投递事件筛选"
                      value={alertDeliveryEventFilter}
                      disabled={alertDeliveryLoading}
                      onChange={event => {
                        const value = event.target.value;
                        void task(() => selectAlertDeliveryFilter(alertDeliveryCodeFilter, value, alertDeliveryFromFilter, alertDeliveryToFilter), "alert-delivery-filter");
                      }}
                    >
                      <option value="">全部事件</option>
                      {alertHistoryEvents.map(event => (
                        <option key={event} value={event}>{alertHistoryEventLabel(event)}</option>
                      ))}
                    </select>
                  </label>
                  <label>起始日期（UTC）
                    <input
                      type="date"
                      value={alertDeliveryFromFilter}
                      disabled={alertDeliveryLoading}
                      onChange={event => {
                        const value = event.target.value;
                        void task(() => selectAlertDeliveryFilter(alertDeliveryCodeFilter, alertDeliveryEventFilter, value, alertDeliveryToFilter), "alert-delivery-filter");
                      }}
                    />
                  </label>
                  <label>结束日期（UTC）
                    <input
                      type="date"
                      value={alertDeliveryToFilter}
                      disabled={alertDeliveryLoading}
                      onChange={event => {
                        const value = event.target.value;
                        void task(() => selectAlertDeliveryFilter(alertDeliveryCodeFilter, alertDeliveryEventFilter, alertDeliveryFromFilter, value), "alert-delivery-filter");
                      }}
                    />
                  </label>
                  {(alertDeliveryCodeFilter || alertDeliveryEventFilter || alertDeliveryFromFilter || alertDeliveryToFilter) && (
                    <button
                      type="button"
                      className="ghost"
                      disabled={alertDeliveryLoading}
                      onClick={() => {
                        void task(() => selectAlertDeliveryFilter("", "", "", ""), "alert-delivery-filter");
                      }}
                    >
                      清除筛选
                    </button>
                  )}
                  <button
                    type="button"
                    className="ghost alert-history-export"
                    disabled={alertDeliveryLoading || alertDeliveryHistory.recent.length === 0}
                    title={alertDeliveryHistory.recent.length ? "导出当前已加载的筛选事件（CSV）" : "当前筛选下没有可导出的投递事件"}
                    onClick={exportAlertHistoryCsv}
                  >
                    <Download />导出 CSV
                  </button>
                  <button
                    type="button"
                    className="ghost alert-history-export-all"
                    disabled={alertDeliveryLoading || isPending("alert-history-export") || (alertDeliveryHistory.recent.length === 0 && !alertDeliveryNextCursor)}
                    title={alertDeliveryHistory.recent.length || alertDeliveryNextCursor ? "从服务端导出当前筛选下的全部投递事件（CSV，自动分批续导）" : "当前筛选下没有可导出的投递事件"}
                    onClick={() => void task(() => exportAlertHistoryAllCsv(), "alert-history-export")}
                  >
                    <Download />{isPending("alert-history-export") ? "导出中…" : "导出全部 CSV"}
                  </button>
                  {isPending("alert-history-export") && alertExportProgress && (
                    <span className="bulk-export-status" role="status">
                      {alertExportProgress.batchCount === 0
                        ? "正在准备导出…"
                        : `已导出 ${alertExportProgress.rowCount} 条 · 第 ${alertExportProgress.batchCount} 批${alertExportProgress.hasMore ? "，继续续导…" : ""}`}
                    </span>
                  )}
                  {isPending("alert-history-export") && (
                    <button type="button" className="ghost bulk-export-cancel" onClick={() => alertExportAbort.current?.abort()}>取消导出</button>
                  )}
                </div>
                {alertExportFailure && !isPending("alert-history-export") && (
                  <div className="bulk-export-error" role="alert">
                    <span>导出失败：{alertExportFailure.message}{alertExportFailure.detail ? `（${alertExportFailure.detail}）` : ""}</span>
                    <button type="button" className="ghost" onClick={() => void task(() => exportAlertHistoryAllCsv(), "alert-history-export")}>重试导出</button>
                  </div>
                )}
                <div className="alert-history-bars" role="list" aria-label="近 24 小时活跃小时">
                    {alertDeliveryHistory.buckets
                      .filter(bucket => bucket.notified + bucket.failed + bucket.exhausted + bucket.resolved + bucket.requeued > 0)
                      .map(bucket => (
                        <div key={bucket.hour} role="listitem" className="alert-history-bar">
                          <span>{alertHistoryHourLabel(bucket.hour)}</span>
                          <small>通知 {bucket.notified} · 失败 {bucket.failed} · 耗尽 {bucket.exhausted} · 解除 {bucket.resolved} · 重新通知 {bucket.requeued}</small>
                        </div>
                      ))}
                  </div>
                  {alertDeliveryHistory.buckets.every(bucket => bucket.notified + bucket.failed + bucket.exhausted + bucket.resolved + bucket.requeued === 0) && (
                    <small className="alert-history-empty">近 {alertDeliveryHistory.windowHours} 小时暂无投递事件。</small>
                  )}
                  {alertDeliveryHistory.recent.length === 0 && (alertDeliveryCodeFilter || alertDeliveryEventFilter || alertDeliveryFromFilter || alertDeliveryToFilter) && (
                    <small className="alert-history-empty">当前筛选条件下没有匹配的投递事件。</small>
                  )}
                  {alertDeliveryHistory.recent.length > 0 && (
                    <small className="alert-history-loaded">已加载 {alertDeliveryHistory.recent.length} 条事件{alertDeliveryNextCursor ? "，可继续加载更早记录" : "。"}</small>
                  )}
                  {alertDeliveryHistory.recent.length > 0 && (
                    <ol className="audit-list alert-history-recent" aria-label="最近投递事件">
                      {alertDeliveryHistory.recent.map(item => (
                        <li key={alertHistoryEventKey(item)} className="audit-item alert-history-event">
                          <div className="audit-item-head">
                            <strong>{alertLabel(item.code)}</strong>
                            <span className={"badge " + (item.event === "notified" ? "green" : item.event === "failed" || item.event === "exhausted" ? "red" : item.event === "requeued" ? "blue" : "grey")}>
                              {alertHistoryEventLabel(item.event)}
                            </span>
                          </div>
                          <small>告警码 {item.code} · 第 {item.attempt} 次尝试{item.error ? ` · 错误 ${alertDeliveryErrorLabel(item.error)}（${item.error}）` : ""}</small>
                          <small>{fmt(item.at)}</small>
                        </li>
                      ))}
                    </ol>
                  )}
                  {alertDeliveryNextCursor && (
                    <div className="audit-more">
                      <button type="button" className="ghost" disabled={alertDeliveryLoading} onClick={() => void task(() => moreAlertHistory(), "alert-history-more")}>
                        {alertDeliveryLoading ? "加载中…" : "加载更多历史事件"}
                      </button>
                    </div>
                  )}
                </section>
              )}
              {alertDeliveryError && alertDeliveryItems.length > 0 && <PanelWarning message="告警投递明细刷新失败，当前显示上次加载结果" detail={alertDeliveryError.detail} onRetry={() => void task(() => refreshAlertDeliveries(), "alert-delivery-refresh")} />}
             {alertDeliveryError && !alertDeliveryItems.length && <PanelError title="告警投递明细加载失败" message={alertDeliveryError.message} detail={alertDeliveryError.detail} onRetry={() => void task(() => refreshAlertDeliveries(), "alert-delivery-refresh")} />}
             {alertDeliveryLoading && !alertDeliveryItems.length && <LoadingPanel text="正在加载告警投递明细…" />}
             {!alertDeliveryLoading && !alertDeliveryError && !alertDeliveryItems.length && (
               <Empty title="暂无告警投递记录">配置告警 Webhook 且触发告警后，这里会显示每个活动时段的投递结果。</Empty>
             )}
             {alertDeliveryItems.length > 0 && (
               <ol className="audit-list alert-delivery-list">
                 {alertDeliveryItems.map(item => (
                   <li key={item.code} className="audit-item alert-delivery-item">
                     <div className="audit-item-head">
                       <strong>{alertLabel(item.code)}</strong>
                       <span className={"badge " + (item.state === "exhausted" ? "red" : item.state === "delivered" ? "green" : item.state === "pending" ? "blue" : "grey")}>{alertDeliveryStateLabel(item.state)}</span>
                     </div>
                     <small>告警码 {item.code} · 严重级别 {item.severity === "critical" ? "严重" : "警告"} · 尝试 {item.attempts}/{alertDeliveryAttemptLimit} 次</small>
                     <small>活动时段 {fmt(item.firstSeen)} 至 {item.state === "resolved" ? fmt(item.lastSeen) : "进行中"} · 最后评估 {fmt(item.lastSeen)}</small>
                     <small>最后尝试 {item.lastAttemptAt ? fmt(item.lastAttemptAt) : "尚未尝试"}{item.notifiedAt ? ` · 通知于 ${fmt(item.notifiedAt)}` : item.state === "pending" ? ` · 计划于 ${fmt(item.due)}` : ""} · 通知编号 {item.notificationId}</small>
                     {item.lastError && <small>最近错误：{alertDeliveryErrorLabel(item.lastError)}（{item.lastError}）</small>}
                     {item.active && (
                       <div className="alert-delivery-foot">
                         <button type="button" className="primary" disabled={item.inFlight || isPending(`alert-delivery-retry-${item.code}`)} onClick={() => void task(() => retryAlertDelivery(item), `alert-delivery-retry-${item.code}`)}>
                           {isPending(`alert-delivery-retry-${item.code}`) ? "重新通知中…" : item.inFlight ? "投递中…" : "重新通知"}
                         </button>
                       </div>
                     )}
                   </li>
                 ))}
               </ol>
             )}
           </article>
            <article className="row controls">
              <div>
                <h2>
                  <LockKeyhole />
                  写入控制
                </h2>
                <p>切换开关会使旧预检失效，审批和版本校验仍会生效。</p>
              </div>
              <button
                className={"write-toggle " + (me.writes ? "danger" : "primary")}
                onClick={() =>
                  task(async () => {
                    const action = me.writes ? "暂停写入" : "开放写入";
                    if (
                      await ask(
                        action,
                        "切换后，已有预检将失效。请通知相关人员重新预检，再提交变更。",
                        true,
                      )
                    ) {
                      await request("controls", { writes: !me.writes });
                      await load(tab);
                      notify("写入设置已更新");
                    }
                  })
                }
              >
                {me.writes ? "暂停写入" : "开放写入"}
              </button>
            </article>
            <article className="row controls">
              <div>
                <h2>
                  <ShieldCheck />
                  分级停止
                </h2>
                <p>分别停止新任务或新的 Dry Run；已通过审批的提交仍受“写入控制”约束。</p>
              </div>
              <button
                className={controls.stopNewTasks ? "primary" : "danger"}
                onClick={() =>
                  task(async () => {
                    const next = !controls.stopNewTasks;
                    if (
                      await ask(
                        next ? "停止新任务" : "恢复新任务",
                        next
                          ? "停止后，新的查询、索引与编排任务将无法启动；已运行的任务与审批流程不受影响。"
                          : "恢复后，新的查询、索引与编排任务可以正常启动。",
                        next,
                      )
                    ) {
                      await request("controls", { stopNewTasks: next });
                      await load(tab);
                      notify(next ? "新任务已停止" : "新任务已恢复");
                    }
                  })
                }
              >
                {controls.stopNewTasks ? "恢复新任务" : "停止新任务"}
              </button>
              <button
                className={controls.stopNewDryrun ? "primary" : "danger"}
                onClick={() =>
                  task(async () => {
                    const next = !controls.stopNewDryrun;
                    if (
                      await ask(
                        next ? "停止 Dry Run" : "恢复 Dry Run",
                        next
                          ? "停止后，将无法创建新的变更预检；已审批的操作仍可提交。"
                          : "恢复后，能力范围内的变更预检可以重新创建。",
                        next,
                      )
                    ) {
                      await request("controls", { stopNewDryrun: next });
                      await load(tab);
                      notify(next ? "Dry Run 已停止" : "Dry Run 已恢复");
                    }
                  })
                }
              >
                {controls.stopNewDryrun ? "恢复 Dry Run" : "停止 Dry Run"}
              </button>
            </article>
            <article className="row controls">
              <div>
                <h2>
                  <LockKeyhole />
                  指定能力停写
                </h2>
                <p>仅停止所列能力编码的新预检与提交，其余能力不受影响。当前已停写 {controls.capabilityWriteKills.length} 项。</p>
              </div>
              <input
                aria-label="待停写的能力编码"
                value={killCode}
                onChange={event => setKillCode(event.target.value)}
                placeholder="例如 crm.customer_note_update"
              />
              <button
                className="danger"
                disabled={!killCode.trim()}
                onClick={() =>
                  task(async () => {
                    const code = killCode.trim();
                    if (!code) return;
                    if (controls.capabilityWriteKills.includes(code)) {
                      notify("该能力已在停写列表中");
                      return;
                    }
                    if (
                      await ask(
                        "停写指定能力",
                        `确认停止能力“${code}”的新预检与提交？`,
                        true,
                      )
                    ) {
                      await request("controls", {
                        capabilityWriteKills: [...controls.capabilityWriteKills, code],
                      });
                      setKillCode("");
                      await load(tab);
                      notify("已停写指定能力");
                    }
                  })
                }
              >
                添加停写能力
              </button>
              {controls.capabilityWriteKills.map(code => (
                <button
                  key={code}
                  className="ghost"
                  onClick={() =>
                    task(async () => {
                      if (
                        await ask(
                          "解除能力停写",
                          `确认恢复能力“${code}”的预检与提交？`,
                          false,
                        )
                      ) {
                        await request("controls", {
                          capabilityWriteKills: controls.capabilityWriteKills.filter(item => item !== code),
                        });
                        await load(tab);
                        notify("已解除能力停写");
                      }
                    })
                  }
                >
                  恢复 {code}
                </button>
              ))}
            </article>
            {report && <Raw value={report} />}
          </>
        )}
        {tab === "审计中心" && (
          <section className="stack">
            <article className="card audit-panel integrity-panel" aria-label="审计链完整性">
              <div className="row">
                <div>
                  <h2><ShieldCheck />审计链完整性</h2>
                  <p>重放已封链的审计事件哈希链并与当前事件逐条核对；校验行为本身也会记录审计事件。</p>
                </div>
                <button type="button" className="ghost" disabled={auditIntegrityLoading} onClick={() => void task(verifyAuditIntegrity, "audit-integrity")}>{auditIntegrityLoading ? "校验中…" : "重新校验"}</button>
              </div>
              {auditIntegrityError && <PanelError title="审计链完整性校验失败" message={auditIntegrityError.message} detail={auditIntegrityError.detail} onRetry={() => void task(verifyAuditIntegrity, "audit-integrity")} />}
              {auditIntegrityLoading && !auditIntegrity && !auditIntegrityError && <LoadingPanel text="正在重放审计链…" />}
              {auditIntegrity && (
                <>
                  <div className="integrity-summary">
                    <span className={"badge " + (auditIntegrity.verify === "PASS" ? "green" : "red")}>{auditIntegrity.verify === "PASS" ? "校验通过" : "校验失败"}</span>
                    <span className={"badge " + (auditIntegrity.complete ? "green" : "amber")}>{auditIntegrity.complete ? "全部已封链" : `未封链 ${auditIntegrity.unsealed} 条`}</span>
                  </div>
                  <div className="integrity-grid">
                    <div><small>已封链条目</small><strong>{auditIntegrity.entries}</strong></div>
                    <div><small>已核对条目</small><strong>{auditIntegrity.checked}</strong></div>
                    <div><small>审计事件总数</small><strong>{auditIntegrity.events}</strong></div>
                    <div><small>尚未封链</small><strong>{auditIntegrity.unsealed}</strong></div>
                  </div>
                  {auditIntegrity.error && (
                    <div className="integrity-error" role="alert">
                      <strong>校验异常：{errorLabel(auditIntegrity.error)}</strong>
                      <small>错误码 {auditIntegrity.error}{auditIntegrity.failedChainSeq ? ` · 链序号 ${auditIntegrity.failedChainSeq}` : ""}</small>
                    </div>
                  )}
                  <div className="integrity-hash">
                    <small>链头哈希</small>
                    <code>{auditIntegrity.lastHash || "—"}</code>
                  </div>
                  {!auditIntegrity.complete && auditIntegrity.verify === "PASS" && (
                    <p className="integrity-note">已封链部分校验通过；仍有 {auditIntegrity.unsealed} 条新事件等待 Worker 封链。</p>
                  )}
                </>
              )}
            </article>
            <article className="card audit-panel">
              <div className="row">
                <div>
                  <h2><History />审计事件</h2>
                  <p>按动作前缀、操作账号、关联资源或 UTC 日期区间（含首尾日期）检索最近审计事件；翻页使用序号游标，不会因新事件插入而重复；“导出全部 CSV”会按服务端游标分批导出全部匹配事件。</p>
                </div>
                <div className="actions">
                  <button type="button" className="ghost" disabled={!auditEvents.length} title={auditEvents.length ? "导出当前已加载的审计事件（CSV）" : "当前没有可导出的审计事件"} onClick={exportAuditCsv}>
                    <Download />导出 CSV
                  </button>
                  <button type="button" className="ghost" disabled={auditLoading || isPending("audit-export") || (!auditEvents.length && !auditNextCursor)} title={auditEvents.length || auditNextCursor ? "从服务端导出当前筛选下的全部审计事件（CSV，自动分批续导）" : "当前筛选下没有可导出的审计事件"} onClick={() => void task(() => exportAuditAllCsv(), "audit-export")}>
                    <Download />{isPending("audit-export") ? "导出中…" : "导出全部 CSV"}
                  </button>
                  <button type="button" className="ghost" disabled={auditLoading} onClick={() => void task(searchAudit, "audit-search")}>刷新</button>
                  {isPending("audit-export") && auditExportProgress && (
                    <span className="bulk-export-status" role="status">
                      {auditExportProgress.batchCount === 0
                        ? "正在准备导出…"
                        : `已导出 ${auditExportProgress.rowCount} 条 · 第 ${auditExportProgress.batchCount} 批${auditExportProgress.hasMore ? "，继续续导…" : ""}`}
                    </span>
                  )}
                  {isPending("audit-export") && (
                    <button type="button" className="ghost bulk-export-cancel" onClick={() => auditExportAbort.current?.abort()}>取消导出</button>
                  )}
                </div>
              </div>
              {auditExportFailure && !isPending("audit-export") && (
                <div className="bulk-export-error" role="alert">
                  <span>导出失败：{auditExportFailure.message}{auditExportFailure.detail ? `（${auditExportFailure.detail}）` : ""}</span>
                  <button type="button" className="ghost" onClick={() => void task(() => exportAuditAllCsv(), "audit-export")}>重试导出</button>
                </div>
              )}
              <form className="audit-filters" onSubmit={event => { event.preventDefault(); void task(searchAudit, "audit-search"); }}>
                <label>动作前缀<input value={auditAction} maxLength={80} placeholder="如 org. 或 retry" onChange={event => setAuditAction(event.target.value)} /></label>
                <label>操作账号<input value={auditActor} maxLength={128} placeholder="如 admin 或 worker" onChange={event => setAuditActor(event.target.value)} /></label>
                <label>关联资源<input value={auditRef} maxLength={128} placeholder="资源编号或 settings" onChange={event => setAuditRef(event.target.value)} /></label>
                <label>起始日期（UTC）<input type="date" value={auditFrom} onChange={event => setAuditFrom(event.target.value)} /></label>
                <label>结束日期（UTC）<input type="date" value={auditTo} onChange={event => setAuditTo(event.target.value)} /></label>
                <button className="primary" disabled={auditLoading}>查询</button>
              </form>
              {auditError && <PanelError title="审计事件加载失败" message={auditError.message} detail={auditError.detail} onRetry={() => void task(searchAudit, "audit-search")} />}
              {auditLoading && !auditEvents.length && <LoadingPanel />}
              {!auditLoading && !auditError && !auditEvents.length && (
                <Empty title="暂无审计事件">调整筛选条件，或等待系统产生新的审计记录。</Empty>
              )}
              {auditEvents.length > 0 && (
                <ol className="audit-list">
                  {auditEvents.map(event => (
                    <li key={event.seq} className="audit-item">
                      <div className="audit-item-head">
                        <code>{event.action}</code>
                        <span>{fmt(event.at)}</span>
                      </div>
                      <small>账号 {event.actor || "—"} · 关联 {event.ref || "—"} · 序号 {event.seq}</small>
                      {event.details != null && (
                        <p>{typeof event.details === "string" ? event.details : JSON.stringify(event.details)}</p>
                      )}
                    </li>
                  ))}
                </ol>
              )}
              {auditNextCursor && (
                <div className="audit-more">
                  <button type="button" className="ghost" disabled={auditLoading} onClick={() => void task(moreAudit, "audit-more")}>
                    {auditLoading ? "加载中…" : "加载更多"}
                  </button>
                </div>
              )}
            </article>
          </section>
        )}
      </fieldset>
      )}
    </Frame>
  );
}

function Process({
  cap,
  item,
  target,
  month,
  write,
}: {
  cap?: Cap;
  item?: Item;
  target: string;
  month: string;
  write: boolean;
}) {
  const linked =
    item?.capability === cap?.code &&
    item?.target === target &&
    (write || item?.input?.month === month);
  const steps = write
    ? ["填写变更", "预检差异", "独立审批", "提交变更"]
    : ["填写条件", "预览确认", "执行查询"];
  const step = !linked
    ? 0
    : write
      ? item?.state === "APPROVED" || item?.state === "SUCCEEDED"
        ? 3
        : item?.state === "PENDING_APPROVAL"
          ? 2
          : 1
      : item?.kind === "plans"
        ? 1
        : 2;
  const complete =
    linked &&
    ["COMPLETED", "SUCCEEDED"].includes(item?.state || "") &&
    item?.kind !== "jobs";
  return (
    <article className="process">
      <h2>
        <ClipboardList />
        操作流程
      </h2>
      <ol>
        {steps.map((s, i) => (
          <li
            key={s}
            className={
              i < step || complete ? "done" : i === step ? "current" : ""
            }
          >
            <b>{i < step || complete ? <Check /> : i + 1}</b>
            {s}
            {i === step && linked && item && <Status value={item.state} />}
          </li>
        ))}
      </ol>
      <div className="scopeNote">
        <ShieldCheck />
        <div>
          <b>{write ? "变更需独立审批" : "查询不会修改数据"}</b>
          <small>
            {write
              ? "提交前请核对变更前后的内容。"
              : "可在任务详情中查看并导出证据。"}
          </small>
        </div>
      </div>
    </article>
  );
}

function HistoryList({
  records,
  caps,
  active,
  approval,
  open,
  error,
  onRetry,
  search,
  filter,
  page,
  onSearch,
  onFilter,
  onPage,
}: {
  records: Item[];
  caps: Cap[];
  active?: string;
  approval: boolean;
  open: (v: Item) => void;
  error?: ErrorInfo;
  onRetry?: () => void;
  search: string;
  filter: string;
  page: number;
  onSearch: (value: string) => void;
  onFilter: (value: string) => void;
  onPage: (value: number) => void;
}) {
  const name = (v: Item) =>
    caps.find((c) => c.code === v.capability)?.name || v.capability;
  const rows = records.filter(
    (v) =>
      (!filter || v.state === filter) &&
      [v.owner_name, v.target, name(v), v.capability, v.id]
        .join(" ")
        .toLowerCase()
        .includes(search.trim().toLowerCase()),
  );
  const maxPage = Math.max(0, Math.ceil(rows.length / 8) - 1),
    index = Math.min(maxPage, page);
  return (
    <article className="history">
      <div className="row">
        <h2>
          {approval ? <ClipboardList /> : <History />}
          {approval ? "审批与异常记录" : "最近任务"}
          <small>{rows.length}</small>
        </h2>
        <div className="tools">
          <span className="inside">
            <Search />
            <input
              aria-label="搜索任务"
              placeholder="搜索对象、能力或发起人"
              type="search"
              value={search}
              onChange={(e) => {
                onSearch(e.target.value);
              }}
            />
          </span>
          <select
            value={filter}
            aria-label="按状态筛选"
            onChange={(e) => {
              onFilter(e.target.value);
            }}
          >
            <option value="">全部状态</option>
            {Array.from(
              new Set([
                ...records.map((v) => v.state),
                ...(filter ? [filter] : []),
              ]),
            ).map((s) => (
              <option key={s} value={s}>
                {label(s)}
              </option>
            ))}
          </select>
        </div>
      </div>
      {error && records.length > 0 && (
        <PanelWarning
          message={(approval ? "审批记录" : "任务记录") + "刷新失败，当前显示上次加载结果"}
          detail={error.detail}
          onRetry={onRetry}
        />
      )}
      {error && !records.length ? (
        <PanelError
          title={approval ? "审批记录加载失败" : "任务记录加载失败"}
          message={error.message}
          detail={error.detail}
          onRetry={onRetry}
        />
      ) : rows.length ? (
        <>
          <table className="records-table" aria-label={approval ? "审批与异常记录列表" : "最近任务列表"}>
            <thead>
              <tr>
                <th scope="col">业务对象</th>
                <th scope="col">任务类型</th>
                <th scope="col">发起人</th>
                <th scope="col">创建时间</th>
                <th scope="col">状态</th>
                <th scope="col">
                  <span className="visually-hidden">操作</span>
                </th>
              </tr>
            </thead>
            <tbody>
              {rows.slice(index * 8, index * 8 + 8).map((v) => (
                <tr key={v.id} className={active === v.id ? "record selected" : "record"}>
                  <th scope="row">
                    <b>{v.target}</b>
                    <small>{name(v)}</small>
                  </th>
                  <td>{label(v.kind)}</td>
                  <td>{v.owner_name}</td>
                  <td className="record-time">{fmt(v.created)}</td>
                  <td>
                    <Status value={v.state} />
                  </td>
                  <td className="record-actions">
                    <button
                      type="button"
                      className="record-open"
                      aria-label={`查看任务详情：${v.target}`}
                      onClick={() => open(v)}
                    >
                      查看详情
                      <ChevronRight />
                    </button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          {maxPage > 0 && (
            <div className="actions end pages">
              <small>
                第 {index + 1} / {maxPage + 1} 页
              </small>
              <button
                aria-label="上一页"
                className="icon"
                disabled={!index}
                onClick={() => onPage(index - 1)}
              >
                <ChevronLeft />
              </button>
              <button
                aria-label="下一页"
                className="icon"
                disabled={index === maxPage}
                onClick={() => onPage(index + 1)}
              >
                <ChevronRight />
              </button>
            </div>
          )}
        </>
      ) : (
        <Empty
          title={
            records.length
              ? "没有匹配的任务"
              : approval
                ? "暂无审批或人工处理记录"
                : "还没有任务"
          }
          actions={
            records.length ? (
              <button
                type="button"
                onClick={() => {
                  onSearch("");
                  onFilter("");
                  onPage(0);
                }}
              >
                清除筛选
              </button>
            ) : undefined
          }
        >
          {records.length
            ? "当前搜索或状态筛选没有匹配结果，可清除筛选后重试。"
            : approval
              ? "新的变更申请和人工办理单会显示在这里。"
              : "发起查询或变更后，可在这里查看进度和证据。"}
        </Empty>
      )}
    </article>
  );
}
function Evaluation({ value }: { value: string }) {
  const data = JSON.parse(value);
  return (
    <>
      <div className="row score">
        <b>{data.department}</b>
        <span className={"badge " + (data.allowed ? "green" : "red")}>
          {data.allowed ? "允许访问" : "拒绝访问"}
        </span>
      </div>
      {Object.entries({
        person: "人员授权",
        client: "客户端授权",
        agent: "代理授权",
        denied: "显式拒绝",
      }).map(([k, v]) => (
        <div className="row rule" key={k}>
          {v}
          <span
            className={!!data[k] !== (k === "denied") ? "positive" : "negative"}
          >
            {k === "denied"
              ? data[k]
                ? "命中"
                : "未命中"
              : data[k]
                ? "已授权"
                : "未授权"}
          </span>
        </div>
      ))}
      <p>排除的指标 · {data.excludedMetrics?.map(label).join("、") || "无"}</p>
      <Raw value={value} />
    </>
  );
}
const formatMonitorAge = (seconds: unknown) => {
  const n = typeof seconds === "number" && Number.isFinite(seconds) ? Math.max(0, Math.floor(seconds)) : 0;
  if (n < 60) return n + " 秒";
  if (n < 3600) return Math.floor(n / 60) + " 分 " + (n % 60) + " 秒";
  if (n < 86400) return Math.floor(n / 3600) + " 小时 " + Math.floor((n % 3600) / 60) + " 分";
  return Math.floor(n / 86400) + " 天 " + Math.floor((n % 86400) / 3600) + " 小时";
};
const formatAlertMetric = (metric: string, value: unknown) => {
  const n = typeof value === "number" && Number.isFinite(value) ? value : 0;
  if (metric === "modelMonthlyCostMicros") return (n / 1e6).toFixed(4) + " USD";
  if (metric.endsWith("Seconds")) return formatMonitorAge(n);
  return String(n);
};
function MonitorAlerts({ data }: { data: any }) {
  const alerts: RuntimeAlert[] = Array.isArray(data.alerts) ? data.alerts : [];
  const summary: RuntimeAlertSummary = data.alertSummary || {
    status: alerts.some((a) => a.severity === "critical") ? "critical" : alerts.length ? "warning" : "ok",
    critical: alerts.filter((a) => a.severity === "critical").length,
    warning: alerts.filter((a) => a.severity !== "critical").length,
    total: alerts.length,
  };
  const [filter, setFilter] = useState<"all" | "critical" | "warning">("all");
  const visible = filter === "all" ? alerts : alerts.filter((a) => (filter === "critical" ? a.severity === "critical" : a.severity !== "critical"));
  return (
    <article className="card monitor-alerts" aria-label="运行告警">
      <div className="row">
        <div>
          <h2>
            <TriangleAlert />
            运行告警
          </h2>
          <p>按服务端当前阈值评估运行指标；严重告警需立即处理，警告告警需尽快关注。</p>
        </div>
        <span className={"badge " + (summary.status === "critical" ? "red" : summary.status === "warning" ? "amber" : "green")}>
          {summary.status === "critical" ? "严重" : summary.status === "warning" ? "警告" : "正常"}
        </span>
      </div>
      <div className="alert-summary" aria-label="告警摘要">
        <span className="badge red">严重 {summary.critical}</span>
        <span className="badge amber">警告 {summary.warning}</span>
        <span className="badge blue">合计 {summary.total}</span>
      </div>
      <div className="alert-filters" role="group" aria-label="告警级别筛选">
        <button type="button" className={filter === "all" ? "primary" : "ghost"} aria-pressed={filter === "all"} onClick={() => setFilter("all")}>全部 {summary.total}</button>
        <button type="button" className={filter === "critical" ? "primary" : "ghost"} aria-pressed={filter === "critical"} onClick={() => setFilter("critical")}>严重 {summary.critical}</button>
        <button type="button" className={filter === "warning" ? "primary" : "ghost"} aria-pressed={filter === "warning"} onClick={() => setFilter("warning")}>警告 {summary.warning}</button>
      </div>
      {visible.length > 0 ? (
        <ol className="audit-list alert-list">
          {visible.map((alert) => (
            <li key={alert.code} className={"audit-item alert-item alert-" + alert.severity}>
              <div className="audit-item-head">
                <span className={"badge " + (alert.severity === "critical" ? "red" : "amber")}>
                  {alert.severity === "critical" ? "严重" : "警告"}
                </span>
                <strong>{alertLabel(alert.code)}</strong>
              </div>
              <small>
                指标 {alert.metric} · 当前 {formatAlertMetric(alert.metric, alert.value)} · 阈值 {formatAlertMetric(alert.metric, alert.threshold)} · 告警码 {alert.code}
              </small>
            </li>
          ))}
        </ol>
      ) : (
        <Empty title={filter === "all" ? "当前没有运行告警" : "该级别暂无告警"}>
          {filter === "all" ? "所有运行指标均在配置阈值范围内。" : "可切换其他级别查看。"}
        </Empty>
      )}
    </article>
  );
}
function MonitorWorkload({ data }: { data: any }) {
  const thresholds: RuntimeAlertThresholds | undefined = data.alertThresholds;
  const deliveries: AlertDeliverySummary = data.alertDeliveries || { active: 0, pending: 0, delivered: 0, exhausted: 0 };
  const webhook: AlertWebhookStatus | undefined = data.alertWebhook;
  const webhookState = !webhook
    ? "unknown"
    : !webhook.configured
      ? "unconfigured"
      : webhook.valid
        ? "configured"
        : "invalid";
  const webhookText =
    webhookState === "unconfigured"
      ? "告警 Webhook 未配置：仅记录投递明细与统计，不会向外部发送通知。"
      : webhookState === "invalid"
        ? `告警 Webhook 配置无效（${webhook?.reason || "配置错误"}）：Worker 会拒绝启动并保留告警，请修正后重启。`
        : webhookState === "configured"
          ? "告警 Webhook 已配置：Worker 将按告警活动时段推送通知，失败按退避重试。"
          : "告警 Webhook 状态未知：请确认 API 与 Worker 版本一致。";
  const webhookBadgeClass =
    webhookState === "configured" ? "green" : webhookState === "invalid" ? "red" : webhookState === "unconfigured" ? "grey" : "blue";
  const webhookBadgeText =
    webhookState === "configured" ? "Webhook 已配置" : webhookState === "invalid" ? "Webhook 配置无效" : webhookState === "unconfigured" ? "Webhook 未配置" : "Webhook 状态未知";
  const workerCount = Array.isArray(data.workers) ? data.workers.length : 0;
  const lastArchive = data.lastAuditArchive;
  const archiveStatus = lastArchive?.status === "SUCCEEDED" ? "成功" : lastArchive?.status === "FAILED" ? "失败" : lastArchive?.status === "RUNNING" ? "运行中" : "";
  return (
    <>
      <article className="card monitor-queues" aria-label="队列与未决时长">
        <div className="row">
          <div>
            <h2>
              <Activity />
              队列与未决时长
            </h2>
            <p>展示排队任务、待核对操作、发件箱与审计链的实时积压和等待时长。</p>
          </div>
        </div>
        <div className="integrity-grid">
          <div>
            <small>任务排队</small>
            <strong>{data.states?.QUEUED ?? 0}</strong>
            <span>{data.oldestQueued ? `最早 ${fmt(data.oldestQueued)} · 已等待 ${formatMonitorAge(data.oldestQueuedAgeSeconds)}` : "暂无排队任务"}</span>
          </div>
          <div>
            <small>未决操作</small>
            <strong>{data.unresolved ?? 0}</strong>
            <span>{data.oldestUnknown ? `最早 ${fmt(data.oldestUnknown)} · 已持续 ${formatMonitorAge(data.oldestUnknownAgeSeconds)}` : "暂无待核对记录"}</span>
          </div>
          <div>
            <small>发件箱积压</small>
            <strong>{data.outboxBacklog ?? 0}</strong>
            <span>待投递事件（不含死信）</span>
          </div>
          <div>
            <small>Worker 心跳</small>
            <strong>{data.staleWorkers ?? 0}</strong>
            <span>陈旧 Worker 数 · 共 {workerCount} 个心跳记录</span>
          </div>
          <div>
            <small>审计归档失败</small>
            <strong>{data.auditArchiveFailures ?? 0}</strong>
            <span>{archiveStatus ? `最近一次${archiveStatus} · ${fmt(lastArchive.finished || lastArchive.started || "")}` : "暂无归档记录"}</span>
          </div>
          <div>
            <small>审计链未封链</small>
            <strong>{data.auditChainUnsealed ?? 0}</strong>
            <span>已封链 {data.auditChainEntries ?? 0} 条 · 最早未封链已等待 {formatMonitorAge(data.auditChainOldestUnsealedAgeSeconds)}</span>
          </div>
        </div>
      </article>
      <article className="card monitor-deliveries" aria-label="告警投递">
        <div className="row">
          <div>
            <h2>
              <Send />
              告警投递
            </h2>
            <p>Worker 通过告警 Webhook 推送告警；同一活动时段最多通知一次，失败按退避重试直至耗尽。</p>
          </div>
          <span className={"badge " + webhookBadgeClass}>{webhookBadgeText}</span>
        </div>
        <p className="monitor-webhook-note" role="status">{webhookText}</p>
        <div className="integrity-grid">
          <div><small>活动告警</small><strong>{deliveries.active}</strong><span>当前活动时段</span></div>
          <div><small>待投递</small><strong>{deliveries.pending}</strong><span>等待 Webhook 确认</span></div>
          <div><small>已通知</small><strong>{deliveries.delivered}</strong><span>已成功送达</span></div>
          <div><small>投递耗尽</small><strong>{deliveries.exhausted}</strong><span>达到最大重试次数，需人工处理</span></div>
          <div><small>近 24 小时已通知</small><strong>{deliveries.delivered24h ?? 0}</strong><span>通知时间在最近 24 小时内的告警</span></div>
          <div><small>近 24 小时失败</small><strong>{deliveries.failed24h ?? 0}</strong><span>最近一次尝试失败且发生在 24 小时内</span></div>
          <div><small>近 24 小时已解除</small><strong>{deliveries.resolved24h ?? 0}</strong><span>24 小时内解除的告警时段</span></div>
          <div><small>最近尝试</small><strong className="monitor-stamp">{deliveries.lastAttemptAt ? fmt(deliveries.lastAttemptAt) : "尚无尝试"}</strong><span>{deliveries.lastNotifiedAt ? `最近成功通知 ${fmt(deliveries.lastNotifiedAt)}` : "尚无成功通知"}</span></div>
        </div>
      </article>
      {thresholds && (
        <article className="card monitor-thresholds" aria-label="告警阈值">
          <div className="row">
            <div>
              <h2>
                <ShieldCheck />
                告警阈值
              </h2>
              <p>当前生效的服务端阈值配置，达到或超过阈值时触发对应告警。</p>
            </div>
          </div>
          <div className="integrity-grid threshold-grid">
            <div><small>陈旧 Worker</small><strong>{thresholds.staleWorkers}</strong><span>心跳超时数量阈值</span></div>
            <div><small>发件箱积压</small><strong>{thresholds.outboxBacklog}</strong><span>待投递事件数量上限</span></div>
            <div><small>死信数量</small><strong>{thresholds.deadLetters}</strong><span>告警触发数量</span></div>
            <div><small>未决操作</small><strong>{thresholds.unresolved}</strong><span>待核对与人工处理数量上限</span></div>
            <div><small>任务排队超时</small><strong>{formatMonitorAge(thresholds.queueAgeSeconds)}</strong><span>最早排队任务等待上限</span></div>
            <div><small>待核对超时</small><strong>{formatMonitorAge(thresholds.unknownAgeSeconds)}</strong><span>未决操作持续时长上限</span></div>
            <div><small>审计归档失败</small><strong>{thresholds.auditArchiveFailures}</strong><span>近 24 小时失败次数</span></div>
            <div><small>审计链封链延迟</small><strong>{formatMonitorAge(thresholds.auditChainLagSeconds)}</strong><span>最早已封链事件等待上限</span></div>
            <div><small>模型月度预算</small><strong>{thresholds.modelMonthlyBudgetMicros > 0 ? `${(thresholds.modelMonthlyBudgetMicros / 1e6).toFixed(2)} USD` : "未配置"}</strong><span>成本告警阈值</span></div>
          </div>
        </article>
      )}
    </>
  );
}
function Monitor({ value }: { value: string }) {
  const data = JSON.parse(value),
    states: Record<string, number> = data.states || {},
    sum = (...keys: string[]) =>
      keys.reduce((total, k) => total + (states[k] || 0), 0),
    total = sum(...Object.keys(states));
  const stats = [
    { icon: ChartNoAxesCombined, name: "资源总数", n: total },
    {
      icon: Activity,
      name: "执行中",
      n: sum("QUEUED", "RUNNING", "COMMITTING"),
    },
    {
      icon: FileSearch,
      name: "需核对或人工处理",
      n: sum("UNKNOWN", "MANUAL_REQUIRED"),
    },
    { icon: TriangleAlert, name: "投递死信", n: data.deadLetters },
  ];
  return (
    <>
      <MonitorAlerts data={data} />
      <div className="stats">
        {stats.map(({ icon: Icon, name, n }) => (
          <article key={name}>
            <Icon />
            <div>
              <small>{name}</small>
              <strong>{n}</strong>
            </div>
          </article>
        ))}
      </div>
      <MonitorWorkload data={data} />
      {data.modelCost && (
        <article>
          <div className="row">
            <h2>
              <Activity />
              模型调用成本（本月）
            </h2>
            <small>
              {data.modelCost.status === "exceeded"
                ? "已超出月度预算，新模型调用已阻断"
                : data.modelCost.status === "warning"
                  ? "已达到月度预算 80%"
                  : data.modelCost.budgetMicros > 0
                    ? `预算 ${(data.modelCost.budgetMicros / 1e6).toFixed(2)} USD`
                    : "未配置预算上限"}
            </small>
          </div>
          <div className="stats">
            <article>
              <Activity />
              <div>
                <small>本月调用</small>
                <strong>{data.modelCost.calls ?? 0}</strong>
              </div>
            </article>
            <article>
              <Activity />
              <div>
                <small>本月 token</small>
                <strong>{data.modelCost.totalTokens ?? 0}</strong>
              </div>
            </article>
            <article>
              <Activity />
              <div>
                <small>估算成本（USD）</small>
                <strong>{((data.modelCost.costMicros ?? 0) / 1e6).toFixed(4)}</strong>
              </div>
            </article>
            <article>
              <Activity />
              <div>
                <small>预算利用率</small>
                <strong>
                  {data.modelCost.budgetMicros > 0
                    ? (data.modelCost.utilizationBasisPoints / 100).toFixed(1) + "%"
                    : "—"}
                </strong>
              </div>
            </article>
          </div>
        </article>
      )}
      <article>
        <div className="row">
          <h2>
            <Activity />
            状态分布
          </h2>
          <small>
            {data.oldestUnknown
              ? "最早待核对时间 · " + fmt(data.oldestUnknown)
              : "暂无待核对记录"}
          </small>
        </div>
        {total ? (
          Object.entries(states)
            .sort((a, b) => b[1] - a[1])
            .map(([state, n]) => (
              <div key={state} className={"distribution " + theme(state)}>
                <span>{label(state)}</span>
                <progress value={n} max={total} />
                <b>{n}</b>
              </div>
            ))
        ) : (
          <Empty title="暂无运行数据" />
        )}
      </article>
    </>
  );
}
createRoot(document.getElementById("root")!).render(<App />);
