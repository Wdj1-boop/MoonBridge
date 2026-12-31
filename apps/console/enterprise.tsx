import { useEffect, useRef, useState, type ReactNode } from "react";
import { Activity, Bot, Boxes, BrainCircuit, Building2, ChevronLeft, ChevronRight, Clock3, Database, Eye, FileText, ListChecks, Network, Play, Plus, Save, Search, ShieldCheck, Trash2, Upload, Users } from "lucide-react";
import { Confirm, Empty, LoadingPanel, Modal, navigateTabs, type Confirmation } from "./elements";
import { actorLabel, errorDetail as errorDiagnostic, errorMessage, fmt, label, type Actor } from "./model";
import { documentText } from "./documents";
import { ScanImport } from "./ScanImport";
import { ServiceAccessEditor } from "./ServiceAccessEditor";
import { AgentFlowCanvas } from "./AgentFlowCanvas";
import { AgentReportCapabilityEditor } from "./AgentReportCapabilityEditor";
import { PersonnelPanel } from "./PersonnelPanel";
import { buildAgentFlowGroups } from "./agentFlow";
import "./enterprise.css";

type Api = <T = any>(path: string, body?: unknown) => Promise<T>;
type Props = { tab: string; api: Api; me: Actor; navigate: (tab: string) => void; demo: boolean };
const pretty = (value: unknown) => JSON.stringify(value, null, 2);
const csv = (value: string) => value.split(",").map(item => item.trim()).filter(Boolean);
const parse = (value: string, fallback: any = {}) => value.trim() ? JSON.parse(value) : fallback;
const roleSavePayload = (role: any) => ({
  id: role.id || "",
  parentId: role.parentId || "",
  name: role.name || "",
  level: role.level,
  scopes: role.scopes || [],
  denied: role.denied || [],
  status: role.status || "active",
  agentIds: role.agentIds || [],
  deniedAgentIds: role.deniedAgentIds || [],
});

function useFeedback() {
  const [error, setErrorState] = useState("");
  const [errorDetail, setErrorDetail] = useState("");
  const setError = (reason: unknown) => {
    setErrorState(reason ? errorMessage(reason) : "");
    setErrorDetail(reason ? errorDiagnostic(reason) : "");
  };
  const [notice, setNotice] = useState("");
  const [busy, setBusy] = useState(false);
  const run = async (work: () => Promise<void>, success = "操作已完成") => {
    setBusy(true);
    setError("");
    setNotice("");
    try {
      await work();
      setNotice(success);
    } catch (e: any) {
      setError(e);
    } finally {
      setBusy(false);
    }
  };
  return { error, errorDetail, notice, busy, run, setError };
}

function FeedbackNotice({ error, errorDetail, notice, busy }: { error: string; errorDetail?: string; notice: string; busy: boolean }) {
  return <div className="feedback-region" aria-live="polite">
    {busy && <span className="feedback-loading" role="status">正在处理，请稍候…</span>}
    {error && <p role="alert" className="enterprise-error"><span>{error}</span>{errorDetail && <small>{errorDetail}</small>}</p>}
    {!error && notice && <p role="status" className="enterprise-notice">{notice}</p>}
  </div>;
}

function FormError({ error }: { error: string }) {
  return error ? <p role="alert" className="enterprise-error form-error">{error}</p> : null;
}

function useConfirmation(run: (work: () => Promise<void>) => Promise<void>) {
  const [confirmation, setConfirmation] = useState<Confirmation>();
  const confirmAction = (title: string, message: string, action: () => Promise<void>) => {
    setConfirmation({ title, message, danger: true, resolve: ok => { if (ok) void run(action); } });
  };
  return { confirmation, confirmAction, closeConfirmation: () => setConfirmation(undefined) };
}
const terminalStates = ["COMPLETED", "PARTIAL", "FAILED", "INVALIDATED"];
async function waitForResource(api: Api, path: string, timeoutMs = 45000): Promise<any> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const result = await api(path);
    if (terminalStates.includes(result.state)) return result;
    await new Promise(resolve => setTimeout(resolve, 250));
  }
  throw Error("任务仍在执行，请稍后从任务记录中查看结果");
}

const systemScopeLabels: Record<string, string> = {
  "org.manage": "组织授权管理",
  approve: "审批处理",
  operate: "运行管理",
  resolve: "异常处理",
  catalog: "系统配置管理",
  publish: "发布管理",
  audit: "审计查看",
  model: "模型调用",
};
const scopeLabel = (me: Actor, code: string) => me.capabilities.find(cap => cap.code === code)?.name || systemScopeLabels[code] || code;
const subjectLabel = (id: string) => ({ admin: "系统管理员", sales: "业务员", finance: "审批员" } as Record<string, string>)[id] || id;
const departmentLabel = (id: string) => ({ "sales-east": "华东销售部", "finance-only": "财务隔离部门" } as Record<string, string>)[id] || id;
const middlewareKindLabel = (kind: string) => ({
  embedding: "Embedding 向量模型",
  qdrant: "Qdrant 向量库",
  redis: "Redis 缓存",
  minio: "MinIO 对象存储",
  rabbitmq: "RabbitMQ 消息队列",
  nacos: "Nacos 注册中心",
  postgresql: "PostgreSQL 数据库",
  mysql: "MySQL 数据库",
  mongodb: "MongoDB 数据库",
  elasticsearch: "Elasticsearch 检索服务",
  kafka: "Kafka 消息队列",
  clickhouse: "ClickHouse 数据库",
  zookeeper: "ZooKeeper 协调服务",
  etcd: "etcd 配置中心",
  custom: "自定义组件",
} as Record<string, string>)[kind] || kind;
const middlewareKindMeta: Record<string, any> = {
  embedding: { provider: "openai-compatible", model: "bge-m3", resourceLabel: "模型名称", secretLabel: "API Key", urlPlaceholder: "https://api.example.com/v1 或 http://127.0.0.1:11434/v1", description: "配置文本向量模型，供知识库向量化与检索使用。", settings: {} },
  postgresql: { provider: "postgresql", model: "", resourceLabel: "数据库名称", secretLabel: "数据库密码", urlPlaceholder: "postgresql://db.example.com:5432/moonbridge", description: "配置 PostgreSQL 数据库连接、数据库名和账号密码。", settings: { ssl: true } },
  mysql: { provider: "mysql", model: "", resourceLabel: "数据库名称", secretLabel: "数据库密码", urlPlaceholder: "mysql://db.example.com:3306/moonbridge", description: "配置 MySQL 数据库连接、数据库名和账号密码。", settings: { ssl: true } },
  mongodb: { provider: "mongodb", model: "", resourceLabel: "数据库名称", secretLabel: "数据库密码", urlPlaceholder: "mongodb://db.example.com:27017/moonbridge", description: "配置 MongoDB 数据库连接、数据库名和账号密码。", settings: { tls: true } },
  redis: { provider: "redis", model: "0", resourceLabel: "缓存数据库索引", secretLabel: "Redis 密码（可选）", urlPlaceholder: "redis://cache.example.com:6379/0", description: "配置 Redis 缓存地址、数据库索引和可选密码。", settings: { tls: false } },
  qdrant: { provider: "qdrant", model: "knowledge", resourceLabel: "集合名称", secretLabel: "API Key（可选）", urlPlaceholder: "https://vector.example.com", description: "配置 Qdrant 向量库地址、集合名称和可选 API Key。", settings: {} },
  minio: { provider: "minio", model: "moonbridge", resourceLabel: "存储桶名称", userLabel: "Access Key ID", secretLabel: "Secret Access Key", urlPlaceholder: "https://minio.example.com 或 http://127.0.0.1:9000", description: "配置 MinIO 服务地址、存储桶和访问密钥（访问密钥填在 Access Key ID 栏位，region 默认 us-east-1 可在扩展设置调整）。启用后可用于报表导出转存；桶不存在时首次导出自动创建，上传失败自动保留内置存储副本，不影响下载。“测试连接”会真实校验密钥签名与桶权限。", settings: { region: "us-east-1" } },
  rabbitmq: { provider: "rabbitmq", model: "/", resourceLabel: "虚拟主机（VHost）", secretLabel: "RabbitMQ 密码", urlPlaceholder: "amqp://mq.example.com:5672/", description: "配置 RabbitMQ 地址、虚拟主机和账号密码。", settings: { tls: false } },
  nacos: { provider: "nacos", model: "public", resourceLabel: "命名空间", secretLabel: "Nacos 密码（可选）", urlPlaceholder: "https://nacos.example.com", description: "配置 Nacos 注册中心地址、命名空间和可选账号密码。", settings: {} },
  elasticsearch: { provider: "elasticsearch", model: "moonbridge", resourceLabel: "索引前缀", secretLabel: "API Key（可选）", urlPlaceholder: "https://search.example.com", description: "配置 Elasticsearch 地址、索引前缀和可选 API Key。", settings: {} },
  kafka: { provider: "kafka", model: "moonbridge-events", resourceLabel: "主题名称", secretLabel: "Kafka 密码（可选）", urlPlaceholder: "kafka://mq.example.com:9092", description: "配置 Kafka 地址、主题名称和可选账号密码。", settings: { tls: false } },
  clickhouse: { provider: "clickhouse", model: "moonbridge", resourceLabel: "数据库名称", secretLabel: "ClickHouse 密码（可选）", urlPlaceholder: "https://clickhouse.example.com:8123", description: "配置 ClickHouse 地址、数据库名称和可选账号密码。", settings: {} },
  zookeeper: { provider: "zookeeper", model: "/moonbridge", resourceLabel: "节点路径", secretLabel: "ZooKeeper 密码（可选）", urlPlaceholder: "zookeeper://coordination.example.com:2181", description: "配置 ZooKeeper 地址、节点路径和可选账号密码。", settings: { tls: false } },
  etcd: { provider: "etcd", model: "/moonbridge/", resourceLabel: "配置前缀", secretLabel: "etcd 密码（可选）", urlPlaceholder: "https://etcd.example.com:2379", description: "配置 etcd 地址、配置前缀和可选账号密码。", settings: {} },
  custom: { provider: "custom", model: "", resourceLabel: "资源名称（可选）", secretLabel: "密钥／密码（可选）", urlPlaceholder: "https://middleware.example.com", description: "自定义组件类型、连接地址和健康检查方式。", settings: {} },
};
const makeMiddlewareEditor = (kind = "postgresql", previous: any = {}) => {
  const meta = middlewareKindMeta[kind] || middlewareKindMeta.custom;
  return { id: previous.id || "", kind, provider: meta.provider, url: previous.url || "", model: previous.model ?? meta.model, username: previous.username || "", secret: "", settings: previous.settings ?? meta.settings, enabled: previous.enabled ?? true, secretConfigured: previous.secretConfigured };
};
const agentRoleLabel = (role: string) => ({ coordinator: "任务编排", executor: "业务执行", summarizer: "结果汇总" } as Record<string, string>)[role] || role;

function PageActions({ action }: { action?: ReactNode }) {
  return action ? <div className="enterprise-page-actions">{action}</div> : null;
}

function serviceCredentialPayload(service: any) {
  if (service.authType === "mes-website") {
    return JSON.stringify({
      loginBaseUrl: service.loginBaseUrl || "",
      tenantId: service.tenantId || "",
      username: service.username || "",
      password: service.password || "",
    });
  }
  if (service.authType !== "oauth2-password") return service.credential || "";
  const config = {
    tokenUrl: service.tokenUrl || "",
    clientId: service.clientId || "",
    clientSecret: service.clientSecret || "",
    username: service.username || "",
    password: service.password || "",
    clientAuth: service.clientAuth || "basic",
    scope: service.scope || "",
  };
  return Object.values(config).some(value => String(value).trim()) ? JSON.stringify(config) : "";
}

function serviceSavePayload(service: any) {
  return {
    id: service.id || "",
    name: service.name || "",
    description: service.description || "",
    baseUrl: service.baseUrl || "",
    authType: service.authType || "none",
    credential: serviceCredentialPayload(service),
    status: service.status || "active",
  };
}

function fuzzyMatch(query: string, fields: any[]) {
  const normalized = String(query || "").trim().toLowerCase();
  if (!normalized) return true;
  return fields.some(field => String(field ?? "").toLowerCase().includes(normalized));
}

function paginateRows(rows: any[], page: number, pageSize: number) {
  const pageCount = Math.max(1, Math.ceil(rows.length / pageSize));
  const current = Math.min(Math.max(1, page), pageCount);
  return { page: current, pageCount, rows: rows.slice((current - 1) * pageSize, current * pageSize) };
}

function CatalogPagination({ total, page, pageSize, pageCount, onPage }: { total: number; page: number; pageSize: number; pageCount: number; onPage: (page: number) => void }) {
  return <div className="catalog-pagination"><span>共 {total} 条 · 每页 {pageSize} 条 · 第 {page} / {pageCount} 页</span><div className="entity-actions"><button disabled={page <= 1} onClick={() => onPage(page - 1)}>上一页</button><button disabled={page >= pageCount} onClick={() => onPage(page + 1)}>下一页</button></div></div>;
}

