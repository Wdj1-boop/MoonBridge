import { useEffect, useState } from "react";
import { Bot, CheckCircle2, Code2, FileBarChart, LoaderCircle, Play, Plus, ShieldCheck, Sparkles } from "lucide-react";
import { Empty, LoadingPanel } from "./elements";
import { errorMessage, fmt, type Actor } from "./model";

type Api = <T = any>(path: string, body?: unknown) => Promise<T>;
type Props = { tab: string; api: Api; me: Actor };
const pretty = (value: unknown) => JSON.stringify(value, null, 2);
const wait = (ms: number) => new Promise(resolve => setTimeout(resolve, ms));
const toolStatus: Record<string, string> = { SANDBOX_QUEUED: "沙箱验证中", SANDBOX_FAILED: "沙箱未通过", TEMPORARY_ACTIVE: "临时可用", PENDING_APPROVAL: "待独立审核", PROJECT_ACTIVE: "通用工具", REJECTED: "已驳回", SUSPENDED: "已停用" };

async function pollRun(api: Api, runId: string) {
  for (let index = 0; index < 160; index++) {
    const run = await api(`runs/${runId}`);
    if (["COMPLETED", "FAILED", "INVALIDATED", "PARTIAL"].includes(run.state)) {
      if (run.state !== "COMPLETED") throw Error(run.result?.error || run.error || "任务执行失败");
      return run;
    }
    await wait(200);
  }
  throw Error("任务仍在执行，请稍后刷新查看");
}

async function pollReport(api: Api, reportId: string) {
  for (let index = 0; index < 160; index++) {
    const report = await api(`reports/runs/${reportId}`);
    if (["COMPLETED", "FAILED"].includes(report.status)) {
      if (report.status === "FAILED") throw Error(report.error || "报表执行失败");
      return report;
    }
    await wait(200);
  }
  throw Error("报表仍在执行，请稍后刷新查看");
}

function Notice({ error, notice, busy }: { error: string; notice: string; busy: boolean }) {
  return <div aria-live="polite">{busy && <p role="status"><LoaderCircle className="spin" /> 正在执行安全校验与任务…</p>}{error && <p role="alert" className="enterprise-error">{error}</p>}{notice && <p role="status" className="enterprise-notice">{notice}</p>}</div>;
}

export function InnovationPage({ tab, api, me }: Props) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const run = async (work: () => Promise<void>, success: string) => {
    setBusy(true); setError(""); setNotice("");
    try { await work(); setNotice(success); } catch (reason) { setError(errorMessage(reason)); } finally { setBusy(false); }
  };
  return tab === "动态工具"
    ? <ToolPool api={api} me={me} busy={busy} error={error} notice={notice} run={run} />
    : <ReportStudio api={api} me={me} busy={busy} error={error} notice={notice} run={run} />;
}

