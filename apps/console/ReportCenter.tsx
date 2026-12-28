import { useEffect, useMemo, useRef, useState } from "react";
import {
  Activity,
  AlarmClock,
  BarChart3,
  ChevronLeft,
  ChevronRight,
  Clock3,
  Download,
  Eye,
  FilePlus2,
  FileSpreadsheet,
  FileText,
  Layers3,
  Pencil,
  Plus,
  RefreshCw,
  Save,
  Search,
  SlidersHorizontal,
  Sparkles,
  Trash2,
  Users,
  X,
} from "lucide-react";
import { Empty, LoadingPanel, Modal, PanelError, PanelWarning } from "./elements";
import { errorInfo, type Actor } from "./model";
import {
  defaultReportSpec,
  formatReportCell,
  formatReportValue,
  reportDataScopeLabel,
  reportOwnerLabel,
  reportStateLabel,
  reportStateTone,
  sanitizeReportSpec,
} from "./report";
import type {
  ReportCatalog,
  ReportRun,
  ReportSaved,
  ReportSchedule,
  ReportSpec,
  ReportTemplateSummary,
} from "./report";
import { ReportDesigner, ReportConfigPanel } from "./ReportDesigner";
import { ReportViewer } from "./ReportViewer";
import { ReportTemplateList } from "./ReportTemplateList";
import { ReportHistory } from "./ReportHistory";
import { VisualReportTemplateEditor, type VisualTemplateEditorValue } from "./VisualReportTemplateEditor";
import { TemplateConversation, type TemplateDraft, type TemplateDraftMessage, type TemplateDraftPhase } from "./TemplateConversation";
import type { ExportPreviewPayload } from "./ReportExportPreview";
import "./report.css";

type Api = <T = any>(path: string, body?: unknown, rev?: number, signal?: AbortSignal) => Promise<T>;
type Props = {
  api: Api;
  me: Actor;
  downloadReportExport: (url: string) => Promise<{ csv: string | Blob; filename: string }>;
};

type TemplateEditorState = VisualTemplateEditorValue;
type ServerTemplateDraft = {
  draftId: string;
  status: string;
  revision: number;
  sourcePrompt: string;
  instruction: string;
  resolvedSpec?: ReportSpec;
  plannerMode?: string;
  previewRun?: ReportRun;
  errorMessage?: string;
  notice?: string;
  canApply: boolean;
  updatedAt?: string;
};

type SavedReportEditorState = {
  id?: string;
  name: string;
  description: string;
  businessType: string;
  spec: ReportSpec;
  rev?: number;
};

type ScheduleEditorState = {
  id?: string;
  rev?: number;
  name: string;
  kind: "SCHEDULE" | "ANOMALY";
  templateId: string;
  reportId: string;
  spec: ReportSpec;
  recipients: string;
  cadence: string;
  hour: number;
  dayOfWeek: number;
  dayOfMonth: number;
  enabled: boolean;
  anomalyMetric: string;
  anomalyComparator: string;
  anomalyThreshold: number;
  anomalySeverity: string;
};

const terminalStates = ["COMPLETED", "PARTIAL", "NEEDS_INPUT", "PERMISSION_DENIED", "FAILED", "EXPIRED", "CANCELLED"];
const wait = (ms: number) => new Promise(resolve => setTimeout(resolve, ms));
const templateMessage = (role: TemplateDraftMessage["role"], content: string): TemplateDraftMessage => ({ id: crypto.randomUUID(), role, content });
const initialTemplateMessages = () => [templateMessage("agent", "告诉我你想分析什么业务、使用哪些指标和图表。我会生成可编辑的模板草案，并展示当前权限内的真实数据预览。")];
const isAbortError = (reason: unknown) => (reason instanceof DOMException || reason instanceof Error) && reason.name === "AbortError";


const saveTextFile = (text: string | Blob, filename: string) => {
  const blob = typeof text === "string" ? new Blob([text], { type: "text/csv;charset=utf-8" }) : text;
  const url = URL.createObjectURL(blob);
  const anchor = document.createElement("a");
  anchor.href = url;
  anchor.download = filename || "report.csv";
  anchor.style.display = "none";
  document.body.appendChild(anchor);
  anchor.click();
  anchor.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
};

