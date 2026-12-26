import { useEffect, useMemo, useState } from "react";
import { Bot, CheckCircle2, ChevronRight, FileCode2, FolderGit2, LoaderCircle, Network, Play, Plus, Save, Server, ShieldCheck, Trash2, X } from "lucide-react";
import { Modal, navigateTabs } from "./elements";
import { errorMessage } from "./model";
import { SshHostKeyTrust } from "./SshHostKeyTrust";

type Api = <T = any>(path: string, body?: unknown) => Promise<T>;
const blank = { id: "", name: "", description: "", sourceType: "git_ssh", host: "", port: 22, username: "", repository: "", rootPath: ".", repoRef: "main", baseUrl: "", authType: "none", knownHosts: "", privateKey: "", includeRules: [], excludeRules: ["node_modules", "dist", "build", "target"], enabled: true };
const stageLabels: Record<string, string> = { queued: "排队中", fetching: "获取快照", analyzing: "AI 分析", review: "成功", completed: "成功", failed: "失败", cancelled: "已取消" };
const resultLabels: Record<string, string> = { empty: "暂无有效结果", review: "待审核", published: "已发布", updated: "有更新", disabled: "已停用" };
const sourceLabels: Record<string, string> = { git_ssh: "Git SSH", sftp: "SFTP", local: "本地目录", t100_adapter: "T100 适配器", t100_metadata: "T100 元数据（SQL*Plus）", t100_webservice: "T100 WebService" };
const pageSize = 10;

function JobDetail({ data, review }: { data: any; review: (job: any) => void }) {
  const job = data.job || {};
  const draft = job.draft;
  return <div className="remote-job-detail-content"><div className="remote-job-detail-title"><div><span className="eyebrow">执行详情</span><h3>{data.name || "远程项目"}</h3><small>#{job.id?.slice(0, 12)}</small></div><span className={"badge " + (job.status === "review" || job.status === "completed" ? "green" : job.status === "failed" ? "red" : "blue")}>{stageLabels[job.status] || job.status}</span></div><div className="remote-detail-metrics"><span>阶段 <b>{job.stage || "—"}</b></span><span>文件 <b>{job.files_scanned ?? 0}</b></span><span>接口 <b>{job.interfaces_found ?? 0}</b></span><span>快照 <code>{job.commit_sha?.slice(0, 10) || job.snapshot_hash?.slice(0, 10) || "—"}</code></span></div>{job.error && <p role="alert" className="enterprise-error">{errorMessage(job.error)}</p>}<section><h4>执行信息</h4><div className="remote-detail-line"><span>开始时间</span><small>{job.started || job.created || "—"}</small></div><div className="remote-detail-line"><span>完成时间</span><small>{job.finished || "进行中"}</small></div></section>{draft?.analysisWarning && <p className="remote-scan-notice" role="status">{draft.analysisWarning}</p>}{draft && <section><h4>扫描草稿摘要</h4><div className="remote-detail-metrics"><span>服务 <b>{draft.service?.name || "—"}</b></span><span>接口 <b>{draft.interfaces?.length || 0}</b></span><span>Agent <b>{draft.agents?.length || 0}</b></span></div><div className="remote-detail-interface-list">{(draft.interfaces || []).map((row: any) => <div className="remote-detail-line" key={row.id}><div><strong>{row.name}</strong><small>{row.module} · {row.method} {row.path}</small></div><code>{row.scope}</code></div>)}</div></section>}<section><h4>文件证据</h4><div className="remote-evidence-list">{(job.evidence || []).slice(0, 30).map((file: any, index: number) => <div className="remote-detail-line" key={`${file.path}-${index}`}><span>{file.path}</span><small>{file.size ? `${file.size} B` : file.type || "证据"}</small></div>)}{!job.evidence?.length && <p className="remote-detail-muted">暂无可展示的文件证据</p>}</div></section>{job.status === "review" && <button className="primary" onClick={() => review(job)}>审核并调整权限</button>}</div>;
}