function ToolPool({ api, me, busy, error, notice, run }: { api: Api; me: Actor; busy: boolean; error: string; notice: string; run: (work: () => Promise<void>, success: string) => Promise<void> }) {
  const [tools, setTools] = useState<any[]>();
  const [goal, setGoal] = useState("");
  const [selected, setSelected] = useState<any>();
  const [input, setInput] = useState("{}");
  const [output, setOutput] = useState<any>();
  const load = async () => setTools(await api("tools"));
  useEffect(() => { void run(load, ""); }, []);
  const generate = () => run(async () => {
    const queued = await api("tools/generate", { goal });
    await pollRun(api, queued.runId);
    setGoal(""); await load();
  }, "临时代码工具已通过只读沙箱验证");
  const invoke = () => run(async () => {
    const queued = await api("tools/invoke", { toolId: selected.id, input: JSON.parse(input || "{}"), sessionId: `console-${selected.id}` });
    const result = await pollRun(api, queued.runId);
    setOutput(result.result); await load();
  }, "工具调用完成，结果与审计证据已保存");
  const review = (tool: any, decision: "approve" | "reject") => run(async () => {
    await api("tools/review", { toolId: tool.id, decision, comment: decision === "approve" ? "沙箱证据、只读权限与调用频率已复核" : "请修改后重新生成并验证" });
    await load();
  }, decision === "approve" ? "工具已归档至部门通用工具池" : "工具申请已驳回");
  const suspend = (tool: any) => run(async () => { await api("tools/suspend", { toolId: tool.id, comment: "由工具负责人或授权管理员停用" }); await load(); }, "工具已停用，后续调用将被拒绝");
  const revalidate = (tool: any) => run(async () => { const queued = await api("tools/revalidate", { toolId: tool.id }); await pollRun(api, queued.runId); await load(); }, "新契约已重新验证；原归档工具需再次独立审核");
  return <div className="enterprise-page"><div className="enterprise-page-head"><div><span className="eyebrow">AI GENERATED · SANDBOX VERIFIED</span><h2><Code2 />动态工具池</h2><p>大模型仅生成受限工具 DSL；真实只读沙箱调用通过后，才能临时使用。</p></div></div>
    <Notice error={error} notice={notice} busy={busy} />
    <section className="enterprise-card"><h3><Sparkles />运行时自研工具</h3><p>当现有能力不足时，描述目标和明确的业务参数。禁止 Shell、任意网络、文件访问和第三方依赖。</p><textarea rows={3} value={goal} onChange={event => setGoal(event.target.value)} placeholder="例如：创建 C-102 在 2026-11 的订单摘要工具，仅保留订单号并最多返回 5 行" /><div className="actions end"><button className="primary" disabled={busy || !goal.trim() || !me.model?.usable} onClick={generate}><Plus />生成并进入沙箱</button></div></section>
    {!tools && <LoadingPanel text="正在读取动态工具池…" />}
    {tools?.length === 0 && <Empty title="尚无动态工具">生成后可在本页查看沙箱报告、调用和审核状态。</Empty>}
    <div className="enterprise-grid">{tools?.map(tool => <article className="enterprise-card" key={tool.id}><div className="entity-head"><span className="entity-icon"><Bot /></span><div><strong>{tool.name}</strong><small>{tool.owner_name} · {tool.language} · v{tool.version || 1}</small></div><span className={"badge " + (["TEMPORARY_ACTIVE", "PROJECT_ACTIVE"].includes(tool.status) ? "green" : tool.status === "PENDING_APPROVAL" ? "amber" : "grey")}>{toolStatus[tool.status] || tool.status}</span></div><p>{tool.description}</p><div className="remote-config-facts"><div><dt>沙箱</dt><dd>{tool.sandbox_report?.passed ? "只读验证通过" : tool.sandbox_report?.error || "等待验证"}</dd></div><div><dt>成功调用</dt><dd>{tool.stats?.successfulCalls || 0} 次</dd></div><div><dt>依赖</dt><dd>无外部依赖</dd></div></div><div className="entity-actions"><button disabled={!["TEMPORARY_ACTIVE", "PENDING_APPROVAL", "PROJECT_ACTIVE"].includes(tool.status)} onClick={() => { setSelected(tool); setInput(pretty(tool.input || {})); setOutput(undefined); }}><Play />调用</button>{["SANDBOX_FAILED", "TEMPORARY_ACTIVE", "PENDING_APPROVAL", "PROJECT_ACTIVE"].includes(tool.status) && (tool.owner_name === me.name || me.rights.includes("publish")) && <button onClick={() => void revalidate(tool)}><ShieldCheck />重新验证</button>}{tool.status === "PENDING_APPROVAL" && me.rights.includes("publish") && tool.owner_name !== me.name && <><button className="primary" onClick={() => void review(tool, "approve")}><ShieldCheck />审核归档</button><button className="danger" onClick={() => void review(tool, "reject")}>驳回</button></>}{["TEMPORARY_ACTIVE", "PENDING_APPROVAL", "PROJECT_ACTIVE"].includes(tool.status) && (tool.owner_name === me.name || me.rights.includes("publish")) && <button className="danger" onClick={() => void suspend(tool)}>停用</button>}</div><details><summary>查看工具 DSL 与沙箱证据</summary><pre>{pretty({ code: tool.code, sandbox: tool.sandbox_report })}</pre></details></article>)}</div>
    {selected && <section className="enterprise-card"><h3>调用：{selected.name}</h3><label>调用输入（JSON）<textarea className="code-input" rows={6} value={input} onChange={event => setInput(event.target.value)} /></label><div className="actions end"><button className="primary" disabled={busy} onClick={invoke}><Play />通过权限网关调用</button></div>{output && <pre>{pretty(output)}</pre>}</section>}
  </div>;
}