export function ReportCenter({ api, me, downloadReportExport }: Props) {
  const [tab, setTab] = useState<"workbench" | "reports" | "templates" | "history">("workbench");
  const [catalog, setCatalog] = useState<ReportCatalog>();
  const [storageOptions, setStorageOptions] = useState<{ id: string; label: string }[]>([]);
  const [templates, setTemplates] = useState<ReportTemplateSummary[]>([]);
  const [myReports, setMyReports] = useState<ReportSaved[]>([]);
  const [myTotal, setMyTotal] = useState(0);
  const [myPage, setMyPage] = useState(1);
  const [myPageCount, setMyPageCount] = useState(1);
  const [myQuery, setMyQuery] = useState("");
  const [myStatus, setMyStatus] = useState("");
  const [runs, setRuns] = useState<ReportRun[]>([]);
  const [exportsRows, setExportsRows] = useState<any[]>([]);
  const [schedules, setSchedules] = useState<ReportSchedule[]>([]);
  const [notifications, setNotifications] = useState<any[]>([]);
  const [notificationUnread, setNotificationUnread] = useState(0);
  const [metrics, setMetrics] = useState<any>();
  const [runPage, setRunPage] = useState(1);
  const [runFilters, setRunFilters] = useState({ q: "", state: "", page: 1 });
  const [runPagination, setRunPagination] = useState({ total: 0, page: 1, pageSize: 10, pageCount: 1 });
  const [spec, setSpec] = useState<ReportSpec | undefined>();
  const [configOpen, setConfigOpen] = useState(false);
  const [templateSidebarOpen, setTemplateSidebarOpen] = useState(() => typeof window === "undefined" || !window.matchMedia("(max-width: 1120px)").matches);
  const initialPreviewRef = useRef(false);
  const [question, setQuestion] = useState("");
  const [selectedTemplateId, setSelectedTemplateId] = useState("");
  const [currentRun, setCurrentRun] = useState<ReportRun | undefined>();
  const [loading, setLoading] = useState(true);
  const [historyLoading, setHistoryLoading] = useState(false);
  const [busy, setBusy] = useState(false);
  const [generating, setGenerating] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [historyError, setHistoryError] = useState("");
  const [editingReportId, setEditingReportId] = useState("");
  const [editingReportRev, setEditingReportRev] = useState<number | undefined>();
  const [templateEditor, setTemplateEditor] = useState<TemplateEditorState>();
  const [templateMode, setTemplateMode] = useState<"manual" | "conversation">("manual");
  const [manualApplyAfterSave, setManualApplyAfterSave] = useState(false);
  const [draft, setDraft] = useState<TemplateDraft>();
  const [draftMessages, setDraftMessages] = useState<TemplateDraftMessage[]>(initialTemplateMessages);
  const [draftInput, setDraftInput] = useState("");
  const [draftPhase, setDraftPhase] = useState<TemplateDraftPhase>("IDLE");
  const [draftError, setDraftError] = useState("");
  const [recentDrafts, setRecentDrafts] = useState<ServerTemplateDraft[]>([]);
  const draftRequestRef = useRef<{ token: number; controller: AbortController; runId?: string } | undefined>(undefined);
  const draftSequenceRef = useRef(0);
  const draftTaskRef = useRef("");
  const [savedEditor, setSavedEditor] = useState<SavedReportEditorState>();
  const [scheduleEditor, setScheduleEditor] = useState<ScheduleEditorState>();
  const [compareResult, setCompareResult] = useState<any>();
  const [drilldown, setDrilldown] = useState<{ dimension: string; value: string; result: any }>();
  const [versionDetail, setVersionDetail] = useState<Record<string, any[]>>({});
  const pollToken = useRef(0);
  const actionCount = useRef(0);
  const mounted = useRef(true);
  const canManage = me.rights.includes("catalog") || me.rights.includes("org.manage");
  // Template-level grants (design 08 §9.4). Only a publisher may manage them, which
  // is exactly the right the backend re-checks before reading or writing grants.
  const [grantEditor, setGrantEditor] = useState<
    | {
        templateId: string;
        templateName: string;
        grantId: string;
        rev: number;
        subjectType: "USER" | "ROLE" | "DEPARTMENT";
        subjectId: string;
        department: string;
        actions: string[];
        grants: any[];
      }
    | undefined
  >();
  const [orgSubjects, setOrgSubjects] = useState<{ members: any[]; roles: any[] }>({ members: [], roles: [] });
  const canReview = me.rights.includes("catalog") || me.rights.includes("approve");

  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      draftRequestRef.current?.controller.abort();
    };
  }, []);
  useEffect(() => {
    if (!notice) return;
    const timer = window.setTimeout(() => setNotice(""), 4200);
    return () => window.clearTimeout(timer);
  }, [notice]);

  const selectedTemplate = useMemo(
    () => templates.find(item => item.id === selectedTemplateId),
    [templates, selectedTemplateId],
  );

  const loadCatalog = async () => {
    const data = await api<ReportCatalog>("reports/catalog");
    if (!mounted.current) return;
    setCatalog(data);
    setTemplates(prev => (data.templates && data.templates.length ? data.templates : prev));
    setSpec(current => current || (data.agents[0] ? defaultReportSpec(data.agents[0]) : undefined));
  };
  const loadTemplates = async () => {
    const data = await api<any>("report-templates?pageSize=50");
    if (!mounted.current) return;
    setTemplates(data.items || data.templates || []);
  };
  const loadMyReports = async (page = myPage, query = myQuery, status = myStatus) => {
    const params = new URLSearchParams({ page: String(page), pageSize: "12" });
    if (query.trim()) params.set("q", query.trim());
    if (status) params.set("status", status);
    const data = await api<any>("reports?" + params.toString());
    if (!mounted.current) return;
    const items = data.items || data.reports || [];
    setMyReports(items);
    setMyTotal(data.total || items.length);
    setMyPage(data.page || page);
    setMyPageCount(data.pageCount || Math.max(1, Math.ceil((data.total || items.length) / 12)));
  };
  const loadHistory = async (page = runFilters.page, q = runFilters.q, state = runFilters.state) => {
    setHistoryLoading(true);
    setHistoryError("");
    try {
      const params = new URLSearchParams({ page: String(page), pageSize: "10" });
      if (q.trim()) params.set("q", q.trim());
      if (state) params.set("state", state);
      const requests: Promise<any>[] = [
        api<any>("reports/runs?" + params.toString()),
        api<any>("report-exports?page=1&pageSize=50"),
        api<any>("report-notifications?page=1&pageSize=50"),
      ];
      if (canManage) requests.push(api<any>("report-schedules?page=1&pageSize=50"), api<any>("reports/metrics"));
      const [runData, exportData, notificationData, scheduleData, metricsData] = await Promise.all(requests);
      if (!mounted.current) return;
      const runItems = runData.items || runData.runs || [];
      const total = runData.total || runItems.length;
      const pageCount = runData.pageCount || Math.max(1, Math.ceil(total / 10));
      const pageValue = runData.page || page;
      setRuns(runItems);
      setRunPagination({ total, page: pageValue, pageSize: runData.pageSize || 10, pageCount });
      setRunPage(pageValue);
      setRunFilters(current => ({ ...current, page: pageValue }));
      setExportsRows(exportData.items || exportData.exports || []);
      setNotifications(notificationData?.items || notificationData?.notifications || []);
      setNotificationUnread(notificationData?.unread || 0);
      if (canManage) setSchedules(scheduleData?.items || scheduleData?.schedules || []);
      if (canManage) setMetrics(metricsData);
    } catch (reason) {
      if (mounted.current) setHistoryError(errorInfo(reason).message);
    } finally {
      if (mounted.current) setHistoryLoading(false);
    }
  };

  useEffect(() => {
    void (async () => {
      setLoading(true);
      setError("");
      try {
        void api<{ backends?: { id: string; label: string }[] }>("report-storage-options")
          .then(result => { if (mounted.current) setStorageOptions(result.backends || []); })
          .catch(() => { if (mounted.current) setStorageOptions([]); });
        await Promise.all([loadCatalog(), loadTemplates(), loadMyReports(1)]);
      } catch (reason) {
        if (mounted.current) setError(errorInfo(reason).message);
      } finally {
        if (mounted.current) setLoading(false);
      }
    })();
  }, []);

  useEffect(() => {
    if (tab === "reports") {
      void loadMyReports(myPage).catch(reason => setError(errorInfo(reason).message));
    } else if (tab === "templates") {
      void loadTemplates().catch(reason => setError(errorInfo(reason).message));
    } else if (tab === "history") {
      void loadHistory(runPage);
    }
  }, [tab]);

  const runAction = async (work: () => Promise<void>, success?: string) => {
    actionCount.current += 1;
    setBusy(true);
    setError("");
    try {
      await work();
      if (success) setNotice(success);
    } catch (reason) {
      const info = errorInfo(reason);
      setError(info.detail ? `${info.message}（${info.detail}）` : info.message);
    } finally {
      actionCount.current = Math.max(0, actionCount.current - 1);
      if (mounted.current && actionCount.current === 0) setBusy(false);
    }
  };

  const followRun = async (runId: string, onDone?: (run: ReportRun) => void, silent = false) => {
    const token = ++pollToken.current;
    setGenerating(true);
    try {
      const deadline = Date.now() + 65000;
      while (Date.now() < deadline && mounted.current && pollToken.current === token) {
        const current = await api<ReportRun>(`reports/runs/${runId}`);
        if (!mounted.current || pollToken.current !== token) return;
        setCurrentRun(current);
        if (terminalStates.includes(current.state)) {
          if (current.resolvedSpec && current.resolvedSpec.agentBindings?.length) {
            setSpec(prev => {
              if (!prev) return current.resolvedSpec;
              // Keep the author's ReportSpec when it already targets the same
              // Agent; otherwise adopt the planner-resolved template.
              return prev.agentBindings?.[0]?.agentId === current.resolvedSpec?.agentBindings?.[0]?.agentId
                ? prev
                : current.resolvedSpec;
            });
          }
          if (current.state === "FAILED" || current.state === "PERMISSION_DENIED" || current.state === "NEEDS_INPUT") {
            setError(current.message || current.errorMessage || reportStateLabel(current.state));
          }
          if (!silent && (current.state === "COMPLETED" || current.state === "PARTIAL")) {
            setNotice(current.state === "PARTIAL" ? "报表已部分生成，请查看缺失指标说明" : "报表生成完成");
          }
          onDone?.(current);
          return;
        }
        await wait(650);
      }
      if (mounted.current && pollToken.current === token) {
        setNotice("报表仍在生成中，稍后可在“生成与导出记录”中查看结果。");
        void loadHistory(1, "", "");
      }
    } catch (reason) {
      if (mounted.current) setError(errorInfo(reason).message);
    } finally {
      if (mounted.current && pollToken.current === token) setGenerating(false);
    }
  };

  const handleGenerate = () => runAction(async () => {
    if (!question.trim() && !selectedTemplate) throw Error("请输入报表需求，或先选择模板");
    const payload: any = { question: question.trim() || selectedTemplate?.name || "生成报表", templateId: selectedTemplateId, conversationId: "" };
    const response = await api<ReportRun>("reports/assistant:generate", payload);
    if (!response.runId) {
      setNotice("同一报表仍在生成中，稍后可在“生成与导出记录”中查看结果。");
      return;
    }
    setCurrentRun(response);
    setNotice("");
    await followRun(response.runId);
  });

  const handlePreview = () => runAction(async () => {
    if (!spec) throw Error("请先生成报表或选择模板");
    const response = await api<ReportRun>("reports/preview", {
      templateId: selectedTemplateId,
      reportId: editingReportId,
      spec: sanitizeReportSpec(spec),
      question: question.trim(),
      filters: {},
      metrics: [],
      dimensions: [],
      visualizations: [],
      dataScope: spec.dataScope,
      name: spec.name,
    });
    setCurrentRun(response);
    await followRun(response.runId);
  });

  const handleUseTemplate = (template: ReportTemplateSummary, silent = false) => runAction(async () => {
    setSelectedTemplateId(template.id);
    if (template.spec) setSpec(template.spec);
    setQuestion(template.description || template.name);
    setEditingReportId("");
    setEditingReportRev(undefined);
    setTab("workbench");
    const response = await api<ReportRun>("reports/runs", {
      templateId: template.id,
      reportId: "",
      spec: null,
      question: `使用模板：${template.name}`,
      filters: null,
      metrics: null,
      dimensions: null,
      visualizations: null,
      dataScope: null,
    });
    setCurrentRun(response);
    await followRun(response.runId, undefined, silent);
  }, "");

  useEffect(() => {
    if (initialPreviewRef.current || !catalog || !spec || currentRun) return;
    initialPreviewRef.current = true;
    const firstTemplate = selectedTemplate || templates.find(item => item.ownerType === "SYSTEM") || templates[0];
    if (firstTemplate) {
      setSelectedTemplateId(firstTemplate.id);
      if (firstTemplate.spec) setSpec(firstTemplate.spec);
      void handleUseTemplate(firstTemplate, true);
    } else {
      void handlePreview();
    }
  }, [catalog, spec, currentRun]);

  const handleNewReport = () => {
    setSelectedTemplateId("");
    setQuestion("");
    setEditingReportId("");
    setEditingReportRev(undefined);
    setCurrentRun(undefined);
    const firstAgent = catalog?.agents[0];
    setSpec(firstAgent ? defaultReportSpec(firstAgent) : undefined);
  };

  const handleCopyTemplate = (template: ReportTemplateSummary) => runAction(async () => {
    const created = await api<ReportTemplateSummary>("report-templates/copy", {
      id: template.id,
      templateId: template.id,
      name: "",
      description: "",
    });
    await loadTemplates();
    setSelectedTemplateId(created.id);
    if (created.spec) setSpec(created.spec);
    setNotice(`已复制为个人模板：${created.name}`);
  });

  const openCreateTemplate = (mode: "manual" | "conversation" = "manual") => {
    draftSequenceRef.current += 1;
    draftRequestRef.current?.controller.abort();
    if (draftTaskRef.current) {
      const taskId = draftTaskRef.current;
      void api(`report-template-drafts/${taskId}/cancel`, { id: taskId, draftId: taskId }).catch(() => undefined);
    }
    draftTaskRef.current = "";
    draftRequestRef.current = undefined;
    setTemplateMode(mode);
    if (mode === "conversation") void loadRecentDrafts();
    setManualApplyAfterSave(false);
    setDraft(undefined);
    setDraftMessages(initialTemplateMessages());
    setDraftInput("");
    setDraftPhase("IDLE");
    setDraftError("");
    const current = spec || (catalog?.agents[0] ? defaultReportSpec(catalog.agents[0]) : undefined);
    setTemplateEditor({
      name: current?.name || "新报表模板",
      description: current?.description || "",
      ownerType: canManage ? "DEPARTMENT" : "PERSONAL",
      spec: current || defaultReportSpec(),
      specText: JSON.stringify(current || defaultReportSpec(), null, 2),
      changeNote: "初始版本",
      jsonMode: false,
      previewRun: currentRun,
    });
  };
  const openEditTemplate = (template: ReportTemplateSummary) => {
    setTemplateMode("manual");
    setManualApplyAfterSave(false);
    setTemplateEditor({
      id: template.id,
      name: template.name,
      description: template.description,
      ownerType: template.ownerType,
      spec: template.spec || defaultReportSpec(),
      specText: JSON.stringify(template.spec || defaultReportSpec(), null, 2),
      changeNote: "",
      jsonMode: false,
      rev: template.rev,
    });
  };
  const previewTemplateEditor = () => runAction(async () => {
    if (!templateEditor) return;
    const previewSpecText = templateEditor.specText;
    const response = await api<ReportRun>("reports/preview", {
      templateId: templateEditor.id || "", reportId: "", spec: sanitizeReportSpec(templateEditor.spec),
      question: `预览模板：${templateEditor.name}`, filters: {}, metrics: [], dimensions: [], visualizations: [], dataScope: templateEditor.spec.dataScope, name: templateEditor.name,
    });
    let current = response;
    const deadline = Date.now() + 65000;
    while (!terminalStates.includes(current.state) && Date.now() < deadline) {
      await wait(500);
      current = await api<ReportRun>(`reports/runs/${current.runId}`);
    }
    setTemplateEditor(editor => editor && editor.specText === previewSpecText ? { ...editor, previewRun: current } : editor);
  });

  const stopDraftGeneration = () => {
    const active = draftRequestRef.current;
    draftSequenceRef.current += 1;
    active?.controller.abort();
    draftRequestRef.current = undefined;
    const taskId = draftTaskRef.current;
    draftTaskRef.current = "";
    if (taskId) {
      void api(`report-template-drafts/${taskId}/cancel`, { id: taskId, draftId: taskId }).catch(() => undefined);
    }
    setDraftError("");
    setDraftPhase("CANCELLED");
    setDraftMessages(current => [...current, templateMessage("agent", "已请求服务端停止本次生成。已取消的任务不会再创建预览运行；当前草案和输入内容仍保留。")]);
  };

  const loadRecentDrafts = async () => {
    try {
      const data = await api<{ items?: ServerTemplateDraft[] }>("report-template-drafts?page=1&pageSize=5");
      if (mounted.current) setRecentDrafts(data.items || []);
    } catch { /* recent draft history is best-effort and must not block template creation */ }
  };

  type DraftTrackMeta = { sourcePrompt: string; instruction: string; revision: number; fallbackName?: string };

  const applyDraftTaskResult = (task: ServerTemplateDraft, meta: DraftTrackMeta, resumed = false) => {
    if (task.status === "READY" && task.previewRun && task.resolvedSpec) {
      const completed = task.previewRun;
      let draftName = task.resolvedSpec.name;
      if (!draftName || draftName.includes("请基于") || draftName.length > 50) draftName = meta.fallbackName || "业务报表模板";
      draftName = draftName.replace(/^业务接口执行 Agent\s*·\s*/, "").slice(0, 60);
      const namedSpec: ReportSpec = { ...task.resolvedSpec, name: draftName };
      const nextDraft: TemplateDraft = {
        draftId: task.draftId,
        runId: completed.runId,
        canApply: true,
        revision: task.revision || meta.revision,
        sourcePrompt: task.sourcePrompt || meta.sourcePrompt,
        instruction: task.instruction || meta.instruction,
        spec: namedSpec,
        previewRun: completed,
        plannerMode: task.plannerMode,
        degraded: !!task.plannerMode?.includes("rules"),
        notice: task.notice || (task.plannerMode?.includes("rules") ? "模型未返回可用规划，已由后端确定性规则生成并通过权限校验。" : undefined),
      };
      setDraft(nextDraft);
      setTemplateEditor(editor => ({
        ownerType: canManage ? "DEPARTMENT" : "PERSONAL",
        changeNote: `对话草案 v${nextDraft.revision}`,
        jsonMode: false,
        ...(editor || {}),
        name: !resumed && editor?.name ? editor.name : draftName,
        description: namedSpec.description || editor?.description || "",
        spec: namedSpec,
        specText: JSON.stringify(namedSpec, null, 2),
        previewRun: completed,
      } as VisualTemplateEditorValue));
      setDraftPhase("READY");
      setDraftMessages(messages => [...messages, templateMessage("agent", resumed
        ? `已恢复服务端保存的草案 v${nextDraft.revision}，预览状态为已完成，可直接应用或继续调整。`
        : `草案 v${nextDraft.revision} 已生成并完成真实数据预览，包含 ${namedSpec.metrics.length} 项指标、${namedSpec.dimensions.length} 个维度和 ${namedSpec.visualizations.length} 个视图。你可以直接应用、继续编辑或重新生成。`)]);
      setDraftInput("");
    } else if (task.status === "PARTIAL" && task.previewRun && task.resolvedSpec) {
      const nextDraft: TemplateDraft = {
        draftId: task.draftId,
        runId: task.previewRun.runId,
        canApply: false,
        revision: task.revision || meta.revision,
        sourcePrompt: task.sourcePrompt || meta.sourcePrompt,
        instruction: task.instruction || meta.instruction,
        spec: task.resolvedSpec,
        previewRun: task.previewRun,
        plannerMode: task.plannerMode,
        notice: "部分指标获取失败，本草案只能继续调整，不能直接应用为正式模板。",
      };
      setDraft(nextDraft);
      setTemplateEditor(editor => editor ? { ...editor, spec: task.resolvedSpec!, specText: JSON.stringify(task.resolvedSpec, null, 2), previewRun: task.previewRun } : editor);
      setDraftPhase("PARTIAL");
      setDraftError("部分指标获取失败，当前草案不能直接应用。请检查指标来源后重新生成。");
      setDraftMessages(messages => [...messages, templateMessage("agent", nextDraft.notice || "部分指标获取失败")]);
    } else {
      const nextPhase: TemplateDraftPhase = task.status === "NEEDS_INPUT" ? "NEEDS_INPUT" : task.status === "PERMISSION_DENIED" ? "PERMISSION_DENIED" : task.status === "CANCELLED" ? "CANCELLED" : "FAILED";
      const message = task.errorMessage || (nextPhase === "NEEDS_INPUT" ? "请补充业务对象、统计时间或指标后重新生成。" : nextPhase === "PERMISSION_DENIED" ? "当前账号缺少所需报表权限，请联系部门负责人授权后重试。" : "本次未能生成有效模板，请调整需求后重试。");
      setDraftPhase(nextPhase);
      setDraftError(message);
      setDraftMessages(messages => [...messages, templateMessage("agent", message)]);
    }
  };

  const trackServerDraftTask = async (initialTask: ServerTemplateDraft, token: number, controller: AbortController, meta: DraftTrackMeta, resumed = false) => {
    let task = initialTask;
    draftTaskRef.current = task.draftId;
    const terminalDraftStates = ["READY", "PARTIAL", "NEEDS_INPUT", "PERMISSION_DENIED", "FAILED", "CANCELLED"];
    const deadline = Date.now() + 180000;
    try {
      while (!terminalDraftStates.includes(task.status) && Date.now() < deadline && draftSequenceRef.current === token) {
        setDraftPhase(task.status === "PLANNING" ? "PLANNING" : "RUNNING");
        await wait(700);
        if (draftSequenceRef.current !== token) return;
        task = await api<ServerTemplateDraft>(`report-template-drafts/${task.draftId}`, undefined, undefined, controller.signal);
      }
      if (draftSequenceRef.current !== token) return;
      if (!terminalDraftStates.includes(task.status)) {
        // Keep draftTaskRef so Stop still cancels the real server job, and offer
        // recent-draft resume so a slow server job is never orphaned in the UI.
        setDraftError("任务仍在服务端后台执行。你可以继续点击停止，或在“最近服务端草案”中稍后恢复进度。");
        setDraftMessages(messages => [...messages, templateMessage("agent", "本次等待时间较长，服务端任务尚未结束；已保留停止入口和恢复入口。")]);
        void loadRecentDrafts();
        return;
      }
      draftTaskRef.current = "";
      applyDraftTaskResult(task, meta, resumed);
      void loadRecentDrafts();
    } catch (reason) {
      if (isAbortError(reason) || draftSequenceRef.current !== token) return;
      const message = errorInfo(reason).message;
      setDraftPhase("FAILED");
      setDraftError(message);
      setDraftMessages(messages => [...messages, templateMessage("agent", `生成失败：${message}。你可以重试、修改需求或改用手动设计。`)]);
    } finally {
      if (draftSequenceRef.current === token) draftRequestRef.current = undefined;
    }
  };

  const resumeServerDraft = (draftId: string) => {
    void (async () => {
      draftSequenceRef.current += 1;
      draftRequestRef.current?.controller.abort();
      const token = draftSequenceRef.current;
      const controller = new AbortController();
      draftRequestRef.current = { token, controller };
      setDraftError("");
      setDraftPhase("PLANNING");
      try {
        const task = await api<ServerTemplateDraft>(`report-template-drafts/${draftId}`, undefined, undefined, controller.signal);
        if (draftSequenceRef.current !== token) return;
        setDraftMessages([...initialTemplateMessages(), templateMessage("agent", `正在恢复服务端草案 v${task.revision}…`)]);
        if (task.resolvedSpec && task.previewRun) {
          setTemplateEditor(editor => ({
            name: task.resolvedSpec?.name || "业务报表模板",
            description: task.resolvedSpec?.description || "",
            ownerType: editor?.ownerType || (canManage ? "DEPARTMENT" : "PERSONAL"),
            spec: task.resolvedSpec!,
            specText: JSON.stringify(task.resolvedSpec, null, 2),
            changeNote: editor?.changeNote || "",
            jsonMode: false,
            previewRun: task.previewRun,
          }));
        }
        await trackServerDraftTask(task, token, controller, {
          sourcePrompt: task.sourcePrompt || task.instruction || "恢复草案",
          instruction: task.instruction || task.sourcePrompt || "",
          revision: task.revision || 1,
          fallbackName: task.resolvedSpec?.name,
        }, true);
      } catch (reason) {
        if (isAbortError(reason) || draftSequenceRef.current !== token) return;
        draftRequestRef.current = undefined;
        setDraftPhase("FAILED");
        setDraftError(errorInfo(reason).message);
      }
    })();
  };

  const generateDraft = async () => {
    const baseDraft = draft?.draftId ? draft : undefined;
    const instruction = draftInput.trim() || (baseDraft ? "保持当前需求，重新生成一版模板" : "");
    if (!instruction) {
      setDraftError("请先描述模板需求，包括业务对象、指标或图表形式。");
      return;
    }
    let currentSpec = templateEditor?.spec;
    try { if (templateEditor) currentSpec = JSON.parse(templateEditor.specText) as ReportSpec; } catch { /* keep last valid spec */ }
    const sourcePrompt = baseDraft?.sourcePrompt || instruction;
    const revision = (baseDraft?.revision || 0) + 1;
    const token = ++draftSequenceRef.current;
    const controller = new AbortController();
    draftRequestRef.current = { token, controller };
    setDraftError("");
    setDraftPhase("PLANNING");
    setDraftMessages(current => [...current, templateMessage("user", instruction)]);
    try {
      const task = await api<ServerTemplateDraft>("report-template-drafts", {
        question: sourcePrompt,
        instruction: baseDraft ? instruction : "",
        baseDraftId: baseDraft?.draftId || "",
        baseSpec: baseDraft ? currentSpec || baseDraft.spec : null,
        forceRules: false,
      }, undefined, controller.signal);
      await trackServerDraftTask(task, token, controller, {
        sourcePrompt,
        instruction: baseDraft ? instruction : "",
        revision,
        fallbackName: currentSpec?.name || baseDraft?.spec.name || templateEditor?.name,
      });
    } catch (reason) {
      if (isAbortError(reason) || draftSequenceRef.current !== token) return;
      const message = errorInfo(reason).message;
      setDraftPhase("FAILED");
      setDraftError(message);
      setDraftMessages(messages => [...messages, templateMessage("agent", `生成失败：${message}。你可以重试、修改需求或改用手动设计。`)]);
    } finally {
      if (draftSequenceRef.current === token) draftRequestRef.current = undefined;
    }
  };

  const submitDraftApply = () => runAction(async () => {
    if (!draft || !templateEditor || draft.canApply === false) return;
    setDraftPhase("APPLYING");
    try {
      const response = await api<{ template: ReportTemplateSummary; run: ReportRun; draft: ServerTemplateDraft }>(`report-template-drafts/${draft.draftId}/apply`, {
        id: draft.draftId,
        draftId: draft.draftId,
        name: templateEditor.name,
        description: templateEditor.description,
        ownerType: templateEditor.ownerType,
        spec: { ...templateEditor.spec, name: templateEditor.name, description: templateEditor.description },
        changeNote: `对话草案 v${draft.revision} 应用`,
      });
      setTemplateEditor(undefined);
      setTemplateMode("manual");
      setManualApplyAfterSave(false);
      await loadTemplates();
      await loadCatalog();
      setSelectedTemplateId(response.template.id);
      if (response.template.spec) setSpec(response.template.spec);
      setTab("workbench");
      setQuestion(`应用模板：${response.template.name}`);
      setCurrentRun(response.run);
      await followRun(response.run.runId);
      setNotice("模板已保存并应用");
    } catch (reason) {
      setDraftPhase("READY");
      throw reason;
    }
  }, "模板已保存并应用");

  const closeTemplateWorkspace = () => {
    if (["PLANNING", "RUNNING"].includes(draftPhase)) stopDraftGeneration();
    setTemplateEditor(undefined);
    setTemplateMode("manual");
    setManualApplyAfterSave(false);
  };

  const editDraftForApply = () => {
    if (!draft) return;
    setTemplateEditor(editor => editor ? { ...editor, changeNote: `来自对话草案 v${draft.revision}` } : editor);
    setManualApplyAfterSave(true);
    setTemplateMode("manual");
  };

  const submitTemplateEditor = (applyAfterSave = false) => runAction(async () => {
    if (!templateEditor) return;
    const editingExisting = !!templateEditor.id;
    if (applyAfterSave) setDraftPhase("APPLYING");
    let parsed: ReportSpec;
    try {
      parsed = JSON.parse(templateEditor.specText);
    } catch {
      throw Error("ReportSpec JSON 格式有误，请检查字段引号和逗号");
    }
    const normalizedSpec: ReportSpec = { ...parsed, name: templateEditor.name.trim(), description: templateEditor.description.trim() };
    const payload = {
      id: templateEditor.id || "",
      templateId: templateEditor.id || "",
      name: templateEditor.name,
      description: templateEditor.description,
      ownerType: templateEditor.ownerType,
      spec: normalizedSpec,
      changeNote: templateEditor.changeNote,
    };
    const saved = await api<ReportTemplateSummary>("report-templates/save", payload, templateEditor.rev);
    setTemplateEditor(undefined);
    setTemplateMode("manual");
    setManualApplyAfterSave(false);
    await loadTemplates();
    await loadCatalog();
    if (saved?.id) {
      setSelectedTemplateId(saved.id);
      if (saved.spec) setSpec(saved.spec);
    }
    if (applyAfterSave && saved?.id) {
      setTab("workbench");
      setQuestion(`使用模板：${saved.name}`);
      const response = await api<ReportRun>("reports/runs", {
        templateId: saved.id,
        reportId: "",
        spec: null,
        question: `使用模板：${saved.name}`,
        filters: null,
        metrics: null,
        dimensions: null,
        visualizations: null,
        dataScope: null,
      });
      setCurrentRun(response);
      await followRun(response.runId);
      setNotice("模板已保存并应用");
    } else {
      setNotice(editingExisting ? "模板已更新" : "模板已创建");
    }
  });

  const deleteTemplate = (template: ReportTemplateSummary) => {
    if (!window.confirm(`确定删除模板“${template.name}”吗？历史报表不受影响；被保存报表或定时任务引用的模板需先解除引用。删除后不可恢复。`)) return;
    void runAction(async () => {
      await api("report-templates/delete", { id: template.id, templateId: template.id }, template.rev);
      if (selectedTemplateId === template.id) setSelectedTemplateId("");
      await loadTemplates();
      await loadCatalog();
      setNotice("模板已删除");
    });
  };
  const publishTemplate = (template: ReportTemplateSummary, action: string) => runAction(async () => {
    await api("report-templates/publish", { id: template.id, templateId: template.id, action, note: "" });
    await loadTemplates();
    await loadCatalog();
    setNotice(({
      submit: "已提交部门发布申请，等待部门负责人审核",
      publish: "模板已发布",
      disable: "模板已停用",
      enable: "模板已启用",
      archive: "模板已归档",
    } as Record<string, string>)[action] || "操作完成");
  });
  const reviewTemplate = (template: ReportTemplateSummary, decision: "approve" | "reject") => runAction(async () => {
    await api("report-templates/review", { id: template.id, templateId: template.id, decision, note: decision === "approve" ? "审核通过" : "审核退回" });
    await loadTemplates();
    await loadCatalog();
    setNotice(decision === "approve" ? "已审核通过并发布为部门模板" : "已退回该模板发布申请");
  });
  // Subjects come from org/roles so the picker never relies on free text; the same
  // catalogue/org.manage predicate that gates this endpoint also gates canManage.
  const loadOrgSubjects = async () => {
    if (!canManage) return;
    try {
      const org = await api<any>("org/roles");
      setOrgSubjects({ members: org.members || [], roles: org.roles || [] });
    } catch {
      // Falling back to an empty picker is safe: the backend still validates the
      // subject against the same department and active-binding rules.
    }
  };
  const openGrantEditor = (template: ReportTemplateSummary) => runAction(async () => {
    await loadOrgSubjects();
    const detail = await api<ReportTemplateSummary>(`report-templates/${template.id}/versions`);
    setGrantEditor({
      templateId: template.id,
      templateName: template.name,
      grantId: "",
      rev: detail.rev ?? template.rev,
      subjectType: "USER",
      subjectId: "",
      department: template.department,
      actions: ["VIEW", "USE"],
      grants: detail.grants || [],
    });
  });
  const editGrant = (grant: any) => {
    if (!grantEditor) return;
    setGrantEditor({
      ...grantEditor,
      grantId: grant.id,
      subjectType: grant.subjectType,
      subjectId: grant.subjectId,
      department: grant.department,
      actions: grant.actions || [],
    });
  };
  const submitGrant = () => runAction(async () => {
    if (!grantEditor) return;
    if (!grantEditor.subjectId.trim()) throw Error("请选择授权对象");
    if (!grantEditor.actions.length) throw Error("请至少选择一项操作");
    const saved = await api<ReportTemplateSummary>(
      "report-templates/grants/save",
      {
        templateId: grantEditor.templateId,
        subjectType: grantEditor.subjectType,
        subjectId: grantEditor.subjectId.trim(),
        department: grantEditor.department.trim(),
        actions: grantEditor.actions,
      },
      grantEditor.rev,
    );
    await loadTemplates();
    await loadCatalog();
    // Keep the panel open with the refreshed list: grants advance the template rev,
    // so the next save/delete must carry the new one instead of a stale If-Match.
    setGrantEditor({
      ...grantEditor,
      grantId: "",
      subjectId: "",
      rev: saved.rev ?? grantEditor.rev + 1,
      grants: saved.grants || [],
    });
    setNotice("模板授权已保存");
  });
  // Revocation always happens from the open panel, which already tracks the current
  // template rev (refreshed from every save/delete response), so no separate rev
  // plumbing is needed here.
  const deleteGrant = (grant: any) => {
    if (!grantEditor) return;
    if (!window.confirm(`确定撤销对“${grant.subjectId}”的模板授权吗？`)) return;
    const { templateId, rev } = grantEditor;
    void runAction(async () => {
      const saved = await api<ReportTemplateSummary>("report-templates/grants/delete", { templateId, grantId: grant.id }, rev);
      await loadTemplates();
      await loadCatalog();
      setGrantEditor(current => current && current.templateId === templateId
        ? { ...current, grantId: "", subjectId: "", rev: saved.rev ?? rev + 1, grants: saved.grants || [] }
        : current);
      setNotice("模板授权已撤销");
    });
  };

  const loadTemplateVersions = async (template: ReportTemplateSummary) => {
    const detail = await api<ReportTemplateSummary>(`report-templates/${template.id}/versions`);
    setVersionDetail(current => ({ ...current, [template.id]: detail.versions || [] }));
    return detail;
  };

  const openSaveReport = () => {
    if (!spec) {
      setError("当前没有可保存的报表配置");
      return;
    }
    setSavedEditor({
      id: editingReportId || "",
      name: spec.name || "我的报表",
      description: spec.description || "",
      businessType: "",
      spec: sanitizeReportSpec(spec),
      rev: editingReportRev,
    });
  };
  const submitSaveReport = () => runAction(async () => {
    if (!savedEditor) return;
    const payload = {
      id: savedEditor.id || "",
      reportId: savedEditor.id || "",
      name: savedEditor.name,
      description: savedEditor.description,
      businessType: savedEditor.businessType,
      templateId: selectedTemplateId,
      templateVersion: selectedTemplate?.version || 0,
      spec: savedEditor.spec,
      filters: {},
    };
    const saved = await api<ReportSaved>("reports/save", payload, savedEditor.rev);
    setEditingReportId(saved.id);
    setEditingReportRev(saved.rev);
    setSavedEditor(undefined);
    await loadMyReports(1);
    setNotice("报表已保存到“我的报表”");
  }, );

  const deleteMyReport = (report: ReportSaved) => {
    if (!window.confirm(`确定删除我的报表“${report.name}”吗？`)) return;
    void runAction(async () => {
      await api("reports/delete", { id: report.id, reportId: report.id }, report.rev);
      await loadMyReports(myPage);
      if (editingReportId === report.id) {
        setEditingReportId("");
        setEditingReportRev(undefined);
      }
      setNotice("报表已删除");
    });
  };
  const refreshMyReport = (report: ReportSaved) => runAction(async () => {
    setEditingReportId(report.id);
    setEditingReportRev(report.rev);
    if (report.spec) setSpec(report.spec);
    setTab("workbench");
    const response = await api<ReportRun>("reports/refresh", { id: report.id, reportId: report.id, filters: {} });
    setCurrentRun(response);
    await followRun(response.runId);
  });
  const openMyReport = (report: ReportSaved) => {
    setEditingReportId(report.id);
    setEditingReportRev(report.rev);
    if (report.spec) setSpec(report.spec);
    setSelectedTemplateId(report.templateId || "");
    setQuestion(report.lastRun?.question || report.description || report.name);
    setTab("workbench");
    if (report.lastRunId) {
      void runAction(async () => {
        const run = await api<ReportRun>(`reports/runs/${report.lastRunId}`);
        setCurrentRun(run);
        if (!terminalStates.includes(run.state)) await followRun(run.runId);
      });
    }
  };
  const reportFromSavedToTemplate = (report: ReportSaved) => {
    setSelectedTemplateId(report.templateId || "");
    setTemplateEditor({
      name: report.name,
      description: report.description,
      ownerType: "PERSONAL",
      spec: report.spec,
      jsonMode: false,
      specText: JSON.stringify(report.spec, null, 2),
      changeNote: `另存自报表 ${report.name}`,
    });
    setTab("templates");
  };
  const exportFromSaved = (report: ReportSaved) => {
    if (!report.lastRunId) {
      setError("该报表还没有生成结果，请先刷新数据");
      return;
    }
    void runAction(() => handleExport(report.lastRunId));
  };

  const handleExport = async (runId: string, fileType = "CSV", storageBackend = "") => {
    setError("");
    const exportRow = await api<any>(`reports/runs/${runId}/export`, { fileType, note: "", ...(storageBackend ? { storageBackend } : {}) });
    const url = exportRow.downloadUrl || `/api/v1/report-exports/${exportRow.id}/download`;
    const file = await downloadReportExport(url);
    saveTextFile(file.csv, file.filename || exportRow.filename || `report.${fileType.toLowerCase()}`);
    setNotice(`已导出 ${exportRow.rowCount ?? 0} 行 ${fileType} 数据`);
    void loadHistory(runPage);
  };

  const downloadExistingExport = (row: any) => runAction(async () => {
    const url = row.downloadUrl || `/api/v1/report-exports/${row.id}/download`;
    const file = await downloadReportExport(url);
    saveTextFile(file.csv, file.filename || row.filename || "report.csv");
    setNotice("导出文件已下载");
  });

  const openRun = (runId: string) => runAction(async () => {
    const run = await api<ReportRun>(`reports/runs/${runId}`);
    setCurrentRun(run);
    if (run.resolvedSpec && run.resolvedSpec.agentBindings?.length) setSpec(run.resolvedSpec);
    setQuestion(run.question || "");
    if (run.reportId) setEditingReportId(run.reportId);
    setTab("workbench");
    if (!terminalStates.includes(run.state)) await followRun(run.runId);
  });
  const cancelRun = (run: ReportRun) => {
    if (!window.confirm(`确定取消报表运行 #${run.runId.slice(0, 8)} 吗？`)) return;
    void runAction(async () => {
      await api("reports/cancel", { id: run.runId, runId: run.runId });
      await loadHistory(runPage);
      if (currentRun?.runId === run.runId) {
        const fresh = await api<ReportRun>(`reports/runs/${run.runId}`);
        setCurrentRun(fresh);
      }
      setNotice("已取消报表生成");
    });
  };
  const compareRun = (runId: string, baseRunId: string) => runAction(async () => {
    const result = await api<any>(`reports/runs/${runId}/compare?baseRunId=${encodeURIComponent(baseRunId)}`);
    setCompareResult(result);
  });
  const handleDrilldown = (dimension: string, value: string) => {
    if (!currentRun) return;
    void runAction(async () => {
      const result = await api<any>(`reports/runs/${currentRun.runId}/drilldown`, {
        dimension,
        value,
        metric: "",
        page: 1,
        pageSize: 100,
        filters: {},
      });
      setDrilldown({ dimension, value, result });
    });
  };

  const openScheduleEditor = () => {
    const current = spec || (catalog?.agents[0] ? defaultReportSpec(catalog.agents[0]) : undefined);
    if (!current) {
      setError("请先在报表工作台选择或生成一个报表配置");
      return;
    }
    setScheduleEditor({
      id: "",
      name: "定时报表",
      kind: "SCHEDULE",
      templateId: selectedTemplateId,
      reportId: editingReportId,
      spec: current,
      recipients: me.name,
      cadence: "DAILY",
      hour: 8,
      dayOfWeek: 1,
      dayOfMonth: 1,
      enabled: true,
      anomalyMetric: current.metrics[0]?.code || "",
      anomalyComparator: "ABOVE",
      anomalyThreshold: 0,
      anomalySeverity: "warning",
    });
  };
  const openEditSchedule = (schedule: ReportSchedule) => {
    setScheduleEditor({
      id: schedule.id,
      rev: schedule.rev,
      name: schedule.name,
      kind: schedule.kind === "ANOMALY" ? "ANOMALY" : "SCHEDULE",
      templateId: schedule.templateId || "",
      reportId: schedule.reportId || "",
      spec: schedule.spec || spec || defaultReportSpec(catalog?.agents[0]),
      recipients: (schedule.recipients || []).join(", "),
      cadence: schedule.cadence || "DAILY",
      hour: schedule.hour ?? 8,
      dayOfWeek: schedule.dayOfWeek ?? 1,
      dayOfMonth: schedule.dayOfMonth ?? 1,
      enabled: schedule.enabled,
      anomalyMetric: schedule.anomaly?.metric || "",
      anomalyComparator: schedule.anomaly?.comparator || "ABOVE",
      anomalyThreshold: Number(schedule.anomaly?.threshold ?? 0),
      anomalySeverity: schedule.anomaly?.severity || "warning",
    });
  };
  const submitScheduleEditor = () => runAction(async () => {
    if (!scheduleEditor) return;
    const recipients = scheduleEditor.recipients.split(/[,，\s]+/).map(item => item.trim()).filter(Boolean);
    const payload: any = {
      id: scheduleEditor.id || "",
      scheduleId: scheduleEditor.id || "",
      name: scheduleEditor.name,
      kind: scheduleEditor.kind,
      templateId: scheduleEditor.templateId,
      reportId: scheduleEditor.reportId,
      spec: scheduleEditor.spec,
      recipients,
      cadence: scheduleEditor.cadence,
      hour: scheduleEditor.hour,
      dayOfWeek: scheduleEditor.dayOfWeek,
      dayOfMonth: scheduleEditor.dayOfMonth,
      enabled: scheduleEditor.enabled,
      anomaly: scheduleEditor.kind === "ANOMALY"
        ? {
            metric: scheduleEditor.anomalyMetric,
            comparator: scheduleEditor.anomalyComparator,
            threshold: scheduleEditor.anomalyThreshold,
            severity: scheduleEditor.anomalySeverity,
          }
        : null,
    };
    await api("report-schedules/save", payload, scheduleEditor.rev);
    setScheduleEditor(undefined);
    await loadHistory(runPage);
    setNotice("定时 / 异常任务已保存，将按接收人的当前权限执行");
  });
  const deleteSchedule = (schedule: ReportSchedule) => {
    if (!window.confirm(`确定删除任务“${schedule.name}”吗？`)) return;
    void runAction(async () => {
      await api("report-schedules/delete", { id: schedule.id, scheduleId: schedule.id }, schedule.rev);
      await loadHistory(runPage);
      setNotice("任务已删除");
    });
  };
  // A notification's schedule can be absent (schedule_id is nullable and cascades on
  // delete), and the subscription endpoint requires a scheduleId, so the toggle is
  // only offered for notifications that still reference a schedule.
  const markNotificationRead = (notification: any) => runAction(async () => {
    const id = notification.notificationId || notification.id;
    await api("report-notifications/read", { id, notificationId: id });
    setNotifications(current => current.map(item =>
      (item.notificationId || item.id) === id ? { ...item, status: "READ", readAt: new Date().toISOString() } : item
    ));
    setNotificationUnread(current => Math.max(0, current - 1));
    setMetrics((current: any) => current ? { ...current, unreadNotifications: Math.max(0, (current.unreadNotifications || 0) - 1) } : current);
    setNotice("通知已标记为已读");
  });
  const markAllNotificationsRead = () => runAction(async () => {
    const result = await api("report-notifications/read-all", {});
    const readAt = new Date().toISOString();
    setNotifications(current => current.map(item => item.status === "UNREAD" ? { ...item, status: "READ", readAt } : item));
    setNotificationUnread(0);
    setMetrics((current: any) => current ? { ...current, unreadNotifications: 0 } : current);
    setNotice(result.readCount > 0 ? `已将 ${result.readCount} 条通知标记为已读` : "没有需要标记的未读通知");
  });
  const toggleNotificationSubscription = (notification: any) => runAction(async () => {
    const scheduleId = notification.scheduleId;
    if (!scheduleId) throw Error("该通知没有关联的定时任务，无法调整订阅");
    const subscribed = notification.subscribed !== false;
    await api("report-notifications/subscription", { scheduleId, enabled: !subscribed });
    // The override is keyed by schedule, so every notification of that schedule
    // flips together rather than only the row that was clicked.
    setNotifications(current => current.map(item =>
      item.scheduleId === scheduleId ? { ...item, subscribed: !subscribed } : item
    ));
    setNotice(subscribed ? "已取消该定时任务的订阅" : "已恢复该定时任务的订阅");
  });

  const toggleSchedule = (schedule: ReportSchedule) => runAction(async () => {
    const payload: any = {
      id: schedule.id,
      scheduleId: schedule.id,
      name: schedule.name,
      kind: schedule.kind,
      templateId: schedule.templateId || "",
      reportId: schedule.reportId || "",
      spec: schedule.spec,
      recipients: schedule.recipients || [],
      cadence: schedule.cadence,
      hour: schedule.hour,
      dayOfWeek: schedule.dayOfWeek,
      dayOfMonth: schedule.dayOfMonth,
      enabled: !schedule.enabled,
      anomaly: schedule.anomaly && Object.keys(schedule.anomaly || {}).length ? schedule.anomaly : null,
    };
    await api("report-schedules/save", payload, schedule.rev);
    await loadHistory(runPage);
    setNotice(schedule.enabled ? "任务已停用" : "任务已启用");
  });

  if (loading) {
    return <div className="report-center"><LoadingPanel text="正在加载报表中心…" /></div>;
  }
  if (!catalog && error) {
    return (
      <div className="report-center">
        <PanelError title="报表中心加载失败" message={error} onRetry={() => void runAction(async () => { setLoading(true); await loadCatalog(); setLoading(false); })} />
      </div>
    );
  }

  const templateListProps = {
    templates,
    selectedId: selectedTemplateId,
    busy,
    canReview,
    onSelect: (template: ReportTemplateSummary) => void handleUseTemplate(template),
    onCopy: (template: ReportTemplateSummary) => void handleCopyTemplate(template),
    onEdit: openEditTemplate,
    onDelete: deleteTemplate,
    onCreate: openCreateTemplate,
    onCreateConversation: () => openCreateTemplate("conversation"),
    onPublish: publishTemplate,
    onReview: reviewTemplate,
    onLoadVersions: loadTemplateVersions,
    onRefresh: () => void runAction(loadTemplates),
    // Gated per-template on canPublish inside ReportTemplateList, mirroring the
    // backend check (report_template_can(row, a, "PUBLISH")) rather than the coarser
    // console-wide canManage, so a department publisher keeps access without org.manage.
    onManageGrants: openGrantEditor,
  };

  return (
    <div className="report-center">
      <div className="feedback-region" aria-live="polite">
        {error && <p role="alert" className="enterprise-error"><span>{error}</span></p>}
        {!error && notice && <p role="status" className="enterprise-notice">{notice}</p>}
        {generating && <span className="feedback-loading" role="status">正在按当前权限生成报表，请稍候…</span>}
      </div>
      <div className="agent-subtabs report-center-tabs" role="tablist" aria-label="报表中心">
        <button type="button" role="tab" aria-selected={tab === "workbench"} className={tab === "workbench" ? "active" : ""} onClick={() => setTab("workbench")}><BarChart3 />报表工作台</button>
        <button type="button" role="tab" aria-selected={tab === "reports"} className={tab === "reports" ? "active" : ""} onClick={() => setTab("reports")}><FileSpreadsheet />我的报表 <span>{myTotal}</span></button>
        <button type="button" role="tab" aria-selected={tab === "templates"} className={tab === "templates" ? "active" : ""} onClick={() => setTab("templates")}><Layers3 />模板管理 <span>{templates.length}</span></button>
        <button type="button" role="tab" aria-selected={tab === "history"} className={tab === "history" ? "active" : ""} onClick={() => setTab("history")}><Clock3 />生成与导出记录</button>
      </div>

      {tab === "workbench" && (<>
        <div className="report-workbench-toolbar">
          <div><strong>{selectedTemplate?.name || "自由报表"}</strong><small>{currentRun ? "权限内真实数据预览" : "选择模板或输入需求开始分析"}</small></div>
          <div className="report-workbench-toolbar-actions"><button type="button" aria-expanded={templateSidebarOpen} onClick={() => setTemplateSidebarOpen(!templateSidebarOpen)}><Layers3 />{templateSidebarOpen ? "收起模板库" : "展开模板库"}</button><button type="button" aria-expanded={configOpen} onClick={() => setConfigOpen(!configOpen)}><SlidersHorizontal />{configOpen ? "收起配置" : "配置报表"}</button></div>
        </div>
        <div className={"report-workbench" + (configOpen ? " config-open" : " config-closed") + (templateSidebarOpen ? "" : " templates-closed")}>
          {templateSidebarOpen && <aside className="report-template-sidebar card">
            <div className="report-sidebar-head">
              <h3><Layers3 />模板栏</h3>
              <small>仅展示当前账号可查看和使用的模板</small>
            </div>
            <ReportTemplateList {...templateListProps} compact />
          </aside>}
          <div className="report-main-column">
            <ReportDesigner
              question={question}
              setQuestion={setQuestion}
              catalog={catalog}
              selectedTemplate={selectedTemplate}
              spec={spec}
              busy={busy}
              generating={generating}
              hasRun={!!currentRun}
              onGenerate={handleGenerate}
              onPreview={handlePreview}
              onUseTemplate={selectedTemplate ? () => void handleUseTemplate(selectedTemplate) : undefined}
              onNewReport={handleNewReport}
              onCopyTemplate={selectedTemplate ? () => void handleCopyTemplate(selectedTemplate) : undefined}
              onRefreshRun={currentRun ? handlePreview : undefined}
            />
            <ReportViewer
              run={currentRun}
              busy={busy || generating}
              loadDatasetPage={async (page, pageSize) => currentRun ? api<any>(`reports/runs/${currentRun.runId}/dataset?page=${page}&pageSize=${pageSize}`) : { rows: [] }}
              onRefresh={currentRun ? handlePreview : undefined}
              storageOptions={storageOptions}
              onExport={currentRun ? ((fileType, exportId, storageBackend) => void runAction(async () => {
                if (exportId) {
                  const file = await downloadReportExport(`/api/v1/report-exports/${exportId}/download`);
                  saveTextFile(file.csv, file.filename || `report.${fileType.toLowerCase()}`);
                  setNotice("已下载预览对应的导出文件");
                  void loadHistory(runPage);
                } else {
                  await handleExport(currentRun.runId, fileType, storageBackend || "");
                }
              })) : undefined}
              loadPreview={currentRun ? ((fileType, storageBackend) => api<ExportPreviewPayload>(`reports/runs/${currentRun.runId}/export-preview`, { fileType, ...(storageBackend ? { storageBackend } : {}) })) : undefined}
              onSaveReport={spec ? openSaveReport : undefined}
              onSaveTemplate={openCreateTemplate}
              onDrilldown={handleDrilldown}
            />
          </div>
          {configOpen && <aside className="report-config-drawer"><ReportConfigPanel
            catalog={catalog}
            spec={spec}
            setSpec={setSpec}
            selectedTemplate={selectedTemplate}
            onPreview={handlePreview}
            busy={busy || generating}
          /></aside>}
        </div>
      </>)}

      {tab === "reports" && (
        <section className="report-my-reports">
          <div className="report-history-head">
            <div>
              <span className="eyebrow">我保存的数据视图</span>
              <h2><FileSpreadsheet />我的报表</h2>
              <p>保存的报表定义会按当前权限刷新获取最新数据；模板修改不会改变历史生成记录。</p>
            </div>
            <div className="report-my-filters">
              <label className="report-search-box"><Search /><input aria-label="搜索我的报表" value={myQuery} onChange={event => { setMyQuery(event.target.value); setMyPage(1); void loadMyReports(1, event.target.value, myStatus).catch(reason => setError(errorInfo(reason).message)); }} placeholder="搜索名称或说明" /></label>
              <select aria-label="筛选报表状态" value={myStatus} onChange={event => { setMyStatus(event.target.value); setMyPage(1); void loadMyReports(1, myQuery, event.target.value).catch(reason => setError(errorInfo(reason).message)); }}>
                <option value="">全部状态</option>
                <option value="ACTIVE">正常</option>
                <option value="DISABLED">已停用</option>
                <option value="ARCHIVED">已归档</option>
              </select>
            </div>
          </div>
          <div className="report-saved-grid">
            {myReports.map(report => (
              <article className="report-card report-saved-card" key={report.id}>
                <div className="report-card-head">
                  <h4><FileSpreadsheet />{report.name}</h4>
                  <span className={"badge " + reportStateTone(report.status)}>{reportStateLabel(report.status)}</span>
                </div>
                <p>{report.description || "暂无说明"}</p>
                <div className="report-template-meta">
                  {report.businessType && <span>类型 {report.businessType}</span>}
                  {report.templateId && <span>来源模板 v{report.templateVersion}</span>}
                  <span>更新 {report.updatedAt || "—"}</span>
                  {report.lastRun && <span>最近状态 {reportStateLabel(report.lastRun.state)}</span>}
                </div>
                <div className="report-row-actions">
                  <button type="button" onClick={() => openMyReport(report)}><Eye />打开</button>
                  <button type="button" disabled={busy} onClick={() => void refreshMyReport(report)}><RefreshCw />刷新数据</button>
                  <button type="button" disabled={!report.lastRunId || busy} onClick={() => exportFromSaved(report)}><Download />导出</button>
                  <button type="button" onClick={() => reportFromSavedToTemplate(report)}><FileText />另存为模板</button>
                  <button type="button" onClick={() => { if (report.lastRunId) { setTab("history"); setRunFilters({ q: "", state: "", page: 1 }); void loadHistory(1, "", ""); } }}><Clock3 />历史</button>
                  <button type="button" className="danger" disabled={busy} onClick={() => deleteMyReport(report)}><Trash2 />删除</button>
                </div>
                {report.lastRun?.errorMessage && ["FAILED", "PERMISSION_DENIED"].includes(report.lastRun.state) && (
                  <small className="report-cell-error">最近一次失败：{report.lastRun.errorMessage}</small>
                )}
              </article>
            ))}
            {!myReports.length && (
              <Empty title="还没有保存的报表">
                在“报表工作台”生成结果后，点击“保存为我的报表”，即可持续刷新并查看历史。
              </Empty>
            )}
          </div>
          <div className="report-pagination">
            <button type="button" disabled={myPage <= 1} onClick={() => void loadMyReports(myPage - 1).catch(reason => setError(errorInfo(reason).message))}><ChevronLeft />上一页</button>
            <span>{myPage} / {myPageCount} · 共 {myTotal} 份</span>
            <button type="button" disabled={myPage >= myPageCount} onClick={() => void loadMyReports(myPage + 1).catch(reason => setError(errorInfo(reason).message))}>下一页<ChevronRight /></button>
          </div>
        </section>
      )}

      {tab === "templates" && (
        <section className="report-template-management">
          <div className="report-history-head">
            <div>
              <span className="eyebrow">模板只描述分析方式</span>
              <h2><Layers3 />模板管理</h2>
              <p>个人模板创建即可使用；提交部门发布后由部门负责人审核；系统模板由管理员维护。模板本身不会授予 Agent 或数据权限。</p>
            </div>
          </div>
          <ReportTemplateList {...templateListProps} />
        </section>
      )}

      {tab === "history" && (
        <ReportHistory
          runs={runs}
          exports={exportsRows}
          schedules={schedules}
          metrics={metrics}
          notifications={notifications}
          notificationUnread={notificationUnread}
          busy={busy}
          loading={historyLoading}
          error={historyError}
          canManageSchedules={canManage}
          filters={runFilters}
          pagination={runPagination}
          onFiltersChange={next => {
            setRunFilters(next);
            void loadHistory(next.page, next.q, next.state);
          }}
          onRefresh={() => void loadHistory(runPage, runFilters.q, runFilters.state)}
          onOpenRun={runId => void openRun(runId)}
          onDownloadExport={row => void downloadExistingExport(row)}
          onCancelRun={cancelRun}
          onCompare={(runId, baseRunId) => void compareRun(runId, baseRunId)}
          onCreateSchedule={openScheduleEditor}
          onDeleteSchedule={deleteSchedule}
          onToggleSchedule={schedule => void toggleSchedule(schedule)}
          onReadNotification={notification => void markNotificationRead(notification)}
          onReadAllNotifications={() => void markAllNotificationsRead()}
          onToggleNotificationSubscription={notification => void toggleNotificationSubscription(notification)}
        />
      )}

      {templateEditor && (
        <Modal title={templateEditor.id ? "编辑报表模板" : "新建报表模板"} close={closeTemplateWorkspace}>
          <div className="template-creation-workspace">
            {!templateEditor.id && <div className="template-creation-modes" role="tablist" aria-label="模板创建方式">
              <button type="button" role="tab" aria-selected={templateMode === "conversation"} className={templateMode === "conversation" ? "active" : ""} onClick={() => { setTemplateMode("conversation"); void loadRecentDrafts(); }}><Sparkles />对话生成</button>
              <button type="button" role="tab" aria-selected={templateMode === "manual"} className={templateMode === "manual" ? "active" : ""} onClick={() => { setManualApplyAfterSave(false); setTemplateMode("manual"); }}><SlidersHorizontal />手动设计</button>
            </div>}
            {templateMode === "conversation" ? <TemplateConversation
              editor={templateEditor}
              draft={draft}
              messages={draftMessages}
              input={draftInput}
              phase={draftPhase}
              error={draftError}
              canManage={canManage}
              recentDrafts={recentDrafts}
              onResumeDraft={resumeServerDraft}
              onEditorChange={setTemplateEditor}
              onInput={setDraftInput}
              onGenerate={() => void generateDraft()}
              onRegenerate={() => void generateDraft()}
              onStop={stopDraftGeneration}
              onEditApply={editDraftForApply}
              onApply={() => void submitDraftApply()}
              onCancel={closeTemplateWorkspace}
              onManual={() => { setManualApplyAfterSave(false); setTemplateMode("manual"); }}
            /> : <VisualReportTemplateEditor
              value={templateEditor}
              catalog={catalog}
              canManage={canManage}
              busy={busy}
              submitLabel={manualApplyAfterSave ? "保存并应用" : "保存模板"}
              onChange={setTemplateEditor}
              onPreview={() => void previewTemplateEditor()}
              onSubmit={() => void submitTemplateEditor(manualApplyAfterSave)}
              onCancel={closeTemplateWorkspace}
            />}
          </div>
        </Modal>
      )}

      {savedEditor && (
        <Modal title={savedEditor.id ? "更新我的报表" : "保存为我的报表"} close={() => setSavedEditor(undefined)}>
          <form className="enterprise-form" onSubmit={event => { event.preventDefault(); void submitSaveReport(); }}>
            <label>报表名称<input required maxLength={120} value={savedEditor.name} onChange={event => setSavedEditor({ ...savedEditor, name: event.target.value })} /></label>
            <label>说明<textarea rows={2} maxLength={1000} value={savedEditor.description} onChange={event => setSavedEditor({ ...savedEditor, description: event.target.value })} /></label>
            <label>业务类型<input maxLength={60} value={savedEditor.businessType} onChange={event => setSavedEditor({ ...savedEditor, businessType: event.target.value })} placeholder="如：销售月度分析" /></label>
            <small>保存的是受控报表定义；刷新时会按当时权限重新获取最新数据。</small>
            <div className="actions end">
              <button type="button" onClick={() => setSavedEditor(undefined)}>取消</button>
              <button type="submit" className="primary" disabled={busy}><Save />{busy ? "保存中…" : "保存报表"}</button>
            </div>
          </form>
        </Modal>
      )}

      {scheduleEditor && (
        <Modal title={scheduleEditor.id ? "编辑定时 / 异常任务" : "新建定时 / 异常任务"} close={() => setScheduleEditor(undefined)}>
          <form className="enterprise-form" onSubmit={event => { event.preventDefault(); void submitScheduleEditor(); }}>
            <div className="form-grid">
              <label>任务名称<input required maxLength={120} value={scheduleEditor.name} onChange={event => setScheduleEditor({ ...scheduleEditor, name: event.target.value })} /></label>
              <label>任务类型
                <select value={scheduleEditor.kind} onChange={event => setScheduleEditor({ ...scheduleEditor, kind: event.target.value as any })}>
                  <option value="SCHEDULE">定时报表</option>
                  <option value="ANOMALY">异常检查 Agent</option>
                </select>
              </label>
            </div>
            <div className="form-grid">
              <label>执行周期
                <select value={scheduleEditor.cadence} onChange={event => setScheduleEditor({ ...scheduleEditor, cadence: event.target.value })}>
                  <option value="DAILY">每日</option>
                  <option value="WEEKLY">每周</option>
                  <option value="MONTHLY">每月</option>
                </select>
              </label>
              <label>执行小时（0-23）<input type="number" min={0} max={23} value={scheduleEditor.hour} onChange={event => setScheduleEditor({ ...scheduleEditor, hour: Number(event.target.value) })} /></label>
            </div>
            <div className="form-grid">
              <label>星期（0=周日，用于每周任务）<input type="number" min={0} max={6} value={scheduleEditor.dayOfWeek} onChange={event => setScheduleEditor({ ...scheduleEditor, dayOfWeek: Number(event.target.value) })} /></label>
              <label>日期（1-28，用于每月任务）<input type="number" min={1} max={28} value={scheduleEditor.dayOfMonth} onChange={event => setScheduleEditor({ ...scheduleEditor, dayOfMonth: Number(event.target.value) })} /></label>
            </div>
            <label>接收人员（登录账号，逗号分隔；留空时使用任务创建人）
              <input value={scheduleEditor.recipients} onChange={event => setScheduleEditor({ ...scheduleEditor, recipients: event.target.value })} placeholder="sales, finance" />
              <small>主动任务会使用每个接收人自己的当前权限与数据范围，不会复用创建人的权限。</small>
            </label>
            {scheduleEditor.kind === "ANOMALY" && (
              <>
                <div className="form-grid">
                  <label>检查指标
                    <select value={scheduleEditor.anomalyMetric} onChange={event => setScheduleEditor({ ...scheduleEditor, anomalyMetric: event.target.value })}>
                      {scheduleEditor.spec.metrics.map(metric => <option key={metric.code} value={metric.code}>{metric.code}</option>)}
                    </select>
                  </label>
                  <label>触发规则
                    <select value={scheduleEditor.anomalyComparator} onChange={event => setScheduleEditor({ ...scheduleEditor, anomalyComparator: event.target.value })}>
                      <option value="ABOVE">高于阈值</option>
                      <option value="BELOW">低于阈值</option>
                      <option value="CHANGE_PCT_ABOVE">环比变化高于阈值（%）</option>
                      <option value="CHANGE_PCT_BELOW">环比变化低于阈值（%）</option>
                    </select>
                  </label>
                </div>
                <div className="form-grid">
                  <label>阈值<input type="number" step="any" value={scheduleEditor.anomalyThreshold} onChange={event => setScheduleEditor({ ...scheduleEditor, anomalyThreshold: Number(event.target.value) })} /></label>
                  <label>级别
                    <select value={scheduleEditor.anomalySeverity} onChange={event => setScheduleEditor({ ...scheduleEditor, anomalySeverity: event.target.value })}>
                      <option value="info">提示</option>
                      <option value="warning">警告</option>
                      <option value="critical">严重</option>
                    </select>
                  </label>
                </div>
              </>
            )}
            <label className="check"><input type="checkbox" checked={scheduleEditor.enabled} onChange={event => setScheduleEditor({ ...scheduleEditor, enabled: event.target.checked })} />启用任务</label>
            <div className="actions end">
              <button type="button" onClick={() => setScheduleEditor(undefined)}>取消</button>
              <button type="submit" className="primary" disabled={busy}><Save />保存任务</button>
            </div>
          </form>
        </Modal>
      )}

      {compareResult && (
        <Modal title="报表版本对比" close={() => setCompareResult(undefined)}>
          <div className="report-compare">
            <p>对比运行 <code>{compareResult.currentRunId.slice(0, 8)}</code> 与基准运行 <code>{compareResult.baseRunId.slice(0, 8)}</code>{compareResult.specChanged ? "（两次 Spec 不同，请结合口径查看）" : ""}</p>
            <div className="report-table-scroll">
              <table className="report-table">
                <thead><tr><th>指标</th><th>基准值</th><th>当前值</th><th>变化</th><th>变化率</th></tr></thead>
                <tbody>
                  {(compareResult.metrics || []).map((metric: any) => (
                    <tr key={metric.code}>
                      <td>{metric.label || metric.code}{metric.available === false ? "（无法对比）" : ""}</td>
                      <td>{formatReportValue(metric.base, metric.unit, metric.currency)}</td>
                      <td>{formatReportValue(metric.current, metric.unit, metric.currency)}</td>
                      <td>{formatReportValue(metric.delta, metric.unit, metric.currency)}</td>
                      <td>{metric.available === false ? "不可用" : metric.deltaPercent || "—"}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <div className="actions end"><button type="button" className="primary" onClick={() => setCompareResult(undefined)}>关闭</button></div>
          </div>
        </Modal>
      )}

      {grantEditor && (
        <Modal title={`模板授权 · ${grantEditor.templateName}`} close={() => setGrantEditor(undefined)}>
          <div className="enterprise-form">
            <p>授权只控制该模板本身的查看、使用、复制、编辑与发布，不会授予 Agent 或数据权限；数据范围仍由组织授权与行列权限决定。</p>
            <div className="report-table-scroll">
              <table className="report-table">
                <caption>已授予的对象</caption>
                <thead><tr><th>对象类型</th><th>授权对象</th><th>部门</th><th>操作</th><th>授权人</th><th>操作</th></tr></thead>
                <tbody>
                  {(grantEditor.grants || []).map((grant: any) => (
                    <tr key={grant.id}>
                      <td>{grant.subjectType === "USER" ? "人员" : grant.subjectType === "ROLE" ? "角色" : "部门"}</td>
                      <td><code>{grant.subjectId}</code></td>
                      <td>{grant.department || "—"}</td>
                      <td>{(grant.actions || []).join("、") || "—"}</td>
                      <td>{grant.grantedBy || "—"}</td>
                      <td><div className="report-row-actions">
                        <button type="button" disabled={busy} onClick={() => editGrant(grant)}><Pencil />编辑</button>
                        <button type="button" className="danger" disabled={busy} onClick={() => deleteGrant(grant)}><Trash2 />撤销</button>
                      </div></td>
                    </tr>
                  ))}
                  {!(grantEditor.grants || []).length && <tr><td colSpan={6} className="report-table-empty">暂无显式授权，仅模板归属与管理员可管理。</td></tr>}
                </tbody>
              </table>
            </div>
            <form className="report-grant-form" onSubmit={event => { event.preventDefault(); void submitGrant(); }}>
              <label>对象类型
                <select aria-label="授权对象类型" disabled={!!grantEditor.grantId} value={grantEditor.subjectType} onChange={event => setGrantEditor({ ...grantEditor, subjectType: event.target.value as any, subjectId: "" })}>
                  <option value="USER">人员</option>
                  <option value="ROLE">角色</option>
                  <option value="DEPARTMENT">部门</option>
                </select>
              </label>
              <label>授权对象
                {grantEditor.subjectType === "USER" && orgSubjects.members.length ? (
                  <select aria-label="授权人员" disabled={!!grantEditor.grantId} value={grantEditor.subjectId} onChange={event => setGrantEditor({ ...grantEditor, subjectId: event.target.value })}>
                    <option value="">请选择人员</option>
                    {orgSubjects.members.map((member: any) => <option key={`${member.subject}-${member.department}`} value={member.subject}>{member.subject}（{member.department}）</option>)}
                  </select>
                ) : grantEditor.subjectType === "ROLE" && orgSubjects.roles.length ? (
                  <select aria-label="授权角色" disabled={!!grantEditor.grantId} value={grantEditor.subjectId} onChange={event => setGrantEditor({ ...grantEditor, subjectId: event.target.value })}>
                    <option value="">请选择角色</option>
                    {orgSubjects.roles.map((role: any) => <option key={role.id} value={role.id}>{role.name || role.id}</option>)}
                  </select>
                ) : grantEditor.subjectType === "DEPARTMENT" ? (
                  <input aria-label="授权部门" required disabled={!!grantEditor.grantId} maxLength={120} value={grantEditor.subjectId} onChange={event => setGrantEditor({ ...grantEditor, subjectId: event.target.value })} placeholder="部门标识" />
                ) : (
                  <input aria-label="授权对象" required disabled={!!grantEditor.grantId} maxLength={120} value={grantEditor.subjectId} onChange={event => setGrantEditor({ ...grantEditor, subjectId: event.target.value })} placeholder="授权对象" />
                )}
              </label>
              <span className="report-grant-legend">允许操作</span>
                <div className="report-grant-actions">
                  {["VIEW", "USE", "COPY", "EDIT", "PUBLISH"].map(action => (
                    <label key={action} className="report-grant-action">
                      <input type="checkbox" aria-label={`授权操作 ${action}`} checked={grantEditor.actions.includes(action)} onChange={event => setGrantEditor({
                        ...grantEditor,
                        actions: event.target.checked
                          ? [...grantEditor.actions, action]
                          : grantEditor.actions.filter(item => item !== action),
                      })} />
                      {{ VIEW: "查看", USE: "使用", COPY: "复制", EDIT: "编辑", PUBLISH: "发布" }[action]}
                    </label>
                  ))}
                </div>
              <small>非管理员只能在本部门内授权，且授权对象必须是本部门的有效人员或角色。编辑既有授权时对象不可更改，如需换对象请先撤销再新增。</small>
              <div className="actions end">
                <button type="button" onClick={() => setGrantEditor(undefined)}>关闭</button>
                <button type="submit" className="primary" disabled={busy}><Users />{busy ? "保存中…" : grantEditor.grantId ? "更新授权" : "保存授权"}</button>
              </div>
            </form>
          </div>
        </Modal>
      )}

      {drilldown && (
        <Modal title={`钻取明细 · ${drilldown.dimension} = ${drilldown.value}`} close={() => setDrilldown(undefined)}>
          <div className="report-drilldown">
            <p>按当前权限重新校验后返回的受控明细，共 {drilldown.result.totalRows} 行（显示前 {drilldown.result.rows?.length || 0} 行）。</p>
            <div className="report-table-scroll">
              <table className="report-table">
                <thead>
                  <tr>{(drilldown.result.schema || []).map((column: any) => <th key={column.key}>{column.label || column.key}</th>)}</tr>
                </thead>
                <tbody>
                  {(drilldown.result.rows || []).map((row: any, index: number) => (
                    <tr key={index}>
                      {(drilldown.result.schema || []).map((column: any) => <td key={column.key}>{formatReportCell(row[column.key])}</td>)}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <div className="actions end"><button type="button" className="primary" onClick={() => setDrilldown(undefined)}>关闭</button></div>
          </div>
        </Modal>
      )}
    </div>
  );
}
