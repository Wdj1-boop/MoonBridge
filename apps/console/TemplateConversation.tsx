import { useEffect, useRef, useState } from "react";
import {
  ArrowLeft,
  Bot,
  Check,
  CircleCheck,
  ChevronDown,
  FileText,
  History,
  LoaderCircle,
  Pencil,
  RefreshCw,
  Send,
  ShieldCheck,
  SlidersHorizontal,
  Sparkles,
  Square,
  User,
  WandSparkles,
} from "lucide-react";
import { Empty, LoadingPanel, PanelWarning } from "./elements";
import { ReportViewer } from "./ReportViewer";
import type { ReportRun, ReportSpec } from "./report";
import type { VisualTemplateEditorValue } from "./VisualReportTemplateEditor";

export type TemplateDraftPhase = "IDLE" | "PLANNING" | "RUNNING" | "READY" | "PARTIAL" | "NEEDS_INPUT" | "FAILED" | "PERMISSION_DENIED" | "CANCELLED" | "APPLYING";
export type TemplateDraftMessage = { id: string; role: "user" | "agent"; content: string };
export type TemplateDraft = {
  draftId: string;
  runId: string;
  canApply?: boolean;
  revision: number;
  sourcePrompt: string;
  instruction: string;
  spec: ReportSpec;
  previewRun: ReportRun;
  plannerMode?: string;
  degraded?: boolean;
  notice?: string;
};

const generating = (phase: TemplateDraftPhase) => phase === "PLANNING" || phase === "RUNNING";

function GenerationSteps({ phase }: { phase: TemplateDraftPhase }) {
  const steps = ["理解模板需求", "匹配权限内 Agent", "生成并校验模板结构", "生成真实数据预览"];
  const active = phase === "PLANNING" ? 0 : phase === "RUNNING" ? 3 : 4;
  return <ol className="template-generation-steps" aria-label="模板生成进度">
    {steps.map((step, index) => <li key={step} className={index < active ? "done" : index === active ? "active" : ""}>
      {index < active ? <CircleCheck /> : index === active ? <LoaderCircle className="spin" /> : <span className="template-step-dot" />}
      <span>{step}</span>
    </li>)}
  </ol>;
}

