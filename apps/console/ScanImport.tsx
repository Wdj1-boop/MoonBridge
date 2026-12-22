import { useState } from "react";
import { Bot, CheckCircle2, Download, FileJson, ListChecks, LoaderCircle, Network, ShieldCheck, Upload } from "lucide-react";
import { Modal, navigateTabs } from "./elements";
import { documentText } from "./documents";
import { RemoteScan } from "./RemoteScan";

type Api = <T = any>(path: string, body?: unknown) => Promise<T>;
const pretty = (value: unknown) => JSON.stringify(value, null, 2);

export function ScanImport({ api, onApplied }: { api: Api; onApplied: () => Promise<void> }) {
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState("");
  const [file, setFile] = useState<File>();
  const [importId, setImportId] = useState("");
  const [draft, setDraft] = useState<any>();
  const [published, setPublished] = useState<any>();
  const [tab, setTab] = useState<"interfaces" | "agents">("interfaces");
  const [error, setError] = useState("");
  const run = async (kind: string, work: () => Promise<void>) => {
    if (busy) return;
    setBusy(kind);
    setError("");
    try { await work(); } catch (cause: any) { setError(cause?.message || "操作失败"); } finally { setBusy(""); }
  };
  const download = () => run("download", async () => {
    const rules = await api("integration/scan-rules");
    const url = URL.createObjectURL(new Blob([rules.content], { type: rules.mediaType }));
    const anchor = document.createElement("a");
    anchor.href = url;
    anchor.download = rules.fileName;
    anchor.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  });
  const parseDocument = () => run("parse", async () => {
    if (!file) return;
    const content = (await documentText(file)).trim();
    if (!content) throw Error("文档中没有可解析的内容");
    if (content.length > 60000) throw Error("扫描文档不能超过 60000 字符，请按服务拆分后导入");
    const result = await api("integration/document-import", { fileName: file.name, content });
    setImportId(result.importId);
    setDraft(result.draft);
  });
  const apply = () => run("apply", async () => {
    const result = await api("integration/document-import/apply", { id: importId, draft });
    setPublished(result);
    setDraft(undefined);
    await onApplied();
  });
  const updateInterface = (index: number, patch: Record<string, unknown>) => {
    setDraft((current: any) => ({ ...current, interfaces: current.interfaces.map((row: any, position: number) => position === index ? { ...row, ...patch } : row) }));
  };
  const toggleRole = (index: number, role: string) => {
    const roles = draft.interfaces[index].roles || [];
    updateInterface(index, { roles: roles.includes(role) ? roles.filter((item: string) => item !== role) : [...roles, role] });
  };
  const interfaceName = (id: string) => draft?.interfaces.find((row: any) => row.id === id)?.name || id;
  const reviewRemote = (result: { importId: string; draft: any }) => {
    setImportId(result.importId);
    setDraft(result.draft);
    setPublished(undefined);
    setOpen(true);
  };
  return <>
    <RemoteScan api={api} onReview={reviewRemote} />
    <button onClick={download} disabled={!!busy}><Download />{busy === "download" ? "正在准备" : "规则下载"}</button>
    <button onClick={() => { setOpen(true); setPublished(undefined); }}><Upload />导入扫描文档</button>
    {error && !open && <p role="alert" className="enterprise-error">{error}</p>}
    {open && <Modal title="外部项目扫描与应用生成" close={() => setOpen(false)}>
      <div className="scan-import-workflow" aria-busy={!!busy}>
        <div className="scan-stepper"><span className="done"><CheckCircle2 />下载规则</span><span className={draft || published ? "done" : "active"}><FileJson />AI 解析</span><span className={published ? "done" : draft ? "active" : ""}><ShieldCheck />审核发布</span></div>
        {error && <p role="alert" className="enterprise-error">{error}</p>}
        {!draft && !published && <div className="scan-upload-stage">
          <section className="scan-rule-summary"><Network /><div><h3>让 Codex / Claude Code 生成标准文档</h3><p>先下载规则并交给外部大模型扫描项目，再上传生成的 JSON 或接口文档。规则明确禁止扫描密钥和生产数据。</p></div></section>
          <label className="scan-file-picker"><FileJson /><strong>{file ? file.name : "选择扫描文档"}</strong><small>{file ? `${(file.size / 1024).toFixed(1)} KiB · 点击可重新选择` : "支持 JSON、TXT、Markdown、PDF、DOCX，按单个服务导入"}</small><input type="file" aria-label="扫描文档" accept=".json,.txt,.md,.markdown,.pdf,.docx" onChange={event => setFile(event.target.files?.[0])} /></label>
          <div className="scan-upload-hints"><span><ShieldCheck />模型只负责解析，后端重新校验契约</span><span><Bot />每个服务只生成协调、执行、汇总 Agent</span></div>
          <div className="actions end"><button onClick={() => setOpen(false)}>取消</button><button className="primary" disabled={!file || !!busy} onClick={parseDocument}>{busy === "parse" ? <LoaderCircle className="spin" /> : <Upload />}{busy === "parse" ? "AI 正在解析文档…" : "调用大模型解析"}</button></div>
        </div>}
        {draft && <div className="scan-draft-stage">
          <section className="scan-service-summary"><div><span className="eyebrow">PARSED SERVICE</span><h3>审核服务与访问边界</h3><p>{draft.interfaces.length} 个接口已按服务归并为 3 个 Agent，没有逐接口创建 Agent。</p></div><span className="badge amber">待管理员发布</span></section>
          {draft.analysisWarning && <p className="remote-scan-notice" role="status">{draft.analysisWarning}</p>}
          <div className="form-grid"><label>服务名称<input value={draft.service.name} onChange={event => setDraft({ ...draft, service: { ...draft.service, name: event.target.value } })} /></label><label>服务 Base URL<input value={draft.service.baseUrl} onChange={event => setDraft({ ...draft, service: { ...draft.service, baseUrl: event.target.value } })} /></label></div>
          <div className="agent-subtabs" role="tablist" onKeyDown={navigateTabs} aria-label="导入预览"><button role="tab" tabIndex={tab === "interfaces" ? 0 : -1} className={tab === "interfaces" ? "active" : ""} aria-selected={tab === "interfaces"} onClick={() => setTab("interfaces")}><ShieldCheck />接口与用户权限 <span>{draft.interfaces.length}</span></button><button role="tab" tabIndex={tab === "agents" ? 0 : -1} className={tab === "agents" ? "active" : ""} aria-selected={tab === "agents"} onClick={() => setTab("agents")}><Bot />Agent 与编排 <span>{draft.application.steps.length}</span></button></div>
          {tab === "interfaces" && <div className="scan-interface-list">{draft.interfaces.map((row: any, index: number) => <article key={row.id} className="scan-interface-card">
            <div className="scan-interface-head"><div><strong>{row.name}</strong><small>{row.module} · {row.capability} · {row.method} {row.path}</small></div><span className={"badge " + (row.action === "read" ? "blue" : "amber")}>{row.action === "read" ? "只读" : "写预检"}</span></div>
            <p className="scan-interface-description">{row.description || "暂无用说明，请管理员补充后再发布。"}</p>
            <div className="scan-permission-grid"><div className="scan-permission-name"><span>访问权限</span><strong>{row.name}权限</strong><small>决定哪些角色可以使用这个功能</small></div><fieldset><legend>可分配的角色模板</legend><label className="check"><input type="checkbox" checked={(row.roles || []).includes("employee")} onChange={() => toggleRole(index, "employee")} />业务人员</label><label className="check"><input type="checkbox" checked={(row.roles || []).includes("manager")} onChange={() => toggleRole(index, "manager")} />部门负责人</label></fieldset></div>
            <details className="scope-technical"><summary>技术标识（高级）</summary><label>权限标识<input aria-label={`接口权限 ${row.name}`} value={row.scope} onChange={event => updateInterface(index, { scope: event.target.value })} /><small>仅用于系统权限匹配，普通用户无需修改。</small></label></details>
            <details><summary>查看接口契约</summary><div className="scan-contract"><section><h4>请求 Schema</h4><pre>{pretty(row.requestSchema)}</pre></section><section><h4>响应映射</h4><pre>{pretty(row.responseMapping)}</pre></section></div></details>
          </article>)}</div>}
          {tab === "agents" && <div className="scan-agent-stage"><section className="scan-agent-grid">{draft.agents.map((agent: any) => <article key={agent.id}><Bot /><strong>{agent.name}</strong><small>{agent.role} · {agent.scopes.length} 项能力</small></article>)}</section><section className="scan-app-summary"><div><ListChecks /><div><h3>{draft.application.name}</h3><p>{draft.application.description}</p></div></div>{draft.application.steps.length ? <ol>{draft.application.steps.map((step: any, index: number) => <li key={`${step.interfaceId}-${index}`}><span>{index + 1}</span><div><strong>{interfaceName(step.interfaceId)}</strong><small>{draft.agents.find((agent: any) => agent.id === step.agentId)?.name} · 参数在执行时按用户任务生成</small></div></li>)}</ol> : <p>未生成固定步骤，运行时将依据权限内接口自主编排。</p>}</section></div>}
          <div className="scan-publish-note"><ShieldCheck /><p>发布会同步接口、Agent、角色模板和编排应用。当前管理员获得本应用权限用于验收；其他员工不会被自动授权，仍需在组织权限中分配角色。Bearer 凭证需另行配置。</p></div>
          <div className="actions end"><button onClick={() => setDraft(undefined)}>重新选择文档</button><button className="primary" disabled={!!busy} onClick={apply}>{busy === "apply" ? <LoaderCircle className="spin" /> : <ShieldCheck />}{busy === "apply" ? "正在发布…" : "确认发布应用"}</button></div>
        </div>}
        {published && <div className="scan-published"><CheckCircle2 /><h3>应用已生成并发布</h3><p>{published.interfaces} 个接口、3 个服务级 Agent 和 1 个编排应用已写入项目。接口权限仍按人员、客户端和 Agent 的交集执行。</p><div className="scan-published-id"><small>服务 ID</small><code>{published.serviceId}</code></div><button className="primary" onClick={() => setOpen(false)}>完成</button></div>}
      </div>
    </Modal>}
  </>;
}