export function RemoteScan({ api, onReview }: { api: Api; onReview: (result: { importId: string; draft: any }) => void }) {
  const [open, setOpen] = useState(false);
  const [tab, setTab] = useState<"results" | "config" | "jobs">("results");
  const [sources, setSources] = useState<any[]>([]);
  const [jobs, setJobs] = useState<any[]>([]);
  const [results, setResults] = useState<any[]>([]);
  const [detail, setDetail] = useState<any>();
  const [jobDetail, setJobDetail] = useState<any>();
  const [selectedJobId, setSelectedJobId] = useState("");
  const [query, setQuery] = useState("");
  const [statusFilter, setStatusFilter] = useState("");
  const [sourceFilter, setSourceFilter] = useState("");
  const [page, setPage] = useState(1);
  const [editor, setEditor] = useState<any>();
  const [selected, setSelected] = useState("");
  const [repoRef, setRepoRef] = useState("");
  const [busy, setBusy] = useState("");
  const [hostKeyBusy, setHostKeyBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const load = async () => {
    const [sourceRows, jobRows, resultRows] = await Promise.all([api("integration/remote-sources"), api("integration/remote-scans"), api("integration/remote-results")]);
    const normalizedSources = Array.isArray(sourceRows) ? sourceRows : [];
    const normalizedJobs = Array.isArray(jobRows) ? jobRows : [];
    setSources(normalizedSources);
    setJobs(normalizedJobs);
    setResults(Array.isArray(resultRows) ? resultRows : []);
    setSelected(current => normalizedSources.some((row: any) => row.id === current) ? current : normalizedSources.find((row: any) => row.enabled)?.id || normalizedSources[0]?.id || "");
  };
  useEffect(() => { if (open) void load().catch(cause => setError(errorMessage(cause))); }, [open]);
  useEffect(() => {
    if (!open || !jobs.some(job => ["queued", "fetching", "analyzing"].includes(job.status))) return;
    const timer = setInterval(() => { void load().catch(cause => setError(errorMessage(cause))); }, 800);
    return () => clearInterval(timer);
  }, [open, jobs]);
  const run = async (kind: string, work: () => Promise<void>) => {
    if (busy || hostKeyBusy) return;
    setBusy(kind); setError(""); setNotice("");
    try { await work(); } catch (cause: any) { setError(errorMessage(cause)); } finally { setBusy(""); }
  };
  const save = () => run("save", async () => {
    const rows = await api("integration/remote-sources/save", editor);
    const normalized = Array.isArray(rows) ? rows : [];
    setSources(normalized);
    const saved = normalized.find((row: any) => row.name === editor.name);
    setSelected(saved?.id || editor.id);
    setEditor(undefined);
    setTab("config");
    setNotice("远程项目配置已保存，私钥不会回显");
  });
  const test = (source: any) => run("test", async () => {
    const result = await api("integration/remote-sources/test", { id: source.id });
    if (!result.healthy) throw Error(result.error || "连接测试失败");
    setNotice(`连接成功：识别 ${result.filesScanned} 个文件、${result.interfacesFound} 个接口`);
    await load();
  });
  const start = () => run("scan", async () => {
    const result = await api("integration/remote-scans", { sourceId: selected, repoRef });
    setNotice(result.existing ? "该服务已有扫描任务，已定位到现有执行记录" : "扫描任务已创建，结果页将保留同一服务记录");
    setTab("results");
    setJobs(current => [{ id: result.jobId, sourceId: selected, status: "queued", stage: "等待扫描 Worker", filesScanned: 0, interfacesFound: 0 }, ...current]);
    await load();
  });
  const openJobDetail = (job: any) => run("job-detail", async () => {
    setSelectedJobId(job.id);
    setJobDetail(await api(`integration/remote-scans/${job.id}`));
  });
  const review = (job: any) => run("review", async () => {
    const result = await api(`integration/remote-scans/${job.id}`);
    if (!result.job?.draft) throw Error("扫描草稿尚未生成");
    onReview({ importId: result.job.importId, draft: result.job.draft });
    setOpen(false);
  });
  const reviewResult = (result: any) => run("review", async () => {
    const data = result.latestJobId ? await api(`integration/remote-scans/${result.latestJobId}`) : await api(`integration/remote-results/${result.id}`);
    const draft = data.job?.draft || data.draft;
    const importId = data.job?.importId || data.importId;
    if (!draft || !importId) throw Error("当前服务还没有可审核的扫描草稿");
    onReview({ importId, draft });
    setOpen(false);
  });
  const openDetail = (result: any) => run("detail", async () => setDetail(await api(`integration/remote-results/${result.id}`)));
  const updateResultStatus = (result: any, action: string) => run("status", async () => { await api("integration/remote-results/status", { id: result.id, action }); await load(); });
  const filteredResults = useMemo(() => results.filter(result => {
    const text = `${result.serviceName} ${result.serviceKey} ${result.sourceName}`.toLowerCase();
    return (!query || text.includes(query.toLowerCase())) && (!statusFilter || result.resultStatus === statusFilter) && (!sourceFilter || result.sourceId === sourceFilter);
  }), [results, query, statusFilter, sourceFilter]);
  const filteredJobs = useMemo(() => jobs.filter(job => {
    const text = `${job.sourceName} ${job.id} ${job.stage}`.toLowerCase();
    return (!query || text.includes(query.toLowerCase())) && (!statusFilter || job.status === statusFilter) && (!sourceFilter || job.sourceId === sourceFilter);
  }), [jobs, query, statusFilter, sourceFilter]);
  const filteredSources = useMemo(() => sources.filter(source => {
    const text = `${source.name} ${source.repository} ${source.root_path} ${source.host}`.toLowerCase();
    return (!query || text.includes(query.toLowerCase())) && (!statusFilter || (statusFilter === "enabled" ? source.enabled : statusFilter === "disabled" ? !source.enabled : source.health === statusFilter)) && (!sourceFilter || source.source_type === sourceFilter);
  }), [sources, query, statusFilter, sourceFilter]);
  const visibleResults = filteredResults.slice((page - 1) * pageSize, page * pageSize);
  const visibleJobs = filteredJobs.slice((page - 1) * pageSize, page * pageSize);
  const visibleSources = filteredSources.slice((page - 1) * pageSize, page * pageSize);
  const currentCount = tab === "results" ? filteredResults.length : tab === "jobs" ? filteredJobs.length : filteredSources.length;
  const rescanResult = (result: any) => run("scan", async () => {
    const data = await api("integration/remote-scans", { sourceId: result.sourceId, repoRef });
    setNotice(data.existing ? "该服务已有扫描任务" : "已重新扫描，仍更新同一服务结果");
    setTab("results");
    await load();
  });
  const source = sources.find(row => row.id === selected);
  const resultBadge = (value: string) => <span className={"badge " + (value === "published" ? "green" : value === "updated" ? "blue" : value === "empty" || value === "disabled" ? "grey" : "amber")}>{resultLabels[value] || value}</span>;
  const executionBadge = (value: string) => <span className={"badge " + (["completed", "review"].includes(value) ? "green" : value === "failed" ? "red" : value === "cancelled" ? "grey" : "amber")}>{stageLabels[value] || value}</span>;
  const pagination = <div className="remote-pagination"><button disabled={page <= 1} onClick={() => setPage(page - 1)}>上一页</button><span>{page} / {Math.max(1, Math.ceil(currentCount / pageSize))} · 共 {currentCount} 条</span><button disabled={page >= Math.ceil(currentCount / pageSize)} onClick={() => setPage(page + 1)}>下一页</button></div>;
  const launchControls = source && <div className="remote-scan-launch"><label>扫描分支 / Tag / Commit<input value={repoRef} onChange={event => setRepoRef(event.target.value)} placeholder={source.repo_ref || "main"} disabled={source.source_type !== "git_ssh"} /></label><div className="remote-scan-target"><small>将要扫描</small><strong>{source.name}</strong><span>{source.root_path}</span></div><button className="primary" disabled={!source.enabled || !!busy} onClick={start}>{busy === "scan" ? <LoaderCircle className="spin" /> : <Play />}开始扫描项目</button></div>;
  return <>
    <button className="primary" onClick={() => setOpen(true)}><FolderGit2 />远程项目扫描</button>
    {open && <Modal title="远程项目扫描与自主解析" close={() => setOpen(false)}>
      <div className="remote-scan-workspace">
        <div className="remote-scan-intro"><div><span className="eyebrow">受控远程连接</span><h3>一次配置，自动读取、解析并生成应用</h3><p>SSH 凭据只保存在远程连接器中，大模型不接触私钥，也不能执行任意 Shell 或项目代码。</p></div><button onClick={() => { setTab("config"); setEditor({ ...blank }); }}><Plus />配置项目</button></div>
        {error && <p role="alert" className="enterprise-error">{error}</p>}
        {notice && <p role="status" className="remote-scan-notice"><CheckCircle2 />{notice}</p>}
        <div className="remote-scan-tabs" role="tablist" onKeyDown={navigateTabs} aria-label="远程扫描工作区"><button role="tab" tabIndex={tab === "results" ? 0 : -1} aria-selected={tab === "results"} className={tab === "results" ? "active" : ""} onClick={() => setTab("results")}><Network />扫描结果 <span>{results.length}</span></button><button role="tab" tabIndex={tab === "config" ? 0 : -1} aria-selected={tab === "config"} className={tab === "config" ? "active" : ""} onClick={() => setTab("config")}><Server />扫描配置 <span>{sources.length}</span></button><button role="tab" tabIndex={tab === "jobs" ? 0 : -1} aria-selected={tab === "jobs"} className={tab === "jobs" ? "active" : ""} onClick={() => setTab("jobs")}><Bot />执行记录 <span>{jobs.length}</span></button></div>
        <div className="remote-filter-bar"><label>搜索<input value={query} onChange={event => { setQuery(event.target.value); setPage(1); }} placeholder={tab === "results" ? "服务、模块或来源" : tab === "config" ? "配置名称、仓库或目录" : "服务、任务编号或阶段"} /></label><label>状态<select value={statusFilter} onChange={event => { setStatusFilter(event.target.value); setPage(1); }}><option value="">全部状态</option>{tab === "results" ? Object.entries(resultLabels).map(([key, value]) => <option value={key} key={key}>{value}</option>) : tab === "jobs" ? Object.entries(stageLabels).map(([key, value]) => <option value={key} key={key}>{value}</option>) : <><option value="enabled">启用</option><option value="disabled">停用</option><option value="ready">连接正常</option><option value="error">连接失败</option><option value="unknown">未测试</option></>}</select></label><label>{tab === "config" ? "连接类型" : "来源配置"}<select value={sourceFilter} onChange={event => { setSourceFilter(event.target.value); setPage(1); }}><option value="">全部来源</option>{tab === "config" ? Object.entries(sourceLabels).map(([key, value]) => <option value={key} key={key}>{value}</option>) : sources.map(row => <option value={row.id} key={row.id}>{row.name}</option>)}</select></label><span className="remote-filter-count">{currentCount} 条记录</span></div>
        {tab === "results" && <section className="remote-results-section">
          <div className="remote-summary"><span>服务总数 <b>{results.length}</b></span><span>已发布 <b>{results.filter(row => row.resultStatus === "published").length}</b></span><span>待审核 <b>{results.filter(row => row.resultStatus === "review" || row.resultStatus === "updated").length}</b></span><span>执行失败 <b>{results.filter(row => row.latestStatus === "failed").length}</b></span></div>
          <div className="remote-result-table">
            <div className="remote-result-row header"><span>服务</span><span>结果状态</span><span>接口 / Agent</span><span>当前版本</span><span>最近执行</span><span>操作</span></div>
            {visibleResults.map(result => <div className="remote-result-row" key={result.serviceKey}>
              <div className="remote-result-service"><strong>{result.serviceName}</strong><small>{result.sourceName} · {result.serviceKey}</small></div>
              <div>{resultBadge(result.resultStatus)}</div>
              <span>{result.interfacesFound} / {result.agentCount}</span>
              <code>{result.latestVersion ? result.latestVersion.slice(0, 10) : "—"}</code>
              <div className="remote-result-execution">{executionBadge(result.latestStatus)}<small>{result.latestStage}</small></div>
              <div className="remote-row-actions"><button onClick={() => openDetail(result)}>查看</button>{result.currentImportId && <button onClick={() => reviewResult(result)}>审核</button>}<button onClick={() => { setSelected(result.sourceId); setTab("config"); }}>配置</button><button onClick={() => rescanResult(result)}>重扫</button><button className={result.resultStatus === "disabled" ? "" : "danger"} onClick={() => updateResultStatus(result, result.resultStatus === "disabled" ? "enable" : "disable")}>{result.resultStatus === "disabled" ? "启用" : "停用"}</button></div>
            </div>)}
            {!visibleResults.length && <div className="remote-empty"><Network /><strong>暂无匹配的服务结果</strong><p>从“扫描配置”开始一次扫描，结果会按服务唯一归并。</p></div>}
          </div>
          {pagination}
        </section>}
        <div className="remote-scan-grid">
          {tab === "config" && <section className="remote-source-panel"><div className="remote-section-head"><div><Server /><h3>项目来源</h3></div><span>{sources.length} 个配置</span></div>
            <div className="remote-source-list">{visibleSources.map(row => <article key={row.id} className={selected === row.id ? "selected" : ""}>
              <button className="remote-source-select" onClick={() => { setSelected(row.id); setRepoRef(row.repo_ref); }}><FolderGit2 /><span><strong>{row.name}</strong><small>{row.source_type === "git_ssh" ? row.repository : row.source_type === "sftp" ? `${row.username}@${row.host}:${row.root_path}` : row.repository || row.root_path}</small></span><ChevronRight /></button>
              <div className="remote-source-meta"><span>{sourceLabels[row.source_type] || row.source_type}</span><span className={"badge " + (row.health === "ready" ? "green" : row.health === "error" ? "red" : "grey")}>{row.health === "ready" ? "连接正常" : row.health === "error" ? "连接失败" : "未测试"}</span></div>
              <div className="remote-source-hint">选择后在右侧管理</div>
            </article>)}
            {!sources.length && <div className="remote-empty"><Network /><strong>尚未配置远程项目</strong><p>添加 Git SSH 仓库或 SFTP 项目目录后即可扫描。手工文档导入仍可作为兜底。</p></div>}
            </div>

          </section>}
          {tab === "config" && <aside className="remote-config-detail-panel">{editor && <div className="remote-inline-editor"><form className="remote-source-form" onSubmit={event => { event.preventDefault(); void save(); }}><div className="form-grid"><label>配置名称<input required maxLength={100} value={editor.name} onChange={event => setEditor({ ...editor, name: event.target.value })} placeholder="例如：生产 ERP 项目" /></label><label>连接方式<select value={editor.sourceType} onChange={event => setEditor({ ...editor, sourceType: event.target.value, knownHosts: "" })}><option value="git_ssh">Git SSH 仓库（推荐）</option><option value="sftp">SFTP 项目目录</option><option value="local">本地演示目录</option><option value="t100_adapter">传统 ERP / T100 适配器</option><option value="t100_metadata">T100 数据库元数据（需 SQL*Plus）</option><option value="t100_webservice">T100 WebService / WSDL</option></select></label></div><label>业务说明<input value={editor.description} onChange={event => setEditor({ ...editor, description: event.target.value })} placeholder="服务用途，供 AI 分类归纳" /></label>{editor.sourceType === "git_ssh" && <div className="form-grid"><label>Git SSH 仓库<input required value={editor.repository} onChange={event => setEditor({ ...editor, repository: event.target.value, knownHosts: "" })} placeholder="git@gitlab.example.com:group/project.git" /></label><label>默认分支 / Tag<input value={editor.repoRef} onChange={event => setEditor({ ...editor, repoRef: event.target.value })} placeholder="main" /></label></div>}{["sftp", "t100_metadata"].includes(editor.sourceType) && <div className="form-grid three"><label>{editor.sourceType === "sftp" ? "SSH 主机" : "数据库主机"}<input required={editor.sourceType === "sftp" || !editor.rootPath.endsWith(".json")} value={editor.host} onChange={event => setEditor({ ...editor, host: event.target.value, knownHosts: "" })} placeholder="192.168.10.20" /></label><label>端口<input type="number" min="1" max="65535" value={editor.port} onChange={event => setEditor({ ...editor, port: Number(event.target.value), knownHosts: "" })} /></label><label>用户名<input required={editor.sourceType === "sftp" || !editor.rootPath.endsWith(".json")} value={editor.username} onChange={event => setEditor({ ...editor, username: event.target.value })} placeholder="readonly-scanner" /></label></div>}{["t100_adapter", "t100_webservice"].includes(editor.sourceType) && <label>{editor.sourceType === "t100_adapter" ? "T100 适配器地址" : "WSDL 地址"}<input required value={editor.repository} onChange={event => setEditor({ ...editor, repository: event.target.value })} placeholder={editor.sourceType === "t100_adapter" ? "http://127.0.0.1:3212" : "https://erp.example.com/service"} /></label>}{editor.sourceType === "t100_metadata" && <small className="permission-help">实时 Oracle 扫描仅在显式启用 SQL*Plus 的自定义 Worker 中可用；官方容器请使用元数据 JSON、WSDL 或 T100 适配器。</small>}{editor.sourceType === "t100_metadata" && !editor.rootPath.endsWith(".json") && <label>数据库服务名<input required value={editor.repository} onChange={event => setEditor({ ...editor, repository: event.target.value })} placeholder="T100P" /></label>}<div className="form-grid"><label>{editor.sourceType === "sftp" ? "远程项目绝对目录" : editor.sourceType === "t100_metadata" ? "Schema 或元数据 JSON 文件" : "项目内扫描目录"}<input required value={editor.rootPath} onChange={event => setEditor({ ...editor, rootPath: event.target.value })} placeholder={editor.sourceType === "sftp" ? "/opt/apps/erp" : editor.sourceType === "t100_metadata" ? "examples/t100-metadata.json" : "."} /></label><label>业务服务 Base URL<input required value={editor.baseUrl} onChange={event => setEditor({ ...editor, baseUrl: event.target.value })} placeholder="https://erp.example.com" /></label></div>{editor.sourceType !== "local" && <><label>{editor.sourceType === "t100_adapter" ? "适配器令牌（可选演示）" : editor.sourceType === "t100_metadata" ? "只读账号密码" : "SSH 私钥或密码"}<textarea required={!editor.privateKeyConfigured && !["t100_adapter", "t100_webservice"].includes(editor.sourceType) && !editor.rootPath.endsWith(".json")} value={editor.privateKey} onChange={event => setEditor({ ...editor, privateKey: event.target.value })} placeholder={editor.privateKeyConfigured ? "已保存，留空保持不变" : "粘贴只读扫描账号的私钥，不会发送给大模型"} /><small>仅用于连接，服务端加密保存且不回显。</small></label><>{["t100_adapter", "t100_webservice"].includes(editor.sourceType) ? <label>CA 证书（可选）<textarea value={editor.knownHosts} onChange={event => setEditor({ ...editor, knownHosts: event.target.value })} placeholder="粘贴自定义 CA 证书" /></label> : <SshHostKeyTrust editor={editor} api={api} busy={busy} onChange={patch => setEditor({ ...editor, ...patch })} onError={setError} onNotice={setNotice} onLoadingChange={setHostKeyBusy} />}</></>}<div className="form-grid"><label>包含规则（逗号分隔）<input value={(editor.includeRules || []).join(", ")} onChange={event => setEditor({ ...editor, includeRules: event.target.value.split(",").map((item: string) => item.trim()).filter(Boolean) })} placeholder="留空扫描全部候选文件" /></label><label>排除规则（逗号分隔）<input value={(editor.excludeRules || []).join(", ")} onChange={event => setEditor({ ...editor, excludeRules: event.target.value.split(",").map((item: string) => item.trim()).filter(Boolean) })} placeholder="node_modules, dist, build" /></label></div><label className="check"><input type="checkbox" checked={editor.enabled} onChange={event => setEditor({ ...editor, enabled: event.target.checked })} />启用此远程项目配置</label><div className="actions end"><button type="button" onClick={() => setEditor(undefined)}>取消</button><button className="primary" disabled={!!busy || hostKeyBusy}>{busy === "save" ? <LoaderCircle className="spin" /> : <Save />}保存配置</button></div></form></div>}
            {!editor && (source ? <><div className="remote-config-summary"><div><span className="eyebrow">来源详情</span><h3>{source.name}</h3><small>{sourceLabels[source.source_type] || source.source_type}</small></div><span className={"badge " + (source.health === "ready" ? "green" : source.health === "error" ? "red" : "grey")}>{source.health === "ready" ? "连接正常" : source.health === "error" ? "连接失败" : "未测试"}</span></div><dl className="remote-config-facts"><div><dt>仓库 / 地址</dt><dd>{source.repository || source.host || "—"}</dd></div><div><dt>项目目录 / Schema</dt><dd>{source.root_path}</dd></div><div><dt>Base URL</dt><dd>{source.base_url}</dd></div><div><dt>默认分支</dt><dd>{source.repo_ref || "—"}</dd></div><div><dt>凭据</dt><dd>{source.privateKeyConfigured ? "已加密配置" : "未配置"}</dd></div><div><dt>状态</dt><dd>{source.enabled ? "已启用" : "已停用"}</dd></div></dl><div className="remote-config-actions"><button onClick={() => setEditor({ ...source, sourceType: source.source_type, rootPath: source.root_path, repoRef: source.repo_ref, baseUrl: source.base_url, authType: source.service_auth_type, privateKey: "" })}>编辑配置</button><button onClick={() => test(source)}>测试连接</button><button className="danger" onClick={() => run("delete", async () => { await api("integration/remote-sources/delete", { id: source.id }); setSelected(""); await load(); })}><Trash2 />删除配置</button></div>{launchControls}</> : <div className="remote-empty"><Server /><strong>选择一个项目来源</strong><p>右侧将显示配置详情，并可直接编辑、测试连接和启动扫描。</p></div>)}</aside>}
          {tab === "jobs" && <section className="remote-jobs-panel"><div className="remote-section-head"><div><Bot /><h3>扫描任务</h3></div><span>{jobs.length} 条记录</span></div>
            <div className="remote-jobs-layout"><div className="remote-job-list">{visibleJobs.map(job => <article key={job.id} className={"remote-job " + job.status + (selectedJobId === job.id ? " selected" : "")} onClick={() => openJobDetail(job)}>
              <div className="remote-job-head" onClick={() => openJobDetail(job)}><div><strong>{job.sourceName || sources.find(row => row.id === job.sourceId)?.name || "远程项目"}</strong><small>#{job.id.slice(0, 8)}</small></div><span className={"badge " + (job.status === "completed" ? "green" : job.status === "failed" ? "red" : job.status === "review" ? "blue" : "amber")}>{stageLabels[job.status] || job.status}</span></div>
              <div className="remote-job-stage">{["queued", "fetching", "analyzing"].includes(job.status) && <LoaderCircle className="spin" />}<span>{job.stage}</span></div>
              <div className="remote-job-stats"><span>{job.filesScanned} 个文件</span><span>{job.interfacesFound} 个接口</span>{job.commitSha && <span title={job.commitSha}>{job.commitSha.slice(0, 8)}</span>}</div>
              {job.error && <p role="alert" className="enterprise-error">{errorMessage(job.error)}</p>}
              <div className="remote-job-actions" onClick={event => event.stopPropagation()}>{job.status === "review" && <button className="primary" onClick={() => review(job)}>审核并调整权限<ChevronRight /></button>}{job.status === "completed" && <button onClick={() => review(job)}>查看已发布草稿</button>}{["queued", "fetching", "analyzing"].includes(job.status) && <button onClick={() => run("cancel", async () => { await api("integration/remote-scans/cancel", { id: job.id }); await load(); })}><X />取消任务</button>}</div>
            </article>)}
            {!jobs.length && <div className="remote-empty"><FileCode2 /><strong>等待第一次扫描</strong><p>扫描会依次完成快照获取、静态解析、AI 语义分析和权限草稿生成。</p></div>}
            </div>
            <aside className="remote-job-detail-panel">{jobDetail ? <JobDetail data={jobDetail} review={review} /> : <div className="remote-empty"><Bot /><strong>选择一条执行记录</strong><p>右侧将展示任务阶段、文件证据、错误信息和扫描草稿摘要。</p></div>}</aside>
          </div>
          </section>}
        </div>
        {tab !== "results" && pagination}
        <div className="remote-security-note"><ShieldCheck /><p>只读快照 · 主机指纹校验 · 敏感文件过滤 · 目录边界 · 部门任务隔离 · 发布前管理员复核</p></div>
      </div>
    </Modal>}

    {detail && <Modal title={`${detail.service_name} · 扫描结果详情`} close={() => setDetail(undefined)}><div className="remote-result-detail"><div className="remote-detail-summary"><div><strong>{detail.service_name}</strong><small>{detail.source?.name || "未知来源"} · {detail.service_key}</small></div>{resultBadge(detail.result_status)}</div><div className="remote-detail-metrics"><span>接口 <b>{detail.draft?.interfaces?.length || 0}</b></span><span>Agent <b>{detail.draft?.agents?.length || 0}</b></span><span>当前版本 <code>{detail.latest_version?.slice(0, 12) || "—"}</code></span></div><section><h3>接口与权限</h3><div className="remote-detail-interface-list">{(detail.draft?.interfaces || []).map((row: any) => <div className="remote-detail-line" key={row.id}><div><strong>{row.name}</strong><small>{row.module} · {row.method} {row.path}</small></div><code>{row.scope}</code></div>)}</div></section><section><h3>服务级 Agent</h3><div className="remote-detail-agent-list">{(detail.draft?.agents || []).map((agent: any) => <span className="scope-chip" key={agent.id}>{agent.name} · {agent.role}</span>)}</div></section><section><h3>版本历史</h3>{(detail.versions || []).map((version: any) => <div className="remote-detail-line" key={version.id}><span>{version.status}</span><code>{version.revision?.slice(0, 12) || "—"}</code><small>{version.created}</small></div>)}</section><section><h3>执行历史</h3>{(detail.executions || []).map((job: any) => <div className="remote-detail-line" key={job.id}><span>{stageLabels[job.status] || job.status}</span><small>{job.stage}</small></div>)}</section></div></Modal>}
  </>;
}