function IntegrationPage({ api, me }: { api: Api; me: Actor }) {
  const [catalog, setCatalog] = useState<any>({ services: [], interfaces: [] });
  const [selectedServiceId, setSelectedServiceId] = useState("");
  const [selectedModuleName, setSelectedModuleName] = useState("");
  const [serviceQuery, setServiceQuery] = useState("");
  const [servicePage, setServicePage] = useState(1);
  const [globalQuery, setGlobalQuery] = useState("");
  const [globalPage, setGlobalPage] = useState(1);
  const [moduleQuery, setModuleQuery] = useState("");
  const [modulePage, setModulePage] = useState(1);
  const [interfaceQuery, setInterfaceQuery] = useState("");
  const [interfacePage, setInterfacePage] = useState(1);
  const [methodFilter, setMethodFilter] = useState("");
  const [actionFilter, setActionFilter] = useState("");
  const [statusFilter, setStatusFilter] = useState("");
  const [service, setService] = useState<any>();
  const [accessService, setAccessService] = useState<any>();
  const [iface, setIface] = useState<any>();
  const [debug, setDebug] = useState<any>({ interfaceId: "", input: "{}" });
  const [result, setResult] = useState("");
  const { error, errorDetail, notice, busy, run, setError } = useFeedback();
  const { confirmation, confirmAction, closeConfirmation } = useConfirmation(run);
  const load = async () => setCatalog(await api("integration/catalog"));
  const scopeName = (code: string) => scopeLabel(me, code);
  const selectedService = catalog.services.find((row: any) => row.id === selectedServiceId);
  const serviceInterfaces = catalog.interfaces.filter((item: any) => item.service_id === selectedServiceId);
  const serviceModules: string[] = Array.from(new Set<string>(serviceInterfaces.map((item: any) => item.module as string)));
  const filteredServices = catalog.services.filter((row: any) => fuzzyMatch(serviceQuery, [row.name, row.description, row.base_url, row.id]));
  const servicePageData = paginateRows(filteredServices, servicePage, 9);
  const globalResults = globalQuery.trim() ? catalog.interfaces.filter((row: any) => fuzzyMatch(globalQuery, [row.name, row.description, row.path, row.method, row.module, row.scope, row.service_id])) : [];
  const globalPageData = paginateRows(globalResults, globalPage, 8);
  const filteredModules = serviceModules.filter(module => fuzzyMatch(moduleQuery, [module, modulePresentation(module).title, modulePresentation(module).description]));
  const modulePageData = paginateRows(filteredModules, modulePage, 8);
  const selectedInterfaces = serviceInterfaces.filter((item: any) => item.module === selectedModuleName)
    .filter((item: any) => fuzzyMatch(interfaceQuery, [item.name, item.description, item.path, item.method, item.scope]))
    .filter((item: any) => !methodFilter || item.method === methodFilter)
    .filter((item: any) => !actionFilter || item.action === actionFilter)
    .filter((item: any) => !statusFilter || item.status === statusFilter);
  const interfacePageData = paginateRows(selectedInterfaces, interfacePage, 12);
  useEffect(() => { void load().catch(e => setError(e)); }, []);
  const newInterface = (serviceId = "", module = "客户") => setIface({ id: "", serviceId, module, name: "", description: "", method: "POST", path: "/query", action: "read", scope: "sales.customer_month", requestSchema: { type: "object", properties: {}, required: [] }, responseMapping: {}, status: "active" });
  const invoke = (row: any) => { setDebug({ interfaceId: row.id, input: pretty(row.requestSchema?.example || {}) }); setResult(""); };
  return <div className="enterprise-page">
    <PageActions action={<div className="entity-actions">{selectedModuleName ? <><button onClick={() => setSelectedModuleName("")}>返回模块目录</button><button className="primary" onClick={() => newInterface(selectedService.id, selectedModuleName)}><Plus />新增接口</button></> : selectedService ? <><button onClick={() => { setSelectedServiceId(""); setSelectedModuleName(""); }}>返回服务目录</button><button onClick={() => setService({ ...selectedService, baseUrl: selectedService.base_url, authType: selectedService.auth_type, credential: "" })}>编辑服务</button></> : <><ScanImport api={api} onApplied={load} /><button onClick={() => setService({ id: "", name: "", baseUrl: "", authType: "none", credential: "", status: "active" })}><Plus />新增服务</button></>}</div>} />
    <FeedbackNotice error={service || iface ? "" : error} errorDetail={errorDetail} notice={notice} busy={busy} />
    {selectedService && <div className="service-breadcrumb"><button onClick={() => { setSelectedServiceId(""); setSelectedModuleName(""); }}>服务目录</button><ChevronRight /><button onClick={() => setSelectedModuleName("")}>{selectedService.name}</button>{selectedModuleName && <><ChevronRight /><span>{modulePresentation(selectedModuleName).title}</span></>}<small>{selectedService.base_url}</small></div>}
    {!selectedService && <>
      <section className="catalog-search-panel">
        <div className="catalog-search-grid">
          <label>搜索服务<input aria-label="搜索服务" value={serviceQuery} onChange={event => { setServiceQuery(event.target.value); setServicePage(1); }} placeholder="服务名称、用途或地址" /></label>
          <label>搜索全部接口<input aria-label="搜索全部接口" value={globalQuery} onChange={event => { setGlobalQuery(event.target.value); setGlobalPage(1); }} placeholder="接口名称、用途、路径、方法、模块或权限编码" /></label>
        </div>
      </section>
      {!!globalQuery.trim() && <section className="global-interface-results">
        <div className="service-interface-summary"><div><strong>跨服务接口结果</strong><small>{globalResults.length} 个匹配接口</small></div>{!!globalResults.length && <button onClick={() => { setGlobalQuery(""); setGlobalPage(1); }}>清除接口搜索</button>}</div>
        <div className="compact-list">{globalPageData.rows.map((item: any) => <button type="button" className="compact-row global-interface-result" key={item.id} onClick={() => { setSelectedServiceId(item.service_id); setSelectedModuleName(item.module); setInterfaceQuery(""); setInterfacePage(1); }}>
          <div><strong>{item.name}</strong><small>{item.description}</small><small>{catalog.services.find((service: any) => service.id === item.service_id)?.name || item.service_id} · {modulePresentation(item.module).title} · {item.method} {item.path}</small></div><span className="badge blue">进入模块</span>
        </button>)}</div>
        {!globalResults.length && <Empty title="没有匹配的接口">可尝试输入“订单”“工单”“searchPage”或“/web/ps”等关键词。</Empty>}
        {!!globalResults.length && <CatalogPagination total={globalResults.length} page={globalPageData.page} pageSize={8} pageCount={globalPageData.pageCount} onPage={setGlobalPage} />}
      </section>}
      <section className="enterprise-grid service-directory">
        {servicePageData.rows.map((row: any) => <article className="enterprise-card service-directory-card" key={row.id}>
          <div className="entity-head"><span className="entity-icon"><Network /></span><div><strong>{row.name}</strong><small>{row.base_url}</small></div><span className="badge green">{label(row.status)}</span></div>
          <p className="service-description">{row.description || "暂未填写服务用途"}</p><div className="entity-meta"><span>{catalog.interfaces.filter((item: any) => item.service_id === row.id).length} 个接口</span><span>{row.auth_type === "bearer" ? "Bearer 认证" : row.auth_type === "oauth2-password" ? "OAuth2 应用认证" : row.auth_type === "mes-website" ? "MES 网站认证" : "无需认证"}</span><span>{row.credentialConfigured ? "凭证已配置" : "无凭证"}</span></div>
          <div className="entity-actions"><button className="primary" onClick={() => { setSelectedServiceId(row.id); setSelectedModuleName(""); setModulePage(1); setInterfacePage(1); }}>查看模块<ChevronRight /></button><button onClick={() => setAccessService(row)}><ShieldCheck />授权配置</button><button onClick={() => setService({ ...row, baseUrl: row.base_url, authType: row.auth_type, credential: "" })}>编辑服务</button><button className="danger" onClick={() => confirmAction("删除服务", "将删除该服务及其连接配置。若仍有接口，系统会阻止删除以避免影响业务。", async () => { await api("integration/services/delete", { id: row.id }); setSelectedServiceId(""); setSelectedModuleName(""); await load(); })}><Trash2 />删除</button></div>
        </article>)}
        {!filteredServices.length && <Empty title="没有匹配的服务">请调整服务名称、用途或地址关键词。</Empty>}
      </section>
      <CatalogPagination total={filteredServices.length} page={servicePageData.page} pageSize={9} pageCount={servicePageData.pageCount} onPage={setServicePage} />
    </>}
    {selectedService && !selectedModuleName && <>
      <section className="catalog-search-panel"><label>搜索当前服务模块<input aria-label="搜索当前服务模块" value={moduleQuery} onChange={event => { setModuleQuery(event.target.value); setModulePage(1); }} placeholder="模块名称、用途或编码" /></label></section>
      <section className="enterprise-grid service-module-directory">
        {modulePageData.rows.map(module => {
          const rows = serviceInterfaces.filter((item: any) => item.module === module);
          const presentation = modulePresentation(module, rows);
          return <article className="enterprise-card service-module-card" key={module}><div className="entity-head"><span className="entity-icon"><Boxes /></span><div><strong>{presentation.title}</strong><small>{presentation.description}</small><small>{rows.length} 个接口 · {rows.filter((item: any) => item.action === "read").length} 个只读 · {rows.filter((item: any) => item.action === "write").length} 个写预检 · 模块编码 {presentation.code}</small></div></div><div className="entity-actions"><button className="primary" onClick={() => { setSelectedModuleName(module); setInterfacePage(1); }}>查看接口<ChevronRight /></button></div></article>;
        })}
        {!filteredModules.length && <Empty title="没有匹配的模块">请调整模块名称、用途或编码关键词。</Empty>}
      </section>
      <CatalogPagination total={filteredModules.length} page={modulePageData.page} pageSize={8} pageCount={modulePageData.pageCount} onPage={setModulePage} />
    </>}
    {selectedService && selectedModuleName && <section className="service-interface-page">
      <div className="service-interface-summary"><div><strong>{modulePresentation(selectedModuleName).title} · 接口清单</strong><small>{serviceInterfaces.filter((item: any) => item.module === selectedModuleName).length} 个接口</small></div><span className="badge green">{label(selectedService.status)}</span></div>
      <div className="catalog-search-panel interface-filter-panel">
        <div className="catalog-search-grid">
          <label>搜索当前模块接口<input aria-label="搜索当前模块接口" value={interfaceQuery} onChange={event => { setInterfaceQuery(event.target.value); setInterfacePage(1); }} placeholder="接口名称、用途、路径或权限编码" /></label>
          <div className="catalog-filter-fields">
            <label>方法<select aria-label="接口方法筛选" value={methodFilter} onChange={event => { setMethodFilter(event.target.value); setInterfacePage(1); }}><option value="">全部方法</option>{["GET", "POST", "PUT", "DELETE"].map(method => <option key={method} value={method}>{method}</option>)}</select></label>
            <label>动作<select aria-label="接口动作筛选" value={actionFilter} onChange={event => { setActionFilter(event.target.value); setInterfacePage(1); }}><option value="">全部动作</option><option value="read">只读</option><option value="write">写预检</option></select></label>
            <label>状态<select aria-label="接口状态筛选" value={statusFilter} onChange={event => { setStatusFilter(event.target.value); setInterfacePage(1); }}><option value="">全部状态</option>{["draft", "validated", "reviewed", "active", "disabled"].map(status => <option key={status} value={status}>{label(status)}</option>)}</select></label>
          </div>
        </div>
      </div>
      <div className="compact-list">{interfacePageData.rows.map((item: any) => <div className="compact-row" key={item.id}>
        <div><strong>{modulePresentation(item.module).title} / {item.name}</strong><small>{item.description}</small><small>{item.method} {item.path} · {scopeName(item.scope)}</small></div>
        <span className={"badge " + (item.action === "read" ? "blue" : "amber")}>{item.action === "read" ? "只读" : "写预检"}</span>
        <div className="entity-actions">{["draft", "validated", "reviewed"].includes(item.status) && <button className="primary" onClick={() => run(async () => { await api("integration/interfaces/advance", { id: item.id, action: item.status === "draft" ? "validate" : item.status === "validated" ? "review" : "publish" }); await load(); })}>{item.status === "draft" ? "验证" : item.status === "validated" ? "独立复核" : "发布"}</button>}<button onClick={() => invoke(item)}>调试</button><button onClick={() => setIface({ ...item, serviceId: item.service_id, requestSchema: item.request_schema, responseMapping: item.response_mapping })}>编辑</button><button className="danger" onClick={() => confirmAction("删除接口", "删除后，该接口将从服务目录移除，后续任务无法继续调用。", async () => { await api("integration/interfaces/delete", { id: item.id }); await load(); })}>删除</button></div>
      </div>)}</div>
      {!selectedInterfaces.length && <Empty title="没有匹配的接口">请调整搜索关键词或筛选条件。</Empty>}
      <CatalogPagination total={selectedInterfaces.length} page={interfacePageData.page} pageSize={12} pageCount={interfacePageData.pageCount} onPage={setInterfacePage} />
    </section>}
    {!catalog.services.length && <Empty title="尚未登记服务">先新增服务，再按模块登记接口。</Empty>}
    {debug.interfaceId && <Modal title={`接口契约调试 · ${catalog.interfaces.find((item: any) => item.id === debug.interfaceId)?.name || "未选择"}`} close={() => setDebug({ interfaceId: "", input: "{}" })}>
    <div className="debug-panel debug-modal">
      <div><span className="eyebrow">契约调用</span><h3>接口契约调试</h3></div>
      <label>选择接口<select value={debug.interfaceId} onChange={e => setDebug({ ...debug, interfaceId: e.target.value })}><option value="">请选择</option>{catalog.interfaces.map((item: any) => <option key={item.id} value={item.id}>{item.name} · {item.id}</option>)}</select></label>
      <label>请求参数 JSON<textarea className="code-input" rows={7} value={debug.input} onChange={e => setDebug({ ...debug, input: e.target.value })} /></label>
      <div className="entity-actions"><button className="primary" disabled={!debug.interfaceId} onClick={() => run(async () => { const response = await api("integration/invoke", { interfaceId: debug.interfaceId, input: parse(debug.input) }); const completed = response.runId ? await waitForResource(api, "runs/" + response.runId) : response; setResult(pretty(completed)); })}><Play />执行权限校验并调用</button></div>
      {result && <pre className="result-block">{result}</pre>}
    </div>
    </Modal>}
    {accessService && <ServiceAccessEditor api={api} service={accessService} interfaces={catalog.interfaces} close={() => setAccessService(undefined)} saved={load} modulePresentation={modulePresentation} />}
    {service && <Modal title={service.id ? "编辑服务" : "新增服务"} close={() => setService(undefined)}><form className="enterprise-form" onSubmit={e => { e.preventDefault(); void run(async () => { await api("integration/services/save", serviceSavePayload(service)); setService(undefined); await load(); }); }}>
      <label>服务名称<input required value={service.name} onChange={e => setService({ ...service, name: e.target.value })} /></label>
      <label>服务用途<textarea rows={3} maxLength={1000} value={service.description || ""} onChange={e => setService({ ...service, description: e.target.value })} placeholder="说明该服务承载的业务能力和使用场景" /></label><label>服务 Base URL<input type="url" required value={service.baseUrl} onChange={e => setService({ ...service, baseUrl: e.target.value })} placeholder="https://erp.example.com 或 http://127.0.0.1:9001" /></label>
      <div className="form-grid"><label>认证方式<select value={service.authType} onChange={e => setService({ ...service, authType: e.target.value, credential: "", credentialConfigured: e.target.value === service.authType && service.credentialConfigured })}><option value="none">无需认证</option><option value="bearer">Bearer Token</option><option value="oauth2-password">OAuth2 密码模式</option><option value="mes-website">MES 网站账号认证</option></select></label><label>状态<select value={service.status} onChange={e => setService({ ...service, status: e.target.value })}><option value="active">启用</option><option value="disabled">停用</option></select></label></div>
      {service.authType === "bearer" && <label>访问凭证<input type="password" value={service.credential} onChange={e => setService({ ...service, credential: e.target.value })} placeholder={service.credentialConfigured ? "已保存，留空保持不变" : "Bearer 认证时填写至少 24 字符"} /></label>}
      {service.authType === "oauth2-password" && <>
        <label>OAuth2 Token 地址<input required={!service.credentialConfigured} value={service.tokenUrl || ""} onChange={e => setService({ ...service, tokenUrl: e.target.value })} placeholder="https://mes.example.com/uaa/oauth/token" /></label>
        <div className="form-grid"><label>客户端 ID<input value={service.clientId || ""} onChange={e => setService({ ...service, clientId: e.target.value })} placeholder={service.credentialConfigured ? "已保存，留空保持不变" : "MES OAuth client_id"} /></label><label>客户端 Secret<input type="password" value={service.clientSecret || ""} onChange={e => setService({ ...service, clientSecret: e.target.value })} placeholder={service.credentialConfigured ? "已保存，留空保持不变" : "MES OAuth client_secret"} /></label></div>
        <div className="form-grid"><label>MES UAT 账号<input value={service.username || ""} onChange={e => setService({ ...service, username: e.target.value })} placeholder={service.credentialConfigured ? "已保存，留空保持不变" : "应用登录账号"} /></label><label>MES UAT 密码<input type="password" value={service.password || ""} onChange={e => setService({ ...service, password: e.target.value })} placeholder={service.credentialConfigured ? "已保存，留空保持不变" : "应用登录密码"} /></label></div>
        <div className="form-grid"><label>客户端认证方式<select value={service.clientAuth || "basic"} onChange={e => setService({ ...service, clientAuth: e.target.value })}><option value="basic">HTTP Basic（默认）</option><option value="body">请求体 client_id/client_secret</option></select></label><label>OAuth Scope（可选）<input value={service.scope || ""} onChange={e => setService({ ...service, scope: e.target.value })} placeholder="按 MES 客户端要求填写" /></label></div>
        <small className="permission-help">配置会加密保存。MoonBridge 自动获取、缓存和刷新 Token，用户与 AI 无需手工处理 Token。</small>
      </>}
      {service.authType === "mes-website" && <>
        <label>MES 网站地址<input required={!service.credentialConfigured} value={service.loginBaseUrl || ""} onChange={e => setService({ ...service, loginBaseUrl: e.target.value })} placeholder="https://mes.example.com" /></label>
        <div className="form-grid"><label>租户 ID<input value={service.tenantId || ""} onChange={e => setService({ ...service, tenantId: e.target.value })} placeholder={service.credentialConfigured ? "已保存，留空保持不变" : "MES 租户 ID"} /></label><label>网站账号<input value={service.username || ""} onChange={e => setService({ ...service, username: e.target.value })} placeholder={service.credentialConfigured ? "已保存，留空保持不变" : "MES 网站登录账号"} /></label></div>
        <label>网站密码<input type="password" value={service.password || ""} onChange={e => setService({ ...service, password: e.target.value })} placeholder={service.credentialConfigured ? "已保存，留空保持不变" : "MES 网站登录密码"} /></label>
        <small className="permission-help">按 MES 网页登录协议完成租户校验、密码加密和 Token 获取。配置加密保存，程序自动刷新 Token，无需 OAuth Client Secret。</small>
      </>}
      <FormError error={error}/><div className="actions end"><button type="button" onClick={() => setService(undefined)}>取消</button><button className="primary" disabled={busy}><Save />{busy ? "保存中…" : "保存服务"}</button></div>
    </form></Modal>}
    {iface && <Modal title={iface.id ? "编辑接口" : "新增接口"} close={() => setIface(undefined)}><form className="enterprise-form" onSubmit={e => { e.preventDefault(); void run(async () => { await api("integration/interfaces/save", { ...iface, requestSchema: typeof iface.requestSchema === "string" ? parse(iface.requestSchema) : iface.requestSchema, responseMapping: typeof iface.responseMapping === "string" ? parse(iface.responseMapping) : iface.responseMapping }); setIface(undefined); await load(); }); }}>
      <div className="form-grid"><label>所属服务<select value={iface.serviceId} onChange={e => setIface({ ...iface, serviceId: e.target.value })} required><option value="">请选择</option>{catalog.services.map((row: any) => <option key={row.id} value={row.id}>{row.name}</option>)}</select></label><label>所属模块<input required value={iface.module} onChange={e => setIface({ ...iface, module: e.target.value })} /></label></div>
      <label>接口名称<input required value={iface.name} onChange={e => setIface({ ...iface, name: e.target.value })} /></label>
      <label>接口说明<textarea rows={2} value={iface.description} onChange={e => setIface({ ...iface, description: e.target.value })} /></label>
      <div className="form-grid three"><label>方法<select value={iface.method} onChange={e => setIface({ ...iface, method: e.target.value })}><option>POST</option><option>GET</option><option>PUT</option><option>DELETE</option></select></label><label>动作<select value={iface.action} onChange={e => setIface({ ...iface, action: e.target.value })}><option value="read">只读</option><option value="write">写预检</option></select></label><label>权限范围<input required value={iface.scope} onChange={e => setIface({ ...iface, scope: e.target.value })} /></label></div>
      <label>请求路径<input required value={iface.path} onChange={e => setIface({ ...iface, path: e.target.value })} placeholder="/webhook/query 或 /customers/{customerId}" /></label>
      <label>请求 JSON Schema<textarea className="code-input" rows={7} value={typeof iface.requestSchema === "string" ? iface.requestSchema : pretty(iface.requestSchema)} onChange={e => setIface({ ...iface, requestSchema: e.target.value })} /></label>
      <label>响应映射<textarea className="code-input" rows={3} value={typeof iface.responseMapping === "string" ? iface.responseMapping : pretty(iface.responseMapping)} onChange={e => setIface({ ...iface, responseMapping: e.target.value })} placeholder={'{"departmentField":"department"}'} /></label>
      <FormError error={error}/><div className="actions end"><button type="button" onClick={() => setIface(undefined)}>取消</button><button className="primary" disabled={busy}><Save />{busy ? "保存中…" : "保存接口"}</button></div>
    </form></Modal>}
    {confirmation && <Confirm data={confirmation} finish={ok => { closeConfirmation(); if (ok) void confirmation.resolve(ok); }} />}
  </div>;
}