export function TemplateConversation({
  editor,
  draft,
  messages,
  input,
  phase,
  error,
  canManage,
  recentDrafts,
  onResumeDraft,
  onEditorChange,
  onInput,
  onGenerate,
  onRegenerate,
  onStop,
  onEditApply,
  onApply,
  onCancel,
  onManual,
}: {
  editor: VisualTemplateEditorValue;
  draft?: TemplateDraft;
  messages: TemplateDraftMessage[];
  input: string;
  phase: TemplateDraftPhase;
  error: string;
  canManage: boolean;
  recentDrafts?: Array<{ draftId: string; status: string; revision: number; sourcePrompt: string; instruction: string }>;
  onResumeDraft?: (draftId: string) => void;
  onEditorChange: (value: VisualTemplateEditorValue) => void;
  onInput: (value: string) => void;
  onGenerate: () => void;
  onRegenerate: () => void;
  onStop: () => void;
  onEditApply: () => void;
  onApply: () => void;
  onCancel: () => void;
  onManual: () => void;
}) {
  const messageEnd = useRef<HTMLDivElement>(null);
  const [mobileView, setMobileView] = useState<"chat" | "draft">("chat");
  const [recentOpen, setRecentOpen] = useState(false);
  const draftStatusLabel = (status: string) => ({
    PLANNING: "排队生成中", RUNNING: "生成/预览中", READY: "可应用", PARTIAL: "部分成功",
    NEEDS_INPUT: "待补充", PERMISSION_DENIED: "权限不足", FAILED: "生成失败", CANCELLED: "已取消", APPLIED: "已应用",
  } as Record<string, string>)[status] || status;
  const busy = generating(phase);
  const applying = phase === "APPLYING";
  const ready = !!draft && draft.canApply !== false && phase !== "PARTIAL" && !busy && !applying;
  useEffect(() => { messageEnd.current?.scrollIntoView({ block: "nearest" }); }, [messages.length, phase]);
  useEffect(() => { if (phase === "READY") setMobileView("draft"); }, [phase, draft?.revision]);
  return <form className="template-conversation" onSubmit={event => { event.preventDefault(); if (draft) onRegenerate(); else onGenerate(); }}>
    <div className="template-conversation-mobile-tabs" role="tablist" aria-label="对话模板生成视图">
      <button type="button" role="tab" aria-selected={mobileView === "chat"} className={mobileView === "chat" ? "active" : ""} onClick={() => setMobileView("chat")}>需求对话</button>
      <button type="button" role="tab" aria-selected={mobileView === "draft"} className={mobileView === "draft" ? "active" : ""} onClick={() => setMobileView("draft")}>模板预览{draft ? ` · v${draft.revision}` : ""}</button>
    </div>
    <div className="template-conversation-grid" data-mobile-view={mobileView}>
      <section className="template-chat-panel" aria-label="模板需求对话">
        <div className="template-chat-head"><div><span className="eyebrow">模板 Agent</span><h3><Sparkles />描述你想要的报表</h3></div><span className="badge blue"><ShieldCheck />权限内生成</span></div>
        <div className="template-chat-messages" role="log" aria-live="polite" aria-label="模板生成对话记录">
          {!!recentDrafts?.length && onResumeDraft && <div className="template-recent-drafts">
          <button type="button" className="template-recent-toggle" aria-expanded={recentOpen} onClick={() => setRecentOpen(open => !open)}>
            <History /><span>最近服务端草案（{recentDrafts.length}）</span><ChevronDown className={recentOpen ? "open" : ""} />
          </button>
          {recentOpen && <ul>{recentDrafts.map(item => <li key={item.draftId}>
            <button type="button" disabled={busy || applying} onClick={() => onResumeDraft(item.draftId)}>
              <span><strong>{(item.instruction || item.sourcePrompt || "未命名需求").slice(0, 28)}</strong><small>{draftStatusLabel(item.status)} · v{item.revision}</small></span>
              <span className="template-recent-resume">恢复</span>
            </button>
          </li>)}</ul>}
        </div>}
        {messages.map(message => <article className={"template-chat-message " + message.role} key={message.id}>
            <span className="template-chat-avatar">{message.role === "agent" ? <Bot /> : <User />}</span>
            <div><strong>{message.role === "agent" ? "模板 Agent" : "你"}</strong><p>{message.content}</p></div>
          </article>)}
          <div ref={messageEnd} />
        </div>
        {busy && <GenerationSteps phase={phase} />}
        {error && <p className="template-conversation-error" role="alert">{error}</p>}
        {draft?.notice ? <PanelWarning message={draft.notice} /> : draft?.degraded && <PanelWarning message="当前模型服务不可用，本草案由后端确定性规则生成。你可以继续编辑，或稍后重新生成。" />}
        {(phase === "PARTIAL" || draft?.previewRun.state === "PARTIAL") && <PanelWarning message="预览包含获取失败的指标，当前只能调整或保存草稿，不能直接应用为正式模板。" />}
        <div className="template-chat-composer">
          {!draft && !busy && <div className="template-prompt-suggestions">
            <button type="button" onClick={() => onInput("创建销售月度分析模板，统计订单量、订单金额和已入账毛利，按月展示趋势，按客户排名，并保留订单明细")}>销售月度分析</button>
            <button type="button" onClick={() => onInput("创建出货分析模板，统计出货单量，按月展示趋势，并保留出货明细")}>出货趋势分析</button>
          </div>}
          <label>{draft ? "修改意见" : "模板需求"}<textarea rows={3} maxLength={3000} value={input} disabled={applying} onChange={event => onInput(event.target.value)} placeholder={draft ? "例如：增加出货单量，去掉饼图，其他配置保持不变" : "例如：创建销售月度分析模板，展示订单趋势、客户排名和订单明细"} /></label>
          <div className="template-chat-composer-actions">
            <small>{input.length}/3000 · 只会使用当前账号已授权的 Agent 和能力</small>
            {busy ? <button type="button" className="danger" onClick={event => { event.preventDefault(); event.stopPropagation(); onStop(); }}><Square />停止生成</button> : <button type="submit" className="primary" disabled={!input.trim() || applying}>{draft ? <RefreshCw /> : <Send />}{draft ? "生成新版本" : "生成模板"}</button>}
          </div>
        </div>
      </section>

      <section className={"template-draft-panel " + (ready ? "template-draft-ready" : "")} aria-label="模板草案预览">
        <div className="template-draft-head"><div><span className="eyebrow">真实数据预览</span><h3><FileText />{draft ? editor.name || "未命名模板" : "模板草案"}</h3></div>{draft && <span className="badge green">草案 v{draft.revision}</span>}</div>
        {draft ? <>
          <div className="template-draft-basic">
            <label>模板名称<input required maxLength={120} value={editor.name} disabled={applying} onChange={event => onEditorChange({ ...editor, name: event.target.value })} /></label>
            <label>使用说明<textarea rows={2} maxLength={1000} value={editor.description} disabled={applying} onChange={event => onEditorChange({ ...editor, description: event.target.value })} /></label>
            <label>模板类型<select value={editor.ownerType} disabled={applying} onChange={event => onEditorChange({ ...editor, ownerType: event.target.value })}><option value="PERSONAL">个人模板（仅自己可用）</option>{canManage && <option value="DEPARTMENT">部门模板（本部门可使用）</option>}{canManage && <option value="SYSTEM">系统模板（按授权范围）</option>}</select></label>
          </div>
          {busy && <div className="template-draft-refreshing" role="status"><RefreshCw className="spin" />正在生成新版本，当前草案保持不变</div>}
          <ReportViewer run={draft.previewRun} busy={busy} showHeader={false} loadDatasetPage={async (page, pageSize) => ({ rows: (draft.previewRun.dataset?.rows || []).slice((page - 1) * pageSize, page * pageSize) })} />
        </> : busy ? <LoadingPanel text="模板 Agent 正在生成草案，请稍候…" /> : <Empty title="模板草案将在这里生成" actions={<button type="button" onClick={onManual}><SlidersHorizontal />改为手动设计</button>}>描述业务目标、指标、维度和图表形式，系统会生成可编辑的模板与真实数据预览。</Empty>}
      </section>
    </div>
    <div className="template-conversation-actions">
      <div><button type="button" data-modal-cancel onClick={onCancel}><ArrowLeft />取消/返回</button><button type="button" onClick={onManual}><SlidersHorizontal />手动设计</button></div>
      <div><button type="button" disabled={!draft || busy || applying} onClick={onRegenerate}><WandSparkles />重新生成</button><button type="button" disabled={!ready || applying} onClick={onEditApply}><Pencil />编辑后应用</button><button type="button" className="primary" disabled={!ready || applying} onClick={onApply}><Check />{applying ? "正在应用…" : "直接应用"}</button></div>
    </div>
  </form>;
}
