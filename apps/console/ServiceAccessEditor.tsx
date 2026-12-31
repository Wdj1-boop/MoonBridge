import { useEffect, useMemo, useState } from "react";
import { Bot, Building2, Check, ChevronDown, ChevronRight, Save, Search, ShieldCheck, Users } from "lucide-react";
import { Empty, Modal } from "./elements";
import { errorMessage } from "./model";
import "./ServiceAccessEditor.css";

type Api = <T = any>(path: string, body?: unknown) => Promise<T>;
type Props = {
  api: Api;
  service: any;
  interfaces: any[];
  close: () => void;
  saved: () => Promise<void>;
  modulePresentation: (module: string, rows?: any[]) => { title: string; description: string; code: string };
};

const unique = (values: string[]) => [...new Set(values)];

export function ServiceAccessEditor({ api, service, interfaces, close, saved, modulePresentation }: Props) {
  const serviceInterfaces = interfaces.filter(row => row.service_id === service.id);
  const [employeeScopes, setEmployeeScopes] = useState<string[]>([]);
  const [managerScopes, setManagerScopes] = useState<string[]>([]);
  const [status, setStatus] = useState("active");
  const [configured, setConfigured] = useState(false);
  const [tab, setTab] = useState<"employee" | "manager">("employee");
  const [expanded, setExpanded] = useState("");
  const [query, setQuery] = useState("");
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    let active = true;
    void api(`integration/services/${encodeURIComponent(service.id)}/access`).then((value: any) => {
      if (!active) return;
      setEmployeeScopes(value.employeeScopes || []);
      setManagerScopes(value.managerScopes || []);
      setStatus(value.status || "active");
      setConfigured(!!value.configured);
    }).catch(reason => { if (active) setError(errorMessage(reason)); }).finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, [api, service.id]);

  const currentScopes = tab === "employee" ? employeeScopes : managerScopes;
  const otherScopes = tab === "employee" ? managerScopes : employeeScopes;
  const setCurrentScopes = tab === "employee" ? setEmployeeScopes : setManagerScopes;
  const selected = useMemo(() => new Set(currentScopes), [currentScopes]);
  const combinedCount = unique([...employeeScopes, ...managerScopes]).length;
  const modules = useMemo(() => {
    const names = [...new Set(serviceInterfaces.map(row => String(row.module || "未分组")))];
    return names.sort((left, right) => left.localeCompare(right, "zh-CN")).map(name => {
      const rows = serviceInterfaces.filter(row => String(row.module || "未分组") === name);
      return { name, rows, presentation: modulePresentation(name, rows) };
    });
  }, [serviceInterfaces]);

  const updateScopes = (next: string[]) => {
    const count = unique([...next, ...otherScopes]).length;
    if (count > 200) {
      setError("角色与 Agent 的合并权限不能超过 200 项，请按业务职责拆分授权");
      return false;
    }
    setError("");
    setCurrentScopes(next);
    return true;
  };
  const toggleScope = (scope: string) => {
    if (selected.has(scope)) updateScopes(currentScopes.filter(item => item !== scope));
    else updateScopes([...currentScopes, scope]);
  };
  const toggleModule = (rows: any[]) => {
    const scopes = rows.map(row => String(row.scope || "")).filter(Boolean);
    const allSelected = scopes.length > 0 && scopes.every(scope => selected.has(scope));
    if (allSelected) {
      const removing = new Set(scopes);
      updateScopes(currentScopes.filter(scope => !removing.has(scope)));
    } else {
      updateScopes(unique([...currentScopes, ...scopes]));
    }
  };
  const save = async () => {
    setBusy(true);
    setError("");
    try {
      await api("integration/services/access", { serviceId: service.id, employeeScopes, managerScopes, status });
      await saved();
      close();
    } catch (reason) {
      setError(errorMessage(reason));
    } finally {
      setBusy(false);
    }
  };

  return <Modal title={`${service.name} · 服务授权`} close={close}>
    <div className="service-access-editor">
      <div className="service-access-intro"><div><span className="eyebrow">服务级授权</span><h3>配置该服务可分配的业务能力</h3><p>保存后生成或更新本服务的业务人员、部门负责人角色，以及任务协调、业务执行、结果汇总三个共享 Agent。</p></div><ShieldCheck /></div>
      {loading ? <div className="service-access-loading" role="status">正在读取当前服务授权…</div> : <>
        <div className="service-access-status"><div><Building2 /><span><strong>{configured ? "已配置服务授权" : "尚未配置服务授权"}</strong><small>角色保存后，仍需在“组织与授权 → 成员授权”中分配给具体员工。</small></span></div><label>授权状态<select value={status} onChange={event => setStatus(event.target.value)}><option value="active">启用</option><option value="disabled">停用</option></select></label></div>
        <div className="service-access-tabs" role="tablist" aria-label="服务角色权限">
          <button type="button" role="tab" aria-selected={tab === "employee"} className={tab === "employee" ? "active" : ""} onClick={() => setTab("employee")}><Users />业务人员<span>{employeeScopes.length} 项</span></button>
          <button type="button" role="tab" aria-selected={tab === "manager"} className={tab === "manager" ? "active" : ""} onClick={() => setTab("manager")}><ShieldCheck />部门负责人追加权限<span>{managerScopes.length} 项</span></button>
        </div>
        <div className="service-access-rule"><Bot /><span>{tab === "employee" ? "业务人员权限是服务的基础可用范围。" : "部门负责人自动继承业务人员权限，这里只选择额外追加的能力。"} 草稿接口仅预授权，发布后才会执行。合并权限 <strong>{combinedCount} / 200</strong>。</span></div>
        <div className="service-access-search"><Search /><input value={query} onChange={event => setQuery(event.target.value)} placeholder="在展开的模块中搜索接口名称、用途或路径" aria-label="搜索服务权限" /></div>
        <div className="service-access-modules">{modules.map(({ name, rows, presentation }) => {
          const scopes = rows.map(row => String(row.scope || "")).filter(Boolean);
          const selectedCount = scopes.filter(scope => selected.has(scope)).length;
          const allSelected = scopes.length > 0 && selectedCount === scopes.length;
          const activeCount = rows.filter(row => row.status === "active").length;
          const visibleRows = rows.filter(row => {
            const keyword = query.trim().toLowerCase();
            return !keyword || [row.name, row.description, row.path, row.scope].some(value => String(value || "").toLowerCase().includes(keyword));
          });
          return <article key={name} className={selectedCount ? "selected" : ""}>
            <div className="service-access-module-head"><label><input type="checkbox" checked={allSelected} onChange={() => toggleModule(rows)} aria-label={`${allSelected ? "取消" : "选择"}${presentation.title}`} /><span><strong>{presentation.title}</strong><small>{presentation.description}</small></span></label><button type="button" onClick={() => setExpanded(expanded === name ? "" : name)}>{expanded === name ? <ChevronDown /> : <ChevronRight />}接口明细</button></div>
            <div className="service-access-module-meta"><span>已选 {selectedCount} / {rows.length}</span><span>{activeCount} 项可执行 · {rows.length - activeCount} 项草稿</span></div>
            {expanded === name && <div className="service-access-interface-list">{visibleRows.map(row => <label key={row.id}><input type="checkbox" checked={selected.has(row.scope)} onChange={() => toggleScope(row.scope)} /><span><strong>{row.name}</strong><small>{row.description || row.path}</small><code>{row.method} {row.path}</code></span><span className={`badge ${row.status === "active" ? "green" : "amber"}`}>{row.status === "active" ? "可执行" : "草稿"}</span>{selected.has(row.scope) && <Check />}</label>)}{!visibleRows.length && <Empty title="没有匹配接口">调整搜索关键词后再试。</Empty>}</div>}
          </article>;
        })}</div>
        {!modules.length && <Empty title="该服务暂无可授权接口">请先登记接口及其权限范围。</Empty>}
        {error && <p className="service-access-error" role="alert">{error}</p>}
        <div className="service-access-actions"><span><Bot />将维护 2 个服务角色和 3 个共享 Agent</span><div><button type="button" onClick={close}>取消</button><button type="button" className="primary" disabled={busy || (!combinedCount && status === "active")} onClick={() => void save()}><Save />{busy ? "保存中…" : "保存服务授权"}</button></div></div>
      </>}
    </div>
  </Modal>;
}