function KnowledgePage({ api, me }: { api: Api; me: Actor }) {
  const [documents, setDocuments] = useState<any[]>([]);
  const [documentSearchInput, setDocumentSearchInput] = useState("");
  const [documentSearch, setDocumentSearch] = useState("");
  const [documentStatusFilter, setDocumentStatusFilter] = useState("");
  const [documentScopeFilter, setDocumentScopeFilter] = useState("");
  const [documentPage, setDocumentPage] = useState(1);
  const [section, setSection] = useState<"search" | "import">("search");
  const [file, setFile] = useState<File>();
  const [title, setTitle] = useState("");
  const [splitMethod, setSplitMethod] = useState("hybrid");
  const [embeddingConfigId, setEmbeddingConfigId] = useState("");
  const [vectorStoreId, setVectorStoreId] = useState("postgres");
  const [ragOptions, setRagOptions] = useState<any>({ embeddingModels: [], vectorStores: [] });
  const [lastImportInfo, setLastImportInfo] = useState("");
  const [scope, setScope] = useState(() => me.capabilities.find(cap => cap.code === "sales.customer_month")?.code || me.capabilities[0]?.code || "");
  const [query, setQuery] = useState("客户订单和毛利如何统计？");
  const [result, setResult] = useState<any>({ items: [] });
  const [preview, setPreview] = useState<any>();
  const { error, errorDetail, notice, busy, run, setError } = useFeedback();
  const { confirmation, confirmAction, closeConfirmation } = useConfirmation(run);
  const load = async () => setDocuments(await api("rag/documents"));
  useEffect(() => { void load().catch(e => setError(e)); }, []);
  useEffect(() => { void api("rag/options").then(setRagOptions).catch(() => undefined); }, []);
  const previewDocument = (doc: any) => run(async () => setPreview(await api(`rag/documents/${doc.id}/content`)));
  const admin = me.rights.includes("catalog");
  const selectedCapability = me.capabilities.find(cap => cap.code === scope);
  const scopeName = (code: string) => scopeLabel(me, code);
  const documentScopes = [...new Set(documents.map(doc => doc.scope).filter(Boolean))];
  const filteredDocuments = documents.filter(doc => {
    const haystack = `${doc.title || ""} ${doc.fileName || ""} ${doc.embeddingModel || ""} ${scopeName(doc.scope)}`.toLowerCase();
    return (!documentSearch || haystack.includes(documentSearch.trim().toLowerCase())) && (!documentStatusFilter || doc.status === documentStatusFilter) && (!documentScopeFilter || doc.scope === documentScopeFilter);
  });
  const documentPageSize = 12;
  const documentPageCount = Math.max(1, Math.ceil(filteredDocuments.length / documentPageSize));
  const currentDocumentPage = Math.min(documentPage, documentPageCount);
  const visibleDocuments = filteredDocuments.slice((currentDocumentPage - 1) * documentPageSize, currentDocumentPage * documentPageSize);
  const resetDocumentFilters = () => {
    setDocumentSearchInput("");
    setDocumentSearch("");
    setDocumentStatusFilter("");
    setDocumentScopeFilter("");
    setDocumentPage(1);
  };

  const displayEmbeddingModel = (name?: string) => !name || name === "pending" ? "未完成向量化" : name === "local-keywords-v1" || name === "legacy-lexical-v1" ? "本地关键词向量" : name;
  const vectorStatusLabel = (status: string) => ({ qdrant: "Qdrant 向量库", postgres: "内置向量存储", postgres_fallback: "内置向量存储（回退）", cleanup_pending: "向量库清理中", qdrant_deleted: "向量库已清理", cleanup_failed: "向量库待清理" } as Record<string, string>)[status] || "内置向量存储";
  const vectorBackendLabel = (backend: string) => ({ qdrant: "Qdrant 向量库", postgres: "内置向量存储", "postgres-fallback": "内置向量存储（外部向量库回退）" } as Record<string, string>)[backend] || "内置向量存储";
  const splitDescription: Record<string, string> = {
    hybrid: "智能混合切分：按标题与句读边界聚合，单块约 900 字，相邻块保留最多 150 字上下文重叠。",
    semantic: "语义切分：按段落与语义换行边界切分，单块约 700 字，超长段落自动二次切分。",
    fixed: "固定长度切分：按固定字符窗口切分，单块 900 字、步长 700 字（相邻块重叠 200 字）。",
  };

  return <div className="enterprise-page">
    <div className="agent-subtabs" role="tablist" onKeyDown={navigateTabs} aria-label="知识库工作区">
      <button role="tab" tabIndex={section === "search" ? 0 : -1} aria-selected={section === "search"} className={section === "search" ? "active" : ""} onClick={() => setSection("search")}><Search />知识检索</button>
      {admin && <button role="tab" tabIndex={section === "import" ? 0 : -1} aria-selected={section === "import"} className={section === "import" ? "active" : ""} onClick={() => setSection("import")}><Upload />文档导入与管理 <span>{documents.length}</span></button>}
    </div>
    <FeedbackNotice error={error} errorDetail={errorDetail} notice={notice} busy={busy} />
    {admin && section === "import" && <section className="upload-panel">
      <div><span className="eyebrow">文档导入</span><h3>导入企业文档</h3><p>支持 TXT、Markdown、HTML、JSON、CSV、PDF、DOCX。选择向量模型与向量库后完成切分、向量化和写入；外部向量库异常会自动回退内置存储。</p></div>
      <div className="form-grid">
        <label>知识标题<input value={title} onChange={e => setTitle(e.target.value)} placeholder={file?.name || "例如：客户经营统计口径"} /></label>
        <label className="permission-field">知识访问范围<div className="permission-control"><ShieldCheck /><select aria-label="知识访问范围" title={selectedCapability?.code} value={scope} onChange={e => setScope(e.target.value)}>{me.capabilities.map(cap => <option key={cap.code} value={cap.code}>{cap.name}</option>)}</select></div><small className="permission-help">仅具有“{selectedCapability?.name || "未分配权限"}”权限的员工可以检索和使用这份文档。</small></label>
      </div>
      <div className="form-grid">
        <label>切分方式<select aria-label="切分方式" value={splitMethod} onChange={e => setSplitMethod(e.target.value)}><option value="hybrid">智能混合切分（推荐）</option><option value="semantic">语义切分</option><option value="fixed">固定长度切分</option></select><small className="permission-help">{splitDescription[splitMethod] || splitDescription.hybrid}</small></label>
        <label>文档文件<input type="file" accept=".txt,.md,.markdown,.html,.htm,.json,.csv,.log,.pdf,.docx" onChange={e => setFile(e.target.files?.[0])} /></label>
      </div>
      <div className="form-grid">
        <label>向量模型<select aria-label="向量模型" value={embeddingConfigId} onChange={e => setEmbeddingConfigId(e.target.value)}><option value="">自动选择默认向量模型（未配置时用本地向量）</option>{(ragOptions.embeddingModels || []).map((item: any) => <option key={item.id} value={item.id}>{item.label}{item.endpoint ? ` · ${item.endpoint}` : ""}</option>)}</select><small className="permission-help">如 bge-m3；显式选择的向量模型调用失败会明确报错，不会静默替换为假向量。</small></label>
        <label>向量库<select aria-label="向量库" value={vectorStoreId} onChange={e => setVectorStoreId(e.target.value)}><option value="postgres">内置 PostgreSQL 向量存储（默认稳定）</option><option value="auto">自动优先已配置向量库（失败自动回退内置存储）</option>{(ragOptions.vectorStores || []).map((item: any) => <option key={item.id} value={item.id}>{item.label}</option>)}</select><small className="permission-help">使用 Qdrant 时自动按向量维度创建集合（集合前缀_维度）并写入向量点位。</small></label>
      </div>
      {lastImportInfo && <small className="permission-help" role="status">{lastImportInfo}</small>}
      <button aria-busy={busy} className="primary" disabled={!file || !title || !scope || busy} onClick={() => run(async () => {
        const content = await documentText(file!);
        if (!content.trim()) throw Error("文档没有可导入的文本");
        if (content.length > 1000000) throw Error("解析后的文本不能超过 100 万字符");
        try {
          const queued = await api("rag/documents", { title, fileName: file!.name, content, splitMethod, scope, embeddingConfigId, vectorStoreId });
          const completed = await waitForResource(api, "runs/" + queued.runId);
          if (completed.state !== "COMPLETED") throw Error(errorMessage(completed.result?.error || "RAG_INDEX_FAILED"));
          const vectorStatus = completed.result?.vectorStatus || "postgres";
          const modelLabel = displayEmbeddingModel(completed.result?.embeddingModel);
          setLastImportInfo(vectorStatus === "qdrant"
            ? `索引完成：向量模型 ${modelLabel} 已写入 Qdrant 向量库。`
            : vectorStatus === "postgres_fallback"
              ? `索引完成：外部向量库暂不可用，已自动回退并写入内置向量存储（向量模型 ${modelLabel}）。`
              : `索引完成：向量模型 ${modelLabel}，已写入内置向量存储。`);
          setFile(undefined); setTitle(""); setResult({ items: [] });
        } finally {
          await load();
        }
      })}><Upload />切分、向量化并写入</button>
    </section>}
    {section === "search" && <section className="search-panel"><label>权限内知识检索<div className="search-line"><input value={query} onChange={e => setQuery(e.target.value)} /><button className="primary" disabled={busy} onClick={() => run(async () => setResult(await api("rag/search", { query, scope: "" })))}><Search />检索并精排</button></div></label>{result.embeddingModel && <small>向量模型：{displayEmbeddingModel(result.embeddingModel)} · 向量存储：{vectorBackendLabel(result.vectorBackend)} · {result.rerank}</small>}</section>}
    {section === "search" && <section className="enterprise-grid">
      {section === "search" && !result.items.length && <Empty title="输入问题，检索权限内知识">系统会自动完成权限校验、向量匹配和精排。</Empty>}
      {section === "search" && result.items.map((item: any) => <article className="enterprise-card" key={`${item.document_id}-${item.seq}`}><div className="entity-head"><span className="entity-icon"><FileText /></span><div><strong>{item.title}</strong><small>知识块 #{item.seq + 1} · 相关度 {item.score}%</small></div><span className="scope-chip">{scopeName(item.scope)}</span></div><p>{item.content}</p></article>)}
    </section>}
    {section === "import" && <section className="document-query-panel"><form onSubmit={event => { event.preventDefault(); setDocumentSearch(documentSearchInput.trim()); setDocumentPage(1); }}><div className="document-query-head"><span><Search /><strong>文档查询</strong></span><small>{filteredDocuments.length} / {documents.length} 份文档</small></div><div className="document-query-grid"><label>文档关键词<div className="search-line"><input value={documentSearchInput} onChange={event => { setDocumentSearchInput(event.target.value); setDocumentPage(1); }} placeholder="输入标题、文件名、向量模型或权限名称" /><button className="primary" type="submit"><Search />查询文档</button></div></label><label>发布状态<select value={documentStatusFilter} onChange={event => { setDocumentStatusFilter(event.target.value); setDocumentPage(1); }}><option value="">全部状态</option><option value="ready">可检索</option><option value="processing">处理中</option><option value="failed">失败</option><option value="revoked">已撤销</option></select></label><label>访问范围<select value={documentScopeFilter} onChange={event => { setDocumentScopeFilter(event.target.value); setDocumentPage(1); }}><option value="">全部范围</option>{documentScopes.map(code => <option key={code} value={code}>{scopeName(code)}</option>)}</select></label><button type="button" onClick={resetDocumentFilters}>重置筛选</button></div></form></section>}
    {section === "import" && <section className="enterprise-grid document-list">
      {visibleDocuments.map((doc: any) => <article className="enterprise-card" key={doc.id}><div className="entity-head"><span className="entity-icon"><FileText /></span><div><strong>{doc.title}</strong><small>{doc.fileName} · {doc.chunkCount} 块 · {displayEmbeddingModel(doc.embeddingModel)}</small></div><span className={"badge " + (doc.status === "ready" ? "green" : doc.status === "failed" ? "red" : "amber")}>{label(doc.status)}</span></div><div className="entity-meta"><span>{doc.splitMethod === "hybrid" ? "智能混合切分" : doc.splitMethod === "fixed" ? "固定长度切分" : "语义切分"}</span><span>{vectorStatusLabel(doc.vectorStatus)}</span><span>{scopeName(doc.scope)}</span><span>版本 {doc.revision} · {fmt(doc.created)}</span></div>{doc.vectorStatus === "postgres_fallback" && <p className="document-vector-note" role="status">{doc.vectorError || "外部向量库暂不可用，当前使用内置向量存储"}</p>}{doc.error && <p role="alert">{doc.error}</p>}{admin && doc.status !== "revoked" && <div className="entity-actions"><button className="danger" onClick={() => confirmAction("撤销文档发布", "撤销后，该文档及其分块将不再出现在助手和知识搜索结果中，历史审计记录仍会保留。", async () => { await api("rag/documents/delete", { id: doc.id }); await load(); })}><Trash2 />撤销发布</button></div>}<button className="document-preview-button" aria-label={`预览文档 ${doc.title}`} title="预览完整文档" onClick={() => previewDocument(doc)}><Eye /></button></article>)}
      {!visibleDocuments.length && <Empty title="没有匹配的文档">调整关键词、发布状态或访问范围后重新查询。</Empty>}
    </section>}
    {section === "import" && filteredDocuments.length > 0 && <div className="run-pagination document-pagination" aria-label="文档分页"><button disabled={currentDocumentPage <= 1} onClick={() => setDocumentPage(currentDocumentPage - 1)}><ChevronLeft />上一页</button><span>每页 {documentPageSize} 份 · 第 {currentDocumentPage} / {documentPageCount} 页 · 共 {filteredDocuments.length} 份</span><button disabled={currentDocumentPage >= documentPageCount} onClick={() => setDocumentPage(currentDocumentPage + 1)}>下一页<ChevronRight /></button></div>}
    {preview && <Modal title={`${preview.title} · 文档预览`} side close={() => setPreview(undefined)}><div className="document-preview-modal"><div className="document-preview-meta"><span><FileText />{preview.fileName}</span><small>{scopeName(preview.scope)} · {preview.status}</small></div>{preview.reconstructed ? <p className="document-preview-note">当前内容按知识分块顺序重组，可能与原始文件的换行和分块边界不同。</p> : <p className="document-preview-note">{preview.contentSource === "upload" ? "展示原始上传文本内容。" : "展示旧知识库保存的完整文本内容。"} PDF、DOCX 等格式展示的是解析后的文本。</p>}<pre className="document-preview-content">{preview.content}</pre></div></Modal>}
    {confirmation && <Confirm data={confirmation} finish={ok => { closeConfirmation(); if (ok) void confirmation.resolve(ok); }} />}
  </div>;
}

function AgentPage({ api, me }: { api: Api; me: Actor }) {
  const [agents, setAgents] = useState<any[]>([]);
  const [catalog, setCatalog] = useState<any>({ interfaces: [] });
  const [runs, setRuns] = useState<any[]>([]);
  const [apps, setApps] = useState<any[]>([]);
  const [section, setSection] = useState<"launch" | "tasks" | "flow" | "agents" | "apps">("tasks");
  const [editor, setEditor] = useState<any>();
  const [publisher, setPublisher] = useState<any>();
  const [goal, setGoal] = useState("查询中兴公司客户订单、出货和毛利并汇总");
  const [selectedRunId, setSelectedRunId] = useState("");
  const [filter, setFilter] = useState("");
  const [stateFilter, setStateFilter] = useState("");
  const [page, setPage] = useState(1);
  const [flowFilter, setFlowFilter] = useState("");
  const [flowStateFilter, setFlowStateFilter] = useState("");
  const [flowLimit, setFlowLimit] = useState(20);
  const [flowFocusRunId, setFlowFocusRunId] = useState("");
  const [activeFlowId, setActiveFlowId] = useState("");
  const loadSeq = useRef(0);
  const { error, errorDetail, notice, busy, run, setError } = useFeedback();
  const { confirmation, confirmAction, closeConfirmation } = useConfirmation(run);
  const admin = me.rights.includes("catalog");
  const load = async () => {
    const requestId = ++loadSeq.current;
    const [agentRows, runRows, interfaceRows, appRows] = await Promise.all([api("agents"), api("orchestrations"), api("integration/catalog"), admin ? api("orchestration/apps") : Promise.resolve([])]);
    if (requestId !== loadSeq.current) return;
    setAgents(agentRows);
    setRuns(runRows);
    setCatalog(interfaceRows);
    setApps(appRows);
    setSelectedRunId(current => current || runRows[0]?.id || "");
  };
  useEffect(() => { void load().catch(e => setError(e)); }, []);
  useEffect(() => {
    if (!runs.some(item => ["QUEUED", "RUNNING"].includes(item.state))) return;
    const timer = setInterval(() => { void load().catch(e => setError(e)); }, 500);
    return () => clearInterval(timer);
  }, [runs]);
  const filteredRuns = runs.filter(item => (!filter || item.goal.toLowerCase().includes(filter.toLowerCase()) || item.id.includes(filter)) && (!stateFilter || item.state === stateFilter));
  const pageCount = Math.max(1, Math.ceil(filteredRuns.length / 5));
  const currentPage = Math.min(page, pageCount);
  const visibleRuns = filteredRuns.slice((currentPage - 1) * 5, currentPage * 5);
  const selectedRun = runs.find(item => item.id === selectedRunId) || visibleRuns[0];
  const interfaceName = (id: string) => catalog.interfaces.find((item: any) => item.id === id)?.name || "历史接口（已移除）";
  const agentName = (id: string) => agents.find(agent => agent.id === id)?.name || id;
  const flowSource = flowFocusRunId ? [...runs].sort((left, right) => Number(right.id === flowFocusRunId) - Number(left.id === flowFocusRunId)) : runs;
  const flowRuns = flowSource.filter(item => (!flowFilter || item.goal.toLowerCase().includes(flowFilter.toLowerCase()) || item.id.includes(flowFilter)) && (!flowStateFilter || item.state === flowStateFilter)).slice(0, flowLimit);
  const flowGroups = buildAgentFlowGroups(flowRuns);
  const flowGroupIds = flowGroups.map(group => group.id).join("|");
  useEffect(() => {
    if (!flowGroups.some(group => group.id === activeFlowId)) setActiveFlowId(flowGroups[0]?.id || "");
  }, [flowGroupIds, activeFlowId]);
  const activeFlow = flowGroups.find(group => group.id === activeFlowId) || flowGroups[0];
  const runGoals = Object.fromEntries(flowRuns.map(item => [item.id, item.goal]));
  const openRun = (runId: string) => {
    setSelectedRunId(runId);
    setFlowFocusRunId("");
    setSection("tasks");
  };
  return <div className="enterprise-page">
    <PageActions action={section === "agents" && admin ? <button onClick={() => setEditor({ id: "", name: "", role: "executor", providerId: "", model: "", scopes: ["sales.customer_month"], status: "active", reportCapabilityText: JSON.stringify({ enabled: false }, null, 2) })}><Plus />注册 Agent</button> : undefined} />
    <div className="agent-subtabs" role="tablist" onKeyDown={navigateTabs} aria-label="Agent 工作区">
      <button role="tab" tabIndex={section === "launch" ? 0 : -1} aria-selected={section === "launch"} className={section === "launch" ? "active" : ""} onClick={() => setSection("launch")}><Play />下发任务</button>
      <button role="tab" tabIndex={section === "tasks" ? 0 : -1} aria-selected={section === "tasks"} className={section === "tasks" ? "active" : ""} onClick={() => setSection("tasks")}><ListChecks />任务记录</button>
      <button role="tab" tabIndex={section === "flow" ? 0 : -1} aria-selected={section === "flow"} className={section === "flow" ? "active" : ""} onClick={() => setSection("flow")}><Network />Agent 图编排</button>
      <button role="tab" tabIndex={section === "agents" ? 0 : -1} aria-selected={section === "agents"} className={section === "agents" ? "active" : ""} onClick={() => setSection("agents")}><Bot />Agent 管理 <span>{agents.length}</span></button>
      {admin && <button role="tab" tabIndex={section === "apps" ? 0 : -1} aria-selected={section === "apps"} className={section === "apps" ? "active" : ""} onClick={() => setSection("apps")}><ListChecks />编排应用 <span>{apps.length}</span></button>}
    </div>
    <FeedbackNotice error={editor ? "" : error} errorDetail={errorDetail} notice={notice} busy={busy} />
    {section === "launch" && <section className="task-launcher"><label>任务目标<textarea rows={3} value={goal} onChange={e => setGoal(e.target.value)} /></label><button className="primary" onClick={() => run(async () => { const queued = await api("orchestrations", { goal }); const planned = await waitForResource(api, "runs/" + queued.planningRunId); if (!planned.result?.orchestrationId) throw Error(planned.result?.answer || "当前权限内没有可执行步骤"); setSelectedRunId(planned.result.orchestrationId); setSection("tasks"); await load(); })}><Play />自动规划并执行</button></section>}
    {section === "tasks" && <>
      <div className="run-filters">
        <label>搜索任务<input value={filter} onChange={e => { setFilter(e.target.value); setPage(1); }} placeholder="输入目标或任务编号" /></label>
        <label>任务状态<select value={stateFilter} onChange={e => { setStateFilter(e.target.value); setPage(1); }}><option value="">全部状态</option><option value="COMPLETED">已完成</option><option value="PARTIAL">部分完成</option><option value="FAILED">失败</option><option value="RUNNING">执行中</option></select></label>
        <span>{filteredRuns.length} 条记录</span>
      </div>
      <section className="run-browser">
        <div className="run-history" aria-label="任务记录">
          {visibleRuns.map(item => <button key={item.id} className={"run-history-item " + (selectedRun?.id === item.id ? "active" : "")} onClick={() => setSelectedRunId(item.id)}>
            <span className="run-history-top"><strong>{item.goal}</strong><span className={"badge " + (item.state === "COMPLETED" ? "green" : item.state === "FAILED" ? "red" : "amber")}>{label(item.state)}</span></span>
            <small><Clock3 />{fmt(item.created)} · #{item.id.slice(0, 8)}</small>
          </button>)}
          {!visibleRuns.length && <Empty title="没有匹配的任务">调整筛选条件，或下发一个新任务。</Empty>}
          <div className="run-pagination"><button disabled={currentPage <= 1} onClick={() => setPage(currentPage - 1)}><ChevronLeft />上一页</button><span>{currentPage} / {pageCount}</span><button disabled={currentPage >= pageCount} onClick={() => setPage(currentPage + 1)}>下一页<ChevronRight /></button></div>
        </div>
        <article className="run-detail">
          {selectedRun ? <>
            <div className="run-detail-head"><div><span className="eyebrow">任务详情</span><h3>{selectedRun.goal}</h3><small title={selectedRun.id}>任务 #{selectedRun.id.slice(0, 8)} · {fmt(selectedRun.created)}</small></div><span className={"badge " + (selectedRun.state === "COMPLETED" ? "green" : "amber")}>{label(selectedRun.state)}</span></div>
            <p className="run-answer">{selectedRun.answer}</p>
            <div className="run-summary"><div><small>任务步骤</small><strong>{selectedRun.steps.length}</strong></div><div><small>成功步骤</small><strong>{selectedRun.steps.filter((step: any) => step.state === "SUCCEEDED").length}</strong></div><div><small>预检／异常</small><strong>{selectedRun.steps.filter((step: any) => step.state !== "SUCCEEDED").length}</strong></div></div>
            <div className="run-detail-views"><button onClick={() => { setFlowFilter(""); setFlowStateFilter(""); setFlowFocusRunId(selectedRun.id); setSection("flow"); }}><Network />查看 Agent 协作图</button>{admin && selectedRun.state === "COMPLETED" && <button className="primary" onClick={() => setPublisher({ sourceRunId: selectedRun.id, name: `${selectedRun.goal.slice(0, 48)} Agent`, category: "", subcategory: "", description: selectedRun.goal, serviceId: "", dataScope: "department", riskLevel: selectedRun.steps.some((step: any) => step.interface_id && catalog.interfaces.find((row: any) => row.id === step.interface_id)?.action === "write") ? "mixed" : "read", inputSchemaText: JSON.stringify({ type: "object", properties: {}, required: [] }, null, 2), outputContractText: JSON.stringify({ type: "object" }, null, 2), metricName: "", metricLabel: "", metricKind: "count", metricField: "", maxPages: 50, maxRows: 10000, timeoutSeconds: 60, maxReplans: 2 })}><Plus />发布为正式 Agent</button>}</div>
            <section className="step-section"><div className="step-section-head"><h4>执行时间线</h4><small>展开单步可查看输入输出</small></div><div className="step-timeline">
              {selectedRun.steps.map((step: any) => <details key={step.id} data-step-seq={step.seq} className="step-item"><summary><span className="step-index">{step.seq + 1}</span><div><strong>{interfaceName(step.interface_id)}</strong><small>{agentName(step.agent_id)}</small></div><span className={"badge " + (step.state === "SUCCEEDED" ? "green" : "amber")}>{step.state === "SUCCEEDED" ? "已完成" : label(step.state)}</span></summary><div className="step-technical">接口编码 <code>{step.interface_id}</code></div><pre>{pretty(step.output || step.error)}</pre></details>)}
            </div></section>
            {Object.keys(selectedRun.shared_state || {}).length > 0 && <details className="shared-state"><summary>查看共享状态与汇总结果</summary><pre>{pretty(selectedRun.shared_state)}</pre></details>}
          </> : <Empty title="选择一个任务">从左侧任务记录中选择一项查看执行时间线和证据。</Empty>}
        </article>
      </section>
    </>}
    {section === "flow" && <section className="agent-flow-workspace">
      <div className="run-filters">
        <label>筛选聚合任务<input value={flowFilter} onChange={e => setFlowFilter(e.target.value)} placeholder="输入任务目标或编号" /></label>
        <label>任务状态<select value={flowStateFilter} onChange={e => setFlowStateFilter(e.target.value)}><option value="">全部状态</option><option value="COMPLETED">已完成</option><option value="PARTIAL">部分完成</option><option value="FAILED">失败</option><option value="RUNNING">执行中</option></select></label>
        <label>聚合数量<select value={flowLimit} onChange={e => setFlowLimit(Number(e.target.value))}><option value={10}>最近 10 个任务</option><option value={20}>最近 20 个任务</option><option value={50}>最近 50 个任务</option></select></label>
        <span>{flowRuns.length} 个任务 · {flowGroups.length} 条流程</span>
      </div>
      <div className="agent-flow-workspace-note"><Network /><div><strong>跨任务 Agent 协作图</strong><small>左侧选择独立流程，右侧查看画布；点击节点在旁侧显示悬浮说明。</small></div></div>
      <div className="agent-flow-workspace-main">
        <div className="agent-flow-directory">
          <div className="agent-flow-directory-head"><strong>图编排目录</strong><span>{flowGroups.length} 条流程</span></div>
          <div className="agent-flow-process-tabs" role="list" aria-label="图编排目录">{flowGroups.map(group => <button role="option" aria-selected={activeFlow?.id === group.id} className={"agent-flow-process-tab " + (activeFlow?.id === group.id ? "active" : "")} key={group.id} onClick={() => setActiveFlowId(group.id)}><span><strong>{group.title}</strong><small>{group.taskCount} 个任务 · {group.agentCount} 个 Agent · {group.callCount} 次调用</small></span><span className={"badge " + (group.state === "SUCCEEDED" ? "green" : group.state === "FAILED" ? "red" : "amber")}>{label(group.state)}</span></button>)}</div>
        </div>
        <div className="agent-flow-canvas-panel">
          {activeFlow && <div className="agent-flow-active-summary"><div><span>当前流程</span><strong>{activeFlow.title}</strong></div><span>{activeFlow.taskCount} 个任务 · {activeFlow.agentCount} 个 Agent · {activeFlow.callCount} 次调用</span></div>}
          {activeFlow && <AgentFlowCanvas key={activeFlow.id} graph={activeFlow.graph} onOpenRun={openRun} runGoals={runGoals} />}
        </div>
      </div>
    </section>}
    {section === "apps" && <section className="enterprise-grid">{apps.map(app => <article className="enterprise-card role-card" key={app.id}><div className="entity-head"><span className="entity-icon"><ListChecks /></span><div><strong>{app.name}</strong><small>{app.serviceName} · {app.coordinatorName}</small></div><span className="badge green">{label(app.status)}</span></div><p>{app.description}</p><div className="entity-meta"><span>{app.steps.length} 个编排步骤</span><span>{app.permissionScopes.length} 项权限</span></div><PermissionOverview row={{ ...app, scopes: app.permissionScopes || [], denied: [] }} me={me} catalog={catalog} />{!!app.steps.length && <details><summary>查看编排步骤</summary><div className="step-timeline">{app.steps.map((step: any, index: number) => <div className="step-item" key={step.interfaceId + "-" + index}><div className="step-item summary"><span className="step-index">{index + 1}</span><div><strong>{interfaceName(step.interfaceId)}</strong><small>{agentName(step.agentId)}</small></div></div></div>)}</div></details>}{!!app.agentGraph?.nodes?.length && <details className="app-agent-graph"><summary>查看 Agent 图编排</summary><AgentFlowCanvas graph={app.agentGraph} /></details>}</article>)}</section>}
    {section === "agents" && <section className="enterprise-grid">{agents.map(agent => <article className="enterprise-card role-card" key={agent.id}><div className="entity-head"><span className="entity-icon"><Bot /></span><div><strong>{agent.name}</strong><small>{agentRoleLabel(agent.role)} · {agent.model || "默认模型"}</small></div><span className="badge green">{label(agent.status)}</span>{agent.reportCapability?.enabled && <span className="badge blue">报表已启用</span>}</div><div className="entity-meta"><span>{agent.category || "未分类"}{agent.subcategory ? ` / ${agent.subcategory}` : ""}</span><span>{agent.lifecycle === "published" ? "已发布" : agent.lifecycle || "已发布"}</span><span>版本 {agent.version || 1}</span></div>{agent.definition?.description && <p>{agent.definition.description}</p>}<PermissionOverview row={{ ...agent, denied: [] }} me={me} catalog={catalog} />{admin && <div className="entity-actions"><button onClick={() => setEditor({ id: agent.id, name: agent.name, role: agent.role, providerId: agent.providerId || "", model: agent.model || "", scopes: agent.scopes || [], status: agent.status, version: agent.version, category: agent.category || "", subcategory: agent.subcategory || "", lifecycle: agent.lifecycle || "published", reportCapabilityText: JSON.stringify(agent.reportCapability || agent.report_capability || { enabled: false }, null, 2) })}>编辑</button><button className="danger" onClick={() => confirmAction("删除 Agent", "删除后，该 Agent 将不再参与新的任务编排，已有任务记录和证据不受影响。", async () => { await api("agents/delete", { id: agent.id }); await load(); })}>删除</button></div>}</article>)}</section>}
    {editor && <Modal title={editor.id ? "编辑 Agent" : "注册 Agent"} close={() => setEditor(undefined)}><form className="enterprise-form" onSubmit={e => { e.preventDefault(); void run(async () => { let reportCapability; try { reportCapability = JSON.parse(editor.reportCapabilityText || "{}"); } catch { throw Error("Agent 报表能力配置 JSON 格式有误，请检查字段引号和逗号"); } await api("agents/save", { id: editor.id || "", name: editor.name, role: editor.role, providerId: editor.providerId || "", model: editor.model || "", scopes: editor.scopes || [], status: editor.status, category: editor.category || "", subcategory: editor.subcategory || "", lifecycle: editor.lifecycle || "published", reportCapability }); setEditor(undefined); await load(); }); }}><label>Agent 名称<input required value={editor.name} onChange={e => setEditor({ ...editor, name: e.target.value })} /></label><div className="form-grid"><label>角色<input required value={editor.role} onChange={e => setEditor({ ...editor, role: e.target.value })} placeholder="coordinator / executor / summarizer" /></label><label>状态<select value={editor.status} onChange={e => setEditor({ ...editor, status: e.target.value })}><option value="active">启用</option><option value="disabled">停用</option></select></label></div><div className="form-grid"><label>模型供应商 ID<input value={editor.providerId} onChange={e => setEditor({ ...editor, providerId: e.target.value })} placeholder="留空使用系统默认" /></label><label>模型名称<input value={editor.model} onChange={e => setEditor({ ...editor, model: e.target.value })} placeholder="留空使用供应商默认模型" /></label></div><div className="form-grid"><label>业务分类<input value={editor.category || ""} onChange={e => setEditor({ ...editor, category: e.target.value })} placeholder="例如：MES" /></label><label>能力分类<input value={editor.subcategory || ""} onChange={e => setEditor({ ...editor, subcategory: e.target.value })} placeholder="例如：生产订单统计" /></label></div><div className="form-grid"><label>生命周期<select value={editor.lifecycle || "published"} onChange={e => setEditor({ ...editor, lifecycle: e.target.value })}><option value="published">已发布</option><option value="disabled">停用</option><option value="retired">淘汰</option></select></label><span /></div><label>接口权限范围（逗号分隔）<input value={editor.scopes.join(", ")} onChange={e => setEditor({ ...editor, scopes: csv(e.target.value) })} /><small className="permission-help">列表中会按中文业务名称展示权限范围。</small></label><AgentReportCapabilityEditor value={editor.reportCapabilityText || "{\"enabled\":false}"} onChange={reportCapabilityText => setEditor({ ...editor, reportCapabilityText })} /><FormError error={error}/><div className="actions end"><button type="button" onClick={() => setEditor(undefined)}>取消</button><button className="primary" disabled={busy}><Save />{busy ? "保存中…" : "保存 Agent"}</button></div></form></Modal>}
    {publisher && <Modal title="发布为正式 Agent" close={() => setPublisher(undefined)}><form className="enterprise-form" onSubmit={event => { event.preventDefault(); void run(async () => {
      let inputSchema, outputContract;
      try { inputSchema = JSON.parse(publisher.inputSchemaText); outputContract = JSON.parse(publisher.outputContractText); } catch { throw Error("输入输出契约必须是有效 JSON 对象"); }
      if (publisher.metricName.trim()) outputContract = { ...outputContract, metrics: [{ name: publisher.metricName.trim(), label: publisher.metricLabel.trim() || publisher.metricName.trim(), kind: publisher.metricKind, field: publisher.metricField.trim() }] };
      const source = runs.find(item => item.id === publisher.sourceRunId);
      const steps = (source?.steps || []).map((step: any) => ({ interfaceId: step.interface_id, agentId: step.agent_id, input: step.input || {}, dependsOn: step.checkpoint?.dependsOn || [], bindings: step.checkpoint?.bindings || {} }));
      await api("agents/publish", { sourceRunId: publisher.sourceRunId, name: publisher.name, description: publisher.description, category: publisher.category, subcategory: publisher.subcategory, serviceId: publisher.serviceId, steps, inputSchema, outputContract, dataScope: publisher.dataScope, riskLevel: publisher.riskLevel, budget: { maxPages: Number(publisher.maxPages), maxRows: Number(publisher.maxRows), timeoutSeconds: Number(publisher.timeoutSeconds), maxReplans: Number(publisher.maxReplans) } });
      setPublisher(undefined); setSection("agents"); await load();
    }); }}>
      <div className="model-security-note"><ShieldCheck /><span>发布只形成正式 Agent，不会自动授予任何员工。请随后在“组织与授权”中按角色分配。</span></div>
      <label>Agent 名称<input required maxLength={100} value={publisher.name} onChange={e => setPublisher({ ...publisher, name: e.target.value })} /></label>
      <label>业务用途<textarea rows={3} maxLength={2000} value={publisher.description} onChange={e => setPublisher({ ...publisher, description: e.target.value })} /></label>
      <div className="form-grid"><label>业务分类<input required maxLength={80} value={publisher.category} onChange={e => setPublisher({ ...publisher, category: e.target.value })} placeholder="例如：MES" /></label><label>能力分类<input maxLength={80} value={publisher.subcategory} onChange={e => setPublisher({ ...publisher, subcategory: e.target.value })} placeholder="例如：生产订单统计" /></label></div>
      <div className="form-grid"><label>所属服务<select value={publisher.serviceId} onChange={e => setPublisher({ ...publisher, serviceId: e.target.value })}><option value="">跨服务 / 未指定</option>{catalog.services.map((service: any) => <option key={service.id} value={service.id}>{service.name}</option>)}</select></label><label>数据范围<select value={publisher.dataScope} onChange={e => setPublisher({ ...publisher, dataScope: e.target.value })}><option value="department">当前部门</option></select></label></div>
      <input type="hidden" value={publisher.riskLevel} readOnly />
      <div className="form-grid"><label>输入契约（JSON）<textarea className="code-input" rows={4} value={publisher.inputSchemaText} onChange={e => setPublisher({ ...publisher, inputSchemaText: e.target.value })} /></label><label>输出契约（JSON）<textarea className="code-input" rows={4} value={publisher.outputContractText} onChange={e => setPublisher({ ...publisher, outputContractText: e.target.value })} /></label></div>
      <fieldset className="role-agent-selector"><legend>统计指标（可选）</legend><p>执行完成后按该契约计算实际结果；不需要统计时可留空。</p><div className="form-grid"><label>指标编码<input value={publisher.metricName} onChange={e => setPublisher({ ...publisher, metricName: e.target.value })} placeholder="例如：orderCount" /></label><label>指标名称<input value={publisher.metricLabel} onChange={e => setPublisher({ ...publisher, metricLabel: e.target.value })} placeholder="例如：生产订单数" /></label></div><div className="form-grid"><label>计算方式<select value={publisher.metricKind} onChange={e => setPublisher({ ...publisher, metricKind: e.target.value })}><option value="count">记录数</option><option value="distinctCount">按字段去重计数</option><option value="sum">字段求和</option><option value="avg">字段平均值</option></select></label><label>统计字段<input value={publisher.metricField} onChange={e => setPublisher({ ...publisher, metricField: e.target.value })} placeholder={publisher.metricKind === "count" ? "记录数可不填" : "例如：orderId 或 grossProfit"} /></label></div></fieldset>
      <div className="form-grid three"><label>最大页数<input type="number" min={1} max={100} value={publisher.maxPages} onChange={e => setPublisher({ ...publisher, maxPages: e.target.value })} /></label><label>最大行数<input type="number" min={1} max={100000} value={publisher.maxRows} onChange={e => setPublisher({ ...publisher, maxRows: e.target.value })} /></label><label>超时（秒）<input type="number" min={1} max={300} value={publisher.timeoutSeconds} onChange={e => setPublisher({ ...publisher, timeoutSeconds: e.target.value })} /></label></div>
      <label>最大自动修订次数<select value={publisher.maxReplans} onChange={e => setPublisher({ ...publisher, maxReplans: Number(e.target.value) })}><option value={0}>不自动修订</option><option value={1}>1 次</option><option value={2}>2 次</option></select></label>
      <FormError error={error}/><div className="actions end"><button type="button" onClick={() => setPublisher(undefined)}>取消</button><button className="primary" disabled={busy}><Save />{busy ? "发布中…" : "审核并发布"}</button></div>
    </form></Modal>}
    {confirmation && <Confirm data={confirmation} finish={ok => { closeConfirmation(); if (ok) void confirmation.resolve(ok); }} />}
  </div>;
}

const hostLikeScope = (code: string) => /(?:\d{1,3}\.){3}\d{1,3}|:\d{2,5}(?:\.|\/|$)/.test(code);
const safeScopeLabel = (me: Actor, code: string) => hostLikeScope(code) ? "T100 业务接口权限" : scopeLabel(me, code);

function PermissionOverview({ row, me, catalog }: { row: any; me: Actor; catalog: { services: any[]; interfaces: any[] } }) {
  const [detailsOpen, setDetailsOpen] = useState(false);
  const [detailTab, setDetailTab] = useState<"business" | "technical">("business");
  const serviceNames = new Map(catalog.services.map((service: any) => [service.id, service.name]));
  const interfaceMeta = new Map(catalog.interfaces.map((item: any) => [item.scope, { ...item, serviceName: serviceNames.get(item.service_id) || "业务服务" }]));
  const describe = (code: string) => {
    const meta: any = interfaceMeta.get(code);
    return {
      code,
      name: meta?.name || safeScopeLabel(me, code),
      serviceName: meta?.serviceName || (hostLikeScope(code) ? "T100 服务" : "平台通用能力"),
      module: meta?.module || (hostLikeScope(code) ? "历史扫描接口" : "基础权限"),
      action: meta?.action === "read" ? "只读" : meta?.action === "write" ? "写入预检" : "业务权限",
    };
  };
  const items = row.scopes.map(describe);
  const groups = Object.values(items.reduce((result: Record<string, any>, item: any) => {
    const key = `${item.serviceName} / ${item.module}`;
    if (!result[key]) result[key] = { serviceName: item.serviceName, module: item.module, items: [] };
    result[key].items.push(item);
    return result;
  }, {}));
  return <div className="role-permission-overview">
    <div className="permission-summary-line"><span><strong>{items.length}</strong> 项允许权限</span><span>{groups.length} 个业务分组</span>{row.denied.length > 0 && <span className="permission-denied-summary">显式拒绝 {row.denied.length} 项</span>}</div>
    <div className="permission-group-list">{groups.slice(0, 4).map((group: any) => <span className="permission-group-chip" key={`${group.serviceName}-${group.module}`}><span>{group.serviceName} · {group.module}</span><b>{group.items.length}</b></span>)}{groups.length > 4 && <span className="permission-group-chip">+ {groups.length - 4} 个分组</span>}</div>
    <div className="permission-overview-actions"><button type="button" onClick={() => { setDetailTab("business"); setDetailsOpen(true); }}>查看业务权限明细</button><button type="button" className="ghost" onClick={() => { setDetailTab("technical"); setDetailsOpen(true); }}>技术编码（高级）</button></div>
    {detailsOpen && <Modal title={`${row.name} · 权限明细`} close={() => setDetailsOpen(false)}><div className="permission-modal"><div className="agent-subtabs permission-modal-tabs" role="tablist" aria-label="权限明细类型"><button role="tab" aria-selected={detailTab === "business"} className={detailTab === "business" ? "active" : ""} onClick={() => setDetailTab("business")}>业务权限</button><button role="tab" aria-selected={detailTab === "technical"} className={detailTab === "technical" ? "active" : ""} onClick={() => setDetailTab("technical")}>技术编码</button></div>{detailTab === "business" ? <div className="permission-group-details">{groups.map((group: any) => <section key={`${group.serviceName}-${group.module}`}><h4>{group.serviceName}<small>{group.module}</small></h4>{group.items.map((item: any) => <div className="permission-item" key={item.code}><span>{item.name}</span><small>{item.action}</small></div>)}</section>)}</div> : <div className="permission-technical-list">{items.map((item: any) => <code key={item.code}>{item.code}</code>)}{row.denied.map((code: string) => <code key={`denied-${code}`}>拒绝：{code}</code>)}</div>}</div></Modal>}
  </div>;
}

function AgentGrantOverview({ row, agents }: { row: any; agents: any[] }) {
  const [open, setOpen] = useState(false);
  const byId = new Map(agents.map(agent => [agent.id, agent]));
  const allowed = row.id === "role-admin" ? agents : (row.agentIds || []).map((id: string) => byId.get(id)).filter(Boolean);
  const denied = (row.deniedAgentIds || []).map((id: string) => byId.get(id)).filter(Boolean);
  const groups = [...new Set(allowed.map((agent: any) => agent.category || "未分类"))];
  return <div className="role-permission-overview agent-grant-overview">
    <div className="permission-summary-line"><span><strong>{row.id === "role-admin" ? "全部" : allowed.length}</strong>{row.id === "role-admin" ? " 个已发布 Agent（内置）" : " 个可用 Agent"}</span><span>{groups.length} 个业务分类</span>{denied.length > 0 && <span className="permission-denied-summary">显式拒绝 {denied.length} 个</span>}</div>
    <div className="permission-group-list">{allowed.slice(0, 3).map((agent: any) => <span className="permission-group-chip" key={agent.id}><span>{agent.name}</span><b>v{agent.version || 1}</b></span>)}{allowed.length > 3 && <span className="permission-group-chip">+ {allowed.length - 3} 个 Agent</span>}</div>
    <div className="permission-overview-actions"><button type="button" onClick={() => setOpen(true)}>查看 Agent 权限明细</button></div>
    {open && <Modal title={`${row.name} · Agent 权限`} close={() => setOpen(false)}><div className="permission-modal"><div className="permission-group-details">{allowed.map((agent: any) => <section key={agent.id}><h4>{agent.name}<small>{agent.category || "未分类"}{agent.subcategory ? ` / ${agent.subcategory}` : ""} · v{agent.version || 1}</small></h4><div className="permission-item"><span>{agent.description || "已批准的业务 Agent"}</span><small>{agent.lifecycle === "published" ? "已发布" : agent.lifecycle}</small></div></section>)}{denied.map((agent: any) => <section key={`denied-${agent.id}`}><h4>{agent.name}<small>显式拒绝</small></h4></section>)}{!allowed.length && !denied.length && <Empty title="尚未分配 Agent">编辑角色后可选择需要授权的 Agent。</Empty>}</div></div></Modal>}
  </div>;
}

function RoleAgentSelector({ role, agents, onChange }: { role: any; agents: any[]; onChange: (agentIds: string[]) => void }) {
  const selected = new Set<string>(role.agentIds || []);
  const categories = [...new Set(agents.map(agent => agent.category || "未分类"))].sort((left, right) => left.localeCompare(right, "zh-CN"));
  return <fieldset className="role-agent-selector"><legend>可用 Agent</legend><p>{role.id === "role-admin" ? "系统管理员默认拥有全部已发布 Agent，无需逐项授权。" : "角色只获得这里选择的 Agent 能力，接口权限由 Agent 在内部受控使用。"}</p>{categories.map(category => <section key={category}><h4>{category}</h4><div>{agents.filter(agent => (agent.category || "未分类") === category).map(agent => <label key={agent.id}><input type="checkbox" disabled={role.id === "role-admin"} checked={role.id === "role-admin" || selected.has(agent.id)} onChange={() => { const next = new Set<string>(selected); if (next.has(agent.id)) next.delete(agent.id); else next.add(agent.id); onChange([...next]); }} /><span><strong>{agent.name}</strong><small>{agent.subcategory || agent.category}{agent.description ? ` · ${agent.description}` : ""}</small></span><span className="badge green">v{agent.version || 1}</span></label>)}</div></section>)}{!agents.length && <Empty title="暂无可授权 Agent">管理员可先从已完成的临时编排发布正式 Agent。</Empty>}</fieldset>;
}

const nextDepartmentFallback = (departments: string[], rows: any[]) => departments[0] || String(rows[0]?.department || "");

const modulePresentations: Record<string, { title: string; description: string }> = {
  CirculationForm: { title: "流转单管理", description: "流转单打印、查询和现场流转处理。" },
  andon: { title: "安灯异常管理", description: "安灯呼叫、异常上报与处理跟踪。" },
  bs: { title: "基础作业与序列号", description: "序列号、基础作业数据及通用现场操作。" },
  cs: { title: "工艺配置", description: "工艺路线、工序、站点与工艺参数配置。" },
  mdm: { title: "主数据管理", description: "物料、产品、组织及其他基础主数据维护。" },
  mm: { title: "物料管理", description: "物料查询、领退补料、物料移动与追踪。" },
  pc: { title: "过程控制", description: "生产过程控制、工艺执行与过程数据处理。" },
  pm: { title: "计划管理", description: "生产计划、计划排程与计划执行跟踪。" },
  productLabel: { title: "产品标签管理", description: "产品标签生成、打印、查询与维护。" },
  ps: { title: "生产执行", description: "生产订单、工单执行、报工、工序操作与生产统计。" },
  sa: { title: "系统应用管理", description: "应用功能、业务配置与系统应用支持。" },
  sys: { title: "系统管理", description: "系统配置、权限、参数与运行维护。" },
  customReport: { title: "自定义报表", description: "自定义报表查询、数据分析与导出。" },
  excel: { title: "Excel 导入导出", description: "业务数据模板下载、导入与导出。" },
};

function modulePresentation(module: string, rows: any[] = []) {
  const known = modulePresentations[module];
  if (known) return { ...known, code: module };
  const examples = rows.slice(0, 2).map(row => row.name).filter(Boolean).join("、");
  return {
    title: `${module} 业务模块`,
    code: module,
    description: examples ? `包含 ${rows.length} 个接口，例如：${examples}。` : `包含 ${rows.length} 个业务接口。`,
  };
}


function OrgPage({ api, me, demo }: { api: Api; me: Actor; demo: boolean }) {
  const isCatalog = me.rights.includes("catalog");
  const isRootAdmin = me.name === "admin";
  const [data, setData] = useState<any>({ roles: [], assignments: [], members: [], departments: [], assignableRoleIds: [], protectedSubjects: [], agentCatalog: [] });
  const [catalog, setCatalog] = useState<any>({ services: [], interfaces: [] });
  const [changes, setChanges] = useState<any[]>([]);
  const [section, setSection] = useState<"roles" | "personnel" | "members" | "changes">(isCatalog ? "roles" : "personnel");
  const [role, setRole] = useState<any>();
  const [assignment, setAssignment] = useState<any>({ subject: "", department: me.department, roleId: "" });
  const [personnelCreateSignal, setPersonnelCreateSignal] = useState(0);
  const [personnelCount, setPersonnelCount] = useState<number>();
  const { error, errorDetail, notice, busy, run, setError } = useFeedback();
  const { confirmation, confirmAction, closeConfirmation } = useConfirmation(run);
  const load = async () => {
    const [roleData, changeRows] = await Promise.all([api("org/roles"), api("org/changes")]);
    setData(roleData);
    setChanges(changeRows);
    if (me.rights.includes("catalog")) {
      try { setCatalog(await api("integration/catalog")); }
      catch { setCatalog({ services: [], interfaces: [] }); }
    }
  };
  useEffect(() => { void load().catch(e => setError(e)); }, []);

  const members: any[] = Array.isArray(data.members) ? data.members : [];
  const protectedSubjects: string[] = Array.isArray(data.protectedSubjects) ? data.protectedSubjects : [];
  const allSubjects: string[] = Array.from(new Set(members.map((row: any) => String(row.subject))));
  const subjects: string[] = isRootAdmin ? allSubjects : allSubjects.filter(item => !protectedSubjects.includes(item));
  const defaultMember = members.find((row: any) => row.department === me.department && (isCatalog || !protectedSubjects.includes(row.subject))) || members.find((row: any) => subjects.includes(String(row.subject)));
  const subject = subjects.includes(assignment.subject) ? assignment.subject : (defaultMember && subjects.includes(defaultMember.subject) ? defaultMember.subject : (subjects[0] || ""));
  const subjectMembers = members.filter((row: any) => row.subject === subject);
  const rawDepartments: string[] = Array.isArray(data.departments) ? data.departments.map(String) : [];
  const departments: string[] = isCatalog
    ? (rawDepartments.length ? rawDepartments : Array.from(new Set(subjectMembers.map((row: any) => String(row.department)))))
    : [me.department];
  const defaultDept = departments.includes(me.department) ? me.department : (departments[0] || "");
  const department = departments.includes(assignment.department) && (isCatalog || assignment.department === me.department) ? assignment.department : defaultDept;
  const existingAssignment = data.assignments.find((row: any) => row.subject === subject && row.department === department);
  const assignableRoleIds: string[] = Array.isArray(data.assignableRoleIds) ? data.assignableRoleIds : data.roles.map((row: any) => String(row.id));
  const assignableRoleSet = new Set(assignableRoleIds);
  const assignableRoles = data.roles.filter((row: any) => assignableRoleSet.has(row.id) && row.status === "active");
  const roleId = assignment.roleId && assignableRoleIds.includes(assignment.roleId) && data.roles.some((row: any) => row.id === assignment.roleId && row.status === "active")
    ? assignment.roleId
    : (existingAssignment && assignableRoleIds.includes(existingAssignment.role_id) ? existingAssignment.role_id : "");
  const currentAssignment = { subject, department, roleId };
  const memberDisplayName = (subj: string) => members.find((row: any) => row.subject === subj)?.displayName || subjectLabel(subj);
  const changeSubject = (nextSubject: string) => {
    const rows = members.filter((row: any) => row.subject === nextSubject);
    const nextDepartment = rows.some((row: any) => row.department === department) ? department : (isCatalog ? (rows.find((row: any) => row.department === me.department)?.department || nextDepartmentFallback(departments, rows)) : me.department);
    const nextRole = data.assignments.find((row: any) => row.subject === nextSubject && row.department === nextDepartment)?.role_id || "";
    setAssignment({ subject: nextSubject, department: nextDepartment, roleId: assignableRoleIds.includes(nextRole) ? nextRole : "" });
  };
  const changeDepartment = (nextDepartment: string) => {
    const nextRole = data.assignments.find((row: any) => row.subject === subject && row.department === nextDepartment)?.role_id || "";
    setAssignment({ subject, department: nextDepartment, roleId: assignableRoleIds.includes(nextRole) ? nextRole : "" });
  };
  const changeLabel = (action: string) => ({
    "org.role.save": "保存角色",
    "org.role.delete": "删除角色",
    "org.assignment.save": "保存授权",
    "org.assignment.delete": "撤销授权",
    "org.personnel.create": "新增人员",
    "org.personnel.update": "编辑人员",
  } as Record<string, string>)[action] || "人员与授权变更";

  const pageAction = section === "roles" && isCatalog
    ? <button onClick={() => setRole({ id: "", parentId: "", name: "", level: 10, scopes: [], denied: [], status: "active", agentIds: [], deniedAgentIds: [] })}><Plus />新增角色</button>
    : section === "members"
      ? <button className="primary" onClick={() => { setSection("personnel"); setPersonnelCreateSignal(signal => signal + 1); }}><Plus />新增人员</button>
      : undefined;

  return <div className="enterprise-page">
    <PageActions action={pageAction} />
    <div className="agent-subtabs" role="tablist" onKeyDown={navigateTabs} aria-label="组织与授权工作区">
      {isCatalog && <button role="tab" tabIndex={section === "roles" ? 0 : -1} aria-selected={section === "roles"} className={section === "roles" ? "active" : ""} onClick={() => setSection("roles")}><Building2 />角色管理 <span>{data.roles.length}</span></button>}
      <button role="tab" tabIndex={section === "personnel" ? 0 : -1} aria-selected={section === "personnel"} className={section === "personnel" ? "active" : ""} onClick={() => setSection("personnel")}><Users />人员管理 {personnelCount !== undefined && <span>{personnelCount}</span>}</button>
      <button role="tab" tabIndex={section === "members" ? 0 : -1} aria-selected={section === "members"} className={section === "members" ? "active" : ""} onClick={() => setSection("members")}>成员授权 <span>{data.assignments.length}</span></button>
      <button role="tab" tabIndex={section === "changes" ? 0 : -1} aria-selected={section === "changes"} className={section === "changes" ? "active" : ""} onClick={() => setSection("changes")}><Clock3 />变更记录 <span>{changes.length}</span></button>
    </div>
    <FeedbackNotice error={role || section === "personnel" ? "" : error} errorDetail={errorDetail} notice={notice} busy={busy} />
    {section === "roles" && isCatalog && <section className="enterprise-grid">{data.roles.map((row: any) => {
      const canManageRole = isRootAdmin || assignableRoleSet.has(row.id);
      return <article className="enterprise-card role-card" key={row.id}><div className="entity-head"><span className="entity-icon"><Building2 /></span><div><strong>{row.name}</strong><small title={row.id}>角色层级 {row.level}{row.parent_id ? ` · 继承 ${data.roles.find((parent: any) => parent.id === row.parent_id)?.name || row.parent_id}` : " · 基础角色"}</small></div><span className="badge green">{label(row.status)}</span></div><AgentGrantOverview row={row} agents={data.agentCatalog} /><div className="entity-actions">{canManageRole ? <><button onClick={() => setRole({ ...row, parentId: row.parent_id || "" })}>编辑</button><button className="danger" onClick={() => confirmAction("删除角色", "仅当没有成员或其他角色引用时才允许删除。相关授权版本会同步更新。", async () => { await api("org/roles/delete", { id: row.id }); await load(); })}>删除</button></> : <span className="personnel-protected-label"><ShieldCheck />仅可查看</span>}</div></article>;
    })}</section>}
    {section === "personnel" && <PersonnelPanel api={api} me={me} demo={demo} createSignal={personnelCreateSignal} onTotalChange={setPersonnelCount} onChanged={() => { void load().catch(e => setError(e)); }} confirmAction={confirmAction} />}
    {section === "members" && <>
      <div className="model-security-note"><ShieldCheck /><span>{isCatalog ? "可按部门为人员分配角色；跨部门授权立即生效，管理员与高权限主账号受保护。" : "部门负责人只能调整本部门成员，且只能授予自身被允许委派的权限；高权限账号不显示修改入口。"}</span></div>
      {!subjects.length && <Empty title="暂无可授权成员">可先在“人员管理”中新增本部门人员账号。</Empty>}
      {!!subjects.length && <section className="assignment-panel"><h3>部门人员授权</h3><div className="form-grid three"><label>人员<select aria-label="人员" value={subject} onChange={e => changeSubject(e.target.value)}>{subjects.map(item => <option key={item} value={item}>{memberDisplayName(item)}（{item}）</option>)}</select></label><label>部门<select aria-label="部门" value={department} disabled={!isCatalog} onChange={e => changeDepartment(e.target.value)}>{departments.map(item => <option key={item} value={item}>{departmentLabel(item)}（{item}）</option>)}</select></label><label>角色<select aria-label="角色" value={roleId} onChange={e => setAssignment({ subject, department, roleId: e.target.value })}><option value="">请选择角色</option>{assignableRoles.map((row: any) => <option key={row.id} value={row.id}>{row.name}</option>)}</select></label></div><button className="primary" disabled={!currentAssignment.roleId || !currentAssignment.subject || (!isCatalog && protectedSubjects.includes(subject))} onClick={() => run(async () => { await api("org/assignments/save", currentAssignment); await load(); })}><Save />保存授权</button></section>}
      <section className="compact-list">{data.assignments.map((row: any) => { const canRevoke = isRootAdmin || (!protectedSubjects.includes(row.subject) && (isCatalog || row.department === me.department)); return <div className="compact-row" key={`${row.subject}-${row.department}`}><div><strong>{memberDisplayName(row.subject)}（{row.subject}）</strong><small>{departmentLabel(row.department)} · {data.roles.find((role: any) => role.id === row.role_id)?.name || row.role_id} · {fmt(row.updated)}</small></div>{canRevoke ? <button className="danger" onClick={() => confirmAction("撤销成员授权", "撤销后，该成员在对应部门的角色授权立即失效，已有审计记录保留。", async () => { await api("org/assignments/delete", { subject: row.subject, department: row.department }); await load(); })}>撤销授权</button> : <span className="personnel-protected-label"><ShieldCheck />受保护账号</span>}</div>; })}</section>
    </>}
    {section === "changes" && <section className="change-table"><div className="change-row header"><span>时间</span><span>操作人</span><span>变更事项</span><span>目标</span></div>{changes.map(row => <div className="change-row" key={row.seq}><span>{fmt(row.at)}</span><span>{memberDisplayName(row.actor) !== row.actor || ["admin", "sales", "finance"].includes(row.actor) ? memberDisplayName(row.actor) : actorLabel(row.actor)}</span><span>{changeLabel(row.action)}</span><span title={row.ref}>{members.find((m: any) => m.subject === row.ref)?.displayName || row.ref}</span></div>)}{!changes.length && <Empty title="暂无变更记录">人员、角色和授权调整后会自动记录。</Empty>}</section>}
    {role && <Modal title={role.id ? "编辑角色" : "新增角色"} close={() => setRole(undefined)}><form className="enterprise-form" onSubmit={e => { e.preventDefault(); void run(async () => { await api("org/roles/save", roleSavePayload(role)); setRole(undefined); await load(); }); }}><label>角色名称<input required value={role.name} onChange={e => setRole({ ...role, name: e.target.value })} /></label><div className="form-grid"><label>继承角色<select value={role.parentId} onChange={e => setRole({ ...role, parentId: e.target.value })}><option value="">不继承</option>{data.roles.filter((row: any) => row.id !== role.id && (isRootAdmin || assignableRoleSet.has(row.id))).map((row: any) => <option key={row.id} value={row.id}>{row.name}</option>)}</select></label><label>层级<input type="number" min={1} max={100} value={role.level} onChange={e => setRole({ ...role, level: Number(e.target.value) })} /></label></div><RoleAgentSelector role={role} agents={data.agentCatalog} onChange={agentIds => setRole({ ...role, agentIds })} /><details className="role-system-scopes"><summary>系统管理与历史权限（高级）</summary><label>系统权限（逗号分隔，不填写接口权限）<textarea rows={3} value={role.scopes.join(", ")} onChange={e => setRole({ ...role, scopes: csv(e.target.value) })} /></label></details><label>显式拒绝权限（优先于允许）<input value={role.denied.join(", ")} onChange={e => setRole({ ...role, denied: csv(e.target.value) })} /></label>
<label>显式拒绝的 Agent ID（优先于允许）<input value={(role.deniedAgentIds || []).join(", ")} onChange={e => setRole({ ...role, deniedAgentIds: csv(e.target.value) })} placeholder="通常留空，仅用于覆盖继承授权" /></label><small className="permission-help">权限编码区分大小写，不允许空白、通配符、逗号或重复项；保存时会校验并拒绝无效值。</small><FormError error={error}/><div className="actions end"><button type="button" onClick={() => setRole(undefined)}>取消</button><button className="primary" disabled={busy}><Save />{busy ? "保存中…" : "保存角色"}</button></div></form></Modal>}
    {confirmation && <Confirm data={confirmation} finish={ok => { closeConfirmation(); if (ok) void confirmation.resolve(ok); }} />}
  </div>;
}

function MiddlewarePage({ api }: { api: Api }) {
  const [items, setItems] = useState<any[]>([]);
  const [initialLoading, setInitialLoading] = useState(true);
  const [editor, setEditor] = useState<any>();
  const { error, errorDetail, notice, busy, run, setError } = useFeedback();
  const { confirmation, confirmAction, closeConfirmation } = useConfirmation(run);
  const load = async () => {
    try { setItems(await api("middleware")); }
    finally { setInitialLoading(false); }
  };
  const newEditor = () => setEditor(makeMiddlewareEditor("postgresql"));
  const changeMiddlewareKind = (kind: string) => setEditor((current: any) => {
    const next = makeMiddlewareEditor(kind, current);
    next.model = middlewareKindMeta[kind]?.model ?? "";
    next.provider = middlewareKindMeta[kind]?.provider ?? "custom";
    // Reset kind-specific settings template so a previous kind (e.g. PostgreSQL ssl)
    // is never carried over into an unrelated component's JSON settings.
    next.settings = { ...(middlewareKindMeta[kind]?.settings || {}) };
    next.secret = "";
    return next;
  });
  useEffect(() => { void load().catch(e => setError(e)); }, []);
  return <div className="enterprise-page">
    <PageActions action={items.length ? <button onClick={newEditor}><Plus />新增配置</button> : undefined} />
    <FeedbackNotice error={editor ? "" : error} errorDetail={errorDetail} notice={notice} busy={busy} />
    <section className="enterprise-grid">{items.map(row => <article className="enterprise-card" key={row.id}><div className="entity-head"><span className="entity-icon">{row.kind === "embedding" ? <BrainCircuit /> : <Database />}</span><div><strong>{middlewareKindLabel(row.kind)} · {row.provider}</strong><small>{row.url}{row.model && ` · ${row.model}`}</small></div><span className={"badge " + (row.enabled ? "green" : "grey")}>{row.enabled ? "已启用" : "已停用"}</span></div><div className="entity-meta"><span>{row.health === "ready" ? "连接正常" : row.health === "error" ? "连接失败" : row.health === "configured" ? "配置校验通过" : row.health === "unknown" ? "尚未测试" : row.health}</span><span>{row.secretConfigured ? "密钥已加密" : "无密钥"}</span><span>{fmt(row.updated)}</span></div><div className="entity-actions"><button onClick={() => run(async () => { const result = await api("middleware/test", { id: row.id }); if (!result.healthy) { const fresh = (result.items || []).find((item: any) => item.id === row.id); throw Error(fresh?.healthError || "连接或响应校验失败"); } await load(); })}><Activity />测试连接</button><button onClick={() => setEditor({ ...row, secret: "" })}>编辑</button><button className="danger" onClick={() => confirmAction("删除组件配置", "删除后，该组件配置及其密钥引用将被移除，相关业务功能可能无法继续使用。", async () => { await api("middleware/delete", { id: row.id }); await load(); })}>删除</button></div></article>)}</section>
    {initialLoading && <LoadingPanel text="正在加载组件配置…" />}
    {!initialLoading && !items.length && <Empty title="尚未配置基础组件">可配置常见基础组件，也可自定义 Elasticsearch、Kafka、ClickHouse 等其他组件。<br /><button className="primary" onClick={newEditor}><Plus />新增配置</button></Empty>}
    {editor && <Modal title={editor.id ? "编辑基础组件" : "新增基础组件"} close={() => setEditor(undefined)}><form className="enterprise-form" onSubmit={e => { e.preventDefault(); void run(async () => { await api("middleware/save", { ...editor, settings: typeof editor.settings === "string" ? parse(editor.settings) : editor.settings }); setEditor(undefined); await load(); }); }}><div className="form-grid"><label htmlFor="middleware-kind">组件类型<select id="middleware-kind" aria-label="组件类型" value={editor.kind} onChange={e => changeMiddlewareKind(e.target.value)}><optgroup label="数据库"><option value="postgresql">PostgreSQL 数据库</option><option value="mysql">MySQL 数据库</option><option value="mongodb">MongoDB 数据库</option><option value="clickhouse">ClickHouse 数据库</option></optgroup><optgroup label="缓存与消息"><option value="redis">Redis 缓存</option><option value="rabbitmq">RabbitMQ 消息队列</option><option value="kafka">Kafka 消息队列</option></optgroup><optgroup label="AI 与检索"><option value="embedding">Embedding 向量模型</option><option value="qdrant">Qdrant 向量库</option><option value="elasticsearch">Elasticsearch 检索服务</option></optgroup><optgroup label="存储与注册"><option value="minio">MinIO 对象存储</option><option value="nacos">Nacos 注册中心</option><option value="zookeeper">ZooKeeper 协调服务</option><option value="etcd">etcd 配置中心</option></optgroup><option value="custom">自定义组件</option></select><small className="permission-help">{middlewareKindMeta[editor.kind]?.description || middlewareKindMeta.custom.description}</small></label><label htmlFor="middleware-provider">供应商／驱动类型<input id="middleware-provider" required value={editor.provider} onChange={e => setEditor({ ...editor, provider: e.target.value })} /></label></div><label>连接地址<input type="url" required value={editor.url} onChange={e => setEditor({ ...editor, url: e.target.value })} placeholder={middlewareKindMeta[editor.kind]?.urlPlaceholder || middlewareKindMeta.custom.urlPlaceholder} /></label><div className="form-grid"><label>{middlewareKindMeta[editor.kind]?.resourceLabel || "资源名称"}<input value={editor.model} onChange={e => setEditor({ ...editor, model: e.target.value })} placeholder={editor.kind === "embedding" ? "bge-m3" : "可选"} /></label><label>{middlewareKindMeta[editor.kind]?.userLabel || "用户名"}<input value={editor.username} onChange={e => setEditor({ ...editor, username: e.target.value })} /></label></div><label>{middlewareKindMeta[editor.kind]?.secretLabel || "密钥／密码"}<input type="password" value={editor.secret} onChange={e => setEditor({ ...editor, secret: e.target.value })} placeholder={editor.secretConfigured ? "已保存，留空保持不变" : "按组件要求填写"} /></label><label>扩展设置 JSON<textarea className="code-input" rows={5} value={typeof editor.settings === "string" ? editor.settings : pretty(editor.settings)} onChange={e => setEditor({ ...editor, settings: e.target.value })} /></label><label className="check"><input type="checkbox" checked={editor.enabled} onChange={e => setEditor({ ...editor, enabled: e.target.checked })} />启用此配置</label><FormError error={error}/><div className="actions end"><button type="button" onClick={() => setEditor(undefined)}>取消</button><button className="primary" disabled={busy}><Save />{busy ? "保存中…" : "保存配置"}</button></div></form></Modal>}
  </div>;
}

function SetupPage({ api, navigate }: { api: Api; navigate: (tab: string) => void }) {
  const [data, setData] = useState<any>({ steps: [], ready: false, completed: false });
  const [initialLoading, setInitialLoading] = useState(true);
  const [selectedStepId, setSelectedStepId] = useState("");
  const { error, errorDetail, notice, busy, run, setError } = useFeedback();
  const load = async () => {
    try { setData(await api("setup")); }
    finally { setInitialLoading(false); }
  };
  useEffect(() => { void load().catch(e => setError(e)); }, []);
  useEffect(() => {
    if (!data.steps.length) return;
    setSelectedStepId(current => data.steps.some((step: any) => step.id === current) ? current : data.steps.find((step: any) => !step.done)?.id || data.steps[0].id);
  }, [data.steps]);
  const selectedStep = data.steps.find((step: any) => step.id === selectedStepId) || data.steps[0];
  const doneCount = data.steps.filter((step: any) => step.done).length;
  const progress = data.steps.length ? Math.round((doneCount / data.steps.length) * 100) : 0;
  const stepCopy = (index: number) => [
    "建立企业身份与首批用户，确定后续权限归属。",
    "配置部门、角色和授权范围，确保员工只看到允许的内容。",
    "登记业务服务和接口，完成连接参数与健康检查。",
    "发布能力契约，让 Agent 能识别可调用的业务动作。",
    "执行一次真实任务，核对结果、证据和审计记录。",
  ][index] || "完成当前阶段的配置并继续检查依赖。";
  const stepIcon = (index: number) => [<Building2 />, <ShieldCheck />, <Network />, <Boxes />, <Play />][index] || <ListChecks />;
  return <div className="enterprise-page setup-page">
    <FeedbackNotice error={error} errorDetail={errorDetail} notice={notice} busy={busy} />
    {initialLoading && <LoadingPanel text="正在检查接入依赖…" />}
    {!initialLoading && <>
      <section className="setup-flow-summary" aria-label="接入进度">
        <div className="setup-hero-copy"><span className="eyebrow">SETUP JOURNEY</span><strong>把企业系统接入，变成一条清晰的路径</strong><p>每一步都有明确目标和可复核的结果。选择左侧阶段查看详情，再前往对应页面完成配置。</p></div>
        <div className="setup-hero-progress"><div className="setup-progress-ring" style={{ background: `conic-gradient(var(--mint) ${progress}%, rgba(255,255,255,.08) 0)` }} role="img" aria-label={`已完成 ${progress}%`}><div><strong>{progress}%</strong><small>{doneCount} / {data.steps.length} 阶段</small></div></div></div>
        <div className="setup-progress-track" role="progressbar" aria-label="接入完成比例" aria-valuemin={0} aria-valuemax={data.steps.length} aria-valuenow={doneCount}><span style={{ width: `${progress}%` }} /></div>
      </section>
      <div className="setup-journey">
        <ol className="setup-flow" aria-label="系统接入流程">
          {data.steps.map((step: any, index: number) => {
            const current = !step.done && data.steps.findIndex((item: any) => !item.done) === index;
            const selected = selectedStep?.id === step.id;
            return <li className={`setup-flow-step ${step.done ? "done" : "pending"} ${current ? "current" : ""}`} key={step.id}>
              <button className={`setup-journey-item ${selected ? "selected" : ""}`} aria-current={selected ? "step" : undefined} onClick={() => setSelectedStepId(step.id)}>
                <span className="setup-flow-node" aria-hidden="true">{step.done ? <ShieldCheck /> : stepIcon(index)}</span>
                <span className="setup-journey-copy"><small>阶段 {String(index + 1).padStart(2, "0")}</small><strong>{step.title}</strong><small>{step.done ? "配置已满足，可随时复核" : current ? "当前待办阶段" : "完成前置阶段后开放"}</small></span>
                <span className={"badge " + (step.done ? "green" : "amber")}>{step.done ? "已满足" : current ? "待办" : "待完成"}</span>
              </button>
            </li>;
          })}
        </ol>
        {selectedStep && <section className="setup-stage-detail" data-stage={String(data.steps.findIndex((step: any) => step.id === selectedStep.id) + 1).padStart(2, "0")}>
          <div className="setup-stage-kicker"><span className="setup-stage-icon">{stepIcon(data.steps.findIndex((step: any) => step.id === selectedStep.id))}</span><span className={"badge " + (selectedStep.done ? "green" : "amber")}>{selectedStep.done ? "阶段已完成" : "当前待办"}</span></div>
          <div className="setup-stage-heading"><span className="eyebrow">阶段 {String(data.steps.findIndex((step: any) => step.id === selectedStep.id) + 1).padStart(2, "0")} / {String(data.steps.length).padStart(2, "0")}</span><h2>{selectedStep.title}</h2><p>{stepCopy(data.steps.findIndex((step: any) => step.id === selectedStep.id))}</p></div>
          <div className="setup-stage-meta"><span>入口：{selectedStep.target}</span><span>{selectedStep.done ? "支持随时复核" : "完成后继续检查依赖"}</span></div>
          <div className="setup-stage-actions"><button className="primary" onClick={() => navigate(selectedStep.target)}>{selectedStep.done ? "查看配置" : "前往处理"}<ChevronRight /></button><span className="setup-stage-note">{selectedStep.done ? "你可以返回此阶段复核，不会影响其他配置。" : "完成此阶段后，返回本页继续下一阶段。"}</span></div>
        </section>}
      </div>
    </>}
    <div className="actions end"><button disabled={busy} onClick={() => void run(load, "接入状态已更新")}><Activity />{busy ? "正在检查…" : "重新检查"}</button><button className="primary" disabled={busy || !data.ready || data.completed} onClick={() => void run(async () => { await api("setup/complete", {}); location.reload(); })}><ShieldCheck />{data.completed ? "接入已完成" : busy ? "正在完成…" : "确认接入完成"}</button></div>
  </div>;
}

export function EnterprisePage({ tab, api, me, navigate, demo }: Props) {
  if (tab === "接入向导") return <SetupPage api={api} navigate={navigate} />;
  if (tab === "服务与接口") return <IntegrationPage api={api} me={me} />;
  if (tab === "知识库") return <KnowledgePage api={api} me={me} />;
  if (tab === "任务编排") return <AgentPage api={api} me={me} />;
  if (tab === "组织与授权") return <OrgPage api={api} me={me} demo={demo} />;
  return <MiddlewarePage api={api} />;
}