function MetricCards({ section }: { section: any }) {
  return <div className="grid">{(section.metrics || []).map((metric: any) => <section key={metric.code}><small>{metric.code}</small><strong>{metric.amounts ? Object.entries(metric.amounts).map(([currency, value]) => `${value} ${currency}`).join(" / ") : `${metric.value ?? "—"}${metric.unit || ""}`}</strong><small>{metric.source}{metric.dateField ? ` · ${metric.dateField}` : ""}</small></section>)}</div>;
}

function ReportResult({ report }: { report: any }) {
  const result = report.result || {};
  return <section className="enterprise-card"><div className="entity-head"><span className="entity-icon"><FileBarChart /></span><div><strong>{result.title || report.name}</strong><small>{report.mode} · {fmt(report.finished || report.created)}</small></div><span className="badge green">数据已填充</span></div>{(result.sections || []).map((section: any) => <section key={section.id}><h3>{section.title}</h3>{section.kind === "metrics" ? <MetricCards section={section} /> : <div className="table-wrap"><table><thead><tr>{(section.columns || []).map((column: string) => <th key={column}>{column}</th>)}</tr></thead><tbody>{(section.rows || []).map((row: any, index: number) => <tr key={index}>{(section.columns || []).map((column: string) => <td key={column}>{String(row[column] ?? "—")}</td>)}</tr>)}</tbody></table></div>}<small>{section.evidenceRunId ? `证据任务 ${section.evidenceRunId}` : `来源接口 ${section.evidenceInterfaceId}`}</small></section>)}</section>;
}

