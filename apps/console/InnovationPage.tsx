import { useEffect, useState } from "react";
import { Bot, Code2, LoaderCircle, Play, Plus, ShieldCheck, Sparkles } from "lucide-react";
import { Empty, LoadingPanel } from "./elements";
import { errorMessage, type Actor } from "./model";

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

function Notice({ error, notice, busy }: { error: string; notice: string; busy: boolean }) {
  return <div aria-live="polite">{busy && <p role="status"><LoaderCircle className="spin" /> 正在执行安全校验与任务…</p>}{error && <p role="alert" className="enterprise-error">{error}</p>}{notice && <p role="status" className="enterprise-notice">{notice}</p>}</div>;
}

export function InnovationPage({ api, me }: Props) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const run = async (work: () => Promise<void>, success: string) => {
    setBusy(true); setError(""); setNotice("");
    try { await work(); setNotice(success); } catch (reason) { setError(errorMessage(reason)); } finally { setBusy(false); }
  };
  return <ToolPool api={api} me={me} busy={busy} error={error} notice={notice} run={run} />;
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
