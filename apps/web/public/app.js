const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];
const esc = (value) => String(value ?? '').replace(/[&<>"']/g, char => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[char]);
const icon = (name, className = '') => `<svg class="${className}" aria-hidden="true"><use href="#i-${name}"/></svg>`;
const pretty = (value) => esc(JSON.stringify(value ?? {}, null, 2));
const date = (value) => value ? new Date(value).toLocaleString('zh-CN', { month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false }) : '—';
const routeNames = { overview: '概览与演示', business: '业务信息', permissions: '权限策略', agents: 'Agent 协作', interfaces: '接口接入', middleware: '中间件', audit: '审计中心', guide: '接入指南' };
const state = {
  token: localStorage.getItem('moonbridge_token'), user: null, bootstrap: null, route: location.hash.slice(1) || 'overview',
  resourceType: 'customer', searchMode: 'keyword', records: [], query: '', overview: null,
  permissions: [], permissionResult: null, permissionSubjectType: 'all',
  agents: [], selectedAgent: 'agent-reader', template: 'inspect', currentRun: null, runs: [], runTimer: null,
  interfaces: [], middleware: null, middlewareTab: 'database', audits: [], auditDecision: '', renderId: 0,
};
const filterDefaults = {
  business: { query: '', department: 'all', status: 'all' },
  permissions: { query: '', interfaceCode: 'all', effect: 'all', scope: 'all' },
  agents: { query: '', role: 'all', department: 'all', status: 'all' },
  runs: { query: '', template: 'all', status: 'all', initiatedBy: 'all' },
  interfaces: { query: '', resourceType: 'all', action: 'all', connector: 'all', risk: 'all', status: 'all' },
  middleware: { query: '', provider: 'all', status: 'all' },
  audit: { query: '', decision: 'all', actorType: 'all', interfaceCode: 'all', agentId: 'all', from: '', to: '' },
};
state.filters = structuredClone(filterDefaults);
const main = $('#main-content');
const modal = $('#modal');
let modalOpener = null;

async function api(path, options = {}) {
  const response = await fetch(path, {
    ...options,
    headers: { 'content-type': 'application/json', ...(state.token ? { authorization: `Bearer ${state.token}` } : {}), ...(options.headers ?? {}) },
    body: options.body && typeof options.body !== 'string' ? JSON.stringify(options.body) : options.body,
  });
  const contentType = response.headers.get('content-type') ?? '';
  const payload = contentType.includes('json') ? await response.json() : { ok: response.ok, data: await response.text() };
  if (!response.ok || payload.ok === false) {
    const error = new Error(payload.error?.message ?? `请求失败 (${response.status})`);
    error.status = response.status; error.code = payload.error?.code; error.details = payload.error?.details; error.requestId = payload.error?.requestId ?? payload.requestId;
    if (response.status === 401 && !path.startsWith('/api/auth/')) showLogin();
    throw error;
  }
  return payload.data;
}
function toast(title, message = '', type = 'success', timeout = 5000) {
  const node = document.createElement('div'); node.className = `toast ${type}`;
  node.innerHTML = `${icon(type === 'error' ? 'warning' : type === 'success' ? 'check' : 'info')}<div><strong>${esc(title)}</strong><span>${esc(message)}</span></div><button class="icon-btn" aria-label="关闭通知">${icon('x')}</button>`;
  node.querySelector('button').onclick = () => node.remove(); $('#toast-region').append(node);
  if (timeout) setTimeout(() => node.remove(), timeout);
}
function showLogin() {
  clearTimeout(state.runTimer); state.token = null; state.user = null; localStorage.removeItem('moonbridge_token');
  $('#app-shell').hidden = true; $('#login-view').hidden = false; $('#user-dropdown').hidden = true;
}
async function demoLogin(username) {
  try {
    const result = await api('/api/auth/demo', { method: 'POST', body: { username } });
    state.token = result.token; localStorage.setItem('moonbridge_token', state.token); await enterApp();
    toast(`已进入${result.user.displayName}演示`, result.user.role === 'admin' ? '可配置权限、接口和中间件，并运行全部场景。' : '业务访问将严格受部门与人员权限约束。');
  } catch (error) { toast('登录失败', error.message, 'error'); }
}
async function enterApp() {
  state.bootstrap = await api('/api/bootstrap'); state.user = state.bootstrap.user;
  $('#login-view').hidden = true; $('#app-shell').hidden = false;
  $('#current-user-name').textContent = state.user.displayName;
  $('#current-user-role').textContent = state.user.role === 'admin' ? '租户管理员' : '业务成员';
  $('#current-avatar').textContent = state.user.displayName.slice(0, 1);
  $('#current-avatar').className = `avatar avatar-${state.user.username === 'admin' ? 'admin' : state.user.username === 'sales' ? 'sales' : 'finance'}`;
  if (!routeNames[state.route]) state.route = 'overview';
  await renderRoute();
}
function openModal(title, content, eyebrow = 'MOONBRIDGE CONTROL', wide = false) {
  if (!modal.open) modalOpener = document.activeElement;
  modal.classList.toggle('modal-wide', wide); $('#modal-title').textContent = title; $('#modal-eyebrow').textContent = eyebrow; $('#modal-body').innerHTML = content;
  if (!modal.open) modal.showModal();
  requestAnimationFrame(() => $('#modal-body input, #modal-body select, #modal-body button')?.focus());
}
function closeModal() { modal.close(); if (modalOpener?.isConnected) modalOpener.focus(); }
function pageHead(eyebrow, title, description, actions = '') { return `<div class="page-head"><div><span class="mini-label">${esc(eyebrow)}</span><h1>${esc(title)}</h1><p>${esc(description)}</p></div><div class="page-actions">${actions}</div></div>`; }
function loading() { return `<div class="loading-state"><div class="skeleton"></div><div class="skeleton"></div><div class="skeleton"></div></div>`; }
function empty(title, description, iconName = 'database') { return `<div class="empty-state">${icon(iconName)}<h3>${esc(title)}</h3><p>${esc(description)}</p></div>`; }
function badge(value, label = null) {
  const map = { active: 'success', ready: 'success', succeeded: 'success', completed: 'success', ALLOW: 'allow', allow: 'allow', DENY: 'deny', deny: 'deny', denied: 'deny', failed: 'failed', disabled: 'danger', deleted: 'danger', degraded: 'warning', UNKNOWN: 'unknown', unknown: 'unknown', running: 'running', queued: 'neutral', completed_with_denials: 'warning', cancelling: 'warning' };
  return `<span class="badge ${map[value] ?? 'neutral'}">${esc(label ?? value ?? 'unknown')}</span>`;
}
function jsonDetails(value, title = '查看结构化数据') { return `<details class="json-details"><summary>${esc(title)}</summary><pre>${pretty(value)}</pre></details>`; }
function codeBlock(code) { return `<div class="code-block"><button class="icon-btn" data-action="copy-code" aria-label="复制代码">${icon('copy')}</button><pre>${esc(code)}</pre></div>`; }
function deptName(id) { return state.bootstrap?.departments.find(item => item.id === id)?.name ?? id ?? '—'; }
function userName(id) { return state.bootstrap?.users.find(item => item.id === id)?.displayName ?? id ?? '—'; }
function agentName(id) { return state.bootstrap?.agents.find(item => item.id === id)?.name ?? id ?? '—'; }
function subjectName(type, id) { return type === 'department' ? deptName(id) : type === 'user' ? userName(id) : agentName(id); }
function scopeLabel(scope) { return ({ own: '仅本人创建', department: '本部门', department_tree: '本部门及下级', tenant: '全租户' })[scope] ?? scope ?? '—'; }
function filtersFor(page) { return state.filters[page] ?? {}; }
function queryMatch(query, ...values) { const keyword = String(query ?? '').trim().toLowerCase(); return !keyword || values.filter(Boolean).join(' ').toLowerCase().includes(keyword); }
function selectOptions(items, current, allLabel = '全部') { return `<option value="all" ${current === 'all' ? 'selected' : ''}>${esc(allLabel)}</option>${items.map(([value,label]) => `<option value="${esc(value)}" ${String(current) === String(value) ? 'selected' : ''}>${esc(label)}</option>`).join('')}`; }
function activeFilterCount(page) { return Object.values(filtersFor(page)).filter(value => value && value !== 'all').length; }
function filterBar(page, fields, resultCount, totalCount) {
  const values = filtersFor(page); const active = activeFilterCount(page);
  return `<form class="filter-bar" data-filter-form="${page}"><div class="filter-bar-fields">${fields.map(field => {
    const value = values[field.name] ?? (field.type === 'date' ? '' : 'all');
    if (field.type === 'search') return `<div class="filter-control filter-search">${icon('search')}<input type="search" name="${field.name}" value="${esc(value)}" placeholder="${esc(field.placeholder)}" aria-label="${esc(field.label)}" data-filter-query></div>`;
    if (field.type === 'date') return `<label class="filter-control filter-date"><span>${esc(field.label)}</span><input type="date" name="${field.name}" value="${esc(value)}" aria-label="${esc(field.label)}" data-filter></label>`;
    return `<select name="${field.name}" aria-label="${esc(field.label)}" title="${esc(field.label)}" data-filter>${selectOptions(field.options, value, field.allLabel ?? field.label)}</select>`;
  }).join('')}</div><div class="filter-bar-actions"><button class="btn btn-sm" type="submit">${icon('search')} 应用</button><button class="btn btn-sm btn-ghost" type="button" data-action="reset-filters" data-page="${page}">${icon('refresh')} 重置${active ? ` (${active})` : ''}</button><span class="filter-result">${resultCount} / ${totalCount} 项</span></div></form>`;
}
function updateFilters(form) { const page = form.dataset.filterForm; state.filters[page] = { ...filtersFor(page), ...formData(form) }; if (page === 'business') state.query = filtersFor(page).query; }
function uniqueOptions(items, key, label = value => value) { return [...new Set(items.map(item => item[key]).filter(Boolean))].map(value => [value, label(value)]); }
function runStatusLabel(status) { return ({ completed: '已完成', completed_with_denials: '部分拦截', failed: '执行失败', running: '运行中', queued: '等待执行', unknown: '结果未知', cancelled: '已取消', cancelling: '取消中' })[status] ?? status; }
function setRoute(route) { if (!routeNames[route]) return; state.route = route; location.hash = route; $('#sidebar').classList.remove('open'); $('#sidebar-backdrop').classList.remove('open'); renderRoute(); }
async function renderRoute() {
  const renderId = ++state.renderId; clearTimeout(state.runTimer);
  $$('.nav-item').forEach(item => item.classList.toggle('active', item.dataset.route === state.route));
  $('#breadcrumb-current').textContent = routeNames[state.route]; main.innerHTML = loading();
  try {
    const renderers = { overview: renderOverview, business: renderBusiness, permissions: renderPermissions, agents: renderAgents, interfaces: renderInterfaces, middleware: renderMiddleware, audit: renderAudit, guide: renderGuide };
    await renderers[state.route](renderId);
  } catch (error) {
    if (renderId !== state.renderId) return;
  main.innerHTML = `${pageHead('ERROR', '页面加载失败', error.message)}<div class="card">${empty('无法加载当前页面', error.code ? `${error.code} · ${error.message}` : error.message, 'warning')}<div style="padding:0 20px 20px;text-align:center"><button class="btn" data-action="refresh-route">${icon('refresh')} 重新加载</button></div></div>`;
  }
}
function formData(form) { return Object.fromEntries(new FormData(form).entries()); }
async function busy(button, task) { if (button) button.disabled = true; try { return await task(); } finally { if (button) button.disabled = false; } }
function auditRows(items) {
  if (!items.length) return `<tr><td colspan="6">${empty('暂无审计记录', '执行一次业务调用或 Agent 任务后，这里会出现真实审计证据。', 'audit')}</td></tr>`;
  return items.map(row => `<tr><td><span class="mono">${date(row.created_at)}</span></td><td><div class="cell-title"><span class="cell-title-icon">${icon(row.agent_id ? 'bot' : 'user')}</span><span><strong>${esc(row.agent_id ? agentName(row.agent_id) : userName(row.actor_id))}</strong><small>${esc(row.run_id ?? row.request_id)}</small></span></div></td><td><span class="mono">${esc(row.interface_code ?? '—')}</span></td><td>${badge(row.decision)}</td><td><span class="mono ${row.decision === 'DENY' ? 'text-danger' : 'muted'}">${esc(row.reason)}</span></td><td><button class="icon-btn" data-action="audit-detail" data-id="${esc(row.id)}" aria-label="查看审计详情">${icon('eye')}</button></td></tr>`).join('');
}
function auditTable(items) { return `<div class="table-wrap"><table><thead><tr><th>时间</th><th>调用主体</th><th>接口</th><th>决策</th><th>原因</th><th></th></tr></thead><tbody>${auditRows(items)}</tbody></table></div>`; }

$('#login-form').addEventListener('submit', async event => {
  event.preventDefault(); const button = event.submitter; const values = formData(event.target);
  await busy(button, async () => { try { const result = await api('/api/auth/login', { method: 'POST', body: values }); state.token = result.token; localStorage.setItem('moonbridge_token', state.token); await enterApp(); } catch (error) { toast('登录失败', error.message, 'error'); } });
});
$('#user-trigger').addEventListener('click', () => { const dropdown = $('#user-dropdown'); dropdown.hidden = !dropdown.hidden; $('#user-trigger').setAttribute('aria-expanded', String(!dropdown.hidden)); });
$('#mobile-menu').addEventListener('click', () => { $('#sidebar').classList.add('open'); $('#sidebar-backdrop').classList.add('open'); });
$('#sidebar-backdrop').addEventListener('click', () => { $('#sidebar').classList.remove('open'); $('#sidebar-backdrop').classList.remove('open'); });
modal.addEventListener('click', event => { if (event.target === modal) closeModal(); });
window.addEventListener('hashchange', () => { const route = location.hash.slice(1); if (route !== state.route && routeNames[route]) { state.route = route; renderRoute(); } });
async function renderOverview(renderId) {
  const data = await api('/api/overview'); if (renderId !== state.renderId) return; state.overview = data;
  const stats = data.stats; const components = [{ name: 'database', ...data.database }, ...Object.entries(data.middleware).map(([name, value]) => ({ name, ...value }))];
  const healthy = components.filter(item => item.status === 'ready').length;
  main.innerHTML = `
    ${pageHead('OPERATIONS OVERVIEW', `欢迎回来，${state.user.displayName}`, '在一个工作台中验证业务接入、权限治理与多 Agent 协作闭环。', `<button class="btn" data-route="business">${icon('database')} 管理业务信息</button><button class="btn btn-primary" data-action="start-template" data-template="inspect">${icon('play')} 运行多 Agent 巡检</button>`)}
    <section class="metrics-grid">
      <div class="card metric-card"><div class="metric-top"><span class="metric-icon">${icon('database')}</span><span class="metric-trend">PERSISTED</span></div><span class="metric-value">${stats.records}</span><span class="metric-label">业务信息记录</span><div class="metric-foot">SQLite 持久化 · 版本化写入</div></div>
      <div class="card metric-card"><div class="metric-top"><span class="metric-icon green">${icon('shield')}</span><span class="metric-trend">DEFAULT DENY</span></div><span class="metric-value">${stats.permissions}</span><span class="metric-label">权限策略规则</span><div class="metric-foot">部门、人员与 Agent 独立授权</div></div>
      <div class="card metric-card"><div class="metric-top"><span class="metric-icon purple">${icon('bot')}</span><span class="metric-trend">${stats.runs} RUNS</span></div><span class="metric-value">${stats.agents}</span><span class="metric-label">已注册 Agent</span><div class="metric-foot">DAG 编排 · 共享状态 · 证据归档</div></div>
      <div class="card metric-card"><div class="metric-top"><span class="metric-icon amber">${icon('audit')}</span><span class="metric-trend">${stats.allowed} ALLOW</span></div><span class="metric-value">${stats.denied}</span><span class="metric-label">已拦截访问</span><div class="metric-foot">每一次拒绝都有明确原因</div></div>
    </section>
    <div class="dashboard-grid">
      <section class="card"><div class="card-head"><div><h2>快速验证实验室</h2><p>不是静态演示：每次点击都会执行真实 API 与权限求值</p></div><span class="badge success">LIVE BACKEND</span></div><div class="card-body"><div class="scenario-grid">
        <article class="scenario-card"><span class="scenario-icon">${icon('shield')}</span><h3>Agent 越权删除拦截</h3><p>人员本身可删除客户，但业务办理 Agent 没有删除授权。运行后将看到 Gateway 拒绝，且独立 Agent 回读确认原记录仍在。</p><button class="btn btn-sm" data-action="run-scenario" data-scenario="delete-check">开始验证 ${icon('arrow')}</button></article>
        <article class="scenario-card"><span class="scenario-icon blue">${icon('workflow')}</span><h3>多 Agent 业务闭环</h3><p>业务办理 Agent 新增记录，检索 Agent 独立回读，复核 Agent 检查权限，最后由协调 Agent 汇总并归档证据。</p><button class="btn btn-sm" data-action="run-scenario" data-scenario="controlled-create">启动协作 ${icon('arrow')}</button></article>
        <article class="scenario-card"><span class="scenario-icon purple">${icon('building')}</span><h3>跨部门数据隔离</h3><p>以客户运营身份直接读取财务部门记录 CUS-003，验证即使知道记录 ID，也无法越过人员行级数据范围。</p><button class="btn btn-sm" data-action="run-scenario" data-scenario="cross-department">验证隔离 ${icon('arrow')}</button></article>
      </div></div></section>
      <section class="card"><div class="card-head"><div><h2>访问控制链路</h2><p>统一 Gateway，双重授权</p></div>${icon('shield')}</div><div class="card-body"><div class="trust-flow">
        <div class="trust-step"><span class="trust-step-icon">${icon('user')}</span><div><strong>01 · 人员身份与部门权限</strong><small>用户登录、部门继承、显式拒绝优先</small></div></div>
        <div class="trust-step"><span class="trust-step-icon">${icon('key')}</span><div><strong>02 · Agent 独立工具授权</strong><small>人员权限不能替代 Agent 自己的权限</small></div></div>
        <div class="trust-step"><span class="trust-step-icon">${icon('workflow')}</span><div><strong>03 · 行级范围与接口契约</strong><small>own / department / department_tree / tenant</small></div></div>
        <div class="trust-step"><span class="trust-step-icon">${icon('audit')}</span><div><strong>04 · 审计与结果证据</strong><small>决策、调用、UNKNOWN 和结果全程可追踪</small></div></div>
      </div><div class="inline-notice success">${icon('check')} 中间件 ${healthy}/${components.length} 项处于正常状态；回退组件会明确标记，不会静默伪装。</div></div></section>
    </div>
    <section class="card"><div class="card-head"><div><h2>最近访问审计</h2><p>真实记录人员、Agent、接口、决策与原因</p></div><button class="card-link btn-ghost" data-route="audit">进入审计中心 ${icon('arrow')}</button></div>${auditTable(data.recentAudits)}</section>`;
}

async function loadRecords() {
  if (state.searchMode === 'semantic' && state.query && state.resourceType === 'customer') {
    const result = await api('/api/search', { method: 'POST', body: { resourceType: state.resourceType, query: state.query, limit: 100 } }); state.records = result.items; return result;
  }
  const result = await api(`/api/records?resourceType=${encodeURIComponent(state.resourceType)}&query=${encodeURIComponent(state.query)}`); state.records = result.items; return result;
}
async function renderBusiness(renderId) {
  state.query = filtersFor('business').query;
  const result = await loadRecords(); if (renderId !== state.renderId) return;
  const filter = filtersFor('business'); const source = result.items;
  const visibleRecords = source.filter(record => (filter.department === 'all' || record.departmentId === filter.department) && (filter.status === 'all' || record.status === filter.status));
  state.records = visibleRecords;
  const isCustomer = state.resourceType === 'customer';
  const departmentOptions = state.bootstrap.departments.map(dept => [dept.id, dept.name]);
  main.innerHTML = `
    ${pageHead('BUSINESS WORKSPACE', '业务信息', '按关键词、部门、状态和语义组合筛选；所有结果仍受当前身份数据范围约束。', `<button class="btn btn-primary" data-action="new-record">${icon('plus')} 新增${isCustomer ? '客户' : '资产'}信息</button>`)}
    <div class="tab-bar"><button class="${isCustomer ? 'active' : ''}" data-action="resource-type" data-type="customer">客户信息</button><button class="${!isCustomer ? 'active' : ''}" data-action="resource-type" data-type="asset">资产与适配器</button></div>
    ${filterBar('business', [{ type: 'search', name: 'query', label: '搜索业务信息', placeholder: '搜索标题、内容或负责人' }, { name: 'department', label: '全部部门', options: departmentOptions }, { name: 'status', label: '全部状态', options: [['active','有效'],['pending','待跟进'],['archived','已归档']] }], visibleRecords.length, source.length)}
    <div class="toolbar"><div class="toolbar-left"><div class="segmented"><button class="${state.searchMode === 'keyword' ? 'active' : ''}" data-action="search-mode" data-mode="keyword">关键词</button>${isCustomer ? `<button class="${state.searchMode === 'semantic' ? 'active' : ''}" data-action="search-mode" data-mode="semantic">语义检索</button>` : ''}</div></div><div class="toolbar-right"><span class="badge info">${visibleRecords.length} 条当前可见</span><span class="badge neutral">${esc(state.user.displayName)}</span></div></div>
    ${state.searchMode === 'semantic' && state.query ? `<div class="inline-notice" style="margin-bottom:14px">${icon('info')} 语义检索先按人员与 Agent 数据范围筛选候选记录，再计算向量相似度，不会从向量库带回越权数据。</div>` : ''}
    <section class="card">${visibleRecords.length ? `<div class="table-wrap"><table><thead><tr><th>信息记录</th><th>所属部门</th><th>状态</th><th>负责人</th><th>版本</th><th>更新时间</th><th>操作</th></tr></thead><tbody>${visibleRecords.map(record => `<tr><td><div class="cell-title"><span class="cell-title-icon">${icon(isCustomer ? 'building' : 'box')}</span><span><strong>${esc(record.title)}</strong><small>${esc(record.id)}${record.score !== undefined ? ` · 相似度 ${record.score}` : ''}</small></span></div></td><td>${esc(deptName(record.departmentId))}</td><td>${badge(record.status, record.status === 'active' ? '有效' : record.status)}</td><td>${esc(record.owner)}</td><td><span class="mono">v${record.version}</span></td><td><span class="mono">${date(record.updatedAt)}</span></td><td><div class="cell-actions"><button class="icon-btn" data-action="view-record" data-id="${esc(record.id)}" aria-label="查看 ${esc(record.title)}">${icon('eye')}</button><button class="icon-btn" data-action="edit-record" data-id="${esc(record.id)}" aria-label="编辑 ${esc(record.title)}">${icon('edit')}</button><button class="icon-btn danger" data-action="delete-record" data-id="${esc(record.id)}" aria-label="删除 ${esc(record.title)}">${icon('trash')}</button></div></td></tr>`).join('')}</tbody></table></div>` : empty('没有符合筛选条件的记录', '请调整关键词、部门或状态，也可以点击“重置”清除全部筛选。')}</section>`;
}function recordForm(record = null) {
  const item = record ?? { resourceType: state.resourceType, departmentId: state.user.departmentId, status: 'active', owner: state.user.displayName, version: 1 };
  return `<form id="record-form" class="form-stack" data-id="${esc(record?.id ?? '')}"><input type="hidden" name="resourceType" value="${esc(item.resourceType)}"><div class="form-grid"><label class="span-2">信息标题<input name="title" value="${esc(item.title ?? '')}" maxlength="200" required placeholder="例如：澄川智能制造"></label><label class="span-2">业务内容<textarea name="content" maxlength="5000" required placeholder="录入真实业务说明、接入需求或备注">${esc(item.content ?? '')}</textarea></label><label>所属部门<select name="departmentId">${state.bootstrap.departments.map(dept => `<option value="${esc(dept.id)}" ${dept.id === item.departmentId ? 'selected' : ''}>${esc(dept.name)}</option>`).join('')}</select></label><label>负责人<input name="owner" value="${esc(item.owner ?? '')}" maxlength="100" required></label><label>状态<select name="status"><option value="active" ${item.status === 'active' ? 'selected' : ''}>有效</option><option value="pending" ${item.status === 'pending' ? 'selected' : ''}>待跟进</option><option value="archived" ${item.status === 'archived' ? 'selected' : ''}>已归档</option></select></label><label>当前版本<input value="v${item.version}" disabled><span class="field-hint">修改时使用乐观版本检查</span></label></div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button type="submit" class="btn btn-primary">${icon('check')} ${record ? '保存修改' : '创建记录'}</button></div></form>`;
}
function findRecord(recordId) { return state.records.find(item => item.id === recordId); }
function showRecord(record) {
  openModal(record.title, `<dl class="detail-grid"><dt>记录 ID</dt><dd class="mono">${esc(record.id)}</dd><dt>信息类型</dt><dd>${esc(record.resourceType)}</dd><dt>所属部门</dt><dd>${esc(deptName(record.departmentId))}</dd><dt>负责人</dt><dd>${esc(record.owner)}</dd><dt>状态 / 版本</dt><dd>${badge(record.status)} <span class="mono">v${record.version}</span></dd><dt>业务内容</dt><dd>${esc(record.content)}</dd><dt>创建信息</dt><dd>${esc(userName(record.createdBy))} · ${date(record.createdAt)}</dd><dt>最近更新</dt><dd>${date(record.updatedAt)}</dd></dl><div class="form-actions"><button class="btn" data-action="edit-record" data-id="${esc(record.id)}">${icon('edit')} 编辑记录</button><button class="btn btn-primary" data-action="close-modal">完成</button></div>`, 'BUSINESS RECORD');
}
async function runScenario(name, button) {
  await busy(button, async () => {
    try {
      const result = await api('/api/demo/scenario', { method: 'POST', body: { name } });
      if (result.id) { state.currentRun = result; state.template = name === 'controlled-create' ? 'controlled-create' : name === 'delete-check' ? 'delete-check' : 'inspect'; state.agentView = 'runs'; await setRoute('agents'); openRunModal(result); pollRun(result.id); toast('演示任务已启动', `任务 ${result.id} 正在执行真实 DAG 与权限校验。`); }
      else openModal(result.blocked ? '访问已被 Gateway 拦截' : '访问检查完成', `<div class="decision-banner ${result.blocked ? 'deny' : 'allow'}"><strong>${result.blocked ? 'DENY' : 'ALLOW'}</strong><span>${esc(result.code ?? 'ACCESS_CHECKED')}</span></div><div class="inline-notice ${result.blocked ? 'danger' : 'success'}" style="margin-top:16px">${icon(result.blocked ? 'shield' : 'check')} ${esc(result.message)}</div><p class="muted">目标记录：CUS-003 · 星野物流服务（财务结算部）</p>${jsonDetails(result, '查看本次验证结果')}`, 'AUTHORIZATION VERIFIED');
    } catch (error) { toast('演示执行失败', `${error.code ?? ''} ${error.message}`, 'error'); }
  });
}
function decisionPanel(result) {
  if (!result) return `<div class="inline-notice">${icon('info')} 选择人员、Agent、接口和记录，点击“实时求值”。这里只计算决策，不执行业务副作用。</div>`;
  return `<div class="decision-banner ${result.allowed ? 'allow' : 'deny'}"><strong>${result.allowed ? 'ALLOW · 允许访问' : 'DENY · 拒绝访问'}</strong><span>${esc(result.reason)}${result.detail ? ` / ${esc(result.detail)}` : ''}</span></div><div class="decision-lane">${icon('user')}<span><strong>人员权限</strong><small>${esc(result.user?.reason ?? '—')} · ${esc(scopeLabel(result.user?.scope))}</small></span>${badge(result.user?.allowed ? 'allow' : 'deny')}</div>${result.agent ? `<div class="decision-lane">${icon('bot')}<span><strong>Agent 权限</strong><small>${esc(result.agent.reason)} · ${esc(scopeLabel(result.agent.scope))}</small></span>${badge(result.agent.allowed ? 'allow' : 'deny')}</div>` : ''}<div class="inline-notice ${result.allowed ? 'success' : 'danger'}">${icon(result.allowed ? 'check' : 'shield')} 最终数据范围：${esc(scopeLabel(result.scope))}。接口与行级范围必须同时通过。</div>`;
}
async function renderPermissions(renderId) {
  if (state.user.role !== 'admin') {
    const data = await api('/api/permissions/effective'); if (renderId !== state.renderId) return;
  main.innerHTML = `${pageHead('MY EFFECTIVE PERMISSIONS', '我的有效权限', '当前身份只读视图；权限策略由租户管理员配置。')}<div class="principle-grid"><div class="card principle">${icon('user')}<div><strong>${esc(state.user.displayName)}</strong><span>${esc(deptName(state.user.departmentId))}</span></div></div><div class="card principle">${icon('shield')}<div><strong>默认拒绝</strong><span>没有明确 allow 即不可访问</span></div></div><div class="card principle">${icon('building')}<div><strong>行级数据隔离</strong><span>接口允许不等于所有记录可见</span></div></div></div><section class="card"><div class="card-head"><h2>接口级有效权限</h2><span class="badge info">${data.items.filter(item => item.effect === 'allow').length} 项允许</span></div><div class="table-wrap"><table><thead><tr><th>接口</th><th>名称</th><th>决策</th><th>数据范围</th><th>求值原因</th></tr></thead><tbody>${data.items.map(item => `<tr><td class="mono">${esc(item.interfaceCode)}</td><td>${esc(item.interfaceName)}</td><td>${badge(item.effect)}</td><td>${esc(scopeLabel(item.recordScope))}</td><td class="mono muted">${esc(item.reason)}${item.detail ? ` / ${esc(item.detail)}` : ''}</td></tr>`).join('')}</tbody></table></div></section>`;
    return;
  }
  const data = await api('/api/permissions'); if (renderId !== state.renderId) return; state.permissions = data.items;
  const subjectFiltered = state.permissionSubjectType === 'all' ? state.permissions : state.permissions.filter(item => item.subjectType === state.permissionSubjectType);
  const policyFilter = filtersFor('permissions');
  const filtered = subjectFiltered.filter(rule => queryMatch(policyFilter.query, rule.interfaceCode, rule.subjectId, subjectName(rule.subjectType, rule.subjectId)) && (policyFilter.interfaceCode === 'all' || rule.interfaceCode === policyFilter.interfaceCode) && (policyFilter.effect === 'all' || rule.effect === policyFilter.effect) && (policyFilter.scope === 'all' || rule.recordScope === policyFilter.scope));
  const pageSize = 8; const pageCount = Math.max(1, Math.ceil(filtered.length / pageSize));
  state.permissionPage = Math.min(Math.max(1, state.permissionPage ?? 1), pageCount);
  const pageItems = filtered.slice((state.permissionPage - 1) * pageSize, state.permissionPage * pageSize);
  main.innerHTML = `
    ${pageHead('POLICY ADMINISTRATION', '权限策略', '页面聚焦规则管理；复杂求值和授权配置在独立弹窗中完成。', `<button class="btn" data-action="open-evaluator">${icon('key')} 打开权限求值器</button><button class="btn btn-primary" data-action="new-permission">${icon('plus')} 新增授权规则</button>`)}
    <div class="principle-grid"><div class="card principle">${icon('shield')}<div><strong>默认拒绝 · 显式拒绝优先</strong><span>任何匹配的 deny 都覆盖 allow</span></div></div><div class="card principle">${icon('key')}<div><strong>人员与 Agent 双重允许</strong><span>effective = user ∩ agent ∩ row scope</span></div></div><div class="card principle">${icon('refresh')}<div><strong>配置实时生效</strong><span>新任务重新在线求值，不重放旧授权</span></div></div></div>
    ${filterBar('permissions', [{ type: 'search', name: 'query', label: '搜索权限规则', placeholder: '搜索接口、主体名称或 ID' }, { name: 'interfaceCode', label: '全部接口', options: state.bootstrap.interfaces.map(item => [item.code, item.code]) }, { name: 'effect', label: '全部决策', options: [['allow','允许'],['deny','拒绝']] }, { name: 'scope', label: '全部数据范围', options: [['own','仅本人创建'],['department','本部门'],['department_tree','本部门及下级'],['tenant','全租户']] }], filtered.length, state.permissions.length)}
    <section class="card"><div class="card-head"><div><h2>授权规则</h2><p>${filtered.length} / ${state.permissions.length} 条规则 · 每页 ${pageSize} 条</p></div><div class="segmented">${[['all','全部'],['department','部门'],['user','人员'],['agent','Agent']].map(([value,label]) => `<button class="${state.permissionSubjectType === value ? 'active' : ''}" data-action="permission-filter" data-type="${value}">${label}</button>`).join('')}</div></div><div class="card-body permission-rules">${pageItems.length ? pageItems.map(rule => `<div class="rule-row"><div class="rule-subject">${icon(rule.subjectType === 'department' ? 'building' : rule.subjectType === 'user' ? 'user' : 'bot')}<span><strong>${esc(subjectName(rule.subjectType, rule.subjectId))}</strong><small>${esc(rule.subjectType)} · ${esc(rule.subjectId)}</small></span></div><div><span class="mono">${esc(rule.interfaceCode)}</span></div><div>${badge(rule.effect)}</div><div><span class="badge neutral">${esc(scopeLabel(rule.recordScope))}</span></div><button class="icon-btn danger" data-action="delete-permission" data-id="${esc(rule.id)}" aria-label="删除授权规则">${icon('trash')}</button></div>`).join('') : empty('没有匹配的授权规则', '切换主体类型或新增一条规则。', 'shield')}</div><div class="pagination"><span>第 ${state.permissionPage} / ${pageCount} 页</span><div><button class="btn btn-sm" data-action="permission-page" data-page="${state.permissionPage - 1}" ${state.permissionPage <= 1 ? 'disabled' : ''}>上一页</button><button class="btn btn-sm" data-action="permission-page" data-page="${state.permissionPage + 1}" ${state.permissionPage >= pageCount ? 'disabled' : ''}>下一页</button></div></div></section>`;
}
function openPermissionEvaluator() {
  openModal('权限求值器', `<p class="modal-intro">选择人员、Agent、接口和记录。求值过程只计算决策，不执行业务副作用。</p><form id="evaluator-form" class="form-stack"><div class="form-grid"><label>人员<select name="userId">${state.bootstrap.users.map(user => `<option value="${user.id}" ${user.id === 'user-sales' ? 'selected' : ''}>${esc(user.displayName)}</option>`).join('')}</select></label><label>Agent（可选）<select name="agentId"><option value="">不指定 Agent</option>${state.bootstrap.agents.map(agent => `<option value="${agent.id}" ${agent.id === 'agent-writer' ? 'selected' : ''}>${esc(agent.name)}</option>`).join('')}</select></label><label>接口<select name="interfaceCode">${state.bootstrap.interfaces.map(item => `<option value="${item.code}" ${item.code === 'customer.delete' ? 'selected' : ''}>${esc(item.code)} · ${esc(item.name)}</option>`).join('')}</select></label><label>记录 ID（可选）<input name="recordId" value="CUS-001" placeholder="例如 CUS-001"></label></div><button class="btn btn-primary btn-full" type="submit">${icon('play')} 实时求值</button></form><div id="evaluator-result" class="evaluator-result">${decisionPanel(state.permissionResult)}</div>`, 'AUTHORIZATION EVALUATOR', true);
}function permissionSubjectOptions(type) {
  const items = type === 'user' ? state.bootstrap.users : type === 'agent' ? state.bootstrap.agents : state.bootstrap.departments;
  return items.map(item => `<option value="${esc(item.id)}">${esc(type === 'department' ? item.name : type === 'user' ? item.displayName : item.name)} · ${esc(item.id)}</option>`).join('');
}
function openPermissionModal() {
  openModal('新增授权规则', `<form id="permission-form" class="form-stack"><div class="inline-notice">${icon('info')} Agent 权限必须独立配置。给部门授权不会自动授权该部门的 Agent。</div><label>接口<select name="interfaceCode">${state.bootstrap.interfaces.map(item => `<option value="${item.code}">${esc(item.code)} · ${esc(item.name)}</option>`).join('')}</select></label><div class="form-grid"><label>主体类型<select name="subjectType" id="permission-subject-type"><option value="department">部门</option><option value="user">人员</option><option value="agent">Agent</option></select></label><label>授权主体<select name="subjectId" id="permission-subject-id">${permissionSubjectOptions('department')}</select></label><label>决策<select name="effect"><option value="allow">允许 · allow</option><option value="deny">拒绝 · deny</option></select></label><label>数据范围<select name="recordScope"><option value="own">仅本人创建</option><option value="department" selected>本部门</option><option value="department_tree">本部门及下级</option><option value="tenant">全租户</option></select></label></div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn btn-primary" type="submit">${icon('check')} 保存并立即生效</button></div></form>`, 'POLICY RULE');
}
async function renderInterfaces(renderId) {
  const data = await api('/api/interfaces'); if (renderId !== state.renderId) return; state.interfaces = data.items;
  const admin = state.user.role === 'admin'; const filter = filtersFor('interfaces');
  const visibleInterfaces = state.interfaces.filter(item => queryMatch(filter.query, item.code, item.name, item.path, item.resourceType) && (filter.resourceType === 'all' || item.resourceType === filter.resourceType) && (filter.action === 'all' || item.action === filter.action) && (filter.connector === 'all' || item.connector.type === filter.connector) && (filter.risk === 'all' || item.risk === filter.risk) && (filter.status === 'all' || String(item.enabled) === filter.status));
  const interfaceFilterBar = filterBar('interfaces', [{ type: 'search', name: 'query', label: '搜索接口', placeholder: '搜索能力编码、名称或路径' }, { name: 'resourceType', label: '全部业务类型', options: uniqueOptions(state.interfaces, 'resourceType') }, { name: 'action', label: '全部动作', options: uniqueOptions(state.interfaces, 'action') }, { name: 'connector', label: '全部连接器', options: [...new Set(state.interfaces.map(item => item.connector.type))].map(value => [value, value]) }, { name: 'risk', label: '全部风险', options: uniqueOptions(state.interfaces, 'risk') }, { name: 'status', label: '全部状态', options: [['true','已启用'],['false','已停用']] }], visibleInterfaces.length, state.interfaces.length);
  main.innerHTML = `${pageHead('LEGACY CONNECTORS', '接口接入', '按业务类型、动作、连接器、风险和状态筛选；详细契约在弹窗中查看。', admin ? `<button class="btn btn-primary" data-action="new-interface">${icon('plus')} 登记新接口</button>` : '')}<div class="inline-notice" style="margin-bottom:17px">${icon('shield')} Agent 只能调用已登记能力。外部 origin 必须预先加入 allowlist，响应还会经过行级权限复核。</div>${interfaceFilterBar}<section class="card"><div class="card-head"><div><h2>能力注册表</h2><p>${visibleInterfaces.length} / ${data.items.length} 个接口 · ${admin ? '管理员可登记新能力' : '仅显示当前身份可用接口'}</p></div><span class="badge success">SCHEMA GOVERNED</span></div>${visibleInterfaces.length ? `<div class="table-wrap"><table><thead><tr><th>能力编码</th><th>业务类型 / 动作</th><th>连接器</th><th>风险</th><th>状态</th><th>详情</th></tr></thead><tbody>${visibleInterfaces.map(item => `<tr><td><div class="cell-title"><span class="cell-title-icon">${icon('plug')}</span><span><strong>${esc(item.code)}</strong><small>${esc(item.name)}</small></span></div></td><td><span class="mono">${esc(item.resourceType)} / ${esc(item.action)}</span></td><td><span class="badge neutral">${esc(item.connector.type)}</span></td><td>${badge(item.risk === 'R2' ? 'warning' : 'neutral', item.risk)}</td><td>${badge(item.enabled ? 'active' : 'disabled', item.enabled ? '已启用' : '已停用')}</td><td><button class="icon-btn" data-action="interface-detail" data-id="${esc(item.code)}" aria-label="查看 ${esc(item.code)} 接口详情">${icon('eye')}</button></td></tr>`).join('')}</tbody></table></div>` : empty('没有符合筛选条件的接口', '请调整筛选条件或点击重置。', 'plug')}</section>`;
}function openInterfaceDetail(code) {
  const item = state.interfaces.find(entry => entry.code === code); if (!item) return;
  openModal(`${item.code} · 接口详情`, `<div class="middleware-modal-summary"><span class="middleware-icon">${icon('plug')}</span><div><strong>${esc(item.name)}</strong><small>${esc(item.resourceType)} / ${esc(item.action)}</small></div>${badge(item.enabled ? 'active' : 'disabled', item.enabled ? '已启用' : '已停用')}</div><dl class="detail-grid" style="margin-top:20px"><dt>能力编码</dt><dd class="mono">${esc(item.code)}</dd><dt>HTTP Method</dt><dd>${badge('info', item.method)}</dd><dt>登记路径</dt><dd class="mono">${esc(item.path)}</dd><dt>风险等级</dt><dd>${esc(item.risk)}</dd><dt>连接器类型</dt><dd class="mono">${esc(item.connector.type)}</dd>${item.connector.baseUrl ? `<dt>老系统 Origin</dt><dd class="mono">${esc(item.connector.baseUrl)}</dd>` : ''}<dt>更新时间</dt><dd>${date(item.updatedAt)}</dd></dl><div class="inline-notice" style="margin-top:18px">${icon('shield')} 请求只使用此处登记的 origin 和 path；响应在字段投影前执行行级权限复核。</div>${jsonDetails(item.connector, '查看连接器配置（已脱敏）')}${jsonDetails(item.fields, '查看响应字段白名单')}`, 'CAPABILITY DETAIL');
}function openInterfaceModal() {
  openModal('登记老系统接口', `<form id="interface-form" class="form-stack"><div class="form-grid"><label>能力编码<input name="code" required pattern="[a-z][a-z0-9_.\\-]{2,100}" placeholder="contract.read"><span class="field-hint">稳定唯一，例如 contract.read</span></label><label>接口名称<input name="name" required placeholder="查询合同信息"></label><label>业务类型<input name="resourceType" required placeholder="contract"></label><label>动作<select name="action"><option value="read">查询 · read</option><option value="create">新增 · create</option><option value="update">修改 · update</option><option value="delete">删除 · delete</option><option value="search">语义检索 · search</option><option value="permission">权限信息 · permission</option></select></label><label>HTTP Method<select name="method"><option>GET</option><option>POST</option><option>PATCH</option><option>PUT</option><option>DELETE</option></select></label><label>风险等级<select name="risk"><option>R0</option><option>R1</option><option>R2</option><option>R3</option></select></label><label class="span-2">登记路径<input name="path" required placeholder="/api/contracts/:id"><span class="field-hint">只允许 :id 路径变量；其他业务参数通过受控 body/query 传递</span></label><label>连接器<select name="connectorType" id="connector-type"><option value="internal">内部业务 Repository</option><option value="http">外部 HTTP 老系统</option></select></label><label>老系统 Base URL<input name="baseUrl" placeholder="http://127.0.0.1:9001"><span class="field-hint">HTTP 连接器必填，且需预先加入 allowlist</span></label><label class="span-2">响应字段白名单<input name="fields" value="id,resourceType,title,content,departmentId,status,owner,version,createdBy,createdAt,updatedAt"><span class="field-hint">逗号分隔，响应按白名单投影</span></label></div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn btn-primary" type="submit">${icon('check')} 校验并登记</button></div></form>`, 'CAPABILITY REGISTRY');
}
function runInputFields() {
  if (state.template === 'inspect') return `<label>巡检主题<input name="query" value="老系统 权限" placeholder="输入需要检索和复核的业务主题"><span class="field-hint">检索 Agent 会执行权限内关键词查询和语义检索，复核 Agent 获取有效权限。</span></label>`;
  if (state.template === 'controlled-create') return `<div class="form-grid"><label class="span-2">新客户标题<input name="title" value="多 Agent 协作演示客户" required></label><label class="span-2">业务内容<textarea name="content">由业务办理 Agent 新增、信息检索 Agent 回读、权限复核 Agent 汇总的真实业务闭环。</textarea></label></div>`;
  if (state.template === 'delete-check') return `<label>目标记录 ID<input name="id" value="CUS-001" required><span class="field-hint">默认业务办理 Agent 没有 customer.delete；拦截后另一个 Agent 回读确认记录仍在。</span></label>`;
  if (state.template === 'single') return `<label>自然语言任务（可选）<textarea name="task" placeholder="例如：查询本部门老系统接入客户；或输入 删除 CUS-001"></textarea><span class="field-hint">不指定接口时，由所选执行器在交集权限候选工具中生成调用计划。</span></label><label>指定接口（可选）<select name="interfaceCode"><option value="">由执行器按权限自动选择</option>${state.bootstrap.interfaces.map(item => `<option value="${item.code}">${esc(item.code)} · ${esc(item.name)}</option>`).join('')}</select></label><label>指定接口的工具输入 JSON<textarea name="inputJson">{"query":""}</textarea></label>`;  return `<label>自定义 DAG 计划 JSON<textarea name="planJson" style="min-height:220px">[{"id":"read","name":"读取客户","agentId":"agent-reader","interfaceCode":"customer.read","input":{"query":""},"dependsOn":[]},{"id":"summary","name":"汇总","agentId":"agent-coordinator","action":"summary","dependsOn":["read"]}]</textarea><span class="field-hint">最多 12 步；依赖必须在当前步骤之前定义。所有工具调用仍经过权限 Gateway。</span></label>`;
}
function outputSummary(output) {
  if (!output) return '';
  if (output.error) return `${output.error.code}: ${output.error.message}`;
  if (output.summary) return output.summary;
  if (output.record) return `${output.record.id} · ${output.record.title ?? output.record.status} · v${output.record.version ?? '—'}`;
  if (output.items) return `返回 ${output.items.length} 项${output.total !== undefined ? ` / 总计 ${output.total} 项` : ''}${output.model ? ` · ${output.model}` : ''}`;
  if (output.verified) return output.message;
  return JSON.stringify(output).slice(0, 260);
}
function runDetail(run) {
  if (!run) return `<section class="card run-console" id="run-detail"><div class="card-body">${empty('尚未运行 Agent 任务', '选择上方模板并启动，DAG 步骤、共享状态和权限拦截会在这里实时呈现。', 'workflow')}</div></section>`;
  const stepStates = run.sharedState?.steps ?? {};
  return `<section class="card run-console" id="run-detail"><div class="card-head"><div class="run-status-head"><div><strong>${esc(run.id)}</strong><small>${esc(run.template)} · 发起人 ${esc(userName(run.initiatedBy))}</small></div></div><div class="run-actions">${['running','queued'].includes(run.status) ? `<button class="btn btn-sm" data-action="cancel-run" data-id="${esc(run.id)}">取消</button>` : ''}${run.evidenceKey ? `<button class="btn btn-sm" data-action="download-evidence" data-id="${esc(run.id)}">${icon('download')} 下载证据</button>` : ''}${badge(run.status, runStatusLabel(run.status))}</div></div><div class="card-body"><div class="dag-list">${run.plan.map((step, index) => { const current = stepStates[step.id] ?? { status: run.status === 'queued' ? 'queued' : 'pending' }; const marker = current.status === 'succeeded' ? 'check' : ['denied','failed'].includes(current.status) ? 'x' : current.status === 'running' ? 'refresh' : String(index + 1); return `<div class="dag-step ${esc(current.status)}"><span class="dag-step-marker">${/^\d+$/.test(marker) ? `<span class="mono">${marker}</span>` : icon(marker)}</span><div class="dag-step-copy"><strong>${esc(step.name)}</strong><small>${esc(agentName(step.agentId))} · ${esc(current.interfaceCode ?? step.interfaceCode ?? 'shared-state summary')}${current.execution?.model ? ` · ${esc(current.execution.model)}` : ''}${step.dependsOn?.length ? ` · 依赖 ${esc(step.dependsOn.join(', '))}` : ''}</small>${current.output ? `<div class="dag-output">${esc(outputSummary(current.output))}</div>` : ''}</div>${badge(current.status, ({succeeded:'成功',denied:'已拦截',failed:'失败',running:'执行中',queued:'等待',pending:'等待',unknown:'未知'})[current.status] ?? current.status)}</div>`; }).join('')}</div>${jsonDetails(run.sharedState, '查看共享状态与完整步骤输出')}</div></section>`;
}
async function renderAgents(renderId) {
  const [agents, runs] = await Promise.all([api('/api/agents'), api('/api/agent-runs')]); if (renderId !== state.renderId) return;
  state.agents = agents.items; state.runs = runs.items; state.bootstrap.agents = state.agents;
  state.agentView ??= 'registry';
  const agentFilter = filtersFor('agents'); const runFilter = filtersFor('runs');
  const visibleAgents = state.agents.filter(agent => queryMatch(agentFilter.query, agent.id, agent.name, agent.role, agent.description, deptName(agent.departmentId)) && (agentFilter.role === 'all' || agent.role === agentFilter.role) && (agentFilter.department === 'all' || agent.departmentId === agentFilter.department) && (agentFilter.status === 'all' || agent.status === agentFilter.status));
  const visibleRuns = state.runs.filter(run => queryMatch(runFilter.query, run.id, run.template, userName(run.initiatedBy)) && (runFilter.template === 'all' || run.template === runFilter.template) && (runFilter.status === 'all' || run.status === runFilter.status) && (runFilter.initiatedBy === 'all' || run.initiatedBy === runFilter.initiatedBy));
  if (!state.currentRun && state.runs.length) state.currentRun = state.runs[0];
  const admin = state.user.role === 'admin';
  const actions = `<button class="btn btn-primary" data-action="new-task">${icon('play')} 新建任务</button>${admin ? `<button class="btn" data-action="new-agent">${icon('plus')} 注册 Agent</button>` : ''}`;
  const tabs = `<div class="tab-bar"><button class="${state.agentView === 'registry' ? 'active' : ''}" data-action="agent-view" data-view="registry">Agent 注册表 <span class="badge neutral">${state.agents.length}</span></button><button class="${state.agentView === 'runs' ? 'active' : ''}" data-action="agent-view" data-view="runs">任务中心 <span class="badge neutral">${state.runs.length}</span></button></div>`;
  let content;
  if (state.agentView === 'registry') {
    content = visibleAgents.length ? `<section class="agent-registry-grid">${visibleAgents.map(agent => `<article class="card agent-summary-card"><div class="agent-card-head"><span class="agent-avatar">${icon(agent.role === 'coordinator' ? 'workflow' : 'bot')}</span><span><strong>${esc(agent.name)}</strong><small>${esc(agent.role)} · v${agent.version} · ${esc(agent.config?.execution?.model ?? 'deterministic-dag')}</small></span>${badge(agent.status, agent.status === 'active' ? '在线' : '停用')}</div><p>${esc(agent.description)}</p><div class="agent-summary-meta"><span>${icon('building')} ${esc(deptName(agent.departmentId))}</span><span class="mono">${esc(agent.id)}</span></div><div class="agent-summary-actions"><button class="btn btn-sm" data-action="agent-detail" data-id="${esc(agent.id)}">${icon('eye')} 详情</button><button class="btn btn-sm btn-primary" data-action="invoke-agent" data-id="${esc(agent.id)}">${icon('play')} 调用</button></div></article>`).join('')}</section>` : `<section class="card">${empty('没有符合筛选条件的 Agent', '请调整角色、部门、状态或关键词。', 'bot')}</section>`;
  } else {
    content = `<section class="card"><div class="card-head"><div><h2>任务运行记录</h2><p>选择一条任务，在弹窗中查看 DAG、共享状态和证据</p></div><span class="badge info">${visibleRuns.length} / ${state.runs.length} RUNS</span></div>${visibleRuns.length ? `<div class="table-wrap"><table><thead><tr><th>任务 ID</th><th>模板</th><th>发起人</th><th>状态</th><th>创建时间</th><th>DAG</th></tr></thead><tbody>${visibleRuns.map(run => `<tr><td class="mono">${esc(run.id)}</td><td>${esc(run.template)}</td><td>${esc(userName(run.initiatedBy))}</td><td>${badge(run.status, runStatusLabel(run.status))}</td><td class="mono">${date(run.createdAt)}</td><td><button class="icon-btn" data-action="view-run" data-id="${esc(run.id)}" aria-label="查看任务 DAG">${icon('eye')}</button></td></tr>`).join('')}</tbody></table></div>` : empty('还没有 Agent 任务', '点击“新建任务”选择巡检、受控写入或自定义 DAG。', 'bot')}</section>`;
  }
  const agentFilterBar = state.agentView === 'registry'
    ? filterBar('agents', [{ type: 'search', name: 'query', label: '搜索 Agent', placeholder: '搜索名称、ID、角色或职责' }, { name: 'role', label: '全部角色', options: uniqueOptions(state.agents, 'role') }, { name: 'department', label: '全部部门', options: state.bootstrap.departments.map(dept => [dept.id, dept.name]) }, { name: 'status', label: '全部状态', options: [['active','在线'],['disabled','停用']] }], visibleAgents.length, state.agents.length)
    : filterBar('runs', [{ type: 'search', name: 'query', label: '搜索任务', placeholder: '搜索任务 ID、模板或发起人' }, { name: 'template', label: '全部模板', options: uniqueOptions(state.runs, 'template') }, { name: 'status', label: '全部状态', options: [['completed','已完成'],['completed_with_denials','部分拦截'],['running','运行中'],['failed','失败'],['unknown','结果未知'],['cancelled','已取消']] }, { name: 'initiatedBy', label: '全部发起人', options: state.bootstrap.users.map(user => [user.id, user.displayName]) }], visibleRuns.length, state.runs.length);main.innerHTML = `${pageHead('MULTI-AGENT ORCHESTRATION', 'Agent 协作', '注册与任务分离，避免把 Agent 列表、编排表单、DAG 和历史记录堆在同一页面。', actions)}${tabs}${agentFilterBar}${content}`;
  if (state.currentRun && ['queued','running'].includes(state.currentRun.status)) pollRun(state.currentRun.id);
}
function openRunLauncher(template = state.template || 'inspect') {
  state.template = template;
  openModal('新建 Agent 任务', `<div class="template-grid">${[['inspect','search','信息巡检','检索 + 语义分析 + 权限复核'],['controlled-create','database','受控新增','新增 + 独立回读 + 证据汇总'],['delete-check','shield','越权验证','删除拦截 + 原记录回读']].map(([value,iconName,title,desc]) => `<button class="template-card ${state.template === value ? 'active' : ''}" data-action="select-template" data-template="${value}">${icon(iconName)}<strong>${title}</strong><small>${desc}</small></button>`).join('')}</div><div class="segmented" style="margin-bottom:16px"><button class="${state.template === 'single' ? 'active' : ''}" data-action="select-template" data-template="single">单 Agent 调用</button><button class="${state.template === 'custom' ? 'active' : ''}" data-action="select-template" data-template="custom">自定义 DAG</button></div><form id="run-form" class="form-stack"><div id="run-input-fields">${runInputFields()}</div><button class="btn btn-primary" type="submit">${icon('play')} 启动任务并验证权限</button></form>`, 'TASK ORCHESTRATOR', true);
}
function openRunModal(run) {
  state.currentRun = run;
  openModal(`${run.id} · 任务详情`, runDetail(run), 'DAG & SHARED STATE', true);
}
function openAgentDetail(agentId) {
  const agent = state.agents.find(item => item.id === agentId); if (!agent) return;
  openModal(`${agent.name} · Agent 详情`, `<div class="middleware-modal-summary"><span class="agent-avatar">${icon(agent.role === 'coordinator' ? 'workflow' : 'bot')}</span><div><strong>${esc(agent.role)} · v${agent.version}</strong><small>${esc(agent.id)}</small></div>${badge(agent.status, agent.status === 'active' ? '在线' : '停用')}</div><dl class="detail-grid" style="margin-top:20px"><dt>所属部门</dt><dd>${esc(deptName(agent.departmentId))}</dd><dt>负责人</dt><dd>${esc(userName(agent.ownerUserId))}</dd><dt>执行器 / 模型</dt><dd class="mono">${esc(agent.config?.execution?.provider ?? 'deterministic')} / ${esc(agent.config?.execution?.model ?? 'deterministic-dag')}</dd><dt>职责描述</dt><dd>${esc(agent.description)}</dd><dt>创建时间</dt><dd>${date(agent.createdAt)}</dd></dl>${jsonDetails(agent.config, '查看工具与调度配置')}<div class="inline-notice" style="margin-top:14px">${icon('shield')} Agent 权限由“权限策略”独立配置，不继承部门或负责人权限。</div><div class="form-actions"><button class="btn" data-action="close-modal">关闭</button><button class="btn btn-primary" data-action="invoke-agent" data-id="${esc(agent.id)}">${icon('play')} 调用此 Agent</button></div>`, 'AGENT PROFILE');
}function agentModelCatalog() { return state.bootstrap.modelProviders ?? [{ provider: 'deterministic', label: '本地规则执行器', description: '不调用外部 LLM。', models: [{ id: 'deterministic-dag', label: 'Deterministic DAG · 无外部模型' }] }]; }
function agentModelOptions(provider) { return (agentModelCatalog().find(item => item.provider === provider) ?? agentModelCatalog()[0]).models.map(model => `<option value="${esc(model.id)}">${esc(model.label)}</option>`).join(''); }
function updateAgentModelDescription(provider) { const selected = agentModelCatalog().find(item => item.provider === provider) ?? agentModelCatalog()[0]; const target = $('#agent-model-description'); if (target) target.innerHTML = `${icon('info')} ${esc(selected.description)}`; }
function openAgentModal() {
  const catalog = agentModelCatalog();
  openModal('注册新 Agent', `<form id="agent-form" class="form-stack"><div class="inline-notice">${icon('info')} Agent 是“身份、权限与执行配置”的组合。注册本身不会创建模型权重；本地规则执行器不调用 LLM，远程模型使用已配置的 OpenAI 兼容 API。</div><div class="form-grid"><label>Agent ID<input name="id" required pattern="[a-zA-Z0-9_\\-]{3,80}" placeholder="agent-contract-reader"></label><label>显示名称<input name="name" required placeholder="合同检索 Agent"></label><label>角色<select name="role"><option value="reader">reader · 只读</option><option value="writer">writer · 写入</option><option value="reviewer">reviewer · 复核</option><option value="coordinator">coordinator · 调度</option></select></label><label>所属部门<select name="departmentId">${state.bootstrap.departments.map(dept => `<option value="${dept.id}">${esc(dept.name)}</option>`).join('')}</select></label><label>执行后端<select name="executionProvider" id="agent-execution-provider">${catalog.map(item => `<option value="${esc(item.provider)}">${esc(item.label)}</option>`).join('')}</select><span class="field-hint">只能选择服务端已注册的执行后端</span></label><label>执行模型<select name="executionModel" id="agent-execution-model">${agentModelOptions(catalog[0].provider)}</select><span class="field-hint">向量 embedding 模型与 Agent 对话模型相互独立</span></label><label class="span-2">职责描述<textarea name="description" required placeholder="说明可调用的工具、数据范围和协作职责"></textarea></label></div><div id="agent-model-description" class="inline-notice">${icon('info')} ${esc(catalog[0].description)}</div><div class="inline-notice">${icon('shield')} 注册后默认没有任何接口权限。自然语言工具选择只使用人员与 Agent 的交集权限候选集，最终调用仍由 Gateway 独立鉴权。</div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button type="submit" class="btn btn-primary">${icon('check')} 注册 Agent</button></div></form>`, 'AGENT IDENTITY & EXECUTION');
}async function pollRun(runId) {
  clearTimeout(state.runTimer);
  try {
    const run = await api(`/api/agent-runs/${runId}`); state.currentRun = run;
    const index = state.runs.findIndex(item => item.id === run.id); if (index >= 0) state.runs[index] = run; else state.runs.unshift(run);
    if (state.route === 'agents') { const container = $('#run-detail'); if (container) container.outerHTML = runDetail(run); }
    if (['queued','running','cancelling'].includes(run.status)) state.runTimer = setTimeout(() => pollRun(runId), 550);
    else if (state.notifiedRun !== `${run.id}:${run.status}`) { state.notifiedRun = `${run.id}:${run.status}`; toast('Agent 任务已结束', `${run.id} · ${runStatusLabel(run.status)}`, run.status === 'failed' ? 'error' : 'success'); }
  } catch (error) { toast('任务状态获取失败', error.message, 'error'); }
}
const middlewareMeta = {
  database: ['数据库', 'database', 'SQLite / PostgreSQL / MySQL'],
  cache: ['缓存', 'layers', 'Memory / Redis'],
  vectorModel: ['向量模型', 'bot', 'Local / OpenAI compatible'],
  agentModel: ['Agent 执行模型', 'workflow', 'Deterministic / OpenAI compatible'],
  vectorStore: ['向量库', 'search', 'SQLite / Qdrant'],
  objectStore: ['对象存储', 'box', 'Local / MinIO'],
  queue: ['消息队列', 'network', 'Local / RabbitMQ'],
  registry: ['配置中心', 'cloud', 'Static / Nacos'],
};
function middlewareComponents() { return { database: state.middleware.database, ...state.middleware.components }; }
async function renderMiddleware(renderId) {
  const data = await api('/api/middleware'); if (renderId !== state.renderId) return; state.middleware = data;
  const components = middlewareComponents(); const filter = filtersFor('middleware');
  const providers = [...new Set(Object.values(components).flatMap(item => [item.configured, item.active].filter(Boolean)))].map(value => [value, value]);
  const visibleEntries = Object.entries(components).filter(([name,item]) => queryMatch(filter.query, name, middlewareMeta[name][0], middlewareMeta[name][2], item.configured, item.active) && (filter.provider === 'all' || item.configured === filter.provider || item.active === filter.provider) && (filter.status === 'all' || item.status === filter.status));
  const middlewareFilterBar = filterBar('middleware', [{ type: 'search', name: 'query', label: '搜索中间件', placeholder: '搜索组件、类型或 provider' }, { name: 'provider', label: '全部 Provider', options: providers }, { name: 'status', label: '全部状态', options: [['ready','正常'],['degraded','已回退'],['error','异常']] }], visibleEntries.length, Object.keys(components).length);
  main.innerHTML = `${pageHead('INTEGRATION LIFECYCLE', '中间件与集成', '筛选组件后点击卡片，在弹窗中查看健康状态、回退原因和脱敏配置。', `<button class="btn" data-action="refresh-middleware">${icon('refresh')} 重新健康检查</button>`)}<div class="inline-notice" style="margin-bottom:17px">${icon('info')} provider 初始化失败会按配置回退并显示 degraded；点击卡片可查看具体原因，不会静默伪装连接状态。</div>${middlewareFilterBar}${visibleEntries.length ? `<section class="middleware-grid">${visibleEntries.map(([name,item]) => { const [label,iconName,desc] = middlewareMeta[name]; return `<button type="button" class="card middleware-card middleware-card-button" data-action="middleware-tab" data-tab="${name}" aria-label="查看${label}配置与健康详情"><div class="middleware-head"><span class="middleware-icon">${icon(iconName)}</span><div><strong>${label}</strong><small>${desc}</small></div>${badge(item.status, item.status === 'ready' ? '正常' : item.status === 'degraded' ? '已回退' : '异常')}</div><div class="middleware-provider"><span>${esc(item.configured ?? data.config[name]?.provider)}</span>${icon('arrow')}<span class="text-success">${esc(item.active ?? item.configured)}</span></div><div class="middleware-detail">${esc(item.detail || item.error || JSON.stringify(item.health ?? {}).slice(0,180))}</div><div class="health-foot"><span>${item.latencyMs !== undefined ? `${item.latencyMs} ms` : '启动时校验'}</span><span class="card-link">查看配置与详情 ${icon('chevron')}</span></div></button>`; }).join('')}</section>` : `<section class="card">${empty('没有符合筛选条件的组件', '请调整 provider、状态或关键词。', 'layers')}</section>`}`;
}function openMiddlewareModal(name) {
  if (!state.middleware || !middlewareMeta[name]) return;
  state.middlewareTab = name;
  const components = middlewareComponents(); const item = components[name]; const [label, iconName, desc] = middlewareMeta[name];
  const config = state.middleware.config[name] ?? {};
  const healthy = item.status === 'ready';
  openModal(`${label} · 配置与运行详情`, `<div class="middleware-modal-summary"><span class="middleware-icon">${icon(iconName)}</span><div><strong>${esc(desc)}</strong><small>configured provider → active provider</small></div>${badge(item.status, healthy ? '连接正常' : item.status === 'degraded' ? '已执行回退' : '连接异常')}</div><div class="decision-banner ${healthy ? 'allow' : 'deny'}" style="margin:16px 0"><strong>${esc(item.configured ?? config.provider ?? 'unknown')} ${icon('arrow')} ${esc(item.active ?? item.configured ?? 'unknown')}</strong><span>${item.latencyMs !== undefined ? `健康检查 ${item.latencyMs} ms` : '服务启动时完成校验'}</span></div>${item.detail || item.error ? `<div class="inline-notice danger" style="margin-bottom:14px">${icon('warning')} ${esc(item.detail || item.error)}</div>` : `<div class="inline-notice success" style="margin-bottom:14px">${icon('check')} 当前组件已完成配置校验、初始化与健康检查。</div>`}<dl class="detail-grid"><dt>组件类型</dt><dd>${esc(label)}</dd><dt>配置 Provider</dt><dd class="mono">${esc(item.configured ?? config.provider ?? '—')}</dd><dt>实际 Provider</dt><dd class="mono">${esc(item.active ?? item.configured ?? '—')}</dd><dt>运行状态</dt><dd>${esc(item.status)}</dd></dl>${jsonDetails(item.health ?? {}, '查看健康检查返回值')}<h3 style="margin:18px 0 8px;font-size:12px">脱敏配置</h3><div class="inline-notice">${icon('shield')} 密码、访问密钥和 Token 不会回显；修改配置文件后需重启服务。</div><pre style="margin-top:12px;background:#0b1424;border:1px solid var(--border);border-radius:8px">${pretty(config)}</pre><div class="form-actions"><button class="btn btn-primary" data-action="close-modal">完成</button></div>`, 'INTEGRATION DETAIL');
}
async function renderAudit(renderId) {
  const data = await api('/api/audit'); if (renderId !== state.renderId) return; state.audits = data.items;
  const filter = filtersFor('audit');
  const fromTime = filter.from ? new Date(`${filter.from}T00:00:00`).getTime() : null;
  const toTime = filter.to ? new Date(`${filter.to}T23:59:59.999`).getTime() : null;
  const visibleAudits = state.audits.filter(row => {
    const rowTime = Date.parse(row.created_at);
    return queryMatch(filter.query, row.request_id, row.run_id, row.interface_code, row.reason, userName(row.actor_id), row.agent_id ? agentName(row.agent_id) : '')
      && (filter.decision === 'all' || row.decision === filter.decision)
      && (filter.actorType === 'all' || (filter.actorType === 'agent' ? Boolean(row.agent_id) : !row.agent_id))
      && (filter.interfaceCode === 'all' || row.interface_code === filter.interfaceCode)
      && (filter.agentId === 'all' || row.agent_id === filter.agentId)
      && (!fromTime || rowTime >= fromTime) && (!toTime || rowTime <= toTime);
  });
  const auditFilterBar = filterBar('audit', [{ type: 'search', name: 'query', label: '搜索审计', placeholder: '搜索请求、任务、主体或原因' }, { name: 'decision', label: '全部决策', options: [['ALLOW','允许'],['DENY','拒绝'],['UNKNOWN','未知']] }, { name: 'actorType', label: '全部主体', options: [['user','人员调用'],['agent','Agent 调用']] }, { name: 'interfaceCode', label: '全部接口', options: uniqueOptions(state.audits, 'interface_code') }, { name: 'agentId', label: '全部 Agent', options: state.bootstrap.agents.map(agent => [agent.id, agent.name]) }, { type: 'date', name: 'from', label: '开始日期' }, { type: 'date', name: 'to', label: '结束日期' }], visibleAudits.length, state.audits.length);
  main.innerHTML = `${pageHead('AUDIT & EVIDENCE', '审计中心', '按决策、主体、接口、Agent 和日期范围组合筛选真实审计证据。', `<button class="btn" data-action="refresh-route">${icon('refresh')} 刷新审计</button>`)}${auditFilterBar}<section class="card"><div class="card-head"><div><h2>审计记录</h2><p>${visibleAudits.length} / ${state.audits.length} 条 · 点击详情查看完整上下文</p></div><span class="badge neutral">只读证据视图</span></div>${visibleAudits.length ? auditTable(visibleAudits) : empty('没有符合筛选条件的审计记录', '请调整日期、主体、接口或关键词。', 'audit')}</section>`;
}
function guideAccordion(number, title, description, code, open = false) {
  return `<details class="guide-accordion" name="moonbridge-guide" ${open ? 'open' : ''}><summary><span class="guide-number">${number}</span><span><strong>${esc(title)}</strong><small>${esc(description)}</small></span>${icon('chevron')}</summary><div class="guide-accordion-body">${codeBlock(code)}</div></details>`;
}
async function renderGuide(renderId) {
  if (renderId !== state.renderId) return;
  const steps = [
    guideAccordion('01', '启动完整应用', 'Node.js 22.13+，默认零外部中间件', 'cd D:\\MoonBridge\n.\\start.ps1 -WithTests\n# 打开 http://127.0.0.1:3210', true),
    guideAccordion('02', '配置数据库与中间件', '通过 provider 和环境变量切换实现', '{\n  "database": { "provider": "postgres", "fallback": "sqlite" },\n  "cache": { "provider": "redis", "fallback": "memory" },\n  "objectStore": { "provider": "minio", "fallback": "local" },\n  "queue": { "provider": "rabbitmq", "fallback": "local" },\n  "registry": { "provider": "nacos", "fallback": "static" }\n}'),
    guideAccordion('03', '登记老系统能力', '注册 CRUD 与权限信息接口', 'POST /api/interfaces\nAuthorization: Bearer <token>\n\n{\n  "code": "contract.read",\n  "name": "查询合同",\n  "resourceType": "contract",\n  "action": "read",\n  "method": "GET",\n  "path": "/api/contracts",\n  "connector": { "type": "http", "baseUrl": "http://127.0.0.1:9001" },\n  "fields": ["id", "title", "departmentId", "createdBy"]\n}'),
    guideAccordion('04', '配置人员与 Agent 权限', '两侧独立授权，行级范围取交集', 'POST /api/permissions\n\n{\n  "interfaceCode": "contract.read",\n  "subjectType": "agent",\n  "subjectId": "agent-contract-reader",\n  "effect": "allow",\n  "recordScope": "department"\n}'),
    guideAccordion('05', '通过统一 Gateway 调用', '只传 interfaceCode，不传任意 URL', 'POST /api/agent-runs\n\n{\n  "template": "single",\n  "agentId": "agent-contract-reader",\n  "input": {\n    "interfaceCode": "contract.read",\n    "input": { "query": "2026" }\n  }\n}'),
  ].join('');
main.innerHTML = `${pageHead('DEVELOPER ONBOARDING', '接入与配置指南', '每一步按需展开，避免所有代码和说明同时占据页面。', `<a class="btn" href="/api/health" target="_blank" rel="noreferrer">${icon('server')} 查看健康状态</a>`)}<div class="dashboard-grid"><section class="card"><div class="card-head"><div><h2>五步完成接入</h2><p>点击步骤标题展开或收起详细配置</p></div><span class="badge info">PROGRESSIVE DISCLOSURE</span></div><div class="card-body guide-accordion-list">${steps}</div></section><aside><section class="card"><div class="card-head"><h2>配置加载顺序</h2></div><div class="card-body"><div class="trust-flow"><div class="trust-step"><span class="trust-step-icon">${icon('file')}</span><div><strong>app.json / extends</strong><small>递归合并配置，检测循环引用</small></div></div><div class="trust-step"><span class="trust-step-icon">${icon('key')}</span><div><strong>环境变量插值</strong><small>敏感字段只脱敏展示</small></div></div><div class="trust-step"><span class="trust-step-icon">${icon('check')}</span><div><strong>Schema 与连接校验</strong><small>启动 fail-fast 或按配置回退</small></div></div><div class="trust-step"><span class="trust-step-icon">${icon('layers')}</span><div><strong>生命周期与健康检查</strong><small>init → ready/degraded → close</small></div></div></div></div></section><section class="card" style="margin-top:18px"><div class="card-head"><h2>可选驱动</h2></div><div class="card-body"><p class="muted">默认零生产依赖，启用外部组件时安装：</p>${codeBlock('npm install pg mysql2 redis minio amqplib')}<div class="inline-notice">${icon('warning')} 生产上线仍需 OIDC、KMS、高可用、渗透测试和容灾证据。</div></div></section></aside></div>`;
}document.addEventListener('click', async event => {
  const routeButton = event.target.closest('[data-route]');
  if (routeButton) { setRoute(routeButton.dataset.route); $('#user-dropdown').hidden = true; return; }
  const demoButton = event.target.closest('[data-demo-user]');
  if (demoButton) { $('#user-dropdown').hidden = true; await demoLogin(demoButton.dataset.demoUser); return; }
  const button = event.target.closest('[data-action]'); if (!button) return;
  const action = button.dataset.action; const recordId = button.dataset.id;
  try {
    if (action === 'reset-filters') { const page = button.dataset.page; state.filters[page] = structuredClone(filterDefaults[page]); if (page === 'business') state.query = ''; if (page === 'audit') state.auditDecision = ''; await renderRoute(); return; }
    if (action === 'refresh-route') await renderRoute();
    else if (action === 'logout') { try { await api('/api/auth/logout', { method: 'POST' }); } finally { showLogin(); } }
    else if (action === 'close-modal') closeModal();
    else if (action === 'copy-code') { await navigator.clipboard.writeText(button.closest('.code-block').querySelector('pre').textContent); toast('已复制到剪贴板'); }
    else if (action === 'new-record') openModal(`新增${state.resourceType === 'customer' ? '客户' : '资产'}信息`, recordForm(), 'BUSINESS CREATE');
    else if (action === 'view-record') showRecord(findRecord(recordId));
    else if (action === 'edit-record') { const record = findRecord(recordId); openModal(`编辑 ${record.title}`, recordForm(record), 'BUSINESS UPDATE'); }
    else if (action === 'delete-record') { const record = findRecord(recordId); openModal('确认删除记录', `<div class="inline-notice danger">${icon('warning')} 即将删除 <strong>${esc(record.title)}</strong>（${esc(record.id)}）。这是持久化软删除操作，权限和版本状态都会写入审计。</div><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-delete-record" data-id="${esc(record.id)}">${icon('trash')} 确认删除</button></div>`, 'DESTRUCTIVE ACTION'); }
    else if (action === 'confirm-delete-record') await busy(button, async () => { await api(`/api/records/${encodeURIComponent(recordId)}?resourceType=${state.resourceType}`, { method: 'DELETE', headers: { 'idempotency-key': crypto.randomUUID() } }); closeModal(); toast('记录已删除', recordId); await renderRoute(); });
    else if (action === 'resource-type') { state.resourceType = button.dataset.type; state.query = ''; state.filters.business = structuredClone(filterDefaults.business); state.searchMode = 'keyword'; await renderRoute(); }
    else if (action === 'search-mode') { state.searchMode = button.dataset.mode; if (state.searchMode === 'semantic' && !state.query) toast('输入检索主题后开始语义检索', '语义检索会在权限过滤后的候选集内执行。', 'info'); await renderRoute(); }
    else if (action === 'run-scenario') await runScenario(button.dataset.scenario, button);
    else if (action === 'start-template') await runScenario(button.dataset.template, button);
    else if (action === 'new-permission') openPermissionModal();
    else if (action === 'open-evaluator') openPermissionEvaluator();
    else if (action === 'permission-page') { state.permissionPage = Number(button.dataset.page); await renderRoute(); }
    else if (action === 'permission-filter') { state.permissionSubjectType = button.dataset.type; state.permissionPage = 1; await renderRoute(); }
    else if (action === 'delete-permission') { const rule = state.permissions.find(item => item.id === recordId); openModal('删除授权规则', `<div class="inline-notice danger">${icon('warning')} 删除后，后续调用会立即重新按默认拒绝求值；已经开始的步骤仍会独立复核。</div><dl class="detail-grid" style="margin-top:16px"><dt>主体</dt><dd>${esc(subjectName(rule.subjectType, rule.subjectId))}</dd><dt>接口</dt><dd class="mono">${esc(rule.interfaceCode)}</dd><dt>决策 / 范围</dt><dd>${esc(rule.effect)} / ${esc(scopeLabel(rule.recordScope))}</dd></dl><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-delete-permission" data-id="${esc(rule.id)}">确认删除</button></div>`, 'POLICY CHANGE'); }
    else if (action === 'confirm-delete-permission') await busy(button, async () => { await api(`/api/permissions/${recordId}`, { method: 'DELETE' }); closeModal(); state.permissionResult = null; toast('授权规则已删除', '后续权限求值立即生效。'); await renderRoute(); });
    else if (action === 'new-interface') openInterfaceModal();
    else if (action === 'interface-detail') openInterfaceDetail(recordId);
    else if (action === 'new-agent') openAgentModal();
    else if (action === 'new-task') openRunLauncher();
    else if (action === 'agent-view') { state.agentView = button.dataset.view; await renderRoute(); }
    else if (action === 'agent-detail') openAgentDetail(recordId);
    else if (action === 'invoke-agent') { state.selectedAgent = recordId; openRunLauncher('single'); }
    else if (action === 'select-agent') { state.selectedAgent = recordId; openRunLauncher('single'); }
    else if (action === 'select-template') openRunLauncher(button.dataset.template);
    else if (action === 'view-run') { state.currentRun = await api(`/api/agent-runs/${recordId}`); await renderRoute(); if (['queued','running'].includes(state.currentRun.status)) pollRun(recordId); }
    else if (action === 'cancel-run') { await api(`/api/agent-runs/${recordId}/cancel`, { method: 'POST' }); await pollRun(recordId); }
    else if (action === 'download-evidence') {
      const response = await fetch(`/api/agent-runs/${recordId}/evidence`, { headers: { authorization: `Bearer ${state.token}` } }); if (!response.ok) throw new Error('证据下载失败');
      const blob = await response.blob(); const url = URL.createObjectURL(blob); const anchor = document.createElement('a'); anchor.href = url; anchor.download = `${recordId}.json`; anchor.click(); URL.revokeObjectURL(url); toast('证据文件已下载');
    }
    else if (action === 'refresh-middleware') { await renderRoute(); toast('健康检查已刷新'); }
    else if (action === 'middleware-tab') openMiddlewareModal(button.dataset.tab);
    else if (action === 'audit-detail') {
      let row = state.audits.find(item => item.id === recordId) ?? state.overview?.recentAudits.find(item => item.id === recordId);
      if (!row) row = (await api('/api/audit')).items.find(item => item.id === recordId);
      if (!row) throw new Error('审计记录不存在或当前身份不可见');
      let details = row.details_json; try { details = JSON.parse(details); } catch {}
      openModal('审计证据详情', `<dl class="detail-grid"><dt>审计 ID</dt><dd class="mono">${esc(row.id)}</dd><dt>请求 ID</dt><dd class="mono">${esc(row.request_id)}</dd><dt>调用主体</dt><dd>${esc(row.agent_id ? agentName(row.agent_id) : userName(row.actor_id))}</dd><dt>Agent / 任务</dt><dd class="mono">${esc(row.agent_id ?? '—')} / ${esc(row.run_id ?? '—')}</dd><dt>接口 / 动作</dt><dd class="mono">${esc(row.interface_code)} / ${esc(row.action)}</dd><dt>记录 ID</dt><dd class="mono">${esc(row.resource_id ?? '—')}</dd><dt>最终决策</dt><dd>${badge(row.decision)} <span class="mono">${esc(row.reason)}</span></dd><dt>发生时间</dt><dd>${date(row.created_at)}</dd></dl>${jsonDetails(details, '查看决策上下文')}`, 'AUDIT EVIDENCE');
    }
  } catch (error) { toast('操作未完成', `${error.code ? `${error.code} · ` : ''}${error.message}`, 'error', 7000); }
});

document.addEventListener('change', async event => {
  if (event.target.id === 'agent-execution-provider') { $('#agent-execution-model').innerHTML = agentModelOptions(event.target.value); updateAgentModelDescription(event.target.value); }
  if (event.target.matches('[data-filter]')) { const form = event.target.closest('[data-filter-form]'); if (form) { updateFilters(form); await renderRoute(); } }
  if (event.target.id === 'permission-subject-type') $('#permission-subject-id').innerHTML = permissionSubjectOptions(event.target.value);
  if (event.target.id === 'audit-filter') { state.auditDecision = event.target.value; await renderRoute(); }
});

document.addEventListener('submit', async event => {
  if (event.target.id === 'login-form') return;
  if (event.target.dataset.filterForm) { event.preventDefault(); updateFilters(event.target); await renderRoute(); return; }
  event.preventDefault(); const form = event.target; const button = event.submitter; const values = formData(form);
  await busy(button, async () => {
    try {
      if (form.getAttribute('id') === 'business-search-form') { state.query = values.query.trim(); await renderRoute(); return; }
      if (form.getAttribute('id') === 'record-form') {
        const recordId = form.dataset.id; const current = recordId ? findRecord(recordId) : null;
        const payload = { ...values, ...(current ? { expectedVersion: current.version } : {}) };
        const result = await api(recordId ? `/api/records/${encodeURIComponent(recordId)}` : '/api/records', { method: recordId ? 'PATCH' : 'POST', body: payload, headers: { 'idempotency-key': crypto.randomUUID() } });
        closeModal(); toast(recordId ? '修改已保存' : '业务记录已创建', `${result.record.id} · v${result.record.version}`); await renderRoute();
      }
      if (form.getAttribute('id') === 'evaluator-form') {
        state.permissionResult = await api('/api/permissions/check', { method: 'POST', body: values }); $('#evaluator-result').innerHTML = decisionPanel(state.permissionResult);
      }
      if (form.getAttribute('id') === 'permission-form') {
        const result = await api('/api/permissions', { method: 'POST', body: values }); closeModal(); state.permissionResult = null; toast('授权规则已生效', `${result.interfaceCode} · ${result.effect} · ${scopeLabel(result.recordScope)}`); await renderRoute();
      }
      if (form.getAttribute('id') === 'interface-form') {
        const payload = { ...values, fields: values.fields.split(',').map(item => item.trim()).filter(Boolean), connector: { type: values.connectorType, ...(values.connectorType === 'http' ? { baseUrl: values.baseUrl } : {}) } };
        delete payload.connectorType; delete payload.baseUrl;
        const result = await api('/api/interfaces', { method: 'POST', body: payload }); state.bootstrap = await api('/api/bootstrap'); closeModal(); toast('接口已登记', `${result.code} 现在可以配置权限并由 Agent 调用。`); await renderRoute();
      }
      if (form.getAttribute('id') === 'agent-form') {
        const payload = { ...values, config: { execution: { provider: values.executionProvider, model: values.executionModel, temperature: 0 } } }; delete payload.executionProvider; delete payload.executionModel; const result = await api('/api/agents', { method: 'POST', body: payload }); state.bootstrap = await api('/api/bootstrap'); state.selectedAgent = result.id; closeModal(); toast('Agent 已注册', '请继续为它配置独立的接口权限。'); await renderRoute();
      }
      if (form.getAttribute('id') === 'run-form') {
        let input = {};
        if (state.template === 'inspect') input = { query: values.query };
        if (state.template === 'controlled-create') input = { record: { title: values.title, content: values.content, departmentId: 'dept-sales' } };
        if (state.template === 'delete-check') input = { id: values.id };
        if (state.template === 'single') { if (!values.interfaceCode && !values.task?.trim()) throw new Error('请输入自然语言任务或选择指定接口'); input = { interfaceCode: values.interfaceCode, input: JSON.parse(values.inputJson), task: values.task }; }
        if (state.template === 'custom') input = { plan: JSON.parse(values.planJson) };
        const run = await api('/api/agent-runs', { method: 'POST', body: { template: state.template, agentId: state.selectedAgent, input } });
        state.currentRun = run; toast('任务已创建', `${run.id} 正在执行。`); await renderRoute(); pollRun(run.id);
      }
    } catch (error) { form.querySelector('.form-error')?.remove(); const notice = document.createElement('div'); notice.className = 'inline-notice danger form-error'; notice.setAttribute('role', 'alert'); notice.textContent = `${error.code ? `${error.code} · ` : ''}${error.message}`; form.prepend(notice); toast('提交失败', error.message, 'error', 7000); }
  });
});

if (state.token) enterApp().catch(() => showLogin()); else showLogin();