function ReportStudio({ api, me, busy, error, notice, run }: { api: Api; me: Actor; busy: boolean; error: string; notice: string; run: (work: () => Promise<void>, success: string) => Promise<void> }) {
  const [templates, setTemplates] = useState<any[]>();
  const [runs, setRuns] = useState<any[]>([]);
  const [prompt, setPrompt] = useState("生成客户经营报表，包含订单、出货和毛利指标");
  const [input, setInput] = useState(pretty({ customerId: "C-102", month: "2026-11" }));
  const [current, setCurrent] = useState<any>();
  const [editorOpen, setEditorOpen] = useState(false);
  const [name, setName] = useState("自定义固定报表");
  const [definition, setDefinition] = useState(pretty({ title: "订单明细报表", sections: [{ id: "orders", title: "订单明细", kind: "table", interfaceId: "demo.sales.orders", input: { customerId: "$input.customerId", month: "$input.month" }, columns: ["orderId", "customerId", "department"] }] }));
  const load = async () => { const [templateData, runData] = await Promise.all([api("reports/templates"), api("reports/runs")]); setTemplates(templateData); setRuns(runData); };
  useEffect(() => { void run(load, ""); }, []);
  const generateFixed = (template: any) => run(async () => {
    const queued = await api("reports/runs", { templateId: template.id, input: JSON.parse(input) });
    setCurrent(await pollReport(api, queued.reportId)); await load();
  }, "固定模板报表已生成");
  const generateAi = () => run(async () => {
    const queued = await api("reports/generate", { prompt, input: JSON.parse(input) });
    setCurrent(await pollReport(api, queued.reportId)); await load();
  }, "AI 动态报表结构与数据查询计划已生成并执行");
  const saveTemplate = () => run(async () => { await api("reports/templates/save", { id: "", name, description: "管理员定义的固定模板", definition: JSON.parse(definition) }); setEditorOpen(false); await load(); }, "固定模板已保存");
  const toggleTemplate = (template: any) => run(async () => { await api("reports/templates/status", { templateId: template.id, action: template.status === "disabled" ? "enable" : "disable" }); await load(); }, template.status === "disabled" ? "模板已重新启用" : "模板已停用，历史报表仍按当前权限可读");
  return <div className="enterprise-page"><div className="enterprise-page-head"><div><span className="eyebrow">FIXED TEMPLATE + AI GENERATED</span><h2><FileBarChart />双模报表引擎</h2><p>固定模板与 AI 动态结构共用受限查询计划、权限裁剪和结果证据。</p></div>{me.rights.includes("catalog") && <button onClick={() => setEditorOpen(!editorOpen)}><Plus />配置固定模板</button>}</div><Notice error={error} notice={notice} busy={busy} />
    <section className="enterprise-card"><h3>报表输入</h3><p>所有区块通过 <code>$input.字段</code> 引用本次输入；模型不能生成 SQL 或任意数据源。</p><textarea className="code-input" rows={4} value={input} onChange={event => setInput(event.target.value)} /></section>
    {editorOpen && <section className="enterprise-card"><h3>固定模板配置</h3><label>模板名称<input value={name} onChange={event => setName(event.target.value)} /></label><label>模板定义（JSON）<textarea className="code-input" rows={12} value={definition} onChange={event => setDefinition(event.target.value)} /></label><div className="actions end"><button className="primary" onClick={saveTemplate}><CheckCircle2 />校验并保存</button></div></section>}
    <section className="enterprise-card"><h3><Sparkles />AI 动态报表</h3><textarea rows={3} value={prompt} onChange={event => setPrompt(event.target.value)} placeholder="描述财务、客户、订单或物料维度，实际可选维度来自权限内元数据" /><div className="actions end"><button className="primary" disabled={busy || !prompt.trim() || !me.model?.usable} onClick={generateAi}><Sparkles />生成结构并填充数据</button></div></section>
    <h3>固定模板</h3>{!templates && <LoadingPanel text="正在读取报表模板…" />}<div className="enterprise-grid">{templates?.filter(template => template.mode === "FIXED").map(template => <article className="enterprise-card" key={template.id}><div className="entity-head"><span className="entity-icon"><FileBarChart /></span><div><strong>{template.name}</strong><small>{template.definition.sections.length} 个报表区块 · {template.status === "disabled" ? "已停用" : "已启用"}</small></div><span className="entity-actions"><button className="primary" disabled={busy || template.status === "disabled"} onClick={() => void generateFixed(template)}><Play />生成</button>{me.rights.includes("catalog") && <button className={template.status === "disabled" ? "" : "danger"} onClick={() => void toggleTemplate(template)}>{template.status === "disabled" ? "启用" : "停用"}</button>}</span></div><p>{template.description}</p><details><summary>查看模板结构</summary><pre>{pretty(template.definition)}</pre></details></article>)}</div>
    {current && <ReportResult report={current} />}
    <h3>最近报表</h3>{runs.length === 0 && <Empty title="尚无报表任务">选择固定模板或使用 AI 生成。</Empty>}<div className="run-list">{runs.map(report => <button className="run-row" key={report.id} onClick={() => setCurrent(report)}><FileBarChart /><span><strong>{report.name}</strong><small>{report.mode} · {fmt(report.created)}</small></span><span className={"badge " + (report.status === "COMPLETED" ? "green" : report.status === "FAILED" ? "red" : "amber")}>{report.status}</span></button>)}</div>
  </div>;
}
