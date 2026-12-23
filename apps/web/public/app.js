const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];
const esc = (value) => String(value ?? '').replace(/[&<>"']/g, char => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[char]);
const icon = (name, className = '') => `<svg class="${className}" aria-hidden="true"><use href="#i-${name}"/></svg>`;
const pretty = (value) => esc(JSON.stringify(value ?? {}, null, 2));
const date = (value) => value ? new Date(value).toLocaleString('zh-CN', { month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false }) : '—';
const routeNames = { overview: '工作概览', business: '业务信息', knowledge: '知识库', chat: 'AI 会话', integration: '集成任务', operations: '写操作中心', serviceAuth: '服务认证', tools: '工具池', baseData: '基础信息', models: '模型供应商', permissions: '权限策略', iam: '角色与成员', organization: '组织与成员', agents: 'Agent 协作', interfaces: '接口接入', middleware: '中间件', audit: '审计中心', guide: '接入向导' };
const state = {
  token: localStorage.getItem('moonbridge_token'), user: null, bootstrap: null, route: location.hash.slice(1) || 'overview',
  resourceType: 'customer', searchMode: 'keyword', records: [], query: '', overview: null,
  permissions: [], permissionResult: null, permissionSubjectType: 'all',
  agents: [], selectedAgent: 'agent-reader', template: 'inspect', currentRun: null, runs: [], runTimer: null,
  setupProgress: null, setupStepId: null,
  integrationGoal: null, integrationPlan: null, integrationRun: null, integrationCatalog: null,
  listPages: {},
  interfaces: [], operations: [], organization: null, middleware: null, middlewareTab: 'database', audits: [], auditDecision: '', renderId: 0,
};
const filterDefaults = {
  business: { query: '', department: 'all', status: 'all' },
  knowledge: { query: '', status: 'all' },
  tools: { query: '', status: 'all', scope: 'all' },
  permissions: { query: '', interfaceCode: 'all', effect: 'all', scope: 'all' },
  agents: { query: '', role: 'all', department: 'all', status: 'all' },
  runs: { query: '', template: 'all', status: 'all', initiatedBy: 'all' },
  integration: { query: '', status: 'all' },
  operations: { status: 'all' },
  serviceAuth: { query: '', status: 'all' },
  interfaces: { query: '', resourceType: 'all', action: 'all', connector: 'all', risk: 'all', status: 'all' },
  middleware: { query: '', provider: 'all', status: 'all' },
  baseData: { query: '', status: 'all' },
  models: { query: '', status: 'all' },
  audit: { query: '', decision: 'all', actorType: 'all', interfaceQuery: '', agentId: 'all', from: '', to: '' },
};
state.filters = structuredClone(filterDefaults);
const main = $('#main-content');
const modal = $('#modal');
let modalOpener = null;
let modalGuardOpener = null;

const friendlyErrorLabels = {
  ERP_GATEWAY_TIMEOUT: 'ERP 网关请求超时，请稍后重试',
  ERP_GATEWAY_ERROR: 'ERP 网关返回异常，请稍后重试',
  INTERNAL_ERROR: '服务内部错误，请稍后重试或联系管理员',
  INTERNAL: '服务内部错误，请稍后重试或联系管理员',
  UNAUTHORIZED: '登录状态已失效，请重新登录',
  FORBIDDEN: '当前身份无此权限或访问已被拒绝',
  RATE_LIMITED: '请求过于频繁，请稍后重试',
  SERVICE_UNAVAILABLE: '服务暂时不可用，请稍后重试',
  REMOTE_ROOT_NOT_FOUND: '远程项目目录不存在或无权限访问',
  GIT_SSH_KEY_REQUIRED: 'Git SSH 扫描必须使用私钥认证，请配置 SSH 私钥',
  REMOTE_REF_INVALID: 'Git 分支或标签名称格式不正确',
  T100_ENDPOINT_INVALID: 'T100 服务接口地址格式不正确，请使用 HTTPS 地址',
  REMOTE_WORKER_RESPONSE_LIMIT: '远程扫描 Worker 返回内容超过大小限制',
  REMOTE_WORKER_BODY_INVALID: '远程扫描 Worker 请求内容格式不正确',
  REMOTE_WORKER_BODY_LIMIT: '远程扫描 Worker 请求内容超过大小限制',
  REMOTE_WORKER_UNAUTHORIZED: '远程扫描 Worker 身份认证失败，请检查令牌配置',
  REMOTE_WORKER_METHOD_NOT_ALLOWED: '远程扫描 Worker 不支持当前请求方式',
  REMOTE_WORKER_NOT_FOUND: '远程扫描 Worker 接口不存在',
  REMOTE_CONFIG_EXISTS: '相同来源的远程项目配置已存在',
  REMOTE_RULE_LIMIT: '包含或排除规则最多各 20 条',
  REMOTE_CREDENTIAL_LIMIT: 'SSH 私钥或 known_hosts 内容超过长度限制',
  REMOTE_RESULT_NOT_FOUND: '远程扫描结果不存在或不在当前部门',
  REMOTE_RESULT_ACTION_INVALID: '扫描结果仅支持启用或停用操作',
  IMPORT_DESCRIPTION_LIMIT: '接口描述内容超过长度限制',
};
function friendlyErrorMessage(message, code, status) {
  if (code && friendlyErrorLabels[code]) return friendlyErrorLabels[code];
  if (/^T100_HTTP_/.test(code || '') || /^T100_HTTP_/.test(message || '')) return 'T100 服务返回异常状态，请检查地址和授权';
  if (!message) return status >= 500 ? '服务暂时不可用，请稍后重试' : '请求失败，请稍后重试';
  if (/socket hang up|ECONN|ETIMEDOUT|ENOTFOUND|EAI_AGAIN|upstream|\b(?:\d{1,3}\.){3}\d{1,3}\b/i.test(message)) return status >= 500 ? '服务暂时不可用，请稍后重试' : '请求失败，请稍后重试';
  if (/^[A-Z][A-Z0-9_]*$/.test(message)) return friendlyErrorLabels[message] || '操作未成功，请稍后重试或联系管理员';
  return message;
}
async function api(path, options = {}) {
  const response = await fetch(path, {
    ...options,
    headers: { 'content-type': 'application/json', ...(state.token ? { authorization: `Bearer ${state.token}` } : {}), ...(options.headers ?? {}) },
    body: options.body && typeof options.body !== 'string' ? JSON.stringify(options.body) : options.body,
  });
  const contentType = response.headers.get('content-type') ?? '';
  const payload = contentType.includes('json') ? await response.json() : { ok: response.ok, data: await response.text() };
  if (!response.ok || payload.ok === false) {
    const rawMessage = payload.error?.message ?? `请求失败 (${response.status})`;
    const error = new Error(friendlyErrorMessage(rawMessage, payload.error?.code, response.status));
    error.status = response.status; error.code = payload.error?.code; error.details = payload.error?.details; error.requestId = payload.error?.requestId ?? payload.requestId; error.rawMessage = rawMessage;
    if (response.status === 401 && !path.startsWith('/api/auth/')) showLogin();
    throw error;
  }
  return payload.data;
}
function toast(title, message = '', type = 'success', timeout) {
  const ttl = type === 'error' ? 0 : timeout === undefined ? 5000 : timeout;
  const region = $('#toast-region');
  const signature = `${type}|${title}|${message}`;
  Array.from(region.children).forEach(existing => { if (existing.dataset.signature === signature) existing.remove(); });
  while (region.children.length >= 2) {
    const disposable = Array.from(region.children).find(child => !child.classList.contains('error'));
    if (!disposable) break;
    disposable.remove();
  }
  const node = document.createElement('div'); node.className = `toast ${type}`;
  node.dataset.signature = signature;
  node.setAttribute('role', type === 'error' ? 'alert' : 'status');
  node.innerHTML = `${icon(type === 'error' ? 'warning' : type === 'success' ? 'check' : 'info')}<div><strong>${esc(title)}</strong><span>${esc(message)}</span></div><button class="icon-btn" aria-label="关闭通知">${icon('x')}</button>`;
  let timer = null, remaining = ttl, startedAt = 0;
  const close = () => { clearTimeout(timer); timer = null; node.remove(); };
  const arm = () => { if (!ttl) return; startedAt = Date.now(); timer = setTimeout(close, remaining); };
  const pause = () => { if (!timer) return; clearTimeout(timer); timer = null; remaining = Math.max(0, remaining - (Date.now() - startedAt)); };
  const resume = () => { if (!ttl || timer || remaining <= 0) return; arm(); };
  node.querySelector('button').onclick = close;
  node.addEventListener('mouseenter', pause); node.addEventListener('mouseleave', resume);
  node.addEventListener('focusin', pause); node.addEventListener('focusout', resume);
  region.append(node);
  arm();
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
const routePermissions = { overview: 'workspace.overview.read', business: 'business.record.read', knowledge: 'knowledge.base.read', chat: 'chat.session.read', integration: 'integration.read', operations: 'operation.read', serviceAuth: 'integration.credential.manage', tools: 'tool.read', agents: 'agent.read', permissions: 'iam.permission.read', iam: 'iam.user.read', organization: 'iam.user.read', baseData: 'base_data.read', models: 'model.provider.read', interfaces: 'interface.read', middleware: 'middleware.read', audit: 'audit.read', guide: 'guide.read' };
function can(permission, target = {}) {
  if (state.user?.role === 'admin') return true;
  const access = state.bootstrap?.access; if (!access?.permissions?.includes(permission)) return false;
  if (target.departmentId) {
    if (access.departmentIds?.includes(target.departmentId)) return true;
    return access.roles?.some(role => role.scopeType === 'tenant' || (role.scopeType === 'department_tree' && target.departmentId === role.scopeId));
  }
  if (target.ownerUserId && target.ownerUserId !== state.user.id) return access.roles?.some(role => role.scopeType !== 'own');
  return true;
}
function canRoute(route) { if (route === 'iam') return can('iam.user.read') || can('iam.role.read'); if (route === 'business') return can('business.record.read') && (state.bootstrap?.access?.effectiveInterfaces?.some(code => code.endsWith('.read'))); return can(routePermissions[route] ?? 'workspace.overview.read'); }
function applySetupNavigation() {
  const progress = state.setupProgress; if (!progress) return;
  $('#setup-progress-label').textContent = `${progress.completed}/${progress.total}`;
  $('#setup-progress-bar').style.width = `${progress.percent}%`;
  const current = progress.steps.find(step => step.id === progress.currentStep);
  $('#setup-current-label').textContent = progress.completed === progress.total ? '接入已完成，可重新验证' : `下一步：${current?.title ?? '继续配置'}`;
  $$('[data-setup-step]').forEach(button => {
    const step = progress.steps.find(item => item.id === button.dataset.setupStep); if (!step) return;
    button.dataset.stepStatus = step.status;
    const stateNode = button.querySelector('.nav-step-state');
    if (stateNode) {
      const status = step.complete ? ['check', '已完成', 'complete'] : step.locked ? ['lock', '未解锁', 'locked'] : step.stale ? ['warning', '需处理', 'stale'] : ['circle', '待开始', 'pending'];
      stateNode.dataset.status = status[2];
      stateNode.innerHTML = `${icon(status[0])}<span class="visually-hidden">${status[1]}</span>`;
      stateNode.setAttribute('aria-label', status[1]);
    }
    button.title = step.complete ? `${step.title}：已完成，点击可返回修改` : step.reason;
  });
  const integration = $('.nav-item[data-route="integration"]');
  if (integration) integration.classList.toggle('nav-dependency-locked', !progress.readiness.integration);
}
function applyAccessControl() {
  $$('.nav-item').forEach(item => { item.hidden = !canRoute(item.dataset.route); });
  $$('.main-nav .nav-group').forEach(group => { const items = $$('.nav-item', group); group.hidden = items.length > 0 && items.every(item => item.hidden); });
  const agentCount = $('.nav-item[data-route="agents"] .nav-count'); if (agentCount) agentCount.textContent = String(state.bootstrap?.agents?.length ?? 0);
  if (!canRoute(state.route)) state.route = 'overview';
  applySetupNavigation();
  const roleNames = state.bootstrap?.access?.roles?.map(role => role.name) ?? [];
  $('#current-user-role').textContent = state.user.role === 'admin' ? '系统管理员' : roleNames.join(' / ') || '普通成员';
}
async function enterApp() {
  const previousUserId = state.user?.id; state.bootstrap = await api('/api/bootstrap'); state.user = state.bootstrap.user; state.setupProgress = state.bootstrap.setup; if (previousUserId && previousUserId !== state.user.id) { state.integrationPlan = null; state.integrationRun = null; state.integrationGoal = null; state.renderedRoute = null; }
  $('#login-view').hidden = true; $('#app-shell').hidden = false;
  $('#current-user-name').textContent = state.user.displayName;
  $('#current-avatar').textContent = state.user.displayName.slice(0, 1);
  $('#current-avatar').className = `avatar avatar-${state.user.username === 'admin' ? 'admin' : state.user.username === 'sales' ? 'sales' : 'finance'}`;
  if (!routeNames[state.route]) state.route = 'overview';
  applyAccessControl(); await renderRoute();
}
function modalFieldValues() { return $$('#modal-body form input, #modal-body form select, #modal-body form textarea').filter(el => el.type !== 'hidden').map(el => `${el.name || el.id || el.type}:${el.type === 'checkbox' || el.type === 'radio' ? el.checked : el.value}`).join('|'); }
function openModal(title, content, eyebrow = 'MOONBRIDGE CONTROL', wide = false) {
  releaseDocumentPreview();
  if (!modal.open) modalOpener = document.activeElement;
  const eyebrowText = /^[\x20-\x7E]+$/.test(eyebrow) ? '' : eyebrow;
  modal.classList.toggle('modal-wide', wide); $('#modal-title').textContent = title; $('#modal-eyebrow').textContent = eyebrowText; $('#modal-eyebrow').hidden = !eyebrowText; $('#modal-body').innerHTML = content;
  $('#modal-unsaved-guard')?.remove();
  modalGuardOpener = null;
  if (!modal.open) modal.showModal();
  modal.dataset.initialSnapshot = modalFieldValues();
  requestAnimationFrame(() => { const target = $('#modal-body input:not([type="hidden"]), #modal-body select, #modal-body textarea') || $('#modal-body button'); target?.focus(); });
}
function releaseDocumentPreview() { if (state.documentPreviewUrl) { URL.revokeObjectURL(state.documentPreviewUrl); state.documentPreviewUrl = null; } }
function closeModal() {
  $('#modal-unsaved-guard')?.remove();
  modalGuardOpener = null;
  releaseDocumentPreview(); modal.close(); delete modal.dataset.initialSnapshot;
  if (modalOpener?.isConnected) modalOpener.focus();
}
function requestCloseModal() {
  if (modal.dataset.initialSnapshot !== undefined && $('#modal-body form') && modalFieldValues() !== modal.dataset.initialSnapshot) {
    if ($('#modal-unsaved-guard')) return;
    modalGuardOpener = document.activeElement;
    const guard = document.createElement('div');
    guard.id = 'modal-unsaved-guard'; guard.className = 'modal-unsaved-guard';
    guard.setAttribute('role', 'alertdialog'); guard.setAttribute('aria-modal', 'true'); guard.setAttribute('aria-label', '放弃未保存的修改');
    guard.innerHTML = '<strong>放弃未保存的修改？</strong><p>当前表单有未保存内容，关闭后将无法恢复。</p><div class="form-actions"><button type="button" class="btn" data-unsaved="continue">继续编辑</button><button type="button" class="btn btn-danger" data-unsaved="discard">放弃修改</button></div>';
    $('#modal-body').appendChild(guard);
    guard.querySelector('[data-unsaved="continue"]').onclick = () => {
      guard.remove();
      const opener = modalGuardOpener; modalGuardOpener = null;
      if (opener?.isConnected && opener !== modal && $('#modal-body').contains(opener)) opener.focus({ preventScroll: true });
      else $('#modal-body form input:not([type="hidden"]):not([disabled]), #modal-body form select:not([disabled]), #modal-body form textarea:not([disabled])')?.focus({ preventScroll: true });
    };
    guard.querySelector('[data-unsaved="discard"]').onclick = () => closeModal();
    guard.querySelector('[data-unsaved="continue"]').focus();
    return;
  }
  closeModal();
}
function pageHead(eyebrow, title, description, actions = '') { const label = /^[\x20-\x7E]+$/.test(eyebrow) ? '' : eyebrow; return `<div class="page-head"><div>${label ? `<span class="mini-label">${esc(label)}</span>` : ''}<h1>${esc(title)}</h1><p>${esc(description)}</p></div><div class="page-actions">${actions}</div></div>`; }
function loading() { return `<div class="loading-state" role="status" aria-label="正在加载页面内容"><div class="skeleton"></div><div class="skeleton"></div><div class="skeleton"></div></div>`; }
function empty(title, description, iconName = 'database') { return `<div class="empty-state">${icon(iconName)}<h3>${esc(title)}</h3><p>${esc(description)}</p></div>`; }
function badge(value, label = null) {
  const map = { active: 'success', ready: 'success', succeeded: 'success', completed: 'success', ALLOW: 'allow', allow: 'allow', DENY: 'deny', deny: 'deny', denied: 'deny', failed: 'failed', disabled: 'danger', deleted: 'danger', degraded: 'warning', APPROVED: 'success', SUCCEEDED: 'success', APPROVAL_PENDING: 'warning', COMMITTING: 'running', MANUAL_REQUIRED: 'danger', REJECTED: 'danger', EXPIRED: 'warning', NOT_EXECUTED: 'neutral', UNKNOWN: 'unknown', unknown: 'unknown', running: 'running', queued: 'neutral', completed_with_denials: 'warning', cancelling: 'warning' };
  return `<span class="badge ${map[value] ?? 'neutral'}">${esc(label ?? value ?? 'unknown')}</span>`;
}
function jsonDetails(value, title = '查看结构化数据') { return `<details class="json-details"><summary>${esc(title)}</summary><pre>${pretty(value)}</pre></details>`; }
function codeBlock(code) { return `<div class="code-block"><button class="icon-btn" data-action="copy-code" aria-label="复制代码">${icon('copy')}</button><pre>${esc(code)}</pre></div>`; }
function deptName(id) { return state.bootstrap?.departments.find(item => item.id === id)?.name ?? id ?? '—'; }
function userName(id) { return state.bootstrap?.users.find(item => item.id === id)?.displayName ?? id ?? '—'; }
function agentName(id) { return state.bootstrap?.agents.find(item => item.id === id)?.name ?? id ?? '—'; }
function subjectName(type, id) { return type === 'department' ? deptName(id) : type === 'user' ? userName(id) : agentName(id); }
function scopeLabel(scope) { return baseLabel('permission_scope', scope, scope ?? '—'); }
function baseItems(category, activeOnly = false) { return (state.bootstrap?.baseData ?? []).filter(item => item.category === category && (!activeOnly || item.active)).sort((a, b) => a.sortOrder - b.sortOrder || a.code.localeCompare(b.code)); }
function baseLabel(category, code, fallback = null) { return baseItems(category).find(item => item.code === code)?.name ?? fallback ?? code ?? '—'; }
function baseOptions(category, activeOnly = false) { return baseItems(category, activeOnly).map(item => [item.code, item.name]); }
async function refreshBaseData() { const data = await api('/api/base-data'); state.baseData = data.items; state.baseCategories = data.categories; if (state.bootstrap) state.bootstrap.baseData = data.items; return data; }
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
function updateFilters(form) { const page = form.dataset.filterForm; state.filters[page] = { ...filtersFor(page), ...formData(form) }; state.listPages[page] = { ...listState(page), page: 1 }; if (page === 'business') state.query = filtersFor(page).query; if (page === 'audit') state.auditPage = 1; }
const FIXED_LIST_PAGE_SIZE = 10;
function listState(route) { const current = state.listPages[route] ?? {}; return { page: Number(current.page) || 1, pageSize: FIXED_LIST_PAGE_SIZE }; }
function listParams(route, extra = {}) { const paging = listState(route); const params = new URLSearchParams({ page: String(paging.page), pageSize: String(paging.pageSize) }); for (const [key, value] of Object.entries(extra)) if (value !== undefined && value !== null && value !== '') params.set(key, String(value)); return params; }
function listPager(route, data) { if (!data.total) return ''; const page = Number(data.page) || 1; const pageCount = Number(data.pageCount) || 1; const pageSize = FIXED_LIST_PAGE_SIZE; state.listPages[route] = { page, pageSize }; return `<div class="pagination list-pagination" aria-label="分页导航"><span>第 ${page} / ${pageCount} 页 · 共 ${data.total} 条 · 本页 ${data.items.length} 条</span><div><span class="fixed-page-size">每页 ${pageSize} 条</span><button class="btn btn-sm" data-action="list-page" data-list="${esc(route)}" data-page="${page - 1}" ${page <= 1 ? 'disabled' : ''}>上一页</button><button class="btn btn-sm" data-action="list-page" data-list="${esc(route)}" data-page="${page + 1}" ${page >= pageCount ? 'disabled' : ''}>下一页</button></div></div>`; }
function clientListPage(route, items) { const { page, pageSize } = listState(route); const total = items.length; const pageCount = Math.max(1, Math.ceil(total / pageSize)); const current = Math.min(Math.max(1, page), pageCount); const result = { items: items.slice((current - 1) * pageSize, current * pageSize), total, page: current, pageSize, pageCount }; state.listPages[route] = { page: current, pageSize }; return result; }

function uniqueOptions(items, key, label = value => value) { return [...new Set(items.map(item => item[key]).filter(Boolean))].map(value => [value, label(value)]); }
function runStatusLabel(status) { return baseLabel('run_status', status, status); }
function setRoute(route) {
  if (!routeNames[route]) return;
  if (!canRoute(route)) { toast('无权访问该页面', '当前角色没有此菜单权限。', 'error'); return; }
  const progress = state.setupProgress;
  if (route === 'integration' && progress && !progress.readiness.integration) {
    state.setupStepId = progress.readiness.interfaces ? 'credentials' : 'interfaces';
    const reason = progress.readiness.interfaces ? '请先完成服务认证并通过连接测试，再进入集成任务。' : '请先完成接口与能力配置。';
    toast('集成任务尚未解锁', reason, 'error'); route = 'guide';
  }
  if (route === 'serviceAuth' && progress && !progress.readiness.interfaces) {
    state.setupStepId = 'interfaces'; toast('服务认证尚未解锁', '请先完成接口与能力配置。', 'error'); route = 'guide';
  }
  if (route === 'guide' && !state.setupStepId) state.setupStepId = progress?.currentStep ?? 'environment';
  state.route = route; location.hash = route; closeMobileDrawer(false); renderRoute();
}
function clearRouteWarning() { $('#route-warning')?.remove(); }
function routeErrorDetail(error) {
  const lines = [];
  if (error?.code) lines.push(`错误编号：${error.code}`);
  if (error?.requestId) lines.push(`请求编号：${error.requestId}`);
  if (error?.status) lines.push(`HTTP 状态：${error.status}`);
  return lines.join('\n');
}
function showRouteWarning(message, detail = '') {
  let node = $('#route-warning');
  if (!node) {
    node = document.createElement('div');
    node.id = 'route-warning'; node.className = 'page-warning-banner'; node.setAttribute('role', 'alert');
    main.prepend(node);
  }
  node.innerHTML = `<div class="route-warning-copy">${icon('warning')}<div><strong>${esc(message)}</strong>${detail ? `<details class="error-details"><summary>技术详情</summary><pre>${esc(detail)}</pre></details>` : ''}</div></div><div class="actions"><button class="btn btn-sm" data-action="refresh-route">${icon('refresh')} 重新加载</button><button class="icon-btn" data-action="dismiss-route-warning" aria-label="关闭提示">${icon('x')}</button></div>`;
}
async function renderRoute() {
  const renderId = ++state.renderId; clearTimeout(state.runTimer);
  if (!canRoute(state.route)) { main.innerHTML = empty('无权访问该页面', '当前角色没有此页面的访问权限。', 'shield'); return; }
  const preserveContent = state.renderedRoute === state.route && main.childElementCount > 0; const previousScrollTop = preserveContent ? window.scrollY : 0;
  if (!preserveContent) clearRouteWarning();
  $$('.nav-item').forEach(item => { const active = item.dataset.route === state.route || (state.route === 'iam' && item.dataset.route === 'organization'); item.classList.toggle('active', active); if (active) item.setAttribute('aria-current', 'page'); else item.removeAttribute('aria-current'); });
  $('#breadcrumb-current').textContent = routeNames[state.route];
  if (preserveContent) main.setAttribute('aria-busy', 'true'); else { main.innerHTML = loading(); main.setAttribute('aria-busy', 'true'); }
  try {
    state.setupProgress = await api('/api/setup/progress'); applySetupNavigation();
    const renderers = { overview: renderOverview, business: renderBusiness, knowledge: renderKnowledge, chat: renderChat, integration: renderIntegration, operations: renderOperations, serviceAuth: renderServiceAuth, tools: renderTools, baseData: renderBaseData, models: renderModelProviders, permissions: renderPermissions, iam: renderIam, organization: renderOrganization, agents: renderAgents, interfaces: renderInterfaces, middleware: renderMiddleware, audit: renderAudit, guide: renderGuide };
    await renderers[state.route](renderId);
    if (renderId !== state.renderId) return;
    state.renderedRoute = state.route;
    clearRouteWarning();
    if (preserveContent) requestAnimationFrame(() => { const maximum = Math.max(0, document.documentElement.scrollHeight - window.innerHeight); window.scrollTo(0, Math.min(previousScrollTop, maximum)); });
  } catch (error) {
    if (renderId !== state.renderId) return;
    console.warn('MoonBridge route load error', error);
    const detail = routeErrorDetail(error);
    if (preserveContent) {
      showRouteWarning(`刷新失败：${error.message || '请稍后重试'}`, detail);
      return;
    }
    state.renderedRoute = state.route;
    main.innerHTML = `${pageHead('ERROR', '页面加载失败', '当前页面暂时无法加载，请稍后重试或联系管理员。')}<div class="card">${empty('无法加载当前页面', error.message || '请稍后重试', 'warning')}<div class="page-error-actions"><button class="btn" data-action="refresh-route">${icon('refresh')} 重新加载</button>${detail ? `<details class="error-details"><summary>技术详情</summary><pre>${esc(detail)}</pre></details>` : ''}</div></div>`;
  } finally {
    if (renderId === state.renderId) main.removeAttribute('aria-busy');
  }
}
window.addEventListener('hashchange', () => { const route = location.hash.slice(1); if (route !== state.route && routeNames[route]) { state.route = route; renderRoute(); } });

function formData(form) { return Object.fromEntries(new FormData(form).entries()); }
async function busy(button, task) { if (button) button.disabled = true; try { return await task(); } finally { if (button) button.disabled = false; } }
function auditRows(items) {
  if (!items.length) return `<tr><td colspan="6">${empty('暂无审计记录', '执行一次业务调用或 Agent 任务后，这里会出现真实审计证据。', 'audit')}</td></tr>`;
  return items.map(row => `<tr><td><span class="mono">${date(row.created_at)}</span></td><td><div class="cell-title"><span class="cell-title-icon">${icon(row.agent_id ? 'bot' : 'user')}</span><span><strong>${esc(row.agent_id ? agentName(row.agent_id) : userName(row.actor_id))}</strong><small>${esc(row.run_id ?? row.request_id)}</small></span></div></td><td><span class="mono">${esc(row.interface_code ?? '—')}</span></td><td>${badge(row.decision)}</td><td><span class="mono ${row.decision === 'DENY' ? 'text-danger' : 'muted'}">${esc(row.reason)}</span></td><td><button class="icon-btn" data-action="audit-detail" data-id="${esc(row.id)}" aria-label="查看审计详情">${icon('eye')}</button></td></tr>`).join('');
}
function auditTable(items, className = '') { return `<div class="table-wrap ${className}" ${className ? 'tabindex="0" role="region" aria-label="审计记录列表，可使用滚轮或键盘滚动"' : '' }><table><thead><tr><th>时间</th><th>调用主体</th><th>接口</th><th>决策</th><th>原因</th><th></th></tr></thead><tbody>${auditRows(items)}</tbody></table></div>`; }

$('#login-form').addEventListener('submit', async event => {
  event.preventDefault(); const button = event.submitter; const values = formData(event.target);
  await busy(button, async () => { try { const result = await api('/api/auth/login', { method: 'POST', body: values }); state.token = result.token; localStorage.setItem('moonbridge_token', state.token); await enterApp(); } catch (error) { toast('登录失败', error.message, 'error'); } });
});
function userDropdownItems() { return $$('#user-dropdown button'); }
function closeUserDropdown(restoreFocus = false) { const dropdown = $('#user-dropdown'); if (!dropdown) return; dropdown.hidden = true; $('#user-trigger')?.setAttribute('aria-expanded', 'false'); if (restoreFocus) $('#user-trigger')?.focus(); }
function openMobileDrawer() {
  const sidebar = $('#sidebar'); if (!sidebar) return;
  sidebar.classList.add('open'); $('#sidebar-backdrop').classList.add('open');
  sidebar.setAttribute('role', 'dialog'); sidebar.setAttribute('aria-modal', 'true');
  const workspace = document.querySelector('.workspace'); if (workspace) workspace.inert = true;
  ($('#sidebar-close') || sidebar.querySelector('button'))?.focus({ preventScroll: true });
}
function closeMobileDrawer(restoreFocus = false) {
  const sidebar = $('#sidebar'); if (!sidebar) return;
  const wasOpen = sidebar.classList.contains('open');
  sidebar.classList.remove('open'); $('#sidebar-backdrop').classList.remove('open');
  sidebar.removeAttribute('role'); sidebar.removeAttribute('aria-modal');
  const workspace = document.querySelector('.workspace'); if (workspace) workspace.inert = false;
  if (restoreFocus && wasOpen) $('#mobile-menu')?.focus({ preventScroll: true });
}
$('#user-trigger').addEventListener('click', () => {
  const dropdown = $('#user-dropdown');
  const opening = dropdown.hidden;
  dropdown.hidden = !opening;
  $('#user-trigger').setAttribute('aria-expanded', String(opening));
  if (opening) userDropdownItems()[0]?.focus({ preventScroll: true });
});
$('#user-trigger').addEventListener('keydown', event => {
  if (event.key === 'ArrowDown' || event.key === 'Enter' || event.key === ' ') {
    event.preventDefault();
    const dropdown = $('#user-dropdown');
    if (dropdown.hidden) { dropdown.hidden = false; $('#user-trigger').setAttribute('aria-expanded', 'true'); }
    userDropdownItems()[0]?.focus({ preventScroll: true });
  }
});
$('#user-dropdown').addEventListener('keydown', event => {
  const items = userDropdownItems();
  if (!items.length) return;
  const index = items.indexOf(document.activeElement);
  if (event.key === 'ArrowDown' || event.key === 'ArrowUp' || event.key === 'Home' || event.key === 'End') {
    event.preventDefault();
    const next = event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1 : (index + (event.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length;
    items[next]?.focus();
  } else if (event.key === 'Escape') {
    event.preventDefault(); closeUserDropdown(true);
  } else if (event.key === 'Tab') {
    closeUserDropdown(false);
  }
});
document.addEventListener('pointerdown', event => {
  if (!$('#user-dropdown').hidden && !event.target.closest('.user-menu-wrap')) closeUserDropdown(false);
});
$('#mobile-menu').addEventListener('click', openMobileDrawer);
$('#sidebar-backdrop').addEventListener('click', () => closeMobileDrawer(true));
$('#sidebar-close')?.addEventListener('click', () => closeMobileDrawer(true));
modal.addEventListener('cancel', event => { event.preventDefault(); requestCloseModal(); });
modal.addEventListener('click', event => { if (event.target === modal) requestCloseModal(); });
window.addEventListener('hashchange', () => { const route = location.hash.slice(1); if (route !== state.route && routeNames[route]) { state.route = route; renderRoute(); } });
async function renderOverview(renderId) {
  const data = await api('/api/overview'); if (renderId !== state.renderId) return; state.overview = data;
  const stats = data.stats; const components = [{ name: 'database', ...data.database }, ...Object.entries(data.middleware).map(([name, value]) => ({ name, ...value }))];
  const healthy = components.filter(item => item.status === 'ready').length;
  main.innerHTML = `
    ${pageHead('OPERATIONS OVERVIEW', `欢迎回来，${state.user.displayName}`, '在一个工作台中验证业务接入、权限治理与多 Agent 协作闭环。', `<button class="btn" data-route="business">${icon('database')} 管理业务信息</button><button class="btn btn-primary" data-action="start-template" data-template="inspect">${icon('play')} 运行多 Agent 巡检</button>`)}
    <section class="metrics-grid">
      <div class="card metric-card"><div class="metric-top"><span class="metric-icon">${icon('database')}</span><span class="metric-trend" title="PERSISTED">已持久化</span></div><span class="metric-value">${stats.records}</span><span class="metric-label">业务信息记录</span><div class="metric-foot">SQLite 持久化 · 版本化写入</div></div>
      <div class="card metric-card"><div class="metric-top"><span class="metric-icon green">${icon('shield')}</span><span class="metric-trend" title="DEFAULT DENY">默认拒绝</span></div><span class="metric-value">${stats.permissions}</span><span class="metric-label">权限策略规则</span><div class="metric-foot">部门、人员与 Agent 独立授权</div></div>
      <div class="card metric-card"><div class="metric-top"><span class="metric-icon purple">${icon('bot')}</span><span class="metric-trend" title="${stats.runs} RUNS">${stats.runs} 次执行</span></div><span class="metric-value">${stats.agents}</span><span class="metric-label">已注册 Agent</span><div class="metric-foot">DAG 编排 · 共享状态 · 证据归档</div></div>
      <div class="card metric-card"><div class="metric-top"><span class="metric-icon amber">${icon('audit')}</span><span class="metric-trend" title="${stats.allowed} ALLOW">${stats.allowed} 条授权</span></div><span class="metric-value">${stats.denied}</span><span class="metric-label">已拦截访问</span><div class="metric-foot">每一次拒绝都有明确原因</div></div>
    </section>
    <div class="dashboard-grid">
      <section class="card"><div class="card-head"><div><h2>快速验证实验室</h2><p>不是静态演示：每次点击都会执行真实 API 与权限求值</p></div><span class="badge success" title="LIVE BACKEND">实时后端</span></div><div class="card-body"><div class="scenario-grid">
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
  if (state.searchMode === 'semantic' && state.query && state.bootstrap.interfaces.some(item => item.code === `${state.resourceType}.search` && item.enabled)) {
    const filter = filtersFor('business'); const paging = listState('business'); const result = await api('/api/search', { method: 'POST', body: { resourceType: state.resourceType, query: state.query, departmentId: filter.department, status: filter.status, page: paging.page, pageSize: paging.pageSize } }); state.records = result.items; return result;
  }
  const filter = filtersFor('business'); const params = listParams('business', { resourceType: state.resourceType, query: state.query, departmentId: filter.department, status: filter.status }); const result = await api(`/api/records?${params}`);
  if (result.items) { state.records = result.items; return result; }
  const external = result.data; const items = Array.isArray(external) ? external : external?.items ?? [];
  const normalized = { ...result, items, total: external?.total ?? items.length }; state.records = items; return normalized;
}
function businessTypeSwitcher(availableTypes, currentTypeName) {
  const preferred = availableTypes.filter(item => ['customer', 'asset'].includes(item.code));
  const quickTypes = [...preferred, ...availableTypes.filter(item => item.code === state.resourceType && !preferred.some(preferredItem => preferredItem.code === item.code))];
  return `<section class="business-type-switcher" aria-label="业务类型切换"><div class="business-type-current"><span class="business-type-icon">${icon('layers')}</span><div><small>当前业务视图</small><strong>${esc(currentTypeName)}</strong><span>${availableTypes.length} 个可访问业务类型</span></div></div><div class="business-type-actions"><div class="business-quick-types" aria-label="常用业务类型">${quickTypes.map(item => `<button class="${state.resourceType === item.code ? 'active' : ''}" data-action="resource-type" data-type="${esc(item.code)}">${icon(item.code === 'customer' ? 'building' : 'box')}<span>${esc(item.name)}</span></button>`).join('')}</div><label class="business-type-select"><span>全部业务类型</span><select id="business-type-select" aria-label="切换业务类型">${availableTypes.map(item => `<option value="${esc(item.code)}" ${item.code === state.resourceType ? 'selected' : ''}>${esc(item.name)}${!state.bootstrap.interfaces.some(row => row.code === `${item.code}.read` && row.enabled) ? ' · 待接入' : ''}</option>`).join('')}</select></label></div></section>`;
}

async function renderBusiness(renderId) {
  const availableTypes = baseItems('business_type', true).filter(item => item.metadata.recordEnabled !== false);
  if (!availableTypes.length) { main.innerHTML = `${pageHead('BUSINESS WORKSPACE', '业务信息', '当前角色尚未获得任何业务类型的查询权限。')}<section class="card">${empty('暂无可访问的业务信息', '请联系管理员配置业务读取权限；系统不会发起未授权的数据请求。', 'shield')}</section>`; return; }
  if (!availableTypes.some(item => item.code === state.resourceType)) state.resourceType = availableTypes[0].code;
  const currentTypeName = baseLabel('business_type', state.resourceType, state.resourceType);
  const hasSemantic = state.bootstrap.interfaces.some(item => item.code === `${state.resourceType}.search` && item.enabled);
  const hasRead = state.bootstrap.interfaces.some(item => item.code === `${state.resourceType}.read` && item.enabled);
  const hasCreate = state.bootstrap.interfaces.some(item => item.code === `${state.resourceType}.create` && item.enabled);
  if (!hasRead) {
    main.innerHTML = `${pageHead('BUSINESS WORKSPACE', '业务信息', '该业务类型已建立基础信息，但查询能力尚未接入。', `<button class="btn" disabled>暂不可新增记录</button>`)}${businessTypeSwitcher(availableTypes, currentTypeName)}<section class="card"><div class="card-body"><div class="empty-state">${icon('plug')}<h3>${esc(currentTypeName)}尚未登记查询接口</h3><p>基础信息只负责业务分类。请登记 ${esc(state.resourceType)}.read 后再查询数据；新增记录还需要单独登记 ${esc(state.resourceType)}.create。</p><div class="page-actions" style="margin-top:18px"><button class="btn btn-primary" data-action="register-capability" data-capability="read">${icon('plus')} 登记查询接口</button><button class="btn" data-route="interfaces">${icon('arrow')} 前往接口接入</button></div></div></div></section>`;
    return;
  }
  state.query = filtersFor('business').query;
  let result;
  try { result = await loadRecords(); } catch (error) {
    const denied = error.status === 403;
    main.innerHTML = `${pageHead('BUSINESS WORKSPACE', '业务信息', denied ? '当前角色没有该业务类型的访问权限。' : '业务数据暂时不可用。')}<div class="tab-bar">${availableTypes.map(item => `<button class="${state.resourceType === item.code ? 'active' : ''}" data-action="resource-type" data-type="${esc(item.code)}">${esc(item.name)}</button>`).join('')}</div><section class="card">${empty(denied ? '无权访问当前业务类型' : '业务接口暂不可用', `${error.code ? `${error.code} · ` : ''}${error.message}`, 'warning')}<div class="form-actions" style="justify-content:center"><button class="btn" data-action="refresh-route">${icon('refresh')} 重试</button>${denied ? `<button class="btn" data-route="permissions">查看我的权限</button>` : ''}</div></section>`;
    return;
  }
  if (renderId !== state.renderId) return;
  const filter = filtersFor('business'); const source = result.items;
  const visibleRecords = source;
  state.records = visibleRecords;
  const isCustomer = state.resourceType === 'customer';
  const createAction = hasCreate && can('business.record.create')
    ? `<button class="btn btn-primary" data-action="new-record">${icon('plus')} 新增${currentTypeName}</button>`
    : can('interface.manage')
      ? `<button class="btn" data-action="register-capability" data-capability="create">${icon('plus')} 登记新增接口</button>`
      : `<button class="btn" disabled title="尚未登记 ${state.resourceType}.create">暂不可新增记录</button>`;
  const departmentOptions = state.bootstrap.departments.map(dept => [dept.id, dept.name]);
  main.innerHTML = `
    ${pageHead('BUSINESS WORKSPACE', '业务信息', '按关键词、部门、状态和语义组合筛选；所有结果仍受当前身份数据范围约束。', createAction)}
    ${businessTypeSwitcher(availableTypes, currentTypeName)}
    ${filterBar('business', [{ type: 'search', name: 'query', label: '搜索业务信息', placeholder: '搜索标题、内容或负责人' }, { name: 'department', label: '全部部门', options: departmentOptions }, { name: 'status', label: '全部状态', options: baseOptions('record_status', true).filter(([code]) => code !== 'deleted') }], visibleRecords.length, result.total ?? source.length)}
    <div class="toolbar"><div class="toolbar-left"><div class="segmented"><button class="${state.searchMode === 'keyword' ? 'active' : ''}" data-action="search-mode" data-mode="keyword">关键词</button>${hasSemantic ? `<button class="${state.searchMode === 'semantic' ? 'active' : ''}" data-action="search-mode" data-mode="semantic">语义检索</button>` : ''}</div></div><div class="toolbar-right"><span class="badge info">${result.total ?? visibleRecords.length} 条当前可见</span><span class="badge neutral">${esc(state.user.displayName)}</span></div></div>
    ${state.searchMode === 'semantic' && state.query ? `<div class="inline-notice" style="margin-bottom:14px">${icon('info')} 语义检索先按人员与 Agent 数据范围筛选候选记录，再计算向量相似度，不会从向量库带回越权数据。</div>` : ''}
    <section class="card">${visibleRecords.length ? `<div class="table-wrap"><table><thead><tr><th>信息记录</th><th>所属部门</th><th>状态</th><th>负责人</th><th>版本</th><th>更新时间</th><th>操作</th></tr></thead><tbody>${visibleRecords.map(record => `<tr><td><div class="cell-title"><span class="cell-title-icon">${icon(isCustomer ? 'building' : 'box')}</span><span><strong>${esc(record.title)}</strong><small>${esc(record.id)}${record.score !== undefined ? ` · 相似度 ${record.score}` : ''}</small></span></div></td><td>${esc(deptName(record.departmentId))}</td><td>${badge(record.status, baseLabel('record_status', record.status, record.status))}</td><td>${esc(record.owner)}</td><td><span class="mono">v${record.version}</span></td><td><span class="mono">${date(record.updatedAt)}</span></td><td><div class="cell-actions"><button class="icon-btn" data-action="view-record" data-id="${esc(record.id)}" aria-label="查看 ${esc(record.title)}">${icon('eye')}</button>${can('business.record.update') ? `<button class="icon-btn" data-action="edit-record" data-id="${esc(record.id)}" aria-label="编辑 ${esc(record.title)}">${icon('edit')}</button>` : ''}${can('business.record.delete') ? `<button class="icon-btn danger" data-action="delete-record" data-id="${esc(record.id)}" aria-label="删除 ${esc(record.title)}">${icon('trash')}</button>` : ''}</div></td></tr>`).join('')}</tbody></table></div>` : empty('没有符合筛选条件的记录', '请调整关键词、部门或状态，也可以点击“重置”清除全部筛选。')}${listPager('business', { ...result, items: visibleRecords })}</section>`;
}function recordForm(record = null) {
  const item = record ?? { resourceType: state.resourceType, departmentId: state.user.departmentId, status: 'active', owner: state.user.displayName, version: 1 };
  return `<form id="record-form" class="form-stack" data-id="${esc(record?.id ?? '')}"><input type="hidden" name="resourceType" value="${esc(item.resourceType)}"><div class="form-grid"><label class="span-2">信息标题<input name="title" value="${esc(item.title ?? '')}" maxlength="200" required placeholder="例如：澄川智能制造"></label><label class="span-2">业务内容<textarea name="content" maxlength="5000" required placeholder="录入真实业务说明、接入需求或备注">${esc(item.content ?? '')}</textarea></label><label>所属部门<select name="departmentId">${state.bootstrap.departments.map(dept => `<option value="${esc(dept.id)}" ${dept.id === item.departmentId ? 'selected' : ''}>${esc(dept.name)}</option>`).join('')}</select></label><label>负责人<input name="owner" value="${esc(item.owner ?? '')}" maxlength="100" required></label><label>状态<select name="status">${baseOptions('record_status', true).filter(([code]) => code !== 'deleted').map(([code,name]) => `<option value="${esc(code)}" ${item.status === code ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select></label><label>当前版本<input value="v${item.version}" disabled><span class="field-hint">修改时使用乐观版本检查</span></label></div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button type="submit" class="btn btn-primary">${icon('check')} ${record ? '保存修改' : '创建记录'}</button></div></form>`;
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
async function renderIam(renderId) {
  const manager = can('iam.role.manage');
  const [roles, users, definitions, changes] = await Promise.all([api('/api/iam/roles'), api('/api/iam/users'), manager ? api('/api/iam/permissions') : Promise.resolve({ items: [] }), manager ? api('/api/iam/changes') : Promise.resolve({ items: [] })]);
  if (renderId !== state.renderId) return;
  state.iam = { roles: roles.items, allRoles: roles.items, users: users.items, permissions: definitions.items, changes: changes.items };
  state.iamTab ??= manager ? 'roles' : 'users'; if (!manager && state.iamTab !== 'users') state.iamTab = 'users';
  const tabs = `<div class="tab-bar">${manager ? `<button class="${state.iamTab === 'roles' ? 'active' : ''}" data-action="iam-tab" data-tab="roles">角色管理</button>` : ''}<button class="${state.iamTab === 'users' ? 'active' : ''}" data-action="iam-tab" data-tab="users">${manager ? '用户授权' : '本部门成员'}</button>${manager ? `<button class="${state.iamTab === 'changes' ? 'active' : ''}" data-action="iam-tab" data-tab="changes">变更审计</button>` : ''}</div>`;
  const rolePage = clientListPage('iamRoles', state.iam.roles); const userPage = clientListPage('iamUsers', state.iam.users); const changePage = clientListPage('iamChanges', state.iam.changes);
  let content;
  if (state.iamTab === 'roles' && manager) {
    content = `<div class="toolbar"><div class="toolbar-left"><span class="badge info">${rolePage.total} 个角色</span></div><button class="btn btn-primary" data-action="new-iam-role">${icon('plus')} 新建角色</button></div><section class="iam-role-grid">${rolePage.items.map(role => `<article class="card knowledge-card"><div class="knowledge-card-head"><span class="agent-avatar">${icon('shield')}</span><div><strong>${esc(role.name)}</strong><small>${esc(role.code)} · L${role.level} · v${role.permissionVersion}</small></div>${badge(role.status === 'active' ? 'success' : 'unknown', role.status === 'active' ? '启用' : role.status)}</div><p>${esc(role.description || '暂无描述')}</p><div class="knowledge-model"><span>${role.permissions.length} 个权限项</span><small>${role.builtIn ? '系统内置' : '自定义'}</small></div><div class="model-provider-actions"><button class="btn btn-sm" data-action="edit-iam-role" data-id="${esc(role.id)}">${icon('edit')} 编辑</button>${!role.builtIn ? `<button class="btn btn-sm btn-danger" data-action="delete-iam-role" data-id="${esc(role.id)}">${icon('trash')} 弃用</button>` : ''}</div></article>`).join('')}</section>${listPager('iamRoles', { ...rolePage, items: rolePage.items })}`;
  } else if (state.iamTab === 'users') {
    content = `<div class="inline-notice" style="margin-bottom:14px">${icon('shield')} ${manager ? '管理员可分配角色并调整授权范围；系统管理角色和最后一名管理员受保护。' : '只能调整本部门普通成员，且只能使用管理员允许委派的角色与权限。'}</div><section class="card"><div class="table-wrap"><table><thead><tr><th>成员</th><th>所属部门</th><th>状态</th><th>操作</th></tr></thead><tbody>${userPage.items.map(member => `<tr><td><div class="cell-title"><span class="cell-title-icon">${icon('user')}</span><span><strong>${esc(member.displayName)}</strong><small>${esc(member.username)} · ${esc(member.id)}</small></span></div></td><td>${esc(deptName(member.departmentId))}</td><td>${badge(member.active ? 'active' : 'disabled', member.active ? '启用' : '停用')}</td><td><button class="btn btn-sm" data-action="iam-user-roles" data-id="${esc(member.id)}">${icon('shield')} 角色与授权</button></td></tr>`).join('')}</tbody></table></div>${listPager('iamUsers', { ...userPage, items: userPage.items })}</section>`;
  } else {
    content = `<section class="card"><div class="table-wrap"><table><thead><tr><th>时间</th><th>操作者</th><th>目标</th><th>变更内容</th></tr></thead><tbody>${changePage.items.map(row => `<tr><td class="mono">${date(row.created_at)}</td><td>${esc(userName(row.actor_id))}</td><td class="mono">${esc(row.target_type)} · ${esc(row.target_id)}</td><td>${jsonDetails({ before: JSON.parse(row.before_json), after: JSON.parse(row.after_json) }, '查看变更前后')}</td></tr>`).join('')}</tbody></table></div>${listPager('iamChanges', { ...changePage, items: changePage.items })}</section>`;
  }
  main.innerHTML = `${pageHead('IDENTITY & ACCESS', '角色与成员', '多角色、多层级权限体系；角色决定功能，部门与项目决定数据范围。')}${tabs}${content}`;
}
const permissionDomainMeta = {
  workspace: '工作空间', business: '业务信息', knowledge: '知识库', chat: 'AI 会话', agent: 'Agent 协作', tool: '工具池',
  model: '模型配置', legacy: '接口接入', infrastructure: '中间件', system: '基础信息', iam: '角色与权限', audit: '审计中心',
};
function renderPermissionEditor(role) {
  const groups = new Map(); for (const permission of state.iam.permissions) { if (!groups.has(permission.domain)) groups.set(permission.domain, []); groups.get(permission.domain).push(permission); }
  return `<div class="permission-editor-toolbar"><div class="filter-search">${icon('search')}<input id="permission-filter" type="search" placeholder="搜索权限名称或编码" aria-label="搜索权限"></div><label class="permission-selected-only"><input id="permission-selected-only" type="checkbox"> 仅看已选</label><span id="permission-selected-summary"></span></div><div class="permission-group-list">${[...groups.entries()].map(([domain, permissions], index) => `<details class="permission-group" name="permission-editor-groups" data-domain="${esc(domain)}" ${index === 0 ? 'open' : ''}><summary><span>${esc(permissionDomainMeta[domain] ?? domain)}</span><span class="permission-group-count" data-permission-count="${esc(domain)}"></span><span class="permission-group-actions"><button type="button" data-action="permission-select-group" data-domain="${esc(domain)}">全选</button><button type="button" data-action="permission-clear-group" data-domain="${esc(domain)}">清空</button></span></summary><div class="permission-group-body">${permissions.map(permission => `<label class="permission-check-item" data-permission-item><input type="checkbox" name="rolePermissions" value="${esc(permission.code)}" ${role?.permissions.some(item => item.code === permission.code && item.effect === 'allow') ? 'checked' : ''}><span>${esc(permission.name)}<small class="mono">${esc(permission.code)}</small></span></label>`).join('')}</div></details>`).join('')}</div>`;
}
function updatePermissionGroupCounts() {
  let selected = 0; const all = $$('input[name="rolePermissions"]'); for (const input of all) if (input.checked) selected++;
  $('#permission-selected-summary').textContent = `已选 ${selected} / ${all.length} 项`;
  for (const [domain] of Object.entries(permissionDomainMeta)) {
    const inputs = all.filter(input => input.closest('[data-domain]')?.dataset.domain === domain);
    const target = $(`[data-permission-count="${domain}"]`); if (target) target.textContent = `${inputs.filter(input => input.checked).length} / ${inputs.length}`;
  }
}
function filterPermissionGroups() {
  const query = ($('#permission-filter')?.value ?? '').trim().toLowerCase(); const selectedOnly = $('#permission-selected-only')?.checked;
  for (const item of $$('[data-permission-item]')) {
    const visible = (!query || item.textContent.toLowerCase().includes(query)) && (!selectedOnly || item.querySelector('input').checked); item.hidden = !visible;
  }
  for (const group of $$('.permission-group')) {
    const visibleItems = [...group.querySelectorAll('[data-permission-item]')].filter(item => !item.hidden); group.hidden = !visibleItems.length;
    if ((query || selectedOnly) && visibleItems.length) group.open = true;
  }
}
function openIamRoleModal(role = null) {
  const editing = Boolean(role);
  openModal(editing ? `编辑角色 · ${role.name}` : '新建角色', `<form id="iam-role-form" data-id="${esc(role?.id ?? '')}" data-version="${role?.permissionVersion ?? 1}" class="form-stack"><div class="form-grid"><label>角色名称<input name="name" value="${esc(role?.name ?? '')}" required placeholder="知识库管理员"></label><label>角色编码<input name="code" value="${esc(role?.code ?? '')}" ${editing ? 'readonly' : ''} required pattern="[a-z][a-z0-9_:-]{2,}" placeholder="knowledge_manager"></label><label>角色层级<input name="level" type="number" min="1" max="99" value="${role?.level ?? 30}" required></label><label>父角色<select name="parentRoleId"><option value="">无继承</option>${state.iam.allRoles.filter(item => item.id !== role?.id && item.status === 'active').map(item => `<option value="${item.id}" ${item.id === role?.parentRoleId ? 'selected' : ''}>${esc(item.name)}</option>`).join('')}</select></label><label>状态<select name="status"><option value="active" ${role?.status !== 'draft' ? 'selected' : ''}>启用</option><option value="draft" ${role?.status === 'draft' ? 'selected' : ''}>草稿</option></select></label><label class="span-2">描述<textarea name="description">${esc(role?.description ?? '')}</textarea></label></div><fieldset class="permission-check-fieldset"><legend>功能权限</legend>${renderPermissionEditor(role)}</fieldset><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn btn-primary" type="submit">${icon('check')} 保存角色</button></div></form>`, 'ROLE EDITOR', true);
  updatePermissionGroupCounts();
}
async function openIamUserRoles(userId) {
  const data = await api(`/api/iam/users/${userId}/roles`); const user = state.iam.users.find(item => item.id === userId);
  openModal(`${user.displayName} · 角色与授权`, `<div class="inline-notice">${icon('info')} ${can('iam.user.assign_role', { departmentId: user.departmentId }) ? '可分配或撤销当前主体允许委派的权限；变更会立即使旧会话失效。' : '当前仅可查看。'}</div><div class="iam-user-role-list">${data.items.map(item => `<div class="iam-user-role"><div><strong>${esc(item.role.name)}</strong><small>${esc(item.role.code)} · v${item.rolePermissionVersion}</small></div><span>${esc(item.scopeType)} · ${esc(item.scopeId)}${item.expiresAt ? ` · ${date(item.expiresAt)} 到期` : ''}</span>${can('iam.user.assign_role', { departmentId: user.departmentId }) ? `<button class="icon-btn danger" data-action="revoke-iam-role" data-user="${esc(userId)}" data-id="${esc(item.id)}" aria-label="撤销角色">${icon('trash')}</button>` : ''}</div>`).join('') || empty('尚未分配角色', '请使用下方表单分配角色。', 'shield')}</div>${can('iam.user.assign_role', { departmentId: user.departmentId }) ? `<form id="iam-assignment-form" data-id="${esc(userId)}" class="form-stack iam-assignment-form"><div class="form-grid"><label>分配角色<select name="roleId">${state.iam.allRoles.filter(role => role.status === 'active').map(role => `<option value="${role.id}">${esc(role.name)} · L${role.level}</option>`).join('')}</select></label>${state.user.role === 'admin' ? `<label>范围类型<select name="scopeType"><option value="department">部门</option><option value="own">本人</option><option value="project">项目</option><option value="tenant">全租户</option></select></label><label>范围 ID<input name="scopeId" value="${esc(user.departmentId)}" required></label>` : `<input type="hidden" name="scopeType" value="department"><input type="hidden" name="scopeId" value="${esc(user.departmentId)}">`}<label>到期时间（可选）<input name="expiresAt" type="datetime-local"></label></div><div class="form-actions"><button class="btn" data-action="close-modal" type="button">完成</button><button class="btn btn-primary" type="submit">${icon('plus')} 分配角色</button></div></form>` : ''}`, 'USER ROLE ASSIGNMENT', true);
}
async function renderPermissions(renderId) {
  if (!can('iam.user.assign_role')) {
    const data = await api('/api/permissions/effective'); if (renderId !== state.renderId) return;
  main.innerHTML = `${pageHead('MY EFFECTIVE PERMISSIONS', '我的有效权限', '当前身份只读视图；权限策略由租户管理员配置。')}<div class="principle-grid"><div class="card principle">${icon('user')}<div><strong>${esc(state.user.displayName)}</strong><span>${esc(deptName(state.user.departmentId))}</span></div></div><div class="card principle">${icon('shield')}<div><strong>默认拒绝</strong><span>没有明确 allow 即不可访问</span></div></div><div class="card principle">${icon('building')}<div><strong>行级数据隔离</strong><span>接口允许不等于所有记录可见</span></div></div></div><section class="card"><div class="card-head"><h2>接口级有效权限</h2><span class="badge info">${data.items.filter(item => item.effect === 'allow').length} 项允许</span></div><div class="table-wrap"><table><thead><tr><th>接口</th><th>名称</th><th>决策</th><th>数据范围</th><th>求值原因</th></tr></thead><tbody>${data.items.map(item => `<tr><td class="mono">${esc(item.interfaceCode)}</td><td>${esc(item.interfaceName)}</td><td>${badge(item.effect, baseLabel('permission_effect', item.effect, item.effect))}</td><td>${esc(scopeLabel(item.recordScope))}</td><td class="mono muted">${esc(item.reason)}${item.detail ? ` / ${esc(item.detail)}` : ''}</td></tr>`).join('')}</tbody></table></div></section>`;
    return;
  }
  const data = await api('/api/permissions'); if (renderId !== state.renderId) return; state.permissions = data.items;
  const subjectFiltered = state.permissionSubjectType === 'all' ? state.permissions : state.permissions.filter(item => item.subjectType === state.permissionSubjectType);
  const policyFilter = filtersFor('permissions');
  const filtered = subjectFiltered.filter(rule => queryMatch(policyFilter.query, rule.interfaceCode, rule.subjectId, subjectName(rule.subjectType, rule.subjectId)) && (policyFilter.interfaceCode === 'all' || rule.interfaceCode === policyFilter.interfaceCode) && (policyFilter.effect === 'all' || rule.effect === policyFilter.effect) && (policyFilter.scope === 'all' || rule.recordScope === policyFilter.scope));
  const groups = groupPermissionRules(filtered);
  const pageSize = 4; const pageCount = Math.max(1, Math.ceil(groups.length / pageSize));
  state.permissionPage = Math.min(Math.max(1, state.permissionPage ?? 1), pageCount);
  const pageItems = groups.slice((state.permissionPage - 1) * pageSize, state.permissionPage * pageSize);
  main.innerHTML = `
    ${pageHead('POLICY ADMINISTRATION', '权限策略', '按授权主体聚合接口权限；独立规则在管理弹窗中精细维护。', `<button class="btn" data-action="open-evaluator">${icon('key')} 打开权限求值器</button>${can('iam.permission.assign') ? `<button class="btn btn-primary" data-action="new-permission">${icon('plus')} 新增授权规则</button>` : ''}`)}
    <div class="principle-grid"><div class="card principle">${icon('shield')}<div><strong>默认拒绝 · 显式拒绝优先</strong><span>任何匹配的 deny 都覆盖 allow</span></div></div><div class="card principle">${icon('key')}<div><strong>人员与 Agent 双重允许</strong><span>effective = user ∩ agent ∩ row scope</span></div></div><div class="card principle">${icon('layers')}<div><strong>主体聚合 · 规则独立</strong><span>展示按主体归并，鉴权仍按接口逐条求值</span></div></div></div>
    ${filterBar('permissions', [{ type: 'search', name: 'query', label: '搜索权限规则', placeholder: '搜索接口、主体名称或 ID' }, { name: 'interfaceCode', label: '全部接口', options: state.bootstrap.interfaces.map(item => [item.code, item.code]) }, { name: 'effect', label: '全部决策', options: baseOptions('permission_effect') }, { name: 'scope', label: '全部数据范围', options: baseOptions('permission_scope') }], groups.length, state.permissions.length)}
    <section class="card"><div class="card-head"><div><h2>主体权限卡</h2><p>${groups.length} 个主体 · ${filtered.length} 条独立规则 · 每页 ${pageSize} 个主体</p></div><div class="segmented">${[['all','全部'],['department','部门'],['user','人员'],['agent','Agent']].map(([value,label]) => `<button class="${state.permissionSubjectType === value ? 'active' : ''}" data-action="permission-filter" data-type="${value}">${label}</button>`).join('')}</div></div><div class="card-body subject-policy-grid">${pageItems.length ? pageItems.map(permissionGroupCard).join('') : empty('没有匹配的授权主体', '切换主体类型或调整筛选条件。', 'shield')}</div><div class="pagination"><span>第 ${state.permissionPage} / ${pageCount} 页 · 按主体分页</span><div><button class="btn btn-sm" data-action="permission-page" data-page="${state.permissionPage - 1}" ${state.permissionPage <= 1 ? 'disabled' : ''}>上一页</button><button class="btn btn-sm" data-action="permission-page" data-page="${state.permissionPage + 1}" ${state.permissionPage >= pageCount ? 'disabled' : ''}>下一页</button></div></div></section>`;
}
function groupPermissionRules(rules) {
  const groups = new Map();
  for (const rule of rules) {
    const key = `${rule.subjectType}:${rule.subjectId}`;
    if (!groups.has(key)) groups.set(key, { key, subjectType: rule.subjectType, subjectId: rule.subjectId, rules: [] });
    groups.get(key).rules.push(rule);
  }
  return [...groups.values()];
}
function interfaceActionLabel(code) {
  const action = code.split('.').at(-1);
  return baseLabel('interface_action', action, action);
}
function permissionGroupCard(group) {
  const allowCount = group.rules.filter(rule => rule.effect === 'allow').length;
  const denyCount = group.rules.length - allowCount;
  const scopes = [...new Set(group.rules.map(rule => rule.recordScope))];
  const typeLabel = baseLabel('subject_type', group.subjectType, group.subjectType);
  return `<article class="subject-policy-card" data-subject-type="${esc(group.subjectType)}" data-subject-id="${esc(group.subjectId)}"><div class="subject-policy-head"><div class="subject-identity"><span class="subject-avatar">${icon(group.subjectType === 'department' ? 'building' : group.subjectType === 'user' ? 'user' : 'bot')}</span><span><strong>${esc(subjectName(group.subjectType, group.subjectId))}</strong><small>${typeLabel} · ${esc(group.subjectId)}</small></span></div><div class="subject-policy-summary"><span class="badge allow">${allowCount} 项允许</span>${denyCount ? `<span class="badge deny">${denyCount} 项拒绝</span>` : ''}<button class="btn btn-sm" data-action="permission-group" data-type="${esc(group.subjectType)}" data-id="${esc(group.subjectId)}">${icon('edit')} 管理权限</button></div></div><div class="subject-policy-scopes"><span>数据范围</span>${scopes.map(scope => `<span class="badge neutral">${esc(scopeLabel(scope))}</span>`).join('')}<span class="subject-rule-count">${group.rules.length} 个接口</span></div><div class="interface-permission-grid">${group.rules.map(rule => `<div class="interface-permission ${rule.effect}"><div><strong>${esc(interfaceActionLabel(rule.interfaceCode))}</strong><small class="mono">${esc(rule.interfaceCode)}</small></div><span class="permission-effect">${rule.effect === 'allow' ? icon('check') : icon('x')}${rule.effect === 'allow' ? '允许' : '拒绝'}</span></div>`).join('')}</div></article>`;
}
function openPermissionGroup(subjectType, subjectId) {
  const rules = state.permissions.filter(rule => rule.subjectType === subjectType && rule.subjectId === subjectId);
  const title = subjectName(subjectType, subjectId);
  openModal(`${title} · 权限管理`, `<div class="inline-notice">${icon('info')} 此处展示该主体的独立接口规则。卡片聚合只改变显示方式，不改变权限求值逻辑。</div><div class="permission-rule-list">${rules.map(rule => `<div class="permission-rule-item"><div><strong>${esc(rule.interfaceCode)}</strong><small>${esc(interfaceActionLabel(rule.interfaceCode))} · ${esc(scopeLabel(rule.recordScope))}</small></div><div>${badge(rule.effect, baseLabel('permission_effect', rule.effect, rule.effect))}<button class="icon-btn danger" data-action="delete-permission" data-id="${esc(rule.id)}" aria-label="删除 ${esc(rule.interfaceCode)} 授权">${icon('trash')}</button></div></div>`).join('')}</div><div class="form-actions"><button class="btn" data-action="new-permission" data-type="${esc(subjectType)}" data-id="${esc(subjectId)}">${icon('plus')} 新增授权规则</button><button class="btn btn-primary" data-action="close-modal">完成</button></div>`, 'SUBJECT PERMISSIONS');
}function openPermissionEvaluator() {
  openModal('权限求值器', `<p class="modal-intro">选择人员、Agent、接口和记录。求值过程只计算决策，不执行业务副作用。</p><form id="evaluator-form" class="form-stack"><div class="form-grid"><label>人员<select name="userId">${state.bootstrap.users.map(user => `<option value="${user.id}" ${user.id === 'user-sales' ? 'selected' : ''}>${esc(user.displayName)}</option>`).join('')}</select></label><label>Agent（可选）<select name="agentId"><option value="">不指定 Agent</option>${state.bootstrap.agents.map(agent => `<option value="${agent.id}" ${agent.id === 'agent-writer' ? 'selected' : ''}>${esc(agent.name)}</option>`).join('')}</select></label><label>接口<select name="interfaceCode">${state.bootstrap.interfaces.map(item => `<option value="${item.code}" ${item.code === 'customer.delete' ? 'selected' : ''}>${esc(item.code)} · ${esc(item.name)}</option>`).join('')}</select></label><label>记录 ID（可选）<input name="recordId" value="CUS-001" placeholder="例如 CUS-001"></label></div><button class="btn btn-primary btn-full" type="submit">${icon('play')} 实时求值</button></form><div id="evaluator-result" class="evaluator-result">${decisionPanel(state.permissionResult)}</div>`, 'AUTHORIZATION EVALUATOR', true);
}function permissionSubjectOptions(type, selectedId = '') {
  const items = type === 'user' ? state.bootstrap.users : type === 'agent' ? state.bootstrap.agents : state.bootstrap.departments;
  return items.map(item => `<option value="${esc(item.id)}" ${item.id === selectedId ? 'selected' : ''}>${esc(type === 'department' ? item.name : type === 'user' ? item.displayName : item.name)} · ${esc(item.id)}</option>`).join('');
}
function openPermissionModal(subjectType = 'department', subjectId = '') {
  const type = ['department', 'user', 'agent'].includes(subjectType) ? subjectType : 'department';
  openModal('新增授权规则', `<form id="permission-form" class="form-stack"><div class="inline-notice">${icon('info')} Agent 权限必须独立配置。给部门授权不会自动授权该部门的 Agent。同一接口与主体重复保存时会更新原规则。</div><label>接口<select name="interfaceCode">${state.bootstrap.interfaces.map(item => `<option value="${item.code}">${esc(item.code)} · ${esc(item.name)}</option>`).join('')}</select></label><div class="form-grid"><label>主体类型<select name="subjectType" id="permission-subject-type">${baseOptions('subject_type', true).map(([code,name]) => `<option value="${esc(code)}" ${code === type ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select></label><label>授权主体<select name="subjectId" id="permission-subject-id">${permissionSubjectOptions(type, subjectId)}</select></label><label>决策<select name="effect">${baseOptions('permission_effect', true).map(([code,name]) => `<option value="${esc(code)}">${esc(name)} · ${esc(code)}</option>`).join('')}</select></label><label>数据范围<select name="recordScope">${baseOptions('permission_scope', true).map(([code,name]) => `<option value="${esc(code)}" ${code === 'department' ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select></label></div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn btn-primary" type="submit">${icon('check')} 保存并立即生效</button></div></form>`, 'POLICY RULE');
}
async function renderBaseData(renderId) {
  const catalog = await refreshBaseData(); const requestedCategory = state.baseCategories.find(item => item.code === state.baseCategory); const firstWithItems = state.baseCategories.find(item => (catalog.categoryCounts?.[item.code] ?? 0) > 0); const category = requestedCategory && (catalog.categoryCounts?.[requestedCategory.code] ?? 0) > 0 ? requestedCategory : firstWithItems ?? requestedCategory ?? state.baseCategories[0];
  state.baseCategory = category.code; const filter = filtersFor('baseData'); const params = listParams('baseData', { ...filter, category: state.baseCategory }); const data = await api(`/api/base-data?${params}`); if (renderId !== state.renderId) return;
  const items = data.items; const admin = can('base_data.manage'); const scopeKind = data.scope ?? state.bootstrap.baseDataScope;
  const scopeText = scopeKind === 'system' ? '维护全局业务与技术字典，所有修改经权限校验后统一生效。' : scopeKind === 'department' ? '仅显示本部门业务与授权相关字典，技术配置和其他部门内容不可见。' : scopeKind === 'audit' ? '仅显示审计分析所需的状态、角色和业务字典，全部只读。' : '仅显示当前身份可使用的业务字典，业务类型按有效查询权限过滤。';
  main.innerHTML = `${pageHead('BASE INFORMATION', '基础信息', scopeText, admin ? (category.allowCustom ? `<button class="btn btn-primary" data-action="new-base-data">${icon('plus')} 新增${esc(category.name)}</button>` : `<button class="btn" disabled title="系统内置编码不可新增，只能编辑现有标签">${icon('shield')} 内置编码不可新增</button>`) : '')}<div class="base-category-bar"><label>信息分类<select id="base-category-select" data-action="base-category">${state.baseCategories.map(item => `<option value="${esc(item.code)}" ${item.code === state.baseCategory ? 'selected' : ''}>${esc(item.name)} · ${data.categoryCounts?.[item.code] ?? 0}</option>`).join('')}</select></label><div class="inline-notice">${icon(admin && category.allowCustom ? 'edit' : 'shield')} ${esc(category.description)}${admin ? (category.allowCustom ? '。可新增自定义编码，已被使用项不可删除。' : '。内置编码不可新增或删除，可维护标签与启停。') : '。当前身份仅可查看，不能新增、修改或删除。'}</div></div>${filterBar('baseData', [{ type: 'search', name: 'query', label: '搜索基础信息', placeholder: '搜索编码、名称或说明' }, { name: 'status', label: '全部状态', options: baseOptions('enabled_status') }], items.length, data.total ?? items.length)}<section class="card"><div class="card-head"><div><h2>${esc(category.name)}</h2><p>本页 ${items.length} 项 · 共 ${data.total ?? items.length} 项 · ${admin ? '全局字典管理' : '按当前身份范围只读展示'}</p></div><span class="badge ${category.allowCustom ? 'info' : 'neutral'}">${admin ? (category.allowCustom ? '可扩展' : '系统内置') : '只读'}</span></div>${items.length ? `<div class="table-wrap"><table><thead><tr><th>名称 / 编码</th><th>说明</th><th>排序</th><th>来源</th><th>状态</th><th>操作</th></tr></thead><tbody>${items.map(item => `<tr><td><div class="cell-title"><span class="cell-title-icon">${icon('database')}</span><span><strong>${esc(item.name)}</strong><small>${esc(item.code)}</small></span></div></td><td><span class="muted">${esc(item.description || '—')}</span>${item.category === 'business_type' ? `<div class="mono muted">业务页签：${item.metadata.recordEnabled === false ? '关闭' : '开启'}</div>` : ''}</td><td class="mono">${item.sortOrder}</td><td>${badge(item.builtIn ? 'neutral' : 'info', item.builtIn ? '系统默认' : '管理员新增')}</td><td>${badge(item.active ? 'active' : 'disabled', baseLabel('enabled_status', item.active ? 'active' : 'disabled'))}</td><td><div class="cell-actions">${admin ? `<button class="btn btn-sm" data-action="edit-base-data" data-id="${esc(item.id)}" aria-label="编辑 ${esc(item.name)}">${icon('edit')} 编辑</button>${!item.builtIn ? `<button class="btn btn-sm btn-danger" data-action="delete-base-data" data-id="${esc(item.id)}" aria-label="删除 ${esc(item.name)}">${icon('trash')} 删除</button>` : `<button class="btn btn-sm" disabled title="系统默认基础信息不可删除，可停用">${icon('shield')} 不可删除</button>`}` : '<span class="muted">只读</span>'}</div></td></tr>`).join('')}</tbody></table></div>` : empty('当前分类没有可见数据', admin ? '调整筛选条件，或新增基础信息。' : '当前身份没有此分类的可见内容，请联系部门负责人或系统管理员。')}${listPager('baseData', { ...data, items })}</section>`;
}
function openBaseDataModal(item = null) {
  const isEdit = Boolean(item); const category = item?.category ?? state.baseCategory;
  const categories = state.baseCategories.filter(entry => entry.allowCustom);
  openModal(isEdit ? `编辑 ${item.name}` : '新增基础信息', `<form id="base-data-form" data-id="${esc(item?.id ?? '')}" class="form-stack"><div class="form-grid"><label>信息分类<select name="category" ${isEdit ? 'disabled' : ''}>${(isEdit ? [{ code: category, name: baseDataCategoryName(category) }] : categories).map(entry => `<option value="${esc(entry.code)}" ${entry.code === category ? 'selected' : ''}>${esc(entry.name)}</option>`).join('')}</select></label><label>编码<input name="code" value="${esc(item?.code ?? '')}" ${isEdit ? 'disabled' : ''} required pattern="[a-zA-Z][a-zA-Z0-9_\\-]{1,59}" placeholder="例如 supplier 或 R4"><span class="field-hint">保存后作为接口和业务数据引用的稳定编码</span></label><label>显示名称<input name="name" value="${esc(item?.name ?? '')}" required placeholder="例如 供应商信息"></label><label>排序<input name="sortOrder" type="number" min="0" max="9999" value="${item?.sortOrder ?? 100}" required></label><label class="span-2">说明<textarea name="description" placeholder="说明该基础信息的业务含义和使用范围">${esc(item?.description ?? '')}</textarea></label>${isEdit ? `<label>状态<select name="active">${baseOptions('enabled_status').map(([code,name]) => `<option value="${code === 'active' ? 'true' : 'false'}" ${Boolean(item.active) === (code === 'active') ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select></label>` : ''}${category === 'business_type' ? `<label class="checkbox-label"><input type="checkbox" name="recordEnabled" ${item?.metadata?.recordEnabled === false ? '' : 'checked'}> 在业务信息页签中显示</label>` : ''}</div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button type="submit" class="btn btn-primary">${icon('check')} 保存基础信息</button></div></form>`, 'BASE DATA EDITOR');
}
function baseDataCategoryName(code) { return state.baseCategories.find(item => item.code === code)?.name ?? code; }
async function renderInterfaces(renderId) {
  state.selectedService ??= 'service-core'; state.selectedModule ??= 'all'; const filter = filtersFor('interfaces');
  const params = listParams('interfaces', { ...filter, serviceId: state.selectedService, moduleId: state.selectedModule });
  const [data, serviceData] = await Promise.all([api(`/api/interfaces?${params}`), api('/api/services')]); if (renderId !== state.renderId) return;
  state.interfaces = data.items; state.services = serviceData.items;
  const selectedService = state.services.find(item => item.id === state.selectedService); if (!selectedService && state.selectedService !== 'all') { state.selectedService = 'all'; state.selectedModule = 'all'; await renderRoute(); return; }
  const visibleInterfaces = data.items; const totalInterfaces = state.services.reduce((sum, service) => sum + Number(service.interfaceCount ?? 0), 0);
  const interfaceFilterBar = filterBar('interfaces', [{ type: 'search', name: 'query', label: '搜索接口', placeholder: '搜索能力编码、名称或路径' }, { name: 'resourceType', label: '全部业务类型', options: baseOptions('business_type') }, { name: 'action', label: '全部动作', options: baseOptions('interface_action') }, { name: 'connector', label: '全部连接器', options: baseOptions('connector_type') }, { name: 'risk', label: '全部风险', options: baseOptions('risk_level') }, { name: 'status', label: '全部状态', options: baseOptions('enabled_status') }], visibleInterfaces.length, data.total ?? visibleInterfaces.length);
  const admin = can('interface.manage'); const branchName = state.selectedService === 'all' ? '全部服务' : selectedService?.name ?? state.selectedService;
  main.innerHTML = `${pageHead('LEGACY CONNECTORS', '接口接入', '按“服务 → 模块 → 接口”组织多服务接口，筛选与详情在当前分支内完成。', admin ? `<button class="btn" data-action="manage-services">${icon('layers')} 服务与模块</button><button class="btn" data-action="import-interfaces">${icon('download')} 导入接口</button><button class="btn btn-primary" data-action="new-interface">${icon('plus')} 登记新接口</button>` : '')}<div class="inline-notice" style="margin-bottom:17px">${icon('shield')} Agent 只能调用已登记能力。服务与模块用于分类和路由治理，不改变原有权限校验。</div><div class="interface-workspace"><aside class="service-tree card"><div class="card-head"><div><h2>服务目录</h2><p>${state.services.length} 个服务 · ${totalInterfaces} 个接口</p></div>${admin ? `<button class="icon-btn" data-action="manage-services" aria-label="新增服务或模块">${icon('plus')}</button>` : ''}</div><div class="service-tree-body"><button class="service-tree-root ${state.selectedService === 'all' ? 'active' : ''}" data-action="select-service" data-id="all">${icon('layers')}<span>全部服务</span><small>${totalInterfaces}</small></button>${state.services.map(service => `<div class="service-tree-group"><button class="service-tree-root ${state.selectedService === service.id ? 'active' : ''}" data-action="select-service" data-id="${esc(service.id)}">${icon('server')}<span>${esc(service.name)}</span><small>${service.interfaceCount}</small></button><div class="service-module-list">${service.modules.map(module => `<button class="service-module-item ${state.selectedService === service.id && state.selectedModule === module.id ? 'active' : ''}" data-action="select-module" data-service="${esc(service.id)}" data-id="${esc(module.id)}"><span>${esc(module.name)}</span><small>${module.interfaceCount}</small></button>`).join('')}</div></div>`).join('')}</div></aside><section class="interface-branch"><div class="interface-branch-head"><div><span class="mini-label">当前分支</span><h2>${esc(branchName)}</h2><p>${state.selectedModule === 'all' ? '全部模块' : esc(moduleName(state.selectedModule))} · 共 ${data.total ?? visibleInterfaces.length} 个接口</p></div><span class="badge info">服务 → 模块 → 接口</span></div>${interfaceFilterBar}<div class="interface-module-sections">${renderInterfaceModules(visibleInterfaces)}</div>${listPager('interfaces', { ...data, items: visibleInterfaces })}</section></div>`;
}
function moduleName(moduleId) { return state.services?.flatMap(service => service.modules).find(module => module.id === moduleId)?.name ?? moduleId ?? '全部模块'; }
function serviceName(serviceId) { return state.services?.find(service => service.id === serviceId)?.name ?? serviceId ?? '—'; }
function renderInterfaceModules(items) {
  if (!items.length) return `<section class="card">${empty('当前分支没有匹配接口', '可选择其他服务或模块，调整筛选条件，或登记/导入新接口。', 'plug')}</section>`;
  const byService = state.selectedService === 'all';
  const groups = new Map();
  for (const item of items) {
    const key = byService ? item.serviceId : item.moduleId;
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(item);
  }
  return [...groups.entries()].map(([groupId, groupItems]) => {
    const title = byService ? serviceName(groupId) : moduleName(groupId);
    const subtitle = byService ? `${groupItems.length} 个接口 · 模块在接口卡片中标明` : `${serviceName(groupItems[0].serviceId)} · ${groupItems.length} 个接口`;
    return `<section class="card interface-module-card"><div class="card-head"><div><h3>${esc(title)}</h3><p>${esc(subtitle)}</p></div><span class="badge neutral">${esc(byService ? '服务' : '模块')}</span></div><div class="interface-card-grid">${groupItems.map(item => `<article class="interface-card"><div class="interface-card-top"><span class="cell-title-icon">${icon('plug')}</span><div><strong>${esc(item.code)}</strong><small>${esc(item.name)}</small></div><button class="icon-btn" data-action="edit-interface" data-id="${esc(item.code)}" aria-label="编辑 ${esc(item.code)}">${icon('edit')}</button><button class="icon-btn" data-action="interface-detail" data-id="${esc(item.code)}" aria-label="查看 ${esc(item.code)} 接口详情">${icon('eye')}</button></div><div class="interface-card-meta"><span>${esc(moduleName(item.moduleId))}</span><span>${esc(baseLabel('interface_action', item.action, item.action))}</span><span>${esc(baseLabel('connector_type', item.connector.type, item.connector.type))}</span><span>${esc(baseLabel('risk_level', item.risk, item.risk))}</span></div><div class="interface-card-foot"><span class="mono">${esc(item.method)} ${esc(item.path)}</span>${badge(item.enabled ? 'active' : 'disabled', baseLabel('enabled_status', item.enabled ? 'active' : 'disabled'))}</div></article>`).join('')}</div></section>`;
  }).join('');
}
function openInterfaceDetail(code) {
  const item = state.interfaces.find(entry => entry.code === code); if (!item) return;
  openModal(`${item.code} · 接口详情`, `<div class="middleware-modal-summary"><span class="middleware-icon">${icon('plug')}</span><div><strong>${esc(item.name)}</strong><small>${esc(baseLabel('business_type', item.resourceType, item.resourceType))} / ${esc(baseLabel('interface_action', item.action, item.action))}</small></div>${badge(item.enabled ? 'active' : 'disabled', baseLabel('enabled_status', item.enabled ? 'active' : 'disabled'))}</div><dl class="detail-grid" style="margin-top:20px"><dt>所属服务</dt><dd>${esc(serviceName(item.serviceId))}</dd><dt>所属模块</dt><dd>${esc(moduleName(item.moduleId))}</dd><dt>能力编码</dt><dd class="mono">${esc(item.code)}</dd><dt>HTTP Method</dt><dd>${badge('info', baseLabel('http_method', item.method, item.method))}</dd><dt>登记路径</dt><dd class="mono">${esc(item.path)}</dd><dt>风险等级</dt><dd>${esc(baseLabel('risk_level', item.risk, item.risk))}</dd><dt>连接器类型</dt><dd class="mono">${esc(baseLabel('connector_type', item.connector.type, item.connector.type))}</dd>${item.connector.baseUrl ? `<dt>老系统 Origin</dt><dd class="mono">${esc(item.connector.baseUrl)}</dd>` : ''}<dt>更新时间</dt><dd>${date(item.updatedAt)}</dd></dl><div class="inline-notice" style="margin-top:18px">${icon('shield')} 请求只使用此处登记的 origin 和 path；响应在字段投影前执行行级权限复核。</div>${jsonDetails(item.connector, '查看连接器配置（已脱敏）')}${jsonDetails({ request: item.requestSchema, response: item.responseSchema }, '查看请求与响应契约')}${jsonDetails(item.fields, '查看响应字段白名单')}<div class="form-actions"><button class="btn" data-action="edit-interface" data-id="${esc(item.code)}">${icon('edit')} 编辑接口</button><button class="btn btn-primary" data-action="close-modal">完成</button></div>`, 'CAPABILITY DETAIL');
}function openImportModal() {
  state.importPreview = null; state.importContent = ''; state.importEncoding = 'utf8';
  openModal('批量导入接口', `<form id="interface-import-form" class="form-stack"><fieldset class="import-mode"><legend>导入范围</legend><label><input type="radio" name="importMode" value="module" checked><span><strong>按模块导入</strong><small>选择目标服务和模块，并在预览中勾选任意数量的接口</small></span></label><label><input type="radio" name="importMode" value="service"><span><strong>按服务导入</strong><small>整份文档导入，可创建新服务，并按业务类型自动分模块</small></span></label></fieldset><div class="form-grid"><label>文档格式<select name="format">${baseOptions('import_format', true).map(([code,name]) => `<option value="${esc(code)}">${esc(name)}</option>`).join('')}</select></label><label>目标服务<select name="serviceId" id="import-service">${serviceOptions('service-legacy')}<option value="new">＋ 创建新服务</option></select></label><div id="new-service-fields" class="form-grid" hidden><label>新服务编码<input name="newServiceCode" placeholder="order-service"></label><label>新服务名称<input name="newServiceName" placeholder="订单服务"></label></div><label id="import-module-field">目标模块<select name="moduleId" id="import-module">${moduleOptions('service-legacy', 'module-general')}<option value="new">＋ 创建新模块</option></select></label><div id="new-module-fields" class="form-grid" hidden><label>新模块编码<input name="newModuleCode" placeholder="order-query"></label><label>新模块名称<input name="newModuleName" placeholder="订单查询"></label></div><div id="import-module-auto-note" class="inline-notice" hidden>${icon('info')} 按服务导入时，将根据每个接口的业务类型自动创建或复用模块。</div><label>重复接口处理<select name="onDuplicate">${baseOptions('duplicate_strategy', true).map(([code,name]) => `<option value="${esc(code)}">${esc(name)}</option>`).join('')}</select></label></div><label class="import-dropzone">选择接口文档<input id="import-file" type="file" accept=".json,.yaml,.yml,.md,.markdown,.html,.htm,.docx"><span>支持 OpenAPI、Postman、Apifox、Markdown、HTML、Word，单文件不超过 6 MB</span></label><label>或粘贴文档内容<textarea id="import-content" name="content" style="min-height:170px" placeholder="粘贴 OpenAPI JSON/YAML、Postman Collection、Markdown 或 HTML 内容"></textarea></label><div class="import-options"><label class="checkbox-label"><input type="checkbox" name="createMissingBaseTypes" checked> 自动创建缺失的业务类型</label><button type="button" class="btn btn-sm" data-action="load-import-sample">${icon('file')} 填入 OpenAPI 示例</button></div><div class="inline-notice">${icon('shield')} 导入只注册能力，不会自动授予人员或 Agent 权限。外部 origin 仍需预先加入 allowlist。</div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button type="submit" class="btn btn-primary">${icon('search')} 解析并预览</button></div></form><div id="import-preview-container"></div>`, 'INTERFACE IMPORT', true);
}
function importSample() {
  return `{"openapi":"3.0.0","info":{"title":"客户信息接口","version":"1.0.0"},"servers":[{"url":"http://127.0.0.1:9001"}],"paths":{"/customers":{"get":{"summary":"查询客户信息","responses":{"200":{"description":"成功","content":{"application/json":{"schema":{"type":"object","properties":{"id":{"type":"string"},"title":{"type":"string"},"departmentId":{"type":"string"}}}}}}}},"post":{"summary":"新增客户信息","responses":{"201":{"description":"创建成功"}}}},"/customers/{id}":{"patch":{"summary":"修改客户信息","responses":{"200":{"description":"修改成功"}}},"delete":{"summary":"删除客户信息","responses":{"204":{"description":"删除成功"}}}}}}`;
}function renderImportPreview() {
  const container = $('#import-preview-container'); if (!container) return;
  const preview = state.importPreview;
  if (!preview) { container.innerHTML = ''; return; }
  container.innerHTML = `<div class="import-preview"><div class="card-head"><div><h3>导入预览 · ${esc(preview.sourceFormat)} · ${preview.options.importMode === 'service' ? '按服务导入' : '按模块导入'}</h3><p class="muted">目标：${esc(preview.target?.serviceName ?? preview.options.serviceId)} / ${esc(preview.target?.moduleName ?? preview.options.moduleId)}</p><p>共 ${preview.summary.total} 个接口，${preview.summary.duplicates} 个重复，${preview.summary.missingBaseTypes} 个缺失业务类型，${preview.summary.errors} 个错误</p></div><span class="badge info" id="import-selected-count">${preview.items.filter(item => item.selected).length} 项待导入</span></div><div class="import-candidate-list">${preview.items.map(item => `<label class="import-candidate ${item.errors.length ? 'has-error' : item.duplicate ? 'is-duplicate' : ''}"><input type="checkbox" data-import-code="${esc(item.code)}" ${item.selected ? 'checked' : ''} ${item.errors.length || preview.options.importMode === 'service' ? 'disabled' : ''}><span class="import-candidate-main"><strong>${esc(item.code)}</strong><small>${esc(item.method)} · ${esc(item.path)} · ${esc(item.name)}</small><small>${esc(item.resourceType)} / ${esc(item.action)} · ${esc(item.risk)} · ${esc(item.connector.type)}</small>${item.warnings.map(warning => `<span class="import-warning">${esc(warning)}</span>`).join('')}${item.errors.map(error => `<span class="import-error">${esc(error)}</span>`).join('')}</span><span class="badge ${item.duplicate ? 'warning' : 'neutral'}">${item.duplicate ? '已存在' : '新接口'}</span></label>`).join('')}</div><div class="form-actions"><span class="muted">确认后将写入能力注册表，权限仍需单独配置。</span><button class="btn btn-primary" data-action="commit-import">${icon('check')} 确认导入</button></div></div>`;
}
function serviceOptions(selected = 'service-core') { return (state.services ?? []).filter(service => service.status === 'active').map(service => `<option value="${esc(service.id)}" ${service.id === selected ? 'selected' : ''}>${esc(service.name)} · ${esc(service.code)}</option>`).join(''); }
function moduleOptions(serviceId, selected = 'all') { const service = state.services?.find(item => item.id === serviceId); return `<option value="all">全部模块</option>${(service?.modules ?? []).filter(module => module.status === 'active').map(module => `<option value="${esc(module.id)}" ${module.id === selected ? 'selected' : ''}>${esc(module.name)} · ${esc(module.code)}</option>`).join('')}`; }
async function refreshServices() { const data = await api('/api/services'); state.services = data.items; if (state.bootstrap) state.bootstrap.services = data.items; return data.items; }
function openServiceManager() {
  openModal('服务与模块管理', `<div class="service-manager-grid"><section><div class="card-head"><h3>已登记服务</h3><span class="badge info">${state.services.length} 个</span></div><div class="service-manager-list">${state.services.map(service => `<div class="service-manager-item"><div><strong>${esc(service.name)}</strong><small>${esc(service.id)} · ${service.interfaceCount} 个接口</small></div><span class="badge neutral">${service.modules.length} 个模块</span></div>${service.modules.map(module => `<div class="service-manager-module"><span>${esc(module.name)}</span><small>${esc(module.code)} · ${module.interfaceCount} 个接口</small></div>`).join('')}`).join('')}</div></section><section><h3>新增服务</h3><form id="service-form" class="form-stack"><label>服务编码<input name="code" required pattern="[a-z][a-z0-9_\\-]{1,59}" placeholder="order-service"></label><label>服务名称<input name="name" required placeholder="订单服务"></label><label>服务说明<textarea name="description" placeholder="说明该服务的职责和边界"></textarea></label><label>Base URL（可选）<input name="baseUrl" placeholder="http://127.0.0.1:9001"></label><button class="btn btn-primary" type="submit">${icon('plus')} 新增服务</button></form><hr><h3>新增模块</h3><form id="module-form" class="form-stack"><label>所属服务<select name="serviceId">${serviceOptions()}</select></label><label>模块编码<input name="code" required pattern="[a-z][a-z0-9_\\-]{1,59}" placeholder="order-query"></label><label>模块名称<input name="name" required placeholder="订单查询"></label><label>模块说明<textarea name="description" placeholder="说明该模块下的接口职责"></textarea></label><button class="btn btn-primary" type="submit">${icon('plus')} 新增模块</button></form></section></div><div class="form-actions"><button class="btn btn-primary" data-action="close-modal">完成</button></div>`, 'SERVICE CATALOG', true);
}
function inferJsonSchema(value) {
  if (value === null) return { type: 'null' };
  if (Array.isArray(value)) return { type: 'array', items: value.length ? inferJsonSchema(value[0]) : {} };
  if (typeof value === 'object') { const properties = {}; for (const [key, item] of Object.entries(value)) properties[key] = inferJsonSchema(item); return { type: 'object', properties, required: Object.keys(properties) };
  }
  if (typeof value === 'number') return { type: Number.isInteger(value) ? 'integer' : 'number' };
  return { type: typeof value };
}
async function importSchemaFile(file) {
  if (!file) throw new Error('请选择 JSON 文件');
  const parsed = JSON.parse(await file.text());
  const isSchema = parsed && !Array.isArray(parsed) && typeof parsed === 'object' && ('$schema' in parsed || 'type' in parsed || 'properties' in parsed || 'items' in parsed);
  return JSON.stringify(isSchema ? parsed : inferJsonSchema(parsed), null, 2);
}
function openInterfaceEditor(code) {
  const item = state.interfaces.find(entry => entry.code === code); if (!item) return;
  openInterfaceModal({ editing: true, code: item.code, name: item.name, resourceType: item.resourceType, action: item.action, method: item.method, risk: item.risk, path: item.path, fields: item.fields.join(','), requestSchema: item.requestSchema, responseSchema: item.responseSchema, connectorType: item.connector.type, baseUrl: item.connector.baseUrl, serviceId: item.serviceId, moduleId: item.moduleId, enabled: item.enabled, entity: item.entity, operation: item.operation, requestMapping: item.requestMapping, responseMapping: item.responseMapping, matchStrategy: item.matchStrategy, integrationEnabled: item.integrationEnabled });
}
function openInterfaceModal(prefill = {}) {
  const editing = Boolean(prefill.editing);
  const defaultService = prefill.serviceId ?? (state.selectedService === 'all' ? 'service-legacy' : state.selectedService);
  const requestSchemaText = JSON.stringify(prefill.requestSchema ?? { type: 'object', properties: {} }, null, 2);
  const responseSchemaText = JSON.stringify(prefill.responseSchema ?? { type: 'object', properties: {} }, null, 2);
  const requestMappingText = JSON.stringify(prefill.requestMapping ?? {}, null, 2); const responseMappingText = JSON.stringify(prefill.responseMapping ?? {}, null, 2);
  const defaultModule = prefill.moduleId ?? (state.selectedModule !== 'all' ? state.selectedModule : prefill.resourceType && (state.services ?? []).some(service => service.modules.some(module => module.id === `module-${prefill.resourceType}`)) ? `module-${prefill.resourceType}` : defaultService === 'service-legacy' ? 'module-general' : (state.services ?? []).find(service => service.id === defaultService)?.modules[0]?.id ?? 'all');
  openModal(editing ? '编辑接口' : '登记老系统接口', `<form id="interface-form" data-editing="${editing}" data-code="${esc(prefill.code ?? '')}" class="form-stack"><div class="form-grid"><div class="generated-code-field"><span>能力编码</span>${editing ? `<code>${esc(prefill.code)}</code><small>编辑时保持原编码不变，避免权限与工具引用失效</small>` : `<strong>保存后由后端自动生成</strong><small>根据连接器、服务、模块、业务实体和动作生成；冲突时自动追加序号</small>`}</div><label>接口名称<input name="name" value="${esc(prefill.name ?? '')}" required placeholder="查询合同信息"></label><label>业务类型<select name="resourceType">${baseOptions('business_type', true).map(([code,name]) => `<option value="${esc(code)}" ${code === prefill.resourceType ? 'selected' : ''}>${esc(name)} · ${esc(code)}</option>`).join('')}</select><span class="field-hint">选项来自“基础信息 → 业务类型”</span></label><label>所属服务<select name="serviceId" id="interface-service">${serviceOptions(defaultService)}</select></label><label>所属模块<select name="moduleId" id="interface-module">${moduleOptions(defaultService, defaultModule)}</select></label><label>业务实体<input name="entity" value="${esc(prefill.entity ?? '')}" placeholder="customer / order / shipment"><span class="field-hint">供跨系统规划器匹配业务对象</span></label><label>业务操作<input name="operation" value="${esc(prefill.operation ?? '')}" placeholder="search / read / profit"></label><label>多结果策略<select name="matchStrategy"><option value="first" ${prefill.matchStrategy === 'first' ? 'selected' : ''}>首条（需明确接受歧义）</option><option value="unique" ${!prefill.matchStrategy || prefill.matchStrategy === 'unique' ? 'selected' : ''}>唯一或精确匹配</option><option value="all" ${prefill.matchStrategy === 'all' ? 'selected' : ''}>保留全部</option></select></label><label>参与集成编排<select name="integrationEnabled"><option value="false" ${!prefill.integrationEnabled ? 'selected' : ''}>不参与</option><option value="true" ${prefill.integrationEnabled ? 'selected' : ''}>启用</option></select></label><label>动作<select name="action">${baseOptions('interface_action', true).map(([code,name]) => `<option value="${esc(code)}" ${code === prefill.action ? 'selected' : ''}>${esc(name)} · ${esc(code)}</option>`).join('')}</select></label><label>HTTP Method<select name="method">${baseOptions('http_method', true).map(([code,name]) => `<option value="${esc(code)}" ${code === prefill.method ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select></label><label>风险等级<select name="risk">${baseOptions('risk_level', true).map(([code,name]) => `<option value="${esc(code)}" ${code === prefill.risk ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select></label><label class="span-2">登记路径<input name="path" value="${esc(prefill.path ?? '')}" required placeholder="/api/contracts/:id"><span class="field-hint">支持 :id、:customerId 等路径变量；业务参数通过受控 body/query 传递</span></label><label>连接器<select name="connectorType" id="connector-type">${baseOptions('connector_type', true).map(([code,name]) => `<option value="${esc(code)}" ${code === prefill.connectorType ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select></label><label>老系统 Base URL<input name="baseUrl" value="${esc(prefill.baseUrl ?? '')}" placeholder="http://127.0.0.1:9001"><span class="field-hint">HTTP 连接器必填，且需预先加入 allowlist</span></label><label class="span-2">请求格式（JSON Schema）<textarea name="requestSchema" class="schema-editor" spellcheck="false">${esc(requestSchemaText)}</textarea><span class="field-hint">定义请求参数类型、必填项、枚举及长度约束</span><input id="request-schema-file" type="file" accept=".json,application/json"><span class="field-hint">可导入 JSON Schema 或请求 JSON 示例</span></label><label class="span-2">响应格式（JSON Schema）<textarea name="responseSchema" class="schema-editor" spellcheck="false">${esc(responseSchemaText)}</textarea><span class="field-hint">定义老系统响应结构、字段类型和必填字段</span><input id="response-schema-file" type="file" accept=".json,application/json"><span class="field-hint">可导入 JSON Schema 或响应 JSON 示例</span></label><label class="span-2">请求参数映射（JSON）<textarea name="requestMapping" class="schema-editor" spellcheck="false">${esc(requestMappingText)}</textarea><span class="field-hint">支持 {{goal.customerName}}、{{steps.customer.output.selected.customerId}}； capability 可登记 erp.customer.search 等语义</span></label><label class="span-2">响应归一化映射（JSON）<textarea name="responseMapping" class="schema-editor" spellcheck="false">${esc(responseMappingText)}</textarea><span class="field-hint">itemsPath 默认 data.items，fields 将上游字段映射为统一业务字段</span></label><label class="span-2">响应字段白名单<input name="fields" value="${esc(prefill.fields ?? 'id,resourceType,title,content,departmentId,status,owner,version,createdBy,createdAt,updatedAt')}"><span class="field-hint">逗号分隔，响应按白名单投影</span></label>${editing ? `<label>状态<select name="enabled"><option value="true" ${prefill.enabled !== false ? 'selected' : ''}>启用</option><option value="false" ${prefill.enabled === false ? 'selected' : ''}>停用</option></select></label>` : ''}</div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn btn-primary" type="submit">${icon('check')} ${editing ? '保存修改' : '校验并登记'}</button></div></form>`, 'CAPABILITY REGISTRY');
}function runInputFields() {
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
async function renderKnowledge(renderId) {
  const filter = filtersFor('knowledge'); const params = listParams('knowledge', filter); const [data, profiles] = await Promise.all([api(`/api/knowledge-bases?${params}`), api('/api/knowledge-embedding-profiles')]); if (renderId !== state.renderId) return;
  state.knowledgeBases = data.items; state.knowledgeProfiles = profiles.items;
  const items = data.items;
  const admin = can('knowledge.base.manage');
  const filters = filterBar('knowledge', [{ type: 'search', name: 'query', label: '搜索知识库', placeholder: '搜索名称、模型或部门' }, { name: 'status', label: '全部状态', options: [['ready', '已有知识'], ['running', '任务进行中'], ['empty', '等待导入']] }], items.length, data.total ?? items.length);
  main.innerHTML = `${pageHead('KNOWLEDGE & RAG', '知识库', '导入文档、选择切分与向量模型，并在权限范围内验证知识检索。', admin ? `<button class="btn btn-primary" data-action="new-knowledge-base">${icon('plus')} 新建知识库</button>` : '')}<div class="inline-notice" style="margin-bottom:17px">${icon('info')} Embedding 与 Agent 对话模型相互独立。语义切分会调用所选向量模型计算相邻文本相似度。</div>${filters}${items.length ? `<section class="knowledge-grid">${items.map(item => `<article class="card knowledge-card"><div class="knowledge-card-head"><span class="agent-avatar">${icon('book')}</span><div><strong>${esc(item.name)}</strong><small>${esc(deptName(item.departmentId))} · ${esc(item.id)}</small></div>${item.runningJobs ? `<span class="badge running">${item.runningJobs} 个任务</span>` : item.chunkCount ? '<span class="badge success">可检索</span>' : '<span class="badge unknown">待导入</span>'}</div><p>${esc(item.description || '暂无描述')}</p><div class="knowledge-stats"><span><strong>${item.documentCount}</strong><small>文档</small></span><span><strong>${item.chunkCount}</strong><small>知识块</small></span><span><strong>${esc(item.embeddingDimension ?? '—')}</strong><small>向量维度</small></span></div><div class="knowledge-model"><span>${icon('bot')} ${esc(item.embeddingModel)}</span><small>${esc(item.vectorProvider)}</small></div><div class="model-provider-actions"><button class="btn btn-sm" data-action="knowledge-detail" data-id="${esc(item.id)}">${icon('eye')} 管理文档</button><button class="btn btn-sm" data-action="search-knowledge" data-id="${esc(item.id)}">${icon('search')} 检索测试</button>${admin ? `<button class="btn btn-sm btn-primary" data-action="import-knowledge" data-id="${esc(item.id)}">${icon('download')} 导入文档</button>` : ''}</div></article>`).join('')}</section>` : `<section class="card">${empty('还没有匹配的知识库', admin ? '点击“新建知识库”开始导入第一份文档。' : '请联系管理员创建知识库并分配访问权限。', 'book')}</section>`}${listPager('knowledge', { ...data, items })}`;
}
function openKnowledgeBaseModal() {
  const profiles = state.knowledgeProfiles ?? [];
  openModal('新建知识库', `<form id="knowledge-base-form" class="form-stack"><div class="inline-notice">${icon('info')} 创建时会测试所选模型的 Embedding 能力并记录实际向量维度。</div><div class="form-grid"><label>知识库名称<input name="name" required placeholder="人事制度知识库"></label><label>所属部门<select name="departmentId">${state.bootstrap.departments.map(dept => `<option value="${dept.id}">${esc(dept.name)}</option>`).join('')}</select></label><label class="span-2">描述<textarea name="description" placeholder="说明知识内容和使用范围"></textarea></label><label class="span-2">Embedding 模型<select name="profileIndex" required>${profiles.map((profile, index) => `<option value="${index}">${esc(profile.label)}</option>`).join('')}</select><span class="field-hint">只列出当前向量模型和供应商目录中名称匹配 bge / embedding / nomic / text-embedding 的模型</span></label><label class="span-2">远程模型内容策略<select name="remoteContentPolicy"><option value="approved_only">仅允许审批后的内容发送至远程模型</option><option value="local_only">只允许本地模型处理</option><option value="allow">允许发送至已配置模型</option></select></label></div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn btn-primary" type="submit">${icon('check')} 创建知识库</button></div></form>`, 'KNOWLEDGE BASE');
}
async function knowledgeFilePayload(file) {
  if (!file) throw new Error('请选择要导入的文档');
  if (file.size > 6291456) throw new Error('单个文档不能超过 6 MB');
  const isBinary = ['.docx', '.pdf'].some(extension => file.name.toLowerCase().endsWith(extension)); const buffer = await file.arrayBuffer();
  if (!isBinary) return { fileName: file.name, mimeType: file.type || 'text/plain', encoding: 'utf8', content: new TextDecoder().decode(buffer) };
  let binary = ''; const bytes = new Uint8Array(buffer); for (let index = 0; index < bytes.length; index += 0x8000) binary += String.fromCharCode(...bytes.subarray(index, index + 0x8000));
  return { fileName: file.name, mimeType: file.type || (file.name.toLowerCase().endsWith('.pdf') ? 'application/pdf' : 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'), encoding: 'base64', content: btoa(binary) };
}
function knowledgeImportPayload(form) {
  if (!state.knowledgeImportFile) throw new Error('请选择要导入的文档');
  const values = formData(form);
  return { ...state.knowledgeImportFile, chunk: { strategy: values.strategy, maxChars: Number(values.strategy === 'semantic' ? values.semanticMaxChars : values.maxChars), overlapChars: Number(values.overlapChars), minChars: Number(values.minChars), similarityThreshold: Number(values.similarityThreshold) } };
}
function updateKnowledgeChunkFields() {
  const strategy = $('#knowledge-chunk-strategy')?.value;
  $$('[data-chunk-fields]').forEach(node => { node.hidden = node.dataset.chunkFields !== strategy; });
}
function openKnowledgeImportModal(baseId) {
  state.knowledgeImportFile = null;
  openModal('导入知识文档', `<form id="knowledge-import-form" data-id="${esc(baseId)}" class="form-stack"><div class="form-grid"><label class="span-2">选择文档<input id="knowledge-file" type="file" required accept=".txt,.md,.markdown,.html,.htm,.docx,.pdf,.json,.csv,.log"><span class="field-hint">支持 TXT、Markdown、HTML、DOCX、PDF、JSON、CSV，单文件不超过 6 MB</span></label><label class="span-2">切分方式<select name="strategy" id="knowledge-chunk-strategy"><option value="fixed">固定长度切分</option><option value="semantic">语义切分</option></select></label><div data-chunk-fields="fixed" class="span-2 form-grid"><label>最大字符数<input name="maxChars" type="number" min="50" max="4000" value="800"></label><label>重叠字符数<input name="overlapChars" type="number" min="0" value="120"></label></div><div data-chunk-fields="semantic" class="span-2 form-grid" hidden><label>最小字符数<input name="minChars" type="number" min="40" value="200"></label><label>最大字符数<input name="semanticMaxChars" type="number" min="100" value="900"></label><label>相似度阈值<input name="similarityThreshold" type="number" min="0.1" max="0.99" step="0.01" value="0.62"></label></div></div><div class="form-actions"><button type="button" class="btn" data-action="preview-knowledge-chunks">${icon('eye')} 预览切分</button><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn btn-primary" type="submit">${icon('download')} 开始导入</button></div><div id="knowledge-chunk-preview"></div></form>`, 'DOCUMENT INGESTION', true);
  updateKnowledgeChunkFields();
}
function renderKnowledgeChunkPreview(result) {
  return `<section class="chunk-preview"><div class="card-head"><h3>切分预览 · ${result.total} 个知识块</h2><span class="badge info">${esc(result.strategy)}</span></div><div class="chunk-list">${result.items.map(chunk => `<article class="chunk-item"><div><strong>#${chunk.ordinal + 1} · ${chunk.charCount} 字符</strong><small>${esc(chunk.headingPath || '未命名段落')}</small></div><p>${esc(chunk.content)}</p></article>`).join('')}</div>${result.total > result.items.length ? '<p class="muted">仅展示前 50 个知识块</p>' : ''}</section>`;
}
async function openKnowledgeDetail(baseId) {
  const data = await api(`/api/knowledge-bases/${baseId}`);
  openModal(`${data.base.name} · 文档管理`, `<div class="knowledge-model"><span>${icon('bot')} ${esc(data.base.embeddingModel)}</span><small>${data.base.chunkCount} 个可检索知识块</small></div><div class="form-actions">${can('knowledge.document.ingest') ? `<button class="btn btn-primary" data-action="import-knowledge" data-id="${esc(baseId)}">${icon('download')} 导入文档</button>` : ''}<button class="btn" data-action="search-knowledge" data-id="${esc(baseId)}">${icon('search')} 检索测试</button></div><h3>文档</h3>${data.documents.length ? `<div class="knowledge-document-list">${data.documents.map(doc => `<div class="knowledge-document-row"><div><button class="document-name-button" data-action="preview-knowledge-document" data-id="${esc(doc.id)}"><strong>${esc(doc.fileName)}</strong><small>${esc(doc.parser ?? '等待解析')} · ${(doc.fileSize / 1024).toFixed(1)} KB</small></button></div>${badge(doc.status === 'ready' ? 'ready' : doc.status === 'failed' ? 'failed' : 'running', doc.status === 'ready' ? '可检索' : doc.status === 'failed' ? '失败' : '处理中')}<button class="btn btn-sm" data-action="preview-knowledge-document" data-id="${esc(doc.id)}">${icon('eye')} 预览</button><button class="btn btn-sm" data-action="knowledge-chunks" data-id="${esc(doc.id)}">知识块</button></div>`).join('')}</div>` : empty('尚未导入文档', '点击上方“导入文档”开始。', 'book')}<h3 style="margin-top:20px">最近任务</h3><div class="knowledge-job-list">${data.jobs.map(job => `<div class="knowledge-job-row" id="knowledge-job-${esc(job.id)}"><div><strong>${esc(job.currentStage)}</strong><small>${esc(job.id)}${job.error ? ` · ${esc(job.error)}` : ''}</small></div><div class="job-progress"><span style="width:${job.progress}%"></span></div><span class="mono">${job.progress}%</span></div>`).join('') || '<span class="muted">暂无导入任务</span>'}</div>`, 'KNOWLEDGE DOCUMENTS', true);
}
function knowledgeDocumentPreviewBody() {
  const data = state.documentPreview; if (!data) return '';
  if (state.documentPreviewMode === 'original') return '<div id="pdf-document-preview" class="pdf-document-preview"><span class="muted">正在加载 PDF 原件…</span></div>';
  return `<pre class="document-text-preview">${esc(data.text)}</pre>`;
}
async function loadPdfDocumentPreview(documentId) {
  try {
    const response = await fetch(`/api/knowledge-documents/${documentId}/raw`, { headers: { authorization: `Bearer ${state.token}` } });
    if (!response.ok) throw new Error('PDF 原件读取失败');
    const blob = await response.blob(); if (state.documentPreview?.document.id !== documentId || state.documentPreviewMode !== 'original') return;
    releaseDocumentPreview(); state.documentPreviewUrl = URL.createObjectURL(blob);
    $('#pdf-document-preview').innerHTML = `<iframe src="${state.documentPreviewUrl}" type="application/pdf" title="PDF 原件预览"></iframe>`;
  } catch (error) { const target = $('#pdf-document-preview'); if (target) target.innerHTML = `<div class="inline-notice danger">${icon('warning')} ${esc(error.message)}</div>`; }
}
async function openKnowledgeDocumentPreview(documentId) {
  const data = await api(`/api/knowledge-documents/${documentId}/preview`); state.documentPreview = data;
  state.documentPreviewMode = data.document.parser === 'pdf' ? 'original' : 'text';
  const pdfTabs = data.document.parser === 'pdf' ? `<div class="segmented"><button data-action="knowledge-document-preview-mode" data-mode="original" class="${state.documentPreviewMode === 'original' ? 'active' : ''}">PDF 原件</button><button data-action="knowledge-document-preview-mode" data-mode="text" class="${state.documentPreviewMode === 'text' ? 'active' : ''}">解析文本</button></div>` : '';
  openModal(`${data.document.fileName} · 原文预览`, `<div class="document-preview-toolbar"><div><span class="badge info">${esc(data.document.parser)}</span><small>${(data.document.fileSize / 1024).toFixed(1)} KB · 权限内预览</small></div><div>${pdfTabs}<button class="btn btn-sm" data-action="download-knowledge-document" data-id="${esc(documentId)}">${icon('download')} 下载原件</button></div></div><div id="document-preview-body">${knowledgeDocumentPreviewBody()}</div>`, 'DOCUMENT PREVIEW', true);
  if (state.documentPreviewMode === 'original') await loadPdfDocumentPreview(documentId);
}
async function downloadKnowledgeDocument(documentId) {
  const data = state.documentPreview; if (!data) return;
  const response = await fetch(`/api/knowledge-documents/${documentId}/raw`, { headers: { authorization: `Bearer ${state.token}` } }); if (!response.ok) throw new Error('原件下载失败');
  const blob = await response.blob(); const url = URL.createObjectURL(blob); const anchor = document.createElement('a'); anchor.href = url; anchor.download = data.document.fileName; anchor.click(); setTimeout(() => URL.revokeObjectURL(url), 1000); toast('原件下载已开始');
}
async function openKnowledgeChunks(documentId) {
  const data = await api(`/api/knowledge-documents/${documentId}/chunks?page=1&pageSize=50`);
  openModal('知识块', `<div class="inline-notice">${icon('info')} 共 ${data.total} 个知识块，按原始顺序展示。</div><div class="chunk-list">${data.items.map(chunk => `<article class="chunk-item"><div><strong>#${chunk.ordinal + 1} · ${chunk.charCount} 字符</strong><small>${esc(chunk.headingPath || '未命名段落')}</small></div><p>${esc(chunk.content)}</p></article>`).join('')}</div>`, 'KNOWLEDGE CHUNKS', true);
}
function retrievalItems(result) {
  if (!result.items.length) return empty('没有检索到知识', '请先导入文档或调整查询内容。', 'search');
  return `<div class="inline-notice ${result.rerankStatus === 'degraded' ? 'warning' : 'success'}">${icon('info')} ${result.rerankStatus === 'degraded' ? '当前为向量 + 关键词排序（降级），独立精排模型将在后续阶段接入。' : '模型精排完成'} · 候选 ${result.totalCandidates} 条</div><div class="retrieval-list">${result.items.map((item, index) => `<article class="retrieval-item"><div><strong>[${index + 1}] ${esc(item.documentName)}</strong><span class="badge info">综合 ${item.rerankScore}</span></div><small>向量 ${item.vectorScore} · 关键词 ${item.keywordScore} · 知识块 #${item.ordinal + 1}</small><p>${esc(item.content)}</p></article>`).join('')}</div>`;
}
function openKnowledgeSearch(baseId) {
  openModal('知识库检索测试', `<form id="knowledge-search-form" data-id="${esc(baseId)}" class="form-stack"><label>查询内容<textarea name="query" required placeholder="例如：请假流程需要哪些审批？"></textarea></label><div class="form-actions"><button class="btn" data-action="close-modal" type="button">取消</button><button class="btn btn-primary" type="submit">${icon('search')} 开始检索</button></div></form><div id="knowledge-search-results"></div>`, 'RETRIEVAL & RERANK', true);
}
async function pollKnowledgeJob(jobId, baseId) {
  try {
    const job = await api(`/api/knowledge-ingest-jobs/${jobId}`); const row = $(`#knowledge-job-${jobId}`);
    if (row) { row.querySelector('.job-progress span').style.width = `${job.progress}%`; row.querySelector('.mono').textContent = `${job.progress}%`; row.querySelector('strong').textContent = job.currentStage; }
    if (['queued', 'running'].includes(job.status)) setTimeout(() => pollKnowledgeJob(jobId, baseId), 600);
    else { toast(job.status === 'completed' ? '知识文档已向量化' : '知识导入失败', job.status === 'completed' ? `${job.totalChunks} 个知识块已写入向量库。` : job.error, job.status === 'completed' ? 'success' : 'error', 7000); if (state.route === 'knowledge') await renderRoute(); if ($('#modal').open) await openKnowledgeDetail(baseId); }
  } catch (error) { toast('任务状态获取失败', error.message, 'error'); }
}
async function renderAgents(renderId) {
  const agentFilter = filtersFor('agents'); const runFilter = filtersFor('runs');
  const [agents, runs] = await Promise.all([api(`/api/agents?${listParams('agents', agentFilter)}`), api(`/api/agent-runs?${listParams('runs', runFilter)}`)]); if (renderId !== state.renderId) return;
  state.agents = agents.items; state.runs = runs.items; state.agentView ??= 'registry';
  const visibleAgents = agents.items; const visibleRuns = runs.items;
  if (!state.currentRun && state.runs.length) state.currentRun = state.runs[0];
  const admin = can('agent.manage');
  const newTaskAction = can('agent.invoke') ? `<button class="btn btn-primary" data-action="new-task">${icon('play')} 新建任务</button>` : '';
  const actions = `${newTaskAction}${admin ? `<button class="btn" data-action="new-agent">${icon('plus')} 注册 Agent</button>` : ''}`;
  const tabs = `<div class="tab-bar"><button class="${state.agentView === 'registry' ? 'active' : ''}" data-action="agent-view" data-view="registry">Agent 注册表 <span class="badge neutral">${agents.total ?? state.agents.length}</span></button><button class="${state.agentView === 'runs' ? 'active' : ''}" data-action="agent-view" data-view="runs">任务中心 <span class="badge neutral">${runs.total ?? state.runs.length}</span></button></div>`;
  let content;
  if (state.agentView === 'registry') {
    content = visibleAgents.length ? `<section class="agent-registry-grid">${visibleAgents.map(agent => `<article class="card agent-summary-card"><div class="agent-card-head"><span class="agent-avatar">${icon(agent.role === 'coordinator' ? 'workflow' : 'bot')}</span><span><strong>${esc(agent.name)}</strong><small>${esc(baseLabel('agent_role', agent.role, agent.role))} · v${agent.version} · ${esc(agent.config?.execution?.model ?? 'deterministic-dag')}</small></span>${badge(agent.status, baseLabel('enabled_status', agent.status, agent.status))}</div><p>${esc(agent.description)}</p><div class="agent-summary-meta"><span>${icon('building')} ${esc(deptName(agent.departmentId))}</span><span class="mono">${esc(agent.id)}</span></div><div class="agent-summary-actions"><button class="btn btn-sm" data-action="agent-detail" data-id="${esc(agent.id)}">${icon('eye')} 详情</button>${admin ? `<button class="btn btn-sm" data-action="edit-agent" data-id="${esc(agent.id)}">${icon('edit')} 编辑</button><button class="btn btn-sm btn-danger" data-action="delete-agent" data-id="${esc(agent.id)}">${icon('trash')} 删除</button>` : ''}<button class="btn btn-sm btn-primary" data-action="invoke-agent" data-id="${esc(agent.id)}" ${agent.status !== 'active' ? 'disabled title="停用状态不能调用"' : ''}>${icon('play')} 调用</button></div></article>`).join('')}</section>` : `<section class="card">${empty('没有符合筛选条件的 Agent', '请调整角色、部门、状态或关键词。', 'bot')}</section>`;
  } else {
    content = `<section class="card"><div class="card-head"><div><h2>任务运行记录</h2><p>选择一条任务，在弹窗中查看 DAG、共享状态和证据</p></div><span class="badge info" title="${runs.total ?? visibleRuns.length} RUNS">${runs.total ?? visibleRuns.length} 次执行</span></div>${visibleRuns.length ? `<div class="table-wrap"><table><thead><tr><th>任务 ID</th><th>模板</th><th>发起人</th><th>状态</th><th>创建时间</th><th>DAG</th></tr></thead><tbody>${visibleRuns.map(run => `<tr><td class="mono">${esc(run.id)}</td><td>${esc(run.template)}</td><td>${esc(userName(run.initiatedBy))}</td><td>${badge(run.status, runStatusLabel(run.status))}</td><td class="mono">${date(run.createdAt)}</td><td><button class="icon-btn" data-action="view-run" data-id="${esc(run.id)}" aria-label="查看任务 DAG">${icon('eye')}</button></td></tr>`).join('')}</tbody></table></div>` : empty('还没有 Agent 任务', '点击“新建任务”选择巡检、受控写入或自定义 DAG。', 'bot')}</section>`;
  }
  const agentFilterBar = state.agentView === 'registry'
    ? filterBar('agents', [{ type: 'search', name: 'query', label: '搜索 Agent', placeholder: '搜索名称、ID、角色或职责' }, { name: 'role', label: '全部角色', options: baseOptions('agent_role') }, { name: 'department', label: '全部部门', options: state.bootstrap.departments.map(dept => [dept.id, dept.name]) }, { name: 'status', label: '全部状态', options: baseOptions('enabled_status') }], visibleAgents.length, agents.total ?? visibleAgents.length)
    : filterBar('runs', [{ type: 'search', name: 'query', label: '搜索任务', placeholder: '搜索任务 ID、模板或发起人' }, { name: 'template', label: '全部模板', options: uniqueOptions(state.runs, 'template') }, { name: 'status', label: '全部状态', options: baseOptions('run_status') }, { name: 'initiatedBy', label: '全部发起人', options: state.bootstrap.users.map(user => [user.id, user.displayName]) }], visibleRuns.length, runs.total ?? visibleRuns.length);main.innerHTML = `${pageHead('MULTI-AGENT ORCHESTRATION', 'Agent 协作', '注册与任务分离，避免把 Agent 列表、编排表单、DAG 和历史记录堆在同一页面。', actions)}${tabs}${agentFilterBar}${content}${state.agentView === 'registry' ? listPager('agents', { ...agents, items: visibleAgents }) : listPager('runs', { ...runs, items: visibleRuns })}`;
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
  openModal(`${agent.name} · Agent 详情`, `<div class="middleware-modal-summary"><span class="agent-avatar">${icon(agent.role === 'coordinator' ? 'workflow' : 'bot')}</span><div><strong>${esc(baseLabel('agent_role', agent.role, agent.role))} · v${agent.version}</strong><small>${esc(agent.id)}</small></div>${badge(agent.status, baseLabel('enabled_status', agent.status, agent.status))}</div><dl class="detail-grid" style="margin-top:20px"><dt>所属部门</dt><dd>${esc(deptName(agent.departmentId))}</dd><dt>负责人</dt><dd>${esc(userName(agent.ownerUserId))}</dd><dt>执行器 / 模型</dt><dd class="mono">${esc(agent.config?.execution?.provider ?? 'deterministic')} / ${esc(agent.config?.execution?.model ?? 'deterministic-dag')}</dd><dt>职责描述</dt><dd>${esc(agent.description)}</dd><dt>创建时间</dt><dd>${date(agent.createdAt)}</dd></dl>${jsonDetails(agent.config, '查看工具与调度配置')}<div class="inline-notice" style="margin-top:14px">${icon('shield')} Agent 权限由“权限策略”独立配置，不继承部门或负责人权限。</div><div class="form-actions"><button class="btn" data-action="close-modal">关闭</button><button class="btn btn-primary" data-action="invoke-agent" data-id="${esc(agent.id)}">${icon('play')} 调用此 Agent</button></div>`, 'AGENT PROFILE');
}function agentModelCatalog() { return state.bootstrap.modelProviders ?? [{ provider: 'deterministic', label: '本地规则执行器', description: '不调用外部 LLM。', models: [{ id: 'deterministic-dag', label: 'Deterministic DAG · 无外部模型' }] }]; }
function agentModelOptions(provider, selectedModel = '') { return (agentModelCatalog().find(item => (item.providerId ?? item.provider) === provider) ?? agentModelCatalog()[0]).models.map(model => `<option value="${esc(model.id)}" ${model.id === selectedModel ? 'selected' : ''}>${esc(model.label)}</option>`).join(''); }
function updateAgentModelDescription(provider) { const selected = agentModelCatalog().find(item => (item.providerId ?? item.provider) === provider) ?? agentModelCatalog()[0]; const target = $('#agent-model-description'); if (target) target.innerHTML = `${icon('info')} ${esc(selected.description)}`; }
function openAgentModal(agent = null) {
  const editing = Boolean(agent); const catalog = agentModelCatalog();
  const execution = agent?.config?.execution ?? { provider: 'deterministic', providerId: 'deterministic', model: 'deterministic-dag', temperature: 0 };
  const requestedProvider = execution.providerId ?? execution.provider ?? 'deterministic';
  const selectedProvider = catalog.find(item => (item.providerId ?? item.provider) === requestedProvider) ?? catalog[0];
  const providerKey = selectedProvider.providerId ?? selectedProvider.provider;
  const notice = editing ? '修改后会生成新版本并立即用于后续任务；历史任务仍保留原执行证据。' : '注册后默认没有任何接口权限，请在权限策略中单独授权。';
  openModal(editing ? `编辑 ${agent.name}` : '注册新 Agent', `<form id="agent-form" data-id="${esc(agent?.id ?? '')}" class="form-stack"><div class="inline-notice">${icon('info')} Agent 是“身份、权限与执行配置”的组合。本地规则执行器不调用 LLM，远程模型使用已配置的 OpenAI 兼容 API。</div><div class="form-grid"><label>Agent ID<input name="id" value="${esc(agent?.id ?? '')}" required pattern="[a-zA-Z0-9_\\-]{3,80}" placeholder="agent-contract-reader" ${editing ? 'readonly' : ''}></label><label>显示名称<input name="name" value="${esc(agent?.name ?? '')}" required placeholder="合同检索 Agent"></label><label>角色<select name="role">${baseOptions('agent_role', true).map(([code,name]) => `<option value="${esc(code)}" ${code === agent?.role ? 'selected' : ''}>${esc(name)} · ${esc(code)}</option>`).join('')}</select></label><label>所属部门<select name="departmentId">${state.bootstrap.departments.map(dept => `<option value="${dept.id}" ${dept.id === agent?.departmentId ? 'selected' : ''}>${esc(dept.name)}</option>`).join('')}</select></label><label>执行后端<select name="executionProvider" id="agent-execution-provider">${catalog.map(item => `<option value="${esc(item.providerId ?? item.provider)}" ${(item.providerId ?? item.provider) === providerKey ? 'selected' : ''}>${esc(item.label)}</option>`).join('')}</select><span class="field-hint">只能选择服务端已注册的执行后端</span></label><label>执行模型<select name="executionModel" id="agent-execution-model">${agentModelOptions(providerKey, execution.model)}</select><span class="field-hint">向量 embedding 模型与 Agent 对话模型相互独立</span></label>${editing ? `<label>状态<select name="status">${baseOptions('enabled_status').map(([code,name]) => `<option value="${code}" ${code === agent.status ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select><span class="field-hint">停用后不能发起新任务，历史记录继续保留</span></label>` : ''}<label class="span-2">职责描述<textarea name="description" required placeholder="说明可调用的工具、数据范围和协作职责">${esc(agent?.description ?? '')}</textarea></label></div><div id="agent-model-description" class="inline-notice">${icon('info')} ${esc(selectedProvider.description)}</div><div class="inline-notice">${icon('shield')} ${notice} 自然语言工具选择只使用人员与 Agent 的交集权限候选集，最终调用仍由 Gateway 独立鉴权。</div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button type="submit" class="btn btn-primary">${icon('check')} ${editing ? '保存修改' : '注册 Agent'}</button></div></form>`, 'AGENT IDENTITY & EXECUTION');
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
async function loadModelProviders() { const data = await api('/api/model-providers'); state.modelProviders = data.items; state.bootstrap = await api('/api/bootstrap'); state.bootstrap.providerConfigs = data.items; return data.items; }
async function renderModelProviders(renderId) {
  await loadModelProviders(); const filter = filtersFor('models'); const data = await api(`/api/model-providers?${listParams('models', filter)}`); const items = data.items; state.modelProviders = items; if (renderId !== state.renderId) return;
  const admin = can('model.provider.manage');
  const filters = filterBar('models', [{ type: 'search', name: 'query', label: '搜索模型供应商', placeholder: '搜索名称、Provider、模型或地址' }, { name: 'status', label: '全部状态', options: [['active', '已启用'], ['disabled', '已停用'], ['ready', '连接正常'], ['error', '连接失败'], ['default', '默认供应商']] }], items.length, data.total ?? items.length);
  main.innerHTML = `${pageHead('MODEL PROVIDERS', '模型配置', '集中管理多个大模型 API 供应商、密钥、模型目录、连接测试和默认路由。', admin ? `<button class="btn btn-primary" data-action="new-model-provider">${icon('plus')} 新增供应商</button>` : '')}<div class="inline-notice" style="margin-bottom:17px">${icon('shield')} API Key 使用 AES-256-GCM 加密存储，页面只显示配置状态，不返回明文。供应商协议为 OpenAI 兼容 chat/completions。</div>${filters}<section class="model-provider-grid">${items.length ? items.map(provider => `<article class="card model-provider-card"><div class="model-provider-head"><span class="agent-avatar">${icon('bot')}</span><div><strong>${esc(provider.name)}</strong><small>${esc(provider.providerType)} · ${esc(provider.id)}</small></div>${provider.isDefault ? '<span class="badge success">默认供应商</span>' : badge(provider.status, provider.status === 'active' ? '启用' : '停用')}</div><dl class="detail-grid"><dt>API 地址</dt><dd class="mono">${esc(provider.baseUrl)}</dd><dt>默认模型</dt><dd class="mono">${esc(provider.defaultModel)}</dd><dt>允许模型</dt><dd>${esc(provider.allowedModels.join('、') || '未限制')}</dd><dt>连接状态</dt><dd>${badge(provider.healthStatus === 'ready' ? 'ready' : provider.healthStatus === 'error' ? 'error' : 'unknown', provider.healthStatus === 'ready' ? '连接正常' : provider.healthStatus === 'error' ? '连接失败' : '未测试')}</dd>${provider.healthError ? `<dt>错误</dt><dd class="text-danger">${esc(provider.healthError)}</dd>` : ''}</dl><div class="model-provider-actions">${admin ? `<button class="btn btn-sm" data-action="test-model-provider" data-id="${esc(provider.id)}">${icon('network')} 测试连接</button><button class="btn btn-sm" data-action="edit-model-provider" data-id="${esc(provider.id)}">${icon('edit')} 编辑</button>${!provider.isDefault ? `<button class="btn btn-sm" data-action="default-model-provider" data-id="${esc(provider.id)}">${icon('check')} 设为默认</button><button class="btn btn-sm btn-danger" data-action="delete-model-provider" data-id="${esc(provider.id)}">${icon('trash')} 删除</button>` : ''}` : '<span class="muted">只读</span>'}</div></article>`).join('') : `<section class="card">${empty('尚未配置模型供应商', '点击“新增供应商”配置 OpenAI 兼容 API、Ollama、DeepSeek、Qwen、豆包或 Azure OpenAI。', 'bot')}</section>`}</section>${listPager('models', { ...data, items })}`;
}
function closeProviderModelDropdowns() {
  for (const kind of ['default', 'allowed']) {
    const panel = $(`#${kind}-model-panel`); const toggle = $(`#${kind}-model-toggle`);
    if (panel) panel.hidden = true; if (toggle) toggle.setAttribute('aria-expanded', 'false');
  }
}
function providerModelsMatching(query = '') {
  const normalized = String(query).trim().toLowerCase();
  return (state.providerFetchedModels ?? []).filter(model => !normalized || model.toLowerCase().includes(normalized));
}
function openProviderModelDropdown(kind) {
  const other = kind === 'default' ? 'allowed' : 'default';
  const otherPanel = $(`#${other}-model-panel`); const otherToggle = $(`#${other}-model-toggle`);
  if (otherPanel) otherPanel.hidden = true; if (otherToggle) otherToggle.setAttribute('aria-expanded', 'false');
  const panel = $(`#${kind}-model-panel`); const toggle = $(`#${kind}-model-toggle`);
  if (panel) panel.hidden = false; if (toggle) toggle.setAttribute('aria-expanded', 'true');
  renderProviderModelDropdowns();
}
function toggleProviderModelDropdown(kind) {
  const opening = $(`#${kind}-model-panel`)?.hidden ?? false;
  if (opening) { if (kind === 'default') state.providerDefaultQuery = ''; openProviderModelDropdown(kind); }
  else closeProviderModelDropdowns();
}
function renderProviderModelDropdowns() {
  const form = $('#model-provider-form'); if (!form) return;
  const fetched = state.providerFetchedModels ?? []; const allowed = state.providerAllowedModels ?? [];
  const defaultValue = form.elements.defaultModel.value.trim();
  const defaultModels = providerModelsMatching(state.providerDefaultQuery ?? '');
  $('#default-model-list').innerHTML = defaultModels.length ? defaultModels.map(model => `<button type="button" class="model-option ${model === defaultValue ? 'selected' : ''}" role="option" aria-selected="${model === defaultValue}" data-action="select-default-provider-model" data-id="${esc(model)}"><span class="model-option-check">${model === defaultValue ? icon('check') : ''}</span><span>${esc(model)}</span></button>`).join('') : `<div class="model-option-empty">${fetched.length ? '没有匹配的供应商模型，可保留当前输入作为自定义模型' : '尚未获取供应商目录，可直接输入自定义模型 ID'}</div>`;
  const allowedInput = $('#allowed-model-input'); const allowedModels = providerModelsMatching(allowedInput?.value ?? '');
  $('#allowed-model-list').innerHTML = allowedModels.length ? allowedModels.map(model => { const selected = allowed.includes(model); return `<button type="button" class="model-option ${selected ? 'selected' : ''}" role="option" aria-selected="${selected}" data-action="toggle-allowed-provider-model" data-id="${esc(model)}"><span class="model-option-check">${selected ? icon('check') : ''}</span><span>${esc(model)}</span><small>${selected ? '已选择' : '选择'}</small></button>`; }).join('') : `<div class="model-option-empty">${fetched.length ? '没有匹配的供应商模型，按回车将当前输入添加为自定义模型' : '尚未获取供应商目录，输入自定义模型后按回车添加'}</div>`;
  const selectAll = $('#select-filtered-provider-models'); if (selectAll) selectAll.disabled = !allowedModels.length;
  $('#allowed-model-selection-count').textContent = `已选择 ${allowed.length} 个 · 当前显示 ${allowedModels.length}/${fetched.length}`;
  const validation = $('#default-model-validation');
  if (validation) { const custom = fetched.length > 0 && defaultValue && !fetched.includes(defaultValue); validation.textContent = custom ? '当前默认模型不在本次供应商目录中，将作为自定义模型保留' : '点击右侧箭头选择，或直接输入自定义模型 ID'; validation.classList.toggle('text-warning', Boolean(custom)); }
}
function renderProviderModelControls() {
  const form = $('#model-provider-form'); if (!form) return;
  const allowed = state.providerAllowedModels ?? []; const fetched = state.providerFetchedModels ?? [];
  form.elements.allowedModels.value = allowed.join(',');
  $('#allowed-model-tags').innerHTML = allowed.length ? allowed.map(model => { const custom = fetched.length > 0 && !fetched.includes(model); return `<span class="model-tag ${custom ? 'custom' : ''}"><span>${esc(model)}</span>${custom ? '<small>自定义</small>' : ''}<button type="button" data-action="remove-provider-model" data-id="${esc(model)}" aria-label="移除模型 ${esc(model)}">${icon('x')}</button></span>`; }).join('') : '';
  renderProviderModelDropdowns();
}
function addProviderAllowedModels(value) {
  const models = String(value ?? '').split(',').map(model => model.trim()).filter(Boolean);
  if (!models.length) return;
  state.providerAllowedModels = [...new Set([...(state.providerAllowedModels ?? []), ...models])];
  renderProviderModelControls();
}
function openModelProviderModal(provider = null) {
  const editing = Boolean(provider); const item = provider ?? { providerType: 'openai-compatible', baseUrl: '', defaultModel: '', allowedModels: [], availableModels: [], settings: { modelDiscovery: true, timeoutMillis: 60000, headers: {} }, status: 'active', isDefault: false };
  state.providerFetchedModels = [...(item.availableModels ?? [])];
  state.providerAllowedModels = [...(item.allowedModels ?? [])];
  state.providerDefaultQuery = '';
  openModal(editing ? `编辑 ${item.name}` : '新增模型供应商', `<form id="model-provider-form" data-id="${esc(item.id ?? '')}" class="form-stack"><div class="form-grid"><label>供应商名称<input name="name" value="${esc(item.name ?? '')}" required placeholder="生产 DeepSeek / 本地 Ollama"></label><label>供应商类型<select name="providerType" id="model-provider-type">${baseOptions('model_provider_type', true).map(([code,name]) => `<option value="${esc(code)}" ${code === item.providerType ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select></label><label class="span-2">API Base URL<input name="baseUrl" value="${esc(item.baseUrl)}" required placeholder="https://api.example.com/v1"><span class="field-hint">OpenAI 兼容端点，模型目录为 /models，调用路径为 /chat/completions</span></label><label>API Key<input name="apiKey" type="password" ${editing ? '' : 'required'} placeholder="${editing ? '留空则保持原密钥不变' : '输入供应商 API Key'}" autocomplete="new-password"><span class="field-hint">只用于服务端调用，加密保存，不回显</span></label><label>状态<select name="status">${baseOptions('enabled_status').map(([code,name]) => `<option value="${code}" ${code === item.status ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select></label><div class="span-2 model-discovery-panel"><div><strong>从供应商获取模型目录</strong><span id="provider-model-fetch-status">${item.availableModels?.length ? `已加载 ${item.availableModels.length} 个已保存模型` : '填写连接信息后获取，获取失败也可以手工输入'}</span></div><button type="button" class="btn" data-action="discover-provider-models">${icon('refresh')} 获取模型列表</button></div><div class="field-label">默认模型<div class="model-combobox" id="default-model-combobox"><div class="model-combobox-input"><input name="defaultModel" value="${esc(item.defaultModel)}" required placeholder="获取后选择，或直接输入" role="combobox" aria-autocomplete="list" aria-controls="default-model-panel" aria-expanded="false" autocomplete="off"><button type="button" id="default-model-toggle" data-action="toggle-default-model-dropdown" aria-label="展开默认模型列表" aria-expanded="false">${icon('chevron')}</button></div><div class="model-combobox-panel" id="default-model-panel" role="listbox" aria-label="供应商默认模型目录" hidden><div class="model-option-list" id="default-model-list"></div></div></div><span class="field-hint" id="default-model-validation">点击右侧箭头选择，或直接输入自定义模型 ID</span></div><label class="checkbox-label"><input type="checkbox" name="isDefault" ${item.isDefault ? 'checked' : ''}> 设为默认模型供应商</label><div class="span-2 field-label">允许模型<input type="hidden" name="allowedModels" value="${esc(item.allowedModels.join(','))}"><div class="model-combobox" id="allowed-model-combobox"><div class="model-combobox-input model-multiselect-input"><div class="model-multiselect-values"><div id="allowed-model-tags" class="model-tag-list"></div><input id="allowed-model-input" placeholder="搜索、选择或输入自定义模型" role="combobox" aria-autocomplete="list" aria-controls="allowed-model-panel" aria-expanded="false" autocomplete="off"></div><button type="button" id="allowed-model-toggle" data-action="toggle-allowed-model-dropdown" aria-label="展开允许模型列表" aria-expanded="false">${icon('chevron')}</button></div><div class="model-combobox-panel" id="allowed-model-panel" role="listbox" aria-multiselectable="true" aria-label="供应商允许模型目录" hidden><div class="model-selection-toolbar"><span id="allowed-model-selection-count"></span><div><button type="button" id="select-filtered-provider-models" data-action="select-filtered-provider-models">全选当前结果</button><button type="button" data-action="clear-allowed-provider-models">清空</button></div></div><div class="model-option-list" id="allowed-model-list"></div></div></div><span class="field-hint">在同一栏位完成搜索、多选和自定义输入；留空时仅开放默认模型</span></div><label class="span-2">高级设置 JSON<textarea name="settings" style="min-height:130px">${esc(JSON.stringify(item.settings ?? {}, null, 2))}</textarea><span class="field-hint">可设置 modelDiscovery、timeoutMillis、contextWindowTokens、outputReserveTokens、headers、apiVersion 等；敏感 header 不会回显</span></label></div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button type="submit" class="btn btn-primary">${icon('check')} ${editing ? '保存供应商' : '创建供应商'}</button></div></form>`, 'MODEL PROVIDER', true);
  renderProviderModelControls();
}
function showProviderTestResult(provider) {
  openModal(`${provider.name} · 连接测试`, `<div class="decision-banner ${provider.healthStatus === 'ready' ? 'allow' : 'deny'}"><strong>${provider.healthStatus === 'ready' ? '连接正常' : '连接失败'}</strong><span>${esc(provider.healthError || '模型目录已获取')}</span></div><h3 style="margin-top:18px">可用模型</h3><div class="model-list">${provider.availableModels.length ? provider.availableModels.map(model => `<span class="badge info">${esc(model)}</span>`).join('') : '<span class="muted">未返回模型目录，将使用默认模型和允许列表。</span>'}</div>${jsonDetails(provider, '查看供应商配置（已脱敏）')}`, 'CONNECTION TEST');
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
  const pendingMiddleware = state.middleware.runtime?.pendingRestart ?? [];
  const pagedMiddleware = clientListPage('middleware', visibleEntries);
  const middlewareFilterBar = filterBar('middleware', [{ type: 'search', name: 'query', label: '搜索中间件', placeholder: '搜索组件、类型或 provider' }, { name: 'provider', label: '全部 Provider', options: providers }, { name: 'status', label: '全部状态', options: baseOptions('health_status') }], pagedMiddleware.total, Object.keys(components).length);
  main.innerHTML = `${pageHead('INTEGRATION LIFECYCLE', '中间件与集成', '筛选组件后点击卡片，在弹窗中查看健康状态、回退原因和脱敏配置。', `<button class="btn" data-action="refresh-middleware">${icon('refresh')} 重新健康检查</button>`)}<div class="inline-notice" style="margin-bottom:17px">${icon('info')} provider 初始化失败会按配置回退并显示 degraded；点击卡片可查看具体原因，不会静默伪装连接状态。</div>${pendingMiddleware.length ? `<div class="inline-notice warning" style="margin-bottom:17px">${icon('warning')} ${pendingMiddleware.map(name => middlewareMeta[name]?.[0] ?? name).join('、')} 的配置已变更，重启后生效。</div>` : ''}${middlewareFilterBar}${pagedMiddleware.total ? `<section class="middleware-grid">${pagedMiddleware.items.map(([name,item]) => { const [label,iconName,desc] = middlewareMeta[name]; return `<button type="button" class="card middleware-card middleware-card-button" data-action="middleware-tab" data-tab="${name}" aria-label="查看${label}配置与健康详情"><div class="middleware-head"><span class="middleware-icon">${icon(iconName)}</span><div><strong>${label}</strong><small>${desc}</small></div>${badge(item.status, item.status === 'ready' ? '正常' : item.status === 'degraded' ? '已回退' : '异常')}</div><div class="middleware-provider"><span>${esc(item.configured ?? data.config[name]?.provider)}</span>${icon('arrow')}<span class="text-success">${esc(item.active ?? item.configured)}</span></div><div class="middleware-detail">${esc(item.detail || item.error || JSON.stringify(item.health ?? {}).slice(0,180))}</div><div class="health-foot"><span>${item.latencyMs !== undefined ? `${item.latencyMs} ms` : '启动时校验'}</span><span class="card-link">查看配置与详情 ${icon('chevron')}</span></div></button>`; }).join('')}</section>` : `<section class="card">${empty('没有符合筛选条件的组件', '请调整 provider、状态或关键词。', 'layers')}</section>`}${listPager('middleware', { ...pagedMiddleware, items: pagedMiddleware.items })}`;
}function openMiddlewareModal(name) {
  if (!state.middleware || !middlewareMeta[name]) return;
  state.middlewareTab = name;
  const components = middlewareComponents(); const item = components[name]; const [label, iconName, desc] = middlewareMeta[name];
  const config = state.middleware.config[name] ?? {};
  const healthy = item.status === 'ready';
  openModal(`${label} · 配置与运行详情`, `<div class="middleware-modal-summary"><span class="middleware-icon">${icon(iconName)}</span><div><strong>${esc(desc)}</strong><small>configured provider → active provider</small></div>${badge(item.status, healthy ? '连接正常' : item.status === 'degraded' ? '已执行回退' : '连接异常')}</div><div class="decision-banner ${healthy ? 'allow' : 'deny'}" style="margin:16px 0"><strong>${esc(item.configured ?? config.provider ?? 'unknown')} ${icon('arrow')} ${esc(item.active ?? item.configured ?? 'unknown')}</strong><span>${item.latencyMs !== undefined ? `健康检查 ${item.latencyMs} ms` : '服务启动时完成校验'}</span></div>${item.detail || item.error ? `<div class="inline-notice danger" style="margin-bottom:14px">${icon('warning')} ${esc(item.detail || item.error)}</div>` : `<div class="inline-notice success" style="margin-bottom:14px">${icon('check')} 当前组件已完成配置校验、初始化与健康检查。</div>`}<dl class="detail-grid"><dt>组件类型</dt><dd>${esc(label)}</dd><dt>配置 Provider</dt><dd class="mono">${esc(item.configured ?? config.provider ?? '—')}</dd><dt>实际 Provider</dt><dd class="mono">${esc(item.active ?? item.configured ?? '—')}</dd><dt>运行状态</dt><dd>${esc(item.status)}</dd></dl>${jsonDetails(item.health ?? {}, '查看健康检查返回值')}<h3 style="margin:18px 0 8px;font-size:12px">脱敏配置</h3><div class="inline-notice">${icon('shield')} 密码、访问密钥和 Token 不会回显；修改配置文件后需重启服务。</div><pre style="margin-top:12px;background:#0b1424;border:1px solid var(--border);border-radius:8px">${pretty(config)}</pre><div class="form-actions">${can('middleware.manage') ? `<button class="btn" data-action="edit-middleware" data-id="${esc(name)}">${icon('edit')} 编辑配置</button><button class="btn btn-danger" data-action="delete-middleware" data-id="${esc(name)}">${icon('trash')} 删除配置</button>` : ''}<button class="btn btn-primary" data-action="close-modal">完成</button></div>`, 'INTEGRATION DETAIL');
}
function middlewareConfigField(section, name, definition, value) {
  const label = `${definition.label}<span class="field-hint">${esc(section)}.${esc(name)}</span>`;
  if (definition.type === 'secret') return `<label>${label}<input name="${esc(name)}" type="password" value="" autocomplete="new-password" placeholder="留空保留当前秘密值"><span class="field-hint">可使用环境变量表达式；页面不会回读明文</span></label>`;
  if (definition.type === 'boolean') return `<label>${label}<select name="${esc(name)}"><option value="true" ${value === true ? 'selected' : ''}>是 / 启用</option><option value="false" ${value !== true ? 'selected' : ''}>否 / 停用</option></select></label>`;
  if (definition.type === 'select') return `<label>${label}<select name="${esc(name)}">${definition.options.map(option => `<option value="${esc(option)}" ${option === value ? 'selected' : ''}>${esc(option)}</option>`).join('')}</select></label>`;
  return `<label>${label}<input name="${esc(name)}" type="${definition.type === 'number' ? 'number' : 'text'}" ${definition.type === 'number' ? 'min="0" step="1"' : ''} value="${esc(value ?? '')}"></label>`;
}
function openMiddlewareEditor(name) {
  const schema = state.middleware?.configSchema?.[name]; if (!schema) return; const config = state.middleware.config[name] ?? {}; const overridden = state.middleware.runtime?.overrides?.includes(name);
  openModal(`${schema.label} · 修改配置`, `<form id="middleware-config-form" data-section="${esc(name)}" class="form-stack"><div class="inline-notice warning">${icon('warning')} 保存写入 config/app.local.json，重启后执行初始化、健康检查与异常回退。当前连接不会被强行中断。</div><div class="inline-notice">${icon('info')} 当前${overridden ? '存在本地覆盖配置' : '使用基础配置'}。敏感字段留空表示保持原值。</div><div class="form-grid">${Object.entries(schema.fields).map(([fieldName, definition]) => middlewareConfigField(name, fieldName, definition, config[fieldName])).join('')}</div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button type="submit" class="btn btn-primary">${icon('check')} 校验并保存</button></div></form>`, 'RUNTIME CONFIGURATION', true);
}

async function createChatSession() {
  const result = await api('/api/ai/sessions', { method: 'POST', body: {} });
  state.chatAutoCreate = true; state.chatSessionId = result.id; closeModal();
  toast('已自动创建会话', '直接输入问题，系统会自动匹配知识和工具。'); await renderRoute();
}
function integrationEvidenceMarkup(evidence) {
  if (!evidence) return empty('暂无集成执行证据', '运行跨系统任务后，这里会显示真实请求、响应与步骤状态。', 'layers');
  return `<div class="integration-result-head"><div><strong>${esc(evidence.run.goal)}</strong><small>${esc(evidence.run.id)} · ${date(evidence.run.createdAt)}</small></div>${badge(evidence.run.status, evidence.run.status)}</div><div class="dag-list">${evidence.steps.map((step, index) => `<div class="dag-step ${step.status === 'succeeded' ? 'succeeded' : step.status === 'failed' ? 'failed' : 'pending'}"><span class="dag-step-marker">${step.status === 'succeeded' ? icon('check') : step.status === 'failed' ? icon('x') : index + 1}</span><div class="dag-step-copy"><strong>${esc(step.name)}</strong><small>${esc(step.capability)} · ${esc(step.interfaceCode)} · 依赖 ${esc(step.dependsOn.join(', ') || '无')}</small><div class="dag-output">${esc(step.status)}${step.output ? ` · 返回 ${step.output.total ?? 0} 条` : ''}${step.error ? ` · ${esc(typeof step.error === 'string' ? step.error : step.error.message)}` : ''}</div>${jsonDetails({ input: step.input, output: step.output, request: step.request, response: step.response }, '查看脱敏请求与响应')}</div>${badge(step.status, step.status)}</div>`).join('')}</div>`;
}
function integrationView() { state.integrationView ??= { tab: 'task' }; return state.integrationView; }
function integrationStepper() {
  const hasPlan = Boolean(state.integrationPlan); const hasResult = Boolean(state.integrationRun);
  const steps = [['goal', '01', '描述目标', hasPlan ? 'done' : 'active'], ['preview', '02', '预览计划', hasResult ? 'done' : hasPlan ? 'active' : ''], ['result', '03', '执行结果', hasResult ? 'active' : '']];
  return `<div class="integration-stepper">${steps.map(([id, number, label, status], index) => `<div class="integration-stage ${status}"><span>${status === 'done' ? icon('check') : number}</span><div><strong>${label}</strong><small>${id === 'goal' ? '自然语言业务需求' : id === 'preview' ? '权限与依赖校验' : '真实接口与证据'}</small></div>${index < steps.length - 1 ? '<em></em>' : ''}</div>`).join('')}</div>`;
}
function integrationPlanMarkup(plan) {
  if (!plan) return '';
  return `<section class="integration-plan"><div class="integration-section-head"><div><span class="mini-label">已校验计划</span><h3>执行计划</h3><p>所有参数来自已登记接口映射，预览阶段不会调用业务接口。</p></div><span class="badge info">${esc(plan.policy.agentId)}</span></div><div class="integration-levels">${plan.parallelGroups.map((group, level) => `<div class="integration-level"><span>阶段 ${level + 1}</span><div>${group.map(stepId => { const step = plan.steps.find(item => item.id === stepId); return `<article class="integration-step-card"><span class="integration-step-index">${level + 1}</span><strong>${esc(step.name)}</strong><small>${esc(step.serviceId)} / ${esc(step.interfaceCode)}</small><code>${esc(JSON.stringify(step.requestMapping.body ?? step.requestMapping.query ?? {}))}</code>${badge(step.allowed ? 'ALLOW' : 'DENY', step.allowed ? '权限通过' : step.permissionReason)}</article>`; }).join('')}</div></div>`).join('')}</div></section>`;
}
function integrationRunMarkup(run) {
  if (!run) return '';
  const metrics = run.result?.metrics ?? {};
  const metricCards = run.result?.metricCards ?? [
    { label: '订单（笔）', value: metrics.orderCount ?? '—' }, { label: '出货单（笔）', value: metrics.shipmentCount ?? '—' },
    { label: `利润 ${metrics.currency ?? ''}`, value: metrics.profit ?? Object.values(metrics.profitByCurrency ?? {}).join(' / ') ?? '—' },
  ];
  const cards = metricCards.map(card => `<span><strong>${esc(card.value ?? '—')}</strong><small>${esc(card.label)}${card.kind === 'sum' && card.currency && !card.label.includes(card.currency) ? ` ${esc(card.currency)}` : ''}</small></span>`).join('');
  return `<section class="integration-run-result"><div class="integration-section-head"><div><span class="mini-label">执行结果</span><h3>实时执行结果</h3><p class="mono">${esc(run.id)}</p></div>${badge(run.status, run.status)}</div><div class="integration-metrics">${cards}</div><pre class="integration-answer">${esc(run.result?.answer ?? run.error ?? '')}</pre><div class="integration-result-actions"><span>${icon('shield')} 数字仅来自本次真实接口响应</span><button class="btn" data-action="integration-evidence" data-id="${esc(run.id)}">${icon('eye')} 完整执行证据</button></div></section>`;
}
function integrationPreparation() {
  const items = state.integrationCatalog?.items ?? []; const allowed = items.filter(item => item.allowed).length; const credentials = items.filter(item => item.credential.configured).length;
  const selectedAgent = state.integrationPlan?.policy?.agentId ?? state.integrationRun?.agentId ?? '执行时自动选择';
  return `<aside class="integration-prep"><div class="integration-prep-head"><span class="pulse-dot"></span><strong>执行准备</strong></div><div class="integration-prep-stats"><div><strong>${allowed}</strong><small>权限内能力</small></div><div><strong>${credentials}</strong><small>已配置认证</small></div></div><dl><div><dt>执行 Agent</dt><dd>${esc(selectedAgent)}</dd></div><div><dt>权限规则</dt><dd>用户 ∩ Agent ∩ 数据范围</dd></div><div><dt>参数来源</dt><dd>接口 Schema 与映射</dd></div></dl><div class="integration-prep-note">${icon('shield')} 模型只负责提出计划，Gateway 独立鉴权并执行。</div><button class="btn btn-sm btn-ghost" data-action="integration-tab" data-tab="catalog">查看全部能力 ${icon('chevron')}</button></aside>`;
}
function integrationTaskWorkspace() {
  const examples = [
    ['summary', '经营汇总', '帮我看下中兴公司客户在ERP系统中总共的下了多少订单，利润是多少，另外对应多少笔出货单'],
    ['orders', '订单分析', '查询中兴公司在 ERP 中的订单数量'],
    ['shipments', '出货查询', '查询中兴公司在 ERP 中有多少笔出货单'],
  ];
  return `${integrationStepper()}<div class="integration-command-grid"><section class="integration-goal-card"><div class="integration-section-head"><div><span class="mini-label">任务描述</span><h3>描述你的业务目标</h3><p>无需选择模型、Agent 或工具，系统会生成并校验执行计划。</p></div><span class="badge success" title="AUTO DAG">自动编排</span></div><div class="integration-goal-examples"><span>快速开始</span>${examples.map(([id, label, goal]) => `<button type="button" data-action="integration-goal-example" data-example="${id}" data-goal="${esc(goal)}">${label}</button>`).join('')}</div><form id="integration-task-form" class="form-stack"><label class="integration-goal-input"><span>业务任务</span><textarea name="goal" rows="3" required placeholder="例如：查询中兴公司在 ERP 中的订单、利润和出货单">${esc(state.integrationGoal ?? examples[0][2])}</textarea></label><div class="integration-goal-footer"><span>${icon('info')} 主体不明确或存在多条结果时会要求澄清，不会猜测。</span><div><button type="button" class="btn" data-action="preview-integration">${icon('layers')} 预览执行计划</button><button type="submit" class="btn btn-primary">${icon('play')} 执行真实任务</button></div></div></form></section>${integrationPreparation()}</div>${integrationRunMarkup(state.integrationRun)}${state.integrationRun ? `<details class="integration-plan-disclosure"><summary>${icon('layers')} 查看本次执行计划 <span>${state.integrationPlan?.steps?.length ?? 0} 个步骤</span></summary>${integrationPlanMarkup(state.integrationPlan)}</details>` : integrationPlanMarkup(state.integrationPlan)}`;
}
function integrationCatalogWorkspace() {
  const data = state.integrationCatalog; const items = data.items;
  const filters = filterBar('integration', [{ type: 'search', name: 'query', label: '搜索集成能力', placeholder: '搜索服务、模块、接口或能力编码' }, { name: 'status', label: '全部状态', options: [['allowed', '当前用户可调用'], ['credential', '已配置本人凭证']] }], items.length, data.total ?? items.length);
  return `<section class="integration-catalog-view"><div class="integration-section-head"><div><span class="mini-label">能力目录</span><h3>可用能力</h3><p>统一来自“接口接入”的服务 → 模块 → 接口。</p></div><button class="btn btn-sm" data-action="integration-tab" data-tab="task">${icon('chevron')} 返回任务工作台</button></div>${filters}${items.length ? `<div class="integration-capability-grid">${items.map(item => `<article class="card integration-capability"><div><span class="badge ${item.allowed ? 'success' : 'danger'}">${item.allowed ? '可调用' : '无权限'}</span>${badge(item.credential.configured ? 'success' : 'unknown', item.credential.configured ? '已认证' : '待认证')}</div><strong>${esc(item.name)}</strong><small>${esc(item.service.name)} → ${esc(item.module.name)}</small><code>${esc(item.capability)}</code><p>${esc(item.method)} ${esc(item.path)} · ${esc(item.entity)} / ${esc(item.operation)}</p></article>`).join('')}</div>` : `<section class="card">${empty('没有匹配的集成能力', '请调整筛选条件，或先在接口接入中启用集成语义。', 'search')}</section>`}${listPager('integration', { ...data, items })}</section>`;
}
function renderIntegrationWorkspace() {
  const view = integrationView(); const count = state.integrationCatalog?.total ?? state.integrationCatalog?.items?.length ?? 0;
  main.innerHTML = `${pageHead('CROSS-SYSTEM ORCHESTRATION', '集成任务', '用自然语言描述目标，预览并执行受控的跨系统任务。', `<button class="btn ${view.tab === 'catalog' ? 'btn-primary' : ''}" data-action="integration-tab" data-tab="catalog">${icon('layers')} 能力目录 <span class="nav-count">${count}</span></button>`)}<div class="integration-view-tabs" role="tablist"><button role="tab" aria-selected="${view.tab === 'task'}" class="${view.tab === 'task' ? 'active' : ''}" data-action="integration-tab" data-tab="task">${icon('play')} 任务工作台</button><button role="tab" aria-selected="${view.tab === 'catalog'}" class="${view.tab === 'catalog' ? 'active' : ''}" data-action="integration-tab" data-tab="catalog">${icon('layers')} 能力目录 <span>${count}</span></button></div>${view.tab === 'catalog' ? integrationCatalogWorkspace() : integrationTaskWorkspace()}`;
}
async function renderIntegration(renderId) {
  const filter = filtersFor('integration'); const data = await api(`/api/integration/catalog?${listParams('integration', filter)}`); if (renderId !== state.renderId) return;
  state.integrationCatalog = data; integrationView(); renderIntegrationWorkspace();
}
function serviceAuthStatus(credential) {
  if (!credential?.configured) return ['unknown', '未配置'];
  if (credential.lastTestStatus === 'failed') return ['danger', '认证失败'];
  if (credential.lastTestStatus === 'ready') return ['success', '认证正常'];
  return ['info', '已保存待测试'];
}
async function renderServiceAuth(renderId) {
  const data = await api('/api/integration/catalog'); if (renderId !== state.renderId) return; state.serviceAuthCatalog = data;
  const services = data.services.filter(service => data.items.some(item => item.service.id === service.id)).map(service => ({ ...service, capabilities: data.items.filter(item => item.service.id === service.id), credential: data.items.find(item => item.service.id === service.id)?.credential ?? { configured: false, status: 'missing' } }));
  const filter = filtersFor('serviceAuth');
  const visible = services.filter(service => queryMatch(filter.query, service.name, service.code, service.base_url) && (filter.status === 'all' || filter.status === 'configured' && service.credential.configured || filter.status === 'missing' && !service.credential.configured || filter.status === 'failed' && service.credential.lastTestStatus === 'failed'));
  const paged = clientListPage('serviceAuth', visible);
  const filters = filterBar('serviceAuth', [{ type: 'search', name: 'query', label: '搜索服务认证', placeholder: '搜索服务名称、编码或地址' }, { name: 'status', label: '全部认证状态', options: [['configured', '已配置'], ['missing', '未配置'], ['failed', '认证失败']] }], visible.length, services.length);
  const configured = services.filter(service => service.credential.configured).length; const failed = services.filter(service => service.credential.lastTestStatus === 'failed').length;
  main.innerHTML = `${pageHead('SERVICE AUTHENTICATION', '服务认证', '集中管理当前用户在各外部服务中的本人凭证。密码与 Token 不回显，Agent 仅在权限内通过服务端使用。')}
    <section class="metrics-grid service-auth-metrics"><div class="card metric-card"><span class="metric-value">${services.length}</span><span class="metric-label">需要认证的服务</span><div class="metric-foot">统一来自服务目录</div></div><div class="card metric-card"><span class="metric-value">${configured}</span><span class="metric-label">本人已配置</span><div class="metric-foot">凭证按用户隔离</div></div><div class="card metric-card"><span class="metric-value">${failed}</span><span class="metric-label">认证异常</span><div class="metric-foot">可重新测试或更新凭证</div></div></section>
    <div class="inline-notice service-auth-notice">${icon('shield')} 每个用户只能维护自己的凭证。保存、测试和删除都会写入审计；凭证不会发送给大模型。</div>${filters}
    ${paged.total ? `<section class="service-auth-grid">${paged.items.map(service => { const [type, label] = serviceAuthStatus(service.credential); return `<article class="card service-auth-card"><div class="service-auth-card-head"><span class="agent-avatar">${icon('shield')}</span><div><strong>${esc(service.name)}</strong><small>${esc(service.code)} · ${service.capabilities.length} 项集成能力</small></div>${badge(type, label)}</div><dl class="detail-grid"><dt>服务地址</dt><dd class="mono">${esc(service.base_url || '由服务连接器配置')}</dd><dt>最近测试</dt><dd>${date(service.credential.lastTestedAt)}</dd><dt>Token 有效期</dt><dd>${date(service.credential.tokenExpiresAt)}</dd></dl><div class="service-auth-card-actions"><button class="btn btn-sm btn-primary" data-action="integration-credential" data-id="${esc(service.id)}">${icon('shield')} ${service.credential.configured ? '更新凭证' : '配置凭证'}</button>${service.credential.configured ? `<button class="btn btn-sm" data-action="test-integration-credential" data-id="${esc(service.id)}">${icon('refresh')} 测试认证</button><button class="btn btn-sm btn-danger" data-action="delete-integration-credential" data-id="${esc(service.id)}">${icon('trash')} 删除</button>` : ''}</div></article>`; }).join('')}</section>` : `<section class="card">${empty('没有匹配的服务', '请调整搜索关键词或认证状态。', 'search')}</section>`}${listPager('serviceAuth', { ...paged, items: paged.items })}`;
}

function openIntegrationCredential(serviceId) {
  const service = (state.serviceAuthCatalog ?? state.integrationCatalog)?.services.find(item => item.id === serviceId);
  const legacyDemo = state.bootstrap?.demoMode && serviceId === 'service-legacy';
  openModal('配置本人服务认证', `<form id="integration-credential-form" data-id="${esc(serviceId)}" class="form-stack"><div class="inline-notice">${icon('shield')} 凭证属于当前登录用户 ${esc(state.user.displayName)}，不会共享给其他人员或写入模型上下文。保存后会立即执行真实登录测试。</div><label>服务<input value="${esc(service?.name ?? serviceId)}" disabled></label><label>服务账号<input name="username" required autocomplete="username" ${legacyDemo ? 'value="admin"' : ''}></label><label>服务密码<input name="password" type="password" required autocomplete="current-password" ${legacyDemo ? 'value="admin123"' : ''}></label>${legacyDemo ? '<span class="field-hint">本地演示 ERP 管理员：admin / admin123。仅用于演示，请勿填写生产密码。</span>' : ''}<div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn btn-primary" type="submit">${icon('check')} 加密保存并测试</button></div></form>`, 'USER-OWNED CREDENTIAL');
}
async function openIntegrationEvidence(runId) {
  const data = await api(`/api/integration/runs/${runId}/evidence`); openModal('跨系统执行证据', integrationEvidenceMarkup(data), 'REQUEST & RESPONSE EVIDENCE', true);
}

async function renderChat(renderId) {
  const [sessionData, knowledgeData] = await Promise.all([api('/api/ai/sessions'), api('/api/knowledge-bases')]); const sessions = sessionData.items; if (renderId !== state.renderId) return;
  const visibleSessions = sessions.filter(item => state.user.role === 'admin' || item.userId === state.user.id); const sessionPage = clientListPage('chat', visibleSessions);
  state.knowledgeBases = knowledgeData.items; state.chatSessions = visibleSessions; if (!visibleSessions.some(item => item.id === state.chatSessionId)) state.chatSessionId = visibleSessions[0]?.id ?? null;
  if (!visibleSessions.length && can('chat.session.create') && state.chatAutoCreate !== false && !state.chatAutoCreating) {
    state.chatAutoCreating = true; try { await createChatSession(); } finally { state.chatAutoCreating = false; } return;
  }
  const current = visibleSessions.find(item => item.id === state.chatSessionId); let messages = [];
  if (current) { try { messages = (await api(`/api/ai/sessions/${current.id}/messages`)).items; } catch (error) { if (error.code !== 'SESSION_ACCESS_DENIED') throw error; state.chatSessionId = null; } }
  if (renderId !== state.renderId) return; state.chatMessages = messages;
  main.innerHTML = `${pageHead('AI CONVERSATION', 'AI 会话', '通过对话完成任务，并查看知识检索、上下文压缩、记忆和工具执行证据。', can('chat.session.create') ? `<button class="btn btn-primary" data-action="new-chat-session">${icon('plus')} 新建会话</button>` : '')}<div class="chat-layout"><aside class="card chat-session-panel"><div class="card-head"><h2>会话</h2><span class="badge neutral">${sessionPage.total}</span></div><div class="chat-session-list">${sessionPage.items.length ? sessionPage.items.map(item => `<div class="chat-session-item ${item.id === state.chatSessionId ? 'active' : ''}" ><button class="chat-session-select" data-action="select-chat" data-id="${esc(item.id)}"><strong>${esc(item.title)}</strong><small>${esc(agentName(item.agentId))} · ${item.knowledgeBaseIds.length} 个知识库</small><span>v${item.contextVersion}</span></button>${can('chat.session.delete') ? `<button class="chat-session-delete icon-btn" data-action="delete-chat-session" data-id="${esc(item.id)}" aria-label="删除会话 ${esc(item.title)}">${icon('trash')}</button>` : ''}</div>`).join('') : '<p class="muted">暂无会话，点击“新建会话”开始。</p>'}</div>${listPager('chat', { ...sessionPage, items: sessionPage.items })}</aside><section class="card chat-workspace">${current ? `<div class="chat-header"><div><strong>${esc(current.title)}</strong><small>默认模型统一入口 · ${esc(current.routingReason ?? '自动路由')} · 自动压缩</small></div><div><button class="btn btn-sm" data-action="chat-memory" data-id="${esc(current.id)}">${icon('database')} 记忆</button></div></div><div class="chat-messages">${messages.map(message => `<article class="chat-message ${message.role}"><div class="chat-message-role">${message.role === 'user' ? icon('user') : icon('bot')}<span>${message.role === 'user' ? '你' : esc(agentName(current.agentId))}</span><small>${date(message.createdAt)}</small></div><div class="chat-message-content">${esc(message.content)}</div>${message.runId ? `<button class="chat-evidence-link" data-action="chat-evidence" data-id="${esc(message.runId)}">${icon('eye')} 查看运行与引用证据</button>` : ''}</article>`).join('') || empty('开始第一个任务', 'Agent 会根据任务检索知识库并调用权限内工具。', 'bot')}</div><form id="chat-message-form" class="chat-composer"><textarea name="content" required aria-label="会话消息内容" placeholder="你可以先问“你能做什么”，或直接下发业务任务"></textarea><div><span>知识检索、精排和工具权限将在每次任务中独立执行</span><button class="btn btn-primary" type="submit">${icon('play')} 发送任务</button></div></form>` : empty('创建 AI 会话', '直接输入问题，系统自动匹配知识和工具。', 'bot')}</section></div>`;
}
async function pollChatRun(runId) {
  state.chatPolls ??= new Map(); if (state.chatPolls.get(runId)) return; state.chatPolls.set(runId, true);
  try {
    const run = await api(`/api/ai/runs/${runId}`);
    if (['queued', 'running'].includes(run.status)) { setTimeout(() => { state.chatPolls.delete(runId); pollChatRun(runId); }, 600); return; }
    if (state.route === 'chat') await renderRoute();
    toast(run.status === 'completed' ? 'Agent 已完成任务' : 'Agent 任务未成功', run.status === 'completed' ? '可查看检索、上下文和工具执行证据。' : run.error, run.status === 'completed' ? 'success' : 'error');
  } finally { state.chatPolls.delete(runId); }
}
function chatEvidenceContent(data) {
  const tab = state.chatEvidenceTab ?? 'timeline';
  const tabs = `<div class="segmented">${[['timeline','运行时间线'],['context','上下文'],['retrieval','知识引用'],...(data.integration ? [['integration','跨系统调用']] : [])].map(([key,label]) => `<button class="${tab === key ? 'active' : ''}" data-action="chat-evidence-tab" data-tab="${key}">${label}</button>`).join('')}</div>`;
  let content;
  if (tab === 'context') content = data.snapshot ? `<dl class="detail-grid"><dt>上下文哈希</dt><dd class="mono">${esc(data.snapshot.contextHash)}</dd><dt>Token 预算</dt><dd>${pretty(data.snapshot.tokenBudget)}</dd><dt>摘要</dt><dd>${data.snapshot.summaryIds.length} 个</dd><dt>记忆对象</dt><dd>${data.snapshot.memoryObjectIds.length} 个</dd></dl><details class="json-details" open><summary>查看实际模型上下文</summary><pre>${esc(data.snapshot.prompt)}</pre></details>` : empty('暂无上下文快照', '任务尚未进入模型规划阶段。', 'layers');
  else if (tab === 'retrieval') content = data.retrieval.length ? `<div class="retrieval-list">${data.retrieval.map(item => `<article class="retrieval-item"><div><strong>[知识 ${item.finalRank}] ${esc(item.documentName)}</strong><span class="badge info">精排 ${item.rerankScore}</span></div><small>向量 ${item.vectorScore} · 关键词 ${item.keywordScore}</small><p>${esc(item.content)}</p></article>`).join('')}</div>` : empty('本次没有知识召回', '该任务可能只使用会话上下文或工具。', 'search');
  else if (tab === 'integration') content = integrationEvidenceMarkup(data.integration);
  else content = `<div class="run-timeline">${data.events.map(event => `<div class="run-timeline-item"><span></span><div><strong>${esc(event.stage)} · ${esc(event.type)}</strong><small>${date(event.createdAt)}</small><pre>${pretty(event.payload)}</pre></div></div>`).join('')}</div>`;
  return `${tabs}<div style="margin-top:16px">${content}</div>`;
}
async function openChatEvidence(runId) {
  const data = await api(`/api/ai/runs/${runId}/evidence`); state.chatEvidence = data; state.chatEvidenceRun = runId; state.chatEvidenceTab ??= 'timeline'; if (state.chatEvidenceTab === 'integration' && !data.integration) state.chatEvidenceTab = 'timeline';
  openModal('AI 运行与引用证据', chatEvidenceContent(data), 'CONTEXT & EVIDENCE', true);
}
async function openChatMemory(sessionId) {
  const data = await api(`/api/ai/sessions/${sessionId}/memory`);
  openModal('会话记忆对象', `<div class="inline-notice">${icon('info')} 重复出现的对象会自动激活。缓存命中前仍会检查会话权限和 TTL。</div><div class="memory-list">${data.items.map(item => `<article class="memory-item"><div><strong>${esc(item.canonicalKey)}</strong><small>${esc(item.objectType)} · ${item.status} · v${item.version}</small></div><p>${esc(item.value.text ?? '')}</p><div><span>出现 ${item.occurrenceCount} 次 · 复用 ${item.hitCount} 次 · ${date(item.expiresAt)} 到期</span><button class="icon-btn danger" data-action="delete-memory" data-session="${esc(sessionId)}" data-id="${esc(item.id)}" aria-label="删除记忆">${icon('trash')}</button></div></article>`).join('') || empty('暂无记忆对象', '重复提及客户号、项目号或明确要求记住信息后会生成。', 'database')}</div>`, 'CONVERSATION MEMORY', true);
}
const toolStatusMeta = { temporary_active: ['临时可用', 'info'], pending_approval: ['等待审批', 'warning'], project_active: ['项目常用', 'success'], suspended: ['已停用', 'unknown'], rejected: ['已驳回', 'danger'], deprecated: ['已废弃', 'unknown'] };
function toolActionButtons(tool) {
  const buttons = [`<button class="btn btn-sm" data-action="execute-tool" data-id="${esc(tool.id)}">${icon('play')} 调用</button>`, `<button class="btn btn-sm" data-action="tool-upgrades" data-id="${esc(tool.id)}">${icon('audit')} 记录</button>`];
  if (can('tool.manage')) buttons.push(`<button class="btn btn-sm" data-action="new-tool-version" data-id="${esc(tool.id)}">${icon('plus')} 新版本</button>`);
  if (tool.status === 'pending_approval' && can('tool.approve')) {
    buttons.push(`<button class="btn btn-sm btn-primary" data-action="tool-transition" data-transition="approve" data-id="${esc(tool.id)}">${icon('check')} 通过</button>`);
    buttons.push(`<button class="btn btn-sm btn-danger" data-action="tool-transition" data-transition="reject" data-id="${esc(tool.id)}">${icon('x')} 驳回</button>`);
  }
  if (['temporary_active', 'project_active'].includes(tool.status) && can('tool.manage')) buttons.push(`<button class="btn btn-sm btn-danger" data-action="tool-transition" data-transition="suspend" data-id="${esc(tool.id)}">${icon('x')} 停用</button>`);
  if (tool.status === 'project_active' && can('tool.manage')) buttons.push(`<button class="btn btn-sm" data-action="tool-transition" data-transition="deprecate" data-id="${esc(tool.id)}">废弃</button>`);
  return buttons.join('');
}
async function renderTools(renderId) {
  const filter = filtersFor('tools'); const params = listParams('tools', filter); const data = await api(`/api/tools?${params}`); if (renderId !== state.renderId) return; state.tools = data.items;
  const items = data.items;
  const filters = filterBar('tools', [{ type: 'search', name: 'query', label: '搜索工具', placeholder: '搜索名称、标识或项目' }, { name: 'status', label: '全部状态', options: Object.entries(toolStatusMeta).map(([value, [label]]) => [value, label]) }, { name: 'scope', label: '全部范围', options: [['temporary', '临时工具'], ['project', '项目工具']] }], items.length, data.total ?? items.length);
  main.innerHTML = `${pageHead('TOOL LIFECYCLE', '工具池', '临时工具按版本统计使用量，达到阈值后经管理员审批升级为项目级工具。', can('tool.create') ? `<button class="btn btn-primary" data-action="new-tool">${icon('plus')} 登记工具</button>` : '')}${filters}${items.length ? `<section class="knowledge-grid">${items.map(tool => { const [statusLabel, statusType] = toolStatusMeta[tool.status] ?? [tool.status, 'unknown']; const stats = tool.stats ?? {}; return `<article class="card knowledge-card"><div class="knowledge-card-head"><span class="agent-avatar">${icon('plug')}</span><div><strong>${esc(tool.name)}</strong><small>${esc(tool.toolKey)} · v${tool.version}</small></div>${badge(statusType, statusLabel)}</div><p>${esc(tool.description || '暂无描述')}</p><div class="knowledge-stats"><span><strong>${stats.callCount ?? 0}</strong><small>调用</small></span><span><strong>${stats.successCount ?? 0}</strong><small>成功</small></span><span><strong>${stats.distinctSessionCount ?? 0}</strong><small>会话</small></span></div><div class="knowledge-model"><span>${icon('layers')} ${esc(tool.projectId)}</span><small>${esc(tool.manifest?.interfaceCode ?? '')}</small></div><div class="model-provider-actions">${toolActionButtons(tool)}</div></article>`; }).join('')}</section>` : `<section class="card">${empty('暂无匹配工具', '登记新工具或在 AI 会话中让 Agent 提议创建工具。', 'plug')}</section>`}${listPager('tools', { ...data, items })}`;
}
function openToolModal() {
  openModal('登记临时工具', `<form id="tool-form" class="form-stack"><div class="inline-notice">${icon('shield')} 当前仅支持将已注册接口封装为工具，避免 Agent 直接创建任意可执行代码。</div><div class="form-grid"><label>工具名称<input name="name" required placeholder="客户查询工具"></label><label>工具标识<input name="toolKey" required pattern="[a-zA-Z][a-zA-Z0-9_.\\-]{2,}" placeholder="tool_customer_read"></label><label>所属项目<input name="projectId" value="project-default" required></label><label>所属 Agent<select name="agentId" required>${state.bootstrap.agents.filter(agent => agent.status === 'active').map(agent => `<option value="${agent.id}">${esc(agent.name)}</option>`).join('')}</select></label><label>关联接口<select name="interfaceCode">${state.bootstrap.interfaces.map(item => `<option value="${item.code}">${esc(item.code)} · ${esc(item.name)}</option>`).join('')}</select></label><label>风险等级<select name="riskLevel">${baseOptions('risk_level', true).map(([code,name]) => `<option value="${code}">${esc(name)} · ${code}</option>`).join('')}</select></label><label class="span-2">描述<textarea name="description" placeholder="说明用途、输入输出和适用范围"></textarea></label></div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn btn-primary" type="submit">${icon('check')} 登记为临时工具</button></div></form>`, 'TEMPORARY TOOL');
}
function openToolExecuteModal(toolId) {
  const tool = state.tools.find(item => item.id === toolId);
  openModal(`调用 ${tool.name}`, `<form id="tool-execute-form" data-id="${esc(toolId)}" class="form-stack"><label>执行 Agent<select name="agentId">${state.bootstrap.agents.filter(agent => agent.status === 'active').map(agent => `<option value="${agent.id}" ${agent.id === tool.createdByAgentId ? 'selected' : ''}>${esc(agent.name)}</option>`).join('')}</select><span class="field-hint">临时工具仅允许创建它的 Agent 调用；Gateway 会再次校验接口权限。</span></label><label>会话 ID（用于统计）<input name="sessionId" value="${esc(state.chatSessionId ?? '')}" placeholder="可选"></label><label>输入参数 JSON<textarea name="inputJson" style="min-height:140px">{}</textarea></label><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn btn-primary" type="submit">${icon('play')} 执行工具</button></div></form><div id="tool-execute-result"></div>`, 'TOOL EXECUTION', true);
}
function openToolTransitionModal(toolId, action) {
  const tool = state.tools.find(item => item.id === toolId); const labels = { approve: '审批通过', reject: '驳回升级', suspend: '停用工具', deprecate: '废弃工具' };
  openModal(`${labels[action]} · ${tool.name}`, `<form id="tool-transition-form" data-id="${esc(toolId)}" data-transition="${action}" class="form-stack"><div class="inline-notice ${action === 'approve' ? 'success' : 'danger'}">${icon('warning')} 当前状态：${esc(tool.status)}。操作会写入工具升级记录。</div><label>审批/操作说明<textarea name="comment" placeholder="记录判断依据"></textarea></label><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn ${action === 'approve' ? 'btn-primary' : 'btn-danger'}" type="submit">确认${labels[action]}</button></div></form>`, 'TOOL LIFECYCLE');
}
function openToolVersionModal(toolId) {
  const tool = state.tools.find(item => item.id === toolId);
  openModal(`创建 ${tool.toolKey} 新版本`, `<form id="tool-version-form" data-id="${esc(toolId)}" class="form-stack"><label>版本名称<input name="name" value="${esc(tool.name)} v${tool.version + 1}" required></label><label>关联接口<select name="interfaceCode">${state.bootstrap.interfaces.map(item => `<option value="${item.code}" ${item.code === tool.manifest?.interfaceCode ? 'selected' : ''}>${esc(item.code)} · ${esc(item.name)}</option>`).join('')}</select></label><label>风险等级<select name="riskLevel">${baseOptions('risk_level', true).map(([code,name]) => `<option value="${code}" ${code === tool.riskLevel ? 'selected' : ''}>${esc(name)} · ${code}</option>`).join('')}</select></label><label>描述<textarea name="description">${esc(tool.description)}</textarea></label><div class="inline-notice">${icon('info')} 新版本会重新成为临时工具并独立统计，原项目版本不受影响。</div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button class="btn btn-primary" type="submit">创建临时版本</button></div></form>`, 'TOOL VERSION');
}
async function openToolUpgrades(toolId) {
  const data = await api(`/api/tools/${toolId}/upgrades`);
  openModal('工具状态与升级记录', `<div class="run-timeline">${data.items.map(item => `<div class="run-timeline-item"><span></span><div><strong>${esc(item.fromStatus)} → ${esc(item.toStatus)}</strong><small>${date(item.createdAt)} · ${esc(item.reviewedBy ?? item.requestedBy)}</small><p>${esc(item.reviewComment ?? '')}</p><pre>${pretty(item.trigger)}</pre></div></div>`).join('') || empty('暂无状态记录', '工具达到阈值或管理员操作后会生成记录。', 'audit')}</div>`, 'TOOL AUDIT', true);
}
async function renderAudit(renderId) {
  state.auditPage ??= 1; state.auditPageSize = FIXED_LIST_PAGE_SIZE;
  const filter = filtersFor('audit'); const params = new URLSearchParams({ page: String(state.auditPage), pageSize: String(state.auditPageSize) });
  for (const key of ['query', 'decision', 'actorType', 'interfaceQuery', 'agentId', 'from', 'to']) { const value = filter[key]; if (value && value !== 'all') params.set(key, value); }
  const data = await api(`/api/audit?${params}`); if (renderId !== state.renderId) return;
  state.audits = data.items; state.auditPage = data.page; state.auditPageSize = data.pageSize; state.auditPageCount = data.pageCount; state.auditTotal = data.total;
  const auditFilterBar = filterBar('audit', [{ type: 'search', name: 'query', label: '搜索审计', placeholder: '搜索请求、任务、主体、接口或原因' }, { name: 'decision', label: '全部决策', options: baseOptions('audit_decision') }, { name: 'actorType', label: '全部主体', options: baseOptions('actor_type') }, { type: 'search', name: 'interfaceQuery', label: '接口模糊搜索', placeholder: '接口名称或编码，如：新增资产 / asset.cre' }, { name: 'agentId', label: '全部 Agent', options: state.bootstrap.agents.map(agent => [agent.id, agent.name]) }, { type: 'date', name: 'from', label: '开始日期' }, { type: 'date', name: 'to', label: '结束日期' }], data.items.length, data.total);
  const pagination = `<div class="pagination"><span>第 ${data.page} / ${data.pageCount} 页 · 共 ${data.total} 条 · 本页 ${data.items.length} 条</span><div><span class="fixed-page-size">每页 ${FIXED_LIST_PAGE_SIZE} 条</span><button class="btn btn-sm" data-action="audit-page" data-page="${data.page - 1}" ${data.page <= 1 ? 'disabled' : ''}>上一页</button><button class="btn btn-sm" data-action="audit-page" data-page="${data.page + 1}" ${data.page >= data.pageCount ? 'disabled' : ''}>下一页</button></div></div>`;
  main.innerHTML = `${pageHead('AUDIT & EVIDENCE', '审计中心', '按决策、主体、接口、Agent 和日期范围组合筛选真实审计证据。', `<button class="btn" data-action="refresh-route">${icon('refresh')} 刷新审计</button>`)}${auditFilterBar}<section class="card"><div class="card-head"><div><h2>审计记录</h2><p>共 ${data.total} 条 · 本页 ${data.items.length} 条 · 服务端分页查询</p></div><span class="badge neutral">只读证据视图</span></div>${data.items.length ? auditTable(data.items, 'audit-table-scroll') : empty('没有符合筛选条件的审计记录', '请调整日期、主体、接口名称或关键词。', 'audit')}${pagination}</section>`;
}
function orgTypeLabel(type) { return ({ group: '集团', company: '公司', department: '部门', team: '团队' })[type] ?? type; }
function organizationOptions(selected = null) { const current = selected ?? state.organizationView?.selectedOrgId ?? 'dept-root'; return (state.organization?.orgs ?? []).map(org => `<option value="${esc(org.id)}" ${org.id === current ? 'selected' : ''}>${esc(org.path)} · ${esc(org.name)}</option>`).join(''); }
function roleOptions(selected = null) { const current = selected ?? 'role-department-member'; return (state.iam?.allRoles ?? state.bootstrap?.roles ?? []).map(role => `<option value="${esc(role.id)}" ${role.id === current ? 'selected' : ''}>${esc(role.name)} · ${esc(role.code)}</option>`).join(''); }
function organizationTypeOptions(selected) { return [['group', '集团'], ['company', '公司'], ['department', '部门'], ['team', '团队']].map(([value, label]) => `<option value="${value}" ${value === selected ? 'selected' : ''}>${label}</option>`).join(''); }
function orgView() {
  state.organizationView ??= { selectedOrgId: 'dept-root', expanded: new Set(state.organization?.orgs.map(org => org.id) ?? ['dept-root']), query: '', type: 'all', tab: 'overview', editor: null };
  if (!state.organizationView.expanded) state.organizationView.expanded = new Set(state.organization.orgs.map(org => org.id));
  if (!state.organization.orgs.some(org => org.id === state.organizationView.selectedOrgId)) state.organizationView.selectedOrgId = state.organization.orgs[0]?.id ?? 'dept-root';
  return state.organizationView;
}
function selectedOrg() { return state.organization.orgs.find(org => org.id === orgView().selectedOrgId) ?? state.organization.orgs[0]; }
function directMembers(orgId) { return state.organization.assignments.filter(item => !item.revoked_at && item.department_id === orgId); }
function directPositions(orgId) { return state.organization.positions.filter(item => item.department_id === orgId); }
function renderOrgTreeNodes() {
  const view = orgView(); const query = view.query.trim().toLowerCase(); const byParent = new Map(); const typed = state.organization.orgs.filter(org => view.type === 'all' || org.org_type === view.type);
  for (const org of state.organization.orgs) { const key = org.parent_id ?? ''; if (!byParent.has(key)) byParent.set(key, []); byParent.get(key).push(org); }
  if (query || view.type !== 'all') return typed.filter(org => !query || `${org.name} ${org.code} ${org.path}`.toLowerCase().includes(query)).map(org => `<div class="org-tree-search-result"><button class="org-tree-node ${org.id === view.selectedOrgId ? 'selected' : ''}" data-action="org-select" data-id="${esc(org.id)}" role="treeitem" aria-selected="${org.id === view.selectedOrgId}"><span class="org-node-icon">${icon(org.org_type === 'group' ? 'layers' : org.org_type === 'team' ? 'user' : 'database')}</span><span><strong>${esc(org.name)}</strong><small><span class="org-type-badge ${org.org_type}">${orgTypeLabel(org.org_type)}</span> · ${esc(org.path)}</small></span></button></div>`).join('') || `<div class="org-tree-empty">${icon('search')} 没有找到匹配组织</div>`;
  const renderNode = (org, depth) => {
    const children = byParent.get(org.id) ?? []; const expanded = view.expanded.has(org.id);
    return `<div class="org-tree-branch" role="treeitem" aria-expanded="${children.length ? expanded : 'false'}"><div class="org-tree-row ${org.id === view.selectedOrgId ? 'selected' : ''}" style="--org-depth:${depth}">${children.length ? `<button class="org-tree-toggle" data-action="org-toggle" data-id="${esc(org.id)}" aria-label="${expanded ? '收起' : '展开'}${esc(org.name)}">${icon('chevron', expanded ? 'expanded' : '')}</button>` : '<span class="org-tree-spacer"></span>'}<button class="org-tree-node ${org.id === view.selectedOrgId ? 'selected' : ''}" data-action="org-select" data-id="${esc(org.id)}" aria-selected="${org.id === view.selectedOrgId}"><span class="org-node-icon">${icon(org.org_type === 'group' ? 'layers' : org.org_type === 'team' ? 'user' : 'database')}</span><span><strong>${esc(org.name)}</strong><small><span class="org-type-badge ${org.org_type}">${orgTypeLabel(org.org_type)}</span> · ${esc(org.code)}</small></span><span class="org-node-count">${directMembers(org.id).length}</span></button>${can('iam.department.manage') ? `<span class="org-node-actions"><button data-action="org-add-child" data-id="${esc(org.id)}" title="新增下级" aria-label="在${esc(org.name)}下新增">＋</button><button data-action="org-edit" data-id="${esc(org.id)}" title="编辑组织" aria-label="编辑${esc(org.name)}">✎</button></span>` : ''}</div>${children.length && expanded ? `<div class="org-tree-children" role="group">${children.map(child => renderNode(child, depth + 1)).join('')}</div>` : ''}</div>`;
  };
  return (byParent.get('') ?? []).map(org => renderNode(org, 0)).join('');
}
function organizationStats() {
  const pending = state.organization.requests.filter(item => item.status === 'PENDING').length;
  return `<div class="org-stat-grid"><button class="org-stat-card" data-action="org-tab" data-tab="overview"><span>${icon('layers')}</span><div><strong>${state.organization.orgs.length}</strong><small>组织节点</small></div><em>任意层级</em></button><button class="org-stat-card" data-action="org-tab" data-tab="people"><span>${icon('user')}</span><div><strong>${state.organization.positions.length}</strong><small>岗位数量</small></div><em>岗位角色分离</em></button><button class="org-stat-card" data-action="org-tab" data-tab="people"><span>${icon('user')}</span><div><strong>${state.organization.assignments.filter(item => !item.revoked_at).length}</strong><small>任职关系</small></div><em>支持跨部门</em></button><button class="org-stat-card ${pending ? 'attention' : ''}" data-action="org-tab" data-tab="approvals"><span>${icon('audit')}</span><div><strong>${pending}</strong><small>待审批变更</small></div><em>${pending ? '需要处理' : '全部已处理'}</em></button></div>`;
}
function orgWorkspaceHeader(org) {
  const path = state.organization.orgs.filter(item => org.path?.startsWith(item.path ?? '__'));
  return `<div class="org-workspace-head"><div class="org-identity"><span class="org-identity-icon">${icon(org.org_type === 'group' ? 'layers' : org.org_type === 'team' ? 'user' : 'database')}</span><div><span class="mini-label">${esc(orgTypeLabel(org.org_type))} · ${esc(org.code)}</span><h2>${esc(org.name)}</h2><p>${esc(org.path)}</p></div></div><div class="org-workspace-actions"><span class="org-version">v${org.version}</span>${can('iam.department.manage') ? `<button class="btn btn-sm" data-action="org-edit" data-id="${esc(org.id)}">${icon('layers')} 编辑组织</button>` : ''}${can('iam.user.assign_role') ? `<button class="btn btn-sm btn-primary" data-action="org-assign">${icon('plus')} 添加成员</button>` : ''}</div></div>`;
}
function orgOverview(org) {
  const members = directMembers(org.id); const positions = directPositions(org.id); const descendants = state.organization.orgs.filter(item => item.id !== org.id && item.path?.startsWith(`${org.path}/`));
  return `<div class="org-detail-grid"><section class="org-detail-card org-detail-wide"><div class="org-card-title"><h3>组织概览</h3><span>${descendants.length} 个下级节点</span></div><div class="org-mini-stats"><div><strong>${members.length}</strong><small>直接成员</small></div><div><strong>${positions.length}</strong><small>直接岗位</small></div><div><strong>${descendants.length}</strong><small>下级组织</small></div></div><dl class="org-definition"><div><dt>组织编码</dt><dd class="mono">${esc(org.code)}</dd></div><div><dt>上级组织</dt><dd>${esc(org.parent_id ?? '根节点')}</dd></div><div><dt>完整路径</dt><dd class="mono">${esc(org.path)}</dd></div><div><dt>数据版本</dt><dd>v${org.version}</dd></div></dl></section><section class="org-detail-card"><div class="org-card-title"><h3>快捷操作</h3><span>作用于当前组织</span></div><div class="org-quick-actions">${can('iam.user.assign_role') ? `<button data-action="org-position-create">${icon('plus')}<span><strong>新建岗位</strong><small>定义职责，再绑定角色</small></span></button><button data-action="org-position-role">${icon('shield')}<span><strong>绑定岗位角色</strong><small>为当前组织岗位配置角色</small></span></button><button data-action="org-batch-grant">${icon('user')}<span><strong>批量授权</strong><small>角色、范围和有效期</small></span></button><button data-action="org-interface-grant">${icon('shield')}<span><strong>角色数据权限</strong><small>接口、字段和数据范围</small></span></button>` : `<p class="muted">当前角色以查看权限为主。</p>`}</div></section><section class="org-detail-card org-detail-wide"><div class="org-card-title"><h3>成员与岗位</h3><button class="btn btn-sm btn-ghost" data-action="org-tab" data-tab="people">查看全部 ${icon('chevron')}</button></div><div class="org-people-preview">${members.length ? members.slice(0, 4).map(member => `<div class="org-person-chip"><span class="avatar avatar-sales">${esc(userName(member.user_id).slice(0, 1))}</span><div><strong>${esc(userName(member.user_id))}</strong><small>${esc(member.position_id ? state.organization.positions.find(position => position.id === member.position_id)?.name ?? member.position_id : '未绑定岗位')}</small></div>${member.is_primary ? badge('active', '主任职') : badge('neutral', '兼职')}</div>`).join('') : ''}${positions.slice(0, 3).map(position => `<div class="org-person-chip"><span class="org-node-icon">${icon('shield')}</span><div><strong>${esc(position.name)}</strong><small>${esc(position.code)} · 岗位</small></div>${badge(position.status)}</div>`).join('')}${!members.length && !positions.length ? `<div class="org-inline-empty">${icon('user')} 当前组织暂无成员和岗位，可点击“添加成员”开始配置。</div>` : ''}</div></section></div>`;
}
function orgPeople(org) {
  const members = directMembers(org.id); const positions = directPositions(org.id);
  return `<div class="org-people-layout"><section class="org-detail-card"><div class="org-card-title"><h3>岗位</h3>${can('iam.user.assign_role') ? `<button class="btn btn-sm" data-action="org-position-create">${icon('plus')} 新建岗位</button>` : ''}</div><div class="org-record-list">${positions.map(position => `<article class="org-record-row"><span class="org-record-icon">${icon('shield')}</span><div><strong>${esc(position.name)}</strong><small class="mono">${esc(position.code)}</small></div>${badge(position.status)}<button class="btn btn-sm btn-ghost" data-action="org-position-role">绑定角色</button></article>`).join('') || `<div class="org-inline-empty">暂无岗位</div>`}</div></section><section class="org-detail-card"><div class="org-card-title"><h3>成员任职</h3><span>${members.length} 人</span></div><div class="org-record-list">${members.map(member => `<article class="org-record-row"><span class="avatar avatar-sales">${esc(userName(member.user_id).slice(0, 1))}</span><div><strong>${esc(userName(member.user_id))}</strong><small>${esc(member.position_id ? state.organization.positions.find(position => position.id === member.position_id)?.name ?? member.position_id : '未绑定岗位')} · ${member.expires_at ? `至 ${date(member.expires_at)}` : '长期'}</small></div>${member.is_primary ? badge('active', '主任职') : badge('neutral', '兼职')}${can('iam.user.assign_role') && !member.is_primary ? `<button class="icon-btn" title="撤销任职" data-action="org-assignment-revoke" data-id="${esc(member.id)}">${icon('x')}</button>` : ''}</article>`).join('') || `<div class="org-inline-empty">暂无任职成员</div>`}</div></section></div>`;
}
function orgPermissions() {
  const grants = state.organization.grants;
  return `<div class="org-detail-grid"><section class="org-detail-card org-detail-wide"><div class="org-card-title"><div><h3>角色接口与数据权限</h3><p>允许逐条合并，显式禁止优先</p></div>${can('iam.permission.assign') ? `<button class="btn btn-sm btn-primary" data-action="org-interface-grant">${icon('plus')} 新增规则</button>` : ''}</div><div class="org-permission-list">${grants.map(grant => `<article class="org-permission-row"><div><strong>${esc(grant.role_id)}</strong><small class="mono">${esc(grant.interface_code)}</small></div><span>${badge(grant.effect)}${badge(grant.record_scope)}</span><div class="org-permission-meta">${grant.expires_at ? `至 ${date(grant.expires_at)}` : '长期'}${grant.fields_json && JSON.parse(grant.fields_json).length ? ` · ${JSON.parse(grant.fields_json).length} 个字段` : ' · 全部字段'}</div></article>`).join('') || '<div class="org-inline-empty">暂无角色接口规则</div>'}</div></section><section class="org-detail-card org-detail-wide"><div class="org-card-title"><div><h3>职责分离</h3><p>互斥权限不能组合授予</p></div>${can('iam.role.manage') ? `<button class="btn btn-sm" data-action="org-sod-create">${icon('plus')} 新增互斥</button>` : ''}</div><div class="org-sod-list">${state.organization.sod.map(rule => `<div class="org-sod-item"><span>${icon('warning')}</span><div><strong>${esc(rule.name)}</strong><small class="mono">${esc(rule.left_permission_code)} ↔ ${esc(rule.right_permission_code)}</small></div>${badge(rule.enabled ? 'active' : 'disabled')}</div>`).join('') || '<div class="org-inline-empty">尚未配置互斥规则</div>'}</div></section></div>`;
}
function orgApprovals() {
  const pending = state.organization.requests.filter(item => item.status === 'PENDING');
  return `<section class="org-detail-card"><div class="org-card-title"><div><h3>待审批变更</h3><p>申请人与审批人必须分离</p></div><span class="badge ${pending.length ? 'warning' : 'success'}">${pending.length} 项</span></div><div class="org-approval-list">${pending.map(item => `<article class="org-approval-card"><div class="org-approval-top"><div><span class="mini-label">${esc(item.request_type)}</span><h4>${esc(item.reason)}</h4></div>${badge(item.risk_level)}</div><div class="org-approval-meta"><span>${icon('user')} ${esc(userName(item.requested_by))}</span><span>${icon('audit')} ${esc(date(item.created_at))}</span></div>${jsonDetails(JSON.parse(item.payload_json), '查看变更内容')}<div class="org-approval-actions">${item.requested_by !== state.user.id && can('iam.role.manage') ? `<button class="btn btn-primary" data-action="org-approve" data-id="${esc(item.id)}">${icon('check')} 批准变更</button><button class="btn" data-action="org-reject" data-id="${esc(item.id)}">拒绝</button>` : '<span class="muted">需要另一位系统管理员审批</span>'}</div></article>`).join('') || `<div class="org-empty-approval">${icon('check')}<h3>所有变更都已处理</h3><p>新的敏感授权申请会出现在这里。</p></div>`}</div></section>`;
}
function orgEffective() {
  const effective = state.organization.effective;
  return `<div class="org-detail-grid"><section class="org-detail-card"><div class="org-card-title"><div><h3>角色来源</h3><p>直接角色与岗位角色合并</p></div><span class="badge info">实时求值</span></div><div class="org-effective-roles">${effective.assignments.map(item => `<div class="org-effective-role"><span>${icon(item.source === 'position' ? 'shield' : 'user')}</span><div><strong>${esc(item.role_id)}</strong><small>${esc(item.scope_type)} · ${esc(item.scope_id ?? '—')}${item.source === 'position' ? ' · 岗位继承' : ' · 直接授权'}</small></div></div>`).join('') || '<div class="org-inline-empty">暂无角色</div>'}</div></section><section class="org-detail-card org-detail-wide"><div class="org-card-title"><div><h3>有效接口与数据范围</h3><p>展示当前登录用户最终允许的接口</p></div></div><div class="org-effective-interfaces">${effective.interfaces.filter(item => item.effect === 'allow').map(item => `<div><code>${esc(item.interfaceCode)}</code>${badge(item.recordScope)}</div>`).join('') || '<div class="org-inline-empty">暂无接口权限</div>'}</div></section></div>`;
}
function openOrgEditor(mode, orgId) {
  const view = orgView(); view.selectedOrgId = orgId; view.editor = { mode, orgId }; renderOrganizationWorkspace();
  requestAnimationFrame(() => $('#org-inline-name')?.focus());
}
function renderOrgEditor() {
  const editor = orgView().editor; if (!editor) return '';
  const editing = editor.mode === 'edit'; const org = selectedOrg();
  const defaultType = editing ? org.org_type : ({ group: 'company', company: 'department', department: 'team', team: 'team' })[org.org_type] ?? 'team';
  return `<form id="org-inline-form" class="org-inline-editor" data-mode="${editor.mode}" data-id="${esc(org.id)}" data-version="${org.version}"><div class="org-inline-editor-head"><strong>${editing ? '编辑组织' : '新增下级组织'}</strong><button type="button" class="icon-btn" data-action="org-editor-cancel" aria-label="取消编辑">${icon('x')}</button></div><p>${editing ? `修改 ${esc(org.name)} 的名称、类型或上级。` : `在“${esc(org.name)}”下创建新组织。`}</p><label>组织名称<input id="org-inline-name" name="name" value="${editing ? esc(org.name) : ''}" required placeholder="输入组织名称"></label><label>组织类型<select name="orgType">${organizationTypeOptions(defaultType)}</select></label><label>上级组织<select name="parentId">${organizationOptions(editing ? org.parent_id : org.id)}</select></label><div class="org-inline-editor-actions"><button type="button" class="btn btn-sm" data-action="org-editor-cancel">取消</button><button type="submit" class="btn btn-sm btn-primary">${editing ? '保存修改' : '创建组织'}</button></div>${editing ? `<small>保存时校验 v${org.version}，防止覆盖其他人的修改。</small>` : ''}</form>`;
}
function renderOrganizationWorkspace() {
  const view = orgView(); const org = selectedOrg(); const manager = can('iam.user.assign_role');
  const tabs = [['overview', '概览'], ['people', '成员与岗位'], ['permissions', '权限规则'], ['approvals', `审批中心 ${state.organization.requests.filter(item => item.status === 'PENDING').length ? `(${state.organization.requests.filter(item => item.status === 'PENDING').length})` : ''}`]];
  const actions = `<button class="btn" data-action="org-effective-open">${icon('shield')} 我的有效权限</button>${manager ? `<button class="btn btn-primary" data-action="org-batch-grant">${icon('user')} 批量授权</button>` : ''}`;
  const content = view.tab === 'people' ? orgPeople(org) : view.tab === 'permissions' ? orgPermissions() : view.tab === 'approvals' ? orgApprovals() : orgOverview(org);
  main.innerHTML = `${pageHead('ORGANIZATION WORKSPACE', '组织与成员', '选择组织后集中管理成员、岗位、角色和权限变更。', actions)}${organizationStats()}<div class="org-shell"><aside class="org-tree-panel"><div class="org-tree-head"><div><h2>组织目录</h2><span>${state.organization.orgs.length} 个节点</span></div>''</div><label class="org-tree-search">${icon('search')}<input id="org-tree-search" type="search" value="${esc(view.query)}" placeholder="搜索组织名称、编码或路径" aria-label="搜索组织"></label><select id="org-type-filter" class="org-type-filter" aria-label="按组织类型筛选"><option value="all" ${view.type === 'all' ? 'selected' : ''}>全部类型</option><option value="group" ${view.type === 'group' ? 'selected' : ''}>集团</option><option value="company" ${view.type === 'company' ? 'selected' : ''}>公司</option><option value="department" ${view.type === 'department' ? 'selected' : ''}>部门</option><option value="team" ${view.type === 'team' ? 'selected' : ''}>团队</option></select><div id="org-tree-nodes" class="org-tree-nodes" role="tree">${renderOrgTreeNodes()}</div>${renderOrgEditor()}${can('iam.department.manage') ? `<button class="org-tree-add" data-action="org-create">${icon('plus')} 新建组织</button>` : ''}<div class="org-tree-footer"><span class="pulse-dot"></span>选中组织后，右侧工作区同步更新</div></aside><section class="org-workspace">${orgWorkspaceHeader(org)}<div class="org-workspace-tabs" role="tablist"><button role="tab" data-route="iam">${icon('user')} 角色与成员</button>${tabs.map(([id, label]) => `<button role="tab" aria-selected="${view.tab === id}" class="${view.tab === id ? 'active' : ''}" data-action="org-tab" data-tab="${id}">${label}</button>`).join('')}</div><div class="org-workspace-content" role="tabpanel">${content}</div></section></div>`;
}
async function renderOrganization(renderId) {
  const manager = can('iam.user.assign_role');
  const [orgs, positions, assignments, requests, grants, effective, sod] = await Promise.all([
    api('/api/iam/orgs'), api('/api/iam/positions'), api('/api/iam/org-assignments'), manager ? api('/api/iam/change-requests') : Promise.resolve({ items: [] }),
    api('/api/iam/role-interface-grants'), api(`/api/iam/effective/${state.user.id}`), manager ? api('/api/iam/sod-rules') : Promise.resolve({ items: [] }),
  ]);
  if (renderId !== state.renderId) return;
  state.organization = { orgs: orgs.items, positions: positions.items, assignments: assignments.items, requests: requests.items, grants: grants.items, effective, sod: sod.items };
  if (!state.iam?.allRoles) { const roles = await api('/api/iam/roles'); state.iam = { ...(state.iam ?? {}), allRoles: roles.items }; }
  orgView(); renderOrganizationWorkspace();
}
document.addEventListener('change', event => { if (event.target.id === 'org-type-filter') { orgView().type = event.target.value; renderOrganizationWorkspace(); } });
document.addEventListener('input', event => {
  if (event.target.id !== 'org-tree-search') return;
  orgView().query = event.target.value; const nodes = document.querySelector('#org-tree-nodes'); if (nodes) nodes.innerHTML = renderOrgTreeNodes();
});
function operationBinding(operation) { return { paramsHash: operation.paramsHash, baseVersion: operation.baseVersion }; }
function operationButtons(operation) {
  const buttons = [`<button class="btn btn-sm" data-action="operation-view" data-id="${esc(operation.id)}">${icon('eye')} 详情</button>`];
  if (operation.state === 'APPROVAL_PENDING' && can('operation.approve', { departmentId: operation.departmentId })) {
    buttons.push(`<button class="btn btn-sm btn-primary" data-action="operation-approve" data-id="${esc(operation.id)}">${icon('check')} 审批</button>`);
    buttons.push(`<button class="btn btn-sm btn-ghost" data-action="operation-reject" data-id="${esc(operation.id)}">拒绝</button>`);
  }
  if (operation.state === 'APPROVED' && operation.userId === state.user.id && can('operation.commit')) buttons.push(`<button class="btn btn-sm btn-primary" data-action="operation-commit" data-id="${esc(operation.id)}">${icon('check')} 提交</button>`);
  if (operation.state === 'SUCCEEDED' && !operation.compensationId && !operation.compensationOf && can('operation.compensate')) buttons.push(`<button class="btn btn-sm" data-action="operation-compensate" data-id="${esc(operation.id)}">${icon('refresh')} 补偿</button>`);
  if (operation.state === 'UNKNOWN' && can('operation.reconcile')) buttons.push(`<button class="btn btn-sm btn-primary" data-action="operation-reconcile" data-id="${esc(operation.id)}">${icon('refresh')} 只读对账</button>`);
  return `<div class="table-actions">${buttons.join('')}</div>`;
}
function openOperationDetail(operation) {
  openModal(`写操作 ${operation.id}`, `<div class="detail-stack"><div class="detail-grid"><div><span>接口</span><strong>${esc(operation.interfaceCode)}</strong></div><div><span>状态</span>${badge(operation.state)}</div><div><span>风险</span><strong>${esc(operation.risk)}</strong></div><div><span>记录版本</span><strong>v${esc(operation.baseVersion)}</strong></div><div><span>审批进度</span><strong>${operation.approvalCount} / ${operation.approvalsRequired}</strong></div><div><span>发起人</span><strong>${esc(userName(operation.userId))}</strong></div></div>${jsonDetails({ input: operation.input, preview: operation.preview, paramsHash: operation.paramsHash, contractVersion: operation.contractVersion }, '预检参数与前后差异')}${jsonDetails(operation.approvals, '审批证据')}${operation.reconciliation ? jsonDetails(operation.reconciliation, '对账证据') : ''}${operation.result ? jsonDetails(operation.result, '执行结果') : ''}<div class="form-actions"><button class="btn" data-action="close-modal">关闭</button>${operationButtons(operation)}</div></div>`, 'WRITE OPERATION', true);
}
function openOperationDryRun() {
  const interfaces = state.bootstrap.interfaces.filter(item => ['create', 'update', 'delete', 'restore'].includes(item.action) && item.enabled && item.connector?.type === 'internal');
  const agents = state.bootstrap.agents.filter(item => item.status === 'active');
  openModal('新建写操作预检', `<form id="operation-dry-run-form" class="form-stack"><label>写接口<select name="interfaceCode" required>${interfaces.map(item => `<option value="${esc(item.code)}" ${item.code === 'customer.delete' ? 'selected' : ''}>${esc(item.name)} · ${esc(item.code)} · ${esc(item.risk)}</option>`).join('')}</select><span class="field-hint">仅列出当前支持真实非执行预检的内部写接口</span></label><label>Agent（可选）<select name="agentId"><option value="">仅使用当前用户身份</option>${agents.map(item => `<option value="${esc(item.id)}">${esc(item.name)}</option>`).join('')}</select></label><label>输入参数 JSON<textarea name="input" class="schema-editor" required spellcheck="false">{
  "id": "CUS-001",
  "expectedVersion": 1
}</textarea><span class="field-hint">修改和删除必须提供 id 与 expectedVersion；新增提供 title、content、departmentId 等合同字段。</span></label><div class="inline-notice">${icon('shield')} Dry Run 只生成预览，不写业务数据。提交前仍会复核权限、参数哈希、记录版本、接口合同和 Agent 版本。</div><div class="form-actions"><button type="button" class="btn" data-action="close-modal">取消</button><button type="submit" class="btn btn-primary">${icon('check')} 执行 Dry Run</button></div></form>`, 'NON-EXECUTING DRY RUN', true);
}
async function renderOperations(renderId) {
  const filter = filtersFor('operations'); const data = await api(`/api/operations?${listParams('operations', filter)}`); if (renderId !== state.renderId) return;
  state.operations = data.items;
  const filters = filterBar('operations', [{ name: 'status', label: '全部状态', options: [['approval_pending', '待审批'], ['approved', '待提交'], ['committing', '提交中'], ['unknown', '待对账'], ['manual_required', '人工处理'], ['succeeded', '已成功'], ['not_executed', '明确未执行'], ['failed', '失败']] }], data.items.length, data.total ?? data.items.length);
  const rows = data.items.map(operation => `<tr><td><div class="cell-title"><span><strong class="mono">${esc(operation.id)}</strong><small>${esc(date(operation.createdAt))}</small></span></div></td><td><span class="mono">${esc(operation.interfaceCode)}</span></td><td>${badge(operation.risk)}</td><td>${badge(operation.state)}</td><td>${esc(userName(operation.userId))}</td><td>${operation.approvalCount} / ${operation.approvalsRequired}</td><td>v${esc(operation.baseVersion)}</td><td>${operationButtons(operation)}</td></tr>`).join('');
  main.innerHTML = `${pageHead('WRITE SAFETY & RECONCILIATION', '写操作中心', '统一完成 Dry Run、审批、提交和 UNKNOWN 只读对账；任何无法确认的结果都会进入人工处理。', `${can('operation.dry_run') ? `<button class="btn btn-primary" data-action="operation-new">${icon('plus')} 新建预检</button>` : ''}<button class="btn" data-action="refresh-route">${icon('refresh')} 刷新</button>`)}${filters}<section class="card"><div class="card-head"><div><h2>写操作与审批证据</h2><p>共 ${data.total ?? data.items.length} 项 · 当前页 ${data.items.length} 项</p></div><span class="badge success" title="FAIL CLOSED">安全拒绝</span></div><div class="table-wrap"><table><thead><tr><th>操作</th><th>接口</th><th>风险</th><th>状态</th><th>发起人</th><th>审批</th><th>版本</th><th>操作</th></tr></thead><tbody>${rows || `<tr><td colspan="8">${empty('暂无写操作', '点击“新建预检”开始一个不会直接写入业务数据的 Dry Run。', 'shield')}</td></tr>`}</tbody></table></div>${listPager('operations', data)}</section>`;
}
async function handleOperationAction(action, button) {
  if (action === 'operation-new') { openOperationDryRun(); return; }
  const operationId = button.dataset.id; let operation = state.operations.find(item => item.id === operationId);
  if (action === 'operation-view') { operation ??= await api(`/api/operations/${operationId}`); openOperationDetail(operation); return; }
  if (action === 'operation-reject' && !window.confirm('确认拒绝该写操作？拒绝后需要重新 Dry Run。')) return;
  if (action === 'operation-commit' && !window.confirm('确认严格按照预检参数提交该写操作？')) return;
  if (action === 'operation-compensate') {
    await busy(button, async () => {
      const prepared = await api(`/api/operations/${operationId}:compensate`, { method: 'POST', body: {} });
      closeModal(); await renderRoute(); openOperationDetail(prepared); toast('补偿预检已创建', `${operationId} → ${prepared.id}`);
    });
    return;
  }
  await busy(button, async () => {
    operation ??= await api(`/api/operations/${operationId}`);
    if (action === 'operation-approve' || action === 'operation-reject') await api(`/api/operations/${operationId}/approvals`, { method: 'POST', body: { ...operationBinding(operation), decision: action === 'operation-approve' ? 'approve' : 'reject' } });
    if (action === 'operation-commit') await api(`/api/operations/${operationId}:commit`, { method: 'POST', body: operationBinding(operation) });
    if (action === 'operation-reconcile') await api(`/api/operations/${operationId}:reconcile`, { method: 'POST', body: {} });
    closeModal(); await renderRoute(); const refreshed = await api(`/api/operations/${operationId}`); openOperationDetail(refreshed);
    toast(action === 'operation-reconcile' ? '对账已完成' : '写操作状态已更新', `${operationId} · ${refreshed.state}`);
  });
}

function guideAccordion(number, title, description, code, open = false) {
  return `<details class="guide-accordion" name="moonbridge-guide" ${open ? 'open' : ''}><summary><span class="guide-number">${number}</span><span><strong>${esc(title)}</strong><small>${esc(description)}</small></span>${icon('chevron')}</summary><div class="guide-accordion-body">${codeBlock(code)}</div></details>`;
}
function setupStepStatus(step) {
  return step.complete ? ['success', '已完成'] : step.stale ? ['warning', '需要复核'] : step.locked ? ['neutral', '未解锁'] : ['info', '当前步骤'];
}
function setupChecklist(step) {
  const items = {
    environment: ['数据库连接正常', '本地缓存、队列、对象存储可用', '后台 Worker 已启动'],
    baseData: ['业务类型已登记', '风险等级和接口动作已登记', 'HTTP 方法与业务状态已登记'],
    interfaces: ['至少一个接口已启用集成编排', '请求与响应 Schema 已配置', '接口合同变更会触发后续复核'],
    credentials: ['服务账号属于当前用户', '连接测试已通过', '接口更新后需要重新测试'],
    verification: ['预览执行计划并确认依赖', '执行一次真实集成任务', '检查结果和完整证据'],
  };
  return `<ul class="setup-checklist">${(items[step.id] ?? []).map(item => `<li>${icon('check')}<span>${item}</span></li>`).join('')}</ul>`;
}
function renderGuideWorkspace() {
  const progress = state.setupProgress; if (!progress) return;
  const currentId = state.setupStepId ?? progress.currentStep; const step = progress.steps.find(item => item.id === currentId) ?? progress.steps[0];
  const index = progress.steps.indexOf(step); const [statusClass, statusText] = setupStepStatus(step);
  const previous = progress.steps[index - 1]; const next = progress.steps[index + 1];
  main.innerHTML = `${pageHead('GUIDED SYSTEM ONBOARDING', '系统接入向导', '按依赖顺序完成配置；已完成步骤可以随时返回修改。', `<span class="badge ${progress.completed === progress.total ? 'success' : 'info'}">${progress.completed} / ${progress.total} 已完成</span>`)}
    <div class="setup-progress-banner"><div><strong>${progress.percent}%</strong><span>整体接入进度</span></div><div class="setup-progress-banner-track"><span style="width:${progress.percent}%"></span></div><small>当前位置：${step.title} · ${statusText}</small></div>
    <div class="setup-wizard-layout"><aside class="setup-step-nav" aria-label="接入步骤">${progress.steps.map((item, itemIndex) => { const [itemClass, itemText] = setupStepStatus(item); return `<button class="setup-step-button ${item.id === currentId ? 'active' : ''} ${item.status}" data-action="setup-step" data-id="${item.id}" aria-current="${item.id === currentId ? 'step' : 'false'}"><span class="setup-step-number">${item.complete ? icon('check') : String(itemIndex + 1).padStart(2, '0')}</span><span><strong>${item.title}</strong><small>${itemText}${item.locked ? ` · ${item.reason}` : ''}</small></span><em>${item.complete ? '可修改' : item.locked ? '锁定' : '进入'}</em></button>`; }).join('')}</aside>
    <section class="setup-step-panel"><div class="setup-step-panel-head"><div><span class="mini-label">步骤 ${String(index + 1).padStart(2, '0')} / ${String(progress.total).padStart(2, '0')}</span><h2>${step.title}</h2><p>${step.description}</p></div><span class="badge ${statusClass}">${statusText}</span></div>
    ${step.stale ? `<div class="inline-notice warning">${icon('warning')} ${step.reason}。完成复核后，后续步骤才会恢复。</div>` : ''}
    ${step.locked ? `<div class="setup-lock-reason">${icon('shield')}<div><strong>此步骤尚未解锁</strong><p>${step.reason}</p></div></div>` : `<div class="setup-step-checks">${setupChecklist(step)}</div>`}
    <div class="setup-step-actions">${previous ? `<button class="btn" data-action="setup-prev" data-id="${previous.id}">${icon('chevron')} 返回上一步</button>` : ''}${!step.locked && canRoute(step.route) ? `<button class="btn btn-primary" data-route="${step.route}">${step.actionLabel} ${icon('chevron')}</button>` : ''}${next ? `<button class="btn" data-action="setup-next" data-id="${next.id}" ${!step.complete ? 'disabled' : ''} title="${!step.complete ? step.reason : `进入${next.title}`}">${next.title} ${icon('chevron')}</button>` : step.complete ? `<span class="badge success">全部接入步骤已完成</span>` : ''}</div>
    <div class="setup-step-footnote">${step.complete ? '你可以返回此步骤修改配置；相关后续步骤会按变更时间自动要求复核。' : step.locked ? '完成前序步骤后会自动解锁，不会限制其他独立业务功能。' : '完成本步骤后，下一步将自动解锁。'}</div></section></div>`;
}
async function renderGuide(renderId) {
  if (renderId !== state.renderId) return;
  state.setupStepId ??= state.setupProgress?.currentStep ?? 'environment';
  renderGuideWorkspace();
}
document.addEventListener('keydown', event => {
  if (event.key === 'Escape') {
    if (!$('#user-dropdown').hidden) { closeUserDropdown(true); event.preventDefault(); return; }
    if ($('#sidebar').classList.contains('open')) { closeMobileDrawer(true); event.preventDefault(); return; }
  }
  if ($('#sidebar').classList.contains('open') && event.key === 'Tab') {
    const focusables = $$('#sidebar button, #sidebar a, #sidebar input, #sidebar select, #sidebar [tabindex]').filter(el => !el.hidden && el.offsetParent !== null && !el.disabled);
    if (!focusables.length) return;
    const first = focusables[0], last = focusables[focusables.length - 1];
    if (event.shiftKey && (document.activeElement === first || !focusables.includes(document.activeElement))) { event.preventDefault(); last.focus(); }
    else if (!event.shiftKey && (document.activeElement === last || !focusables.includes(document.activeElement))) { event.preventDefault(); first.focus(); }
  }
  if (event.key === 'Enter' && event.target.id === 'allowed-model-input') { event.preventDefault(); addProviderAllowedModels(event.target.value); event.target.value = ''; openProviderModelDropdown('allowed'); event.target.focus(); }
  if (event.key === 'Enter' && event.target.name === 'defaultModel' && event.target.closest('#default-model-combobox')) {
    event.preventDefault(); const [first] = providerModelsMatching(state.providerDefaultQuery ?? ''); if (first) event.target.value = first;
    state.providerDefaultQuery = ''; closeProviderModelDropdowns(); renderProviderModelControls();
  }
});
document.addEventListener('click', async event => {
  if (!event.target.closest('.model-combobox')) closeProviderModelDropdowns();
  const routeButton = event.target.closest('[data-route]');
  if (routeButton) { setRoute(routeButton.dataset.route); closeUserDropdown(false); return; }
  const demoButton = event.target.closest('[data-demo-user]');
  if (demoButton) { closeUserDropdown(false); await demoLogin(demoButton.dataset.demoUser); return; }
  const button = event.target.closest('[data-action]'); if (!button) return;
  const action = button.dataset.action; const recordId = button.dataset.id;
  try {
    if (action === 'setup-step') { const step = state.setupProgress.steps.find(item => item.id === button.dataset.id); if (step.locked) { toast('步骤尚未解锁', step.reason, 'error'); return; } state.setupStepId = step.id; renderGuideWorkspace(); return; }
    if (action === 'setup-prev') { state.setupStepId = button.dataset.id; renderGuideWorkspace(); return; }
    if (action === 'setup-next') { state.setupStepId = button.dataset.id; renderGuideWorkspace(); return; }
    if (action === 'org-effective-open') { openModal('我的有效权限', orgEffective(), 'EFFECTIVE PERMISSIONS', true); return; }
    if (action === 'org-tab') { orgView().tab = button.dataset.tab; renderOrganizationWorkspace(); return; }
    if (action === 'org-select') { orgView().selectedOrgId = button.dataset.id; orgView().tab = 'overview'; renderOrganizationWorkspace(); return; }
    if (action === 'org-toggle') { const view = orgView(); if (view.expanded.has(button.dataset.id)) view.expanded.delete(button.dataset.id); else view.expanded.add(button.dataset.id); renderOrganizationWorkspace(); return; }
    if (action === 'org-assignment-revoke') { await api(`/api/iam/org-assignments/${button.dataset.id}`, { method: 'DELETE' }); toast('任职已撤销'); await renderRoute(); return; }
    if (action === 'org-create') { openOrgEditor('create', orgView().selectedOrgId); return; }
    if (action === 'org-add-child') { openOrgEditor('create', button.dataset.id); return; }
    if (action === 'org-edit') { openOrgEditor('edit', button.dataset.id); return; }
    if (action === 'org-editor-cancel') { orgView().editor = null; renderOrganizationWorkspace(); return; }
    if (action === 'org-move') { openOrgEditor('edit', button.dataset.id); return; }
    if (action === 'org-position-create') { openModal('新建岗位', `<form id="org-position-form" class="form-stack"><label>岗位编码<input name="code" required></label><label>岗位名称<input name="name" required></label><label>所属组织<select name="departmentId">${organizationOptions()}</select></label><button class="btn btn-primary" type="submit">创建岗位</button></form>`, 'POSITION'); return; }
    if (action === 'org-position-role') { openModal('绑定岗位角色', `<form id="org-position-role-form" class="form-stack"><label>岗位<select name="positionId">${state.organization.positions.map(item => `<option value="${esc(item.id)}">${esc(item.name)}</option>`).join('')}</select></label><label>角色<select name="roleId">${roleOptions()}</select></label><label>到期时间（可选）<input name="expiresAt" type="datetime-local"></label><button class="btn btn-primary" type="submit">绑定角色</button></form>`, 'POSITION ROLE'); return; }
    if (action === 'org-assign') { openModal('跨部门任职', `<form id="org-assignment-form" class="form-stack"><label>用户<select name="userId">${state.bootstrap.users.map(item => `<option value="${esc(item.id)}">${esc(item.displayName)}</option>`).join('')}</select></label><label>任职组织<select name="departmentId">${organizationOptions()}</select></label><label>岗位（可选）<select name="positionId"><option value="">不绑定岗位</option>${state.organization.positions.map(item => `<option value="${esc(item.id)}">${esc(item.name)}</option>`).join('')}</select></label><label>到期时间（可选）<input name="expiresAt" type="datetime-local"></label><label class="checkbox-label"><input name="isPrimary" type="checkbox"> 设为主任职</label><button class="btn btn-primary" type="submit">保存任职</button></form>`, 'CROSS-DEPARTMENT ASSIGNMENT'); return; }
    if (action === 'org-batch-grant') { openModal('批量角色授权', `<form id="org-batch-grant-form" class="form-stack"><label>用户 ID（逗号分隔）<textarea name="userIds" required>user-sales-member</textarea></label><label>角色<select name="roleId">${roleOptions()}</select></label><label>范围<select name="scopeType"><option value="department">本部门</option><option value="department_tree">本部门及下级</option><option value="own">本人</option><option value="tenant">租户</option></select></label><label>范围组织<select name="scopeId">${organizationOptions()}</select></label><label>到期时间（可选）<input name="expiresAt" type="datetime-local"></label><label>申请原因<textarea name="reason" required>业务权限变更</textarea></label><button class="btn btn-primary" type="submit">提交授权</button></form>`, 'BATCH GRANT'); return; }
    if (action === 'org-interface-grant') { openModal('角色接口与数据权限', `<form id="org-interface-grant-form" class="form-stack"><label>角色<select name="roleId">${roleOptions()}</select></label><label>接口<select name="interfaceCode">${state.bootstrap.interfaces.map(item => `<option value="${esc(item.code)}">${esc(item.name)} · ${esc(item.code)} · ${esc(item.risk)}</option>`).join('')}</select></label><label>效果<select name="effect"><option value="allow">允许</option><option value="deny">显式禁止</option></select></label><label>数据范围<select name="recordScope"><option value="own">本人</option><option value="department" selected>本部门</option><option value="department_tree">本部门及下级</option><option value="tenant">租户</option><option value="custom">自定义规则</option></select></label><label>字段白名单（逗号分隔，留空不限）<input name="fields"></label><label>自定义规则 JSON<textarea name="customScope">{"departmentIds":["dept-sales"],"includeDescendants":true,"statuses":["active"]}</textarea></label><button class="btn btn-primary" type="submit">保存数据权限</button></form>`, 'ROLE INTERFACE GRANT', true); return; }
    if (action === 'org-sod-create') { openModal('新增职责分离规则', `<form id="org-sod-form" class="form-stack"><label>规则编码<input name="code" required></label><label>规则名称<input name="name" required></label><label>互斥权限 A<input name="leftPermissionCode" value="business.record.delete" required></label><label>互斥权限 B<input name="rightPermissionCode" value="operation.approve" required></label><button class="btn btn-primary" type="submit">保存互斥规则</button></form>`, 'SEPARATION OF DUTIES'); return; }
    if (action === 'org-approve' || action === 'org-reject') { await api(`/api/iam/change-requests/${button.dataset.id}/approve`, { method: 'POST', body: { decision: action === 'org-approve' ? 'approve' : 'reject', comment: '组织权限审批' } }); toast('权限变更已处理'); await renderRoute(); return; }
    if (action.startsWith('operation-')) { await handleOperationAction(action, button); return; }
    if (action === 'reset-filters') { const page = button.dataset.page; state.filters[page] = structuredClone(filterDefaults[page]); if (page === 'business') state.query = ''; if (page === 'audit') { state.auditDecision = ''; state.auditPage = 1; } state.listPages[page] = { ...listState(page), page: 1 }; await renderRoute(); return; }
    if (action === 'refresh-route') await renderRoute();
    else if (action === 'dismiss-route-warning') clearRouteWarning();
    else if (action === 'logout') { try { await api('/api/auth/logout', { method: 'POST' }); } finally { showLogin(); } }
    else if (action === 'close-modal') requestCloseModal();
    else if (action === 'copy-code') { await navigator.clipboard.writeText(button.closest('.code-block').querySelector('pre').textContent); toast('已复制到剪贴板'); }
    else if (action === 'new-record') openModal(`新增${state.resourceType === 'customer' ? '客户' : '资产'}信息`, recordForm(), 'BUSINESS CREATE');
    else if (action === 'view-record') showRecord(findRecord(recordId));
    else if (action === 'edit-record') { const record = findRecord(recordId); openModal(`编辑 ${record.title}`, recordForm(record), 'BUSINESS UPDATE'); }
    else if (action === 'delete-record') { const record = findRecord(recordId); openModal('确认删除记录', `<div class="inline-notice danger">${icon('warning')} 即将删除 <strong>${esc(record.title)}</strong>（${esc(record.id)}）。这是持久化软删除操作，权限和版本状态都会写入审计。</div><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-delete-record" data-id="${esc(record.id)}">${icon('trash')} 确认删除</button></div>`, 'DESTRUCTIVE ACTION'); }
    else if (action === 'confirm-delete-record') await busy(button, async () => { await api(`/api/records/${encodeURIComponent(recordId)}?resourceType=${state.resourceType}`, { method: 'DELETE', headers: { 'idempotency-key': crypto.randomUUID() } }); closeModal(); toast('记录已删除', recordId); await renderRoute(); });
    else if (action === 'resource-type') { state.resourceType = button.dataset.type; state.listPages.business = { ...listState('business'), page: 1 }; state.query = ''; state.filters.business = structuredClone(filterDefaults.business); state.searchMode = 'keyword'; await renderRoute(); }
    else if (action === 'search-mode') { state.searchMode = button.dataset.mode; state.listPages.business = { ...listState('business'), page: 1 }; if (state.searchMode === 'semantic' && !state.query) toast('输入检索主题后开始语义检索', '语义检索会在权限过滤后的候选集内执行。', 'info'); await renderRoute(); }
    else if (action === 'run-scenario') await runScenario(button.dataset.scenario, button);
    else if (action === 'start-template') await runScenario(button.dataset.template, button);
    else if (action === 'iam-tab') { state.iamTab = button.dataset.tab; await renderRoute(); }
    else if (action === 'permission-select-group' || action === 'permission-clear-group') {
      const checked = action === 'permission-select-group'; const domain = button.dataset.domain;
      $$('input[name="rolePermissions"]').filter(input => input.closest('[data-domain]')?.dataset.domain === domain).forEach(input => { input.checked = checked; });
      updatePermissionGroupCounts(); filterPermissionGroups(); event.preventDefault(); event.stopPropagation();
    }
    else if (action === 'new-iam-role') openIamRoleModal();
    else if (action === 'edit-iam-role') openIamRoleModal(state.iam.roles.find(role => role.id === recordId));
    else if (action === 'iam-user-roles') await openIamUserRoles(recordId);
    else if (action === 'delete-iam-role') { const role = state.iam.roles.find(item => item.id === recordId); openModal('弃用角色', `<p>确认弃用 ${esc(role.name)}？弃用后不能再分配，历史授权和审计保留。</p><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-delete-iam-role" data-id="${esc(role.id)}">确认弃用</button></div>`); }
    else if (action === 'confirm-delete-iam-role') { await api(`/api/iam/roles/${recordId}`, { method: 'DELETE' }); closeModal(); toast('角色已弃用'); await renderRoute(); }
    else if (action === 'revoke-iam-role') openModal('撤销角色授权', `<p>确认撤销该角色授权？目标用户的旧会话将立即失效。</p><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-revoke-iam-role" data-user="${button.dataset.user}" data-id="${esc(recordId)}">确认撤销</button></div>`);
    else if (action === 'confirm-revoke-iam-role') { await api(`/api/iam/assignments/${recordId}`, { method: 'DELETE' }); closeModal(); toast('角色授权已撤销'); await openIamUserRoles(button.dataset.user); }
    else if (action === 'new-permission') openPermissionModal(button.dataset.type ?? 'department', recordId ?? '');
    else if (action === 'open-evaluator') openPermissionEvaluator();
    else if (action === 'permission-page') { state.permissionPage = Number(button.dataset.page); await renderRoute(); }
    else if (action === 'list-page') { state.listPages[button.dataset.list] = { ...listState(button.dataset.list), page: Number(button.dataset.page) }; await renderRoute(); }
    else if (action === 'audit-page') { state.auditPage = Number(button.dataset.page); await renderRoute(); }
    else if (action === 'permission-group') openPermissionGroup(button.dataset.type, recordId);
    else if (action === 'permission-filter') { state.permissionSubjectType = button.dataset.type; state.permissionPage = 1; await renderRoute(); }
    else if (action === 'delete-permission') { const rule = state.permissions.find(item => item.id === recordId); openModal('删除授权规则', `<div class="inline-notice danger">${icon('warning')} 删除后，后续调用会立即重新按默认拒绝求值；已经开始的步骤仍会独立复核。</div><dl class="detail-grid" style="margin-top:16px"><dt>主体</dt><dd>${esc(subjectName(rule.subjectType, rule.subjectId))}</dd><dt>接口</dt><dd class="mono">${esc(rule.interfaceCode)}</dd><dt>决策 / 范围</dt><dd>${esc(rule.effect)} / ${esc(scopeLabel(rule.recordScope))}</dd></dl><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-delete-permission" data-id="${esc(rule.id)}">确认删除</button></div>`, 'POLICY CHANGE'); }
    else if (action === 'confirm-delete-permission') await busy(button, async () => { await api(`/api/permissions/${recordId}`, { method: 'DELETE' }); closeModal(); state.permissionResult = null; toast('授权规则已删除', '后续权限求值立即生效。'); await renderRoute(); });
    else if (action === 'integration-tab') { integrationView().tab = button.dataset.tab; renderIntegrationWorkspace(); return; }
    else if (action === 'integration-goal-example') { state.integrationGoal = button.dataset.goal; state.integrationPlan = null; state.integrationRun = null; renderIntegrationWorkspace(); return; }
    else if (action === 'preview-integration') await busy(button, async () => { const goal = formData($('#integration-task-form')).goal; state.integrationGoal = goal; state.integrationPlan = await api('/api/integration/plans:preview', { method: 'POST', body: { goal } }); state.integrationRun = null; toast('执行计划已生成', '参数来自接口文档与映射，尚未调用业务接口。'); await renderRoute(); });
    else if (action === 'integration-credential') openIntegrationCredential(recordId);
    else if (action === 'test-integration-credential') await busy(button, async () => { const result = await api(`/api/integration/services/${recordId}/credential/test`, { method: 'POST', body: {} }); toast('服务认证测试通过', result.message); await renderRoute(); });
    else if (action === 'delete-integration-credential') openModal('删除本人服务凭证', `<p>删除后，后续跨系统任务将无法登录该服务，历史审计证据仍保留。</p><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-delete-integration-credential" data-id="${esc(recordId)}">确认删除</button></div>`);
    else if (action === 'confirm-delete-integration-credential') { await api(`/api/integration/services/${recordId}/credential`, { method: 'DELETE' }); closeModal(); state.integrationRun = null; toast('本人服务凭证已删除'); await renderRoute(); }
    else if (action === 'integration-evidence') await openIntegrationEvidence(recordId);
    else if (action === 'edit-middleware') openMiddlewareEditor(recordId);
    else if (action === 'delete-middleware') openModal('删除中间件配置', `<div class="inline-notice warning">${icon('warning')} 删除的是 config/app.local.json 中该组件的本地覆盖，重启后恢复基础配置。系统基础默认值不会被物理删除。</div><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-delete-middleware" data-id="${esc(recordId)}">确认删除并恢复默认</button></div>`);
    else if (action === 'confirm-delete-middleware') { const result = await api(`/api/middleware/${recordId}`, { method: 'DELETE' }); closeModal(); toast('配置删除操作已保存', result.message); await renderRoute(); }
    else if (action === 'new-chat-session') { state.chatAutoCreate = true; await createChatSession(); }
    else if (action === 'select-chat') { state.chatSessionId = recordId; state.chatEvidenceTab = 'timeline'; await renderRoute(); }
    else if (action === 'chat-evidence') await openChatEvidence(recordId);
    else if (action === 'chat-evidence-tab') { state.chatEvidenceTab = button.dataset.tab; $('#modal-body').innerHTML = chatEvidenceContent(state.chatEvidence); }
    else if (action === 'delete-chat-session') { const session = state.chatSessions.find(item => item.id === recordId); openModal('删除会话', `<p>确认删除“${esc(session?.title ?? '该会话')}”？会话将从列表移除，历史证据仍保留用于审计。</p><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-delete-chat-session" data-id="${esc(recordId)}">确认删除</button></div>`); }
    else if (action === 'confirm-delete-chat-session') { await api(`/api/ai/sessions/${recordId}`, { method: 'DELETE' }); state.chatAutoCreate = false; state.chatSessionId = null; closeModal(); toast('会话已删除'); await renderRoute(); }
    else if (action === 'chat-memory') await openChatMemory(recordId);
    else if (action === 'delete-memory') { await api(`/api/ai/sessions/${button.dataset.session}/memory/${recordId}`, { method: 'DELETE' }); toast('记忆对象已删除'); await openChatMemory(button.dataset.session); }
    else if (action === 'new-tool') openToolModal();
    else if (action === 'execute-tool') openToolExecuteModal(recordId);
    else if (action === 'tool-transition') openToolTransitionModal(recordId, button.dataset.transition);
    else if (action === 'new-tool-version') openToolVersionModal(recordId);
    else if (action === 'tool-upgrades') await openToolUpgrades(recordId);
    else if (action === 'new-knowledge-base') openKnowledgeBaseModal();
    else if (action === 'knowledge-detail') await openKnowledgeDetail(recordId);
    else if (action === 'import-knowledge') openKnowledgeImportModal(recordId);
    else if (action === 'preview-knowledge-document') await openKnowledgeDocumentPreview(recordId);
    else if (action === 'knowledge-document-preview-mode') { state.documentPreviewMode = button.dataset.mode; $$('#modal [data-action="knowledge-document-preview-mode"]').forEach(item => item.classList.toggle('active', item === button)); $('#document-preview-body').innerHTML = knowledgeDocumentPreviewBody(); if (state.documentPreviewMode === 'original') await loadPdfDocumentPreview(state.documentPreview.document.id); }
    else if (action === 'download-knowledge-document') await downloadKnowledgeDocument(recordId);
    else if (action === 'knowledge-chunks') await openKnowledgeChunks(recordId);
    else if (action === 'search-knowledge') openKnowledgeSearch(recordId);
    else if (action === 'preview-knowledge-chunks') await busy(button, async () => { const form = $('#knowledge-import-form'); const result = await api(`/api/knowledge-bases/${form.dataset.id}/chunk-preview`, { method: 'POST', body: knowledgeImportPayload(form) }); $('#knowledge-chunk-preview').innerHTML = renderKnowledgeChunkPreview(result); });
    else if (action === 'new-base-data') openBaseDataModal();
    else if (action === 'edit-base-data') openBaseDataModal(state.baseData.find(item => item.id === recordId));
    else if (action === 'delete-base-data') {
      const item = state.baseData.find(row => row.id === recordId);
      openModal('删除基础信息', `<div class="inline-notice danger">${icon('warning')} 仅未使用的管理员自定义项可删除。系统会再次检查接口和业务记录引用。</div><p>确认删除 <strong>${esc(item.name)}</strong>（${esc(item.code)}）？</p><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-delete-base-data" data-id="${esc(item.id)}">确认删除</button></div>`, 'BASE DATA DELETE');
    }
    else if (action === 'confirm-delete-base-data') await busy(button, async () => { await api(`/api/base-data/${encodeURIComponent(recordId)}`, { method: 'DELETE' }); closeModal(); await refreshBaseData(); toast('基础信息已删除'); await renderRoute(); });
    else if (action === 'register-capability') openInterfaceModal({ resourceType: state.resourceType, action: button.dataset.capability, code: `${state.resourceType}.${button.dataset.capability}`, name: `${baseLabel('business_type', state.resourceType, state.resourceType)}${baseLabel('interface_action', button.dataset.capability, button.dataset.capability)}`, path: `/internal/${state.resourceType}s`, method: button.dataset.capability === 'read' ? 'GET' : 'POST' });
    else if (action === 'import-interfaces') openImportModal();
    else if (action === 'load-import-sample') { state.importEncoding = 'utf8'; state.importContent = importSample(); $('#import-content').value = state.importContent; }
    else if (action === 'commit-import') await busy(button, async () => {
      const selectedCodes = $$('[data-import-code]:checked').map(input => input.dataset.importCode);
      const onDuplicate = $('[name="onDuplicate"]').value;
      const result = await api('/api/interfaces/import/commit', { method: 'POST', body: { importId: state.importPreview.importId, selectedCodes, onDuplicate } });
      state.bootstrap = await api('/api/bootstrap'); state.interfaces = (await api('/api/interfaces')).items; state.selectedService = state.importPreview.target?.serviceId ?? state.importPreview.options.serviceId; state.selectedModule = state.importPreview.options.importMode === 'service' ? 'all' : state.importPreview.options.moduleId;
      closeModal(); toast('接口导入完成', `新增 ${result.summary.imported}，更新 ${result.summary.updated}，跳过 ${result.summary.skipped}。请继续配置权限。`); await renderRoute();
    });
    else if (action === 'select-service') { state.selectedService = button.dataset.id; state.selectedModule = 'all'; state.listPages.interfaces = { ...listState('interfaces'), page: 1 }; await renderRoute(); }
    else if (action === 'select-module') { state.selectedService = button.dataset.service; state.selectedModule = button.dataset.id; state.listPages.interfaces = { ...listState('interfaces'), page: 1 }; await renderRoute(); }
    else if (action === 'manage-services') openServiceManager();
    else if (action === 'edit-interface') openInterfaceEditor(recordId);
    else if (action === 'discover-provider-models') await busy(button, async () => {
      const form = $('#model-provider-form'); const values = formData(form);
      const result = await api('/api/model-providers/discover', { method: 'POST', body: { providerId: form.dataset.id || undefined, providerType: values.providerType, baseUrl: values.baseUrl, apiKey: values.apiKey, settings: JSON.parse(values.settings) } });
      state.providerFetchedModels = [...result.models];
      state.providerDefaultQuery = '';
      renderProviderModelControls();
      $('#provider-model-fetch-status').textContent = result.models.length ? `已获取 ${result.models.length} 个模型，请在下方选择或输入自定义模型` : '连接成功，但供应商未返回模型目录，请手工输入模型 ID';
      if (result.models.length) openProviderModelDropdown('default');
    });
    else if (action === 'toggle-default-model-dropdown') toggleProviderModelDropdown('default');
    else if (action === 'toggle-allowed-model-dropdown') { toggleProviderModelDropdown('allowed'); if (!$('#allowed-model-panel').hidden) $('#allowed-model-input').focus(); }
    else if (action === 'select-default-provider-model') { const form = $('#model-provider-form'); form.elements.defaultModel.value = recordId; state.providerDefaultQuery = ''; closeProviderModelDropdowns(); renderProviderModelControls(); }
    else if (action === 'toggle-allowed-provider-model') { const allowed = state.providerAllowedModels ?? []; state.providerAllowedModels = allowed.includes(recordId) ? allowed.filter(model => model !== recordId) : [...allowed, recordId]; renderProviderModelControls(); $('#allowed-model-input').focus(); }
    else if (action === 'select-filtered-provider-models') { state.providerAllowedModels = [...new Set([...(state.providerAllowedModels ?? []), ...providerModelsMatching($('#allowed-model-input').value)])]; renderProviderModelControls(); $('#allowed-model-input').focus(); }
    else if (action === 'clear-allowed-provider-models') { state.providerAllowedModels = []; renderProviderModelControls(); $('#allowed-model-input').focus(); }
    else if (action === 'remove-provider-model') { state.providerAllowedModels = (state.providerAllowedModels ?? []).filter(model => model !== recordId); renderProviderModelControls(); }
    else if (action === 'new-model-provider') openModelProviderModal();
    else if (action === 'edit-model-provider') openModelProviderModal(state.modelProviders.find(item => item.id === recordId));
    else if (action === 'test-model-provider') await busy(button, async () => { const provider = await api(`/api/model-providers/${recordId}/test`, { method: 'POST' }); await loadModelProviders(); showProviderTestResult(provider); await renderRoute(); });
    else if (action === 'default-model-provider') { await api(`/api/model-providers/${recordId}/default`, { method: 'POST' }); await loadModelProviders(); toast('默认模型供应商已切换'); await renderRoute(); }
    else if (action === 'delete-model-provider') {
      const provider = state.modelProviders.find(item => item.id === recordId);
      openModal('删除模型供应商', `<div class="inline-notice danger">${icon('warning')} 默认供应商和仍被 Agent 引用的供应商不能删除。确认删除 ${esc(provider.name)}？</div><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-delete-model-provider" data-id="${esc(provider.id)}">确认删除</button></div>`, 'MODEL PROVIDER DELETE');
    }
    else if (action === 'confirm-delete-model-provider') await busy(button, async () => { await api(`/api/model-providers/${recordId}`, { method: 'DELETE' }); closeModal(); await loadModelProviders(); toast('模型供应商已删除'); await renderRoute(); });
    else if (action === 'new-interface') openInterfaceModal();
    else if (action === 'interface-detail') openInterfaceDetail(recordId);
    else if (action === 'new-agent') openAgentModal();
    else if (action === 'edit-agent') openAgentModal(state.agents.find(agent => agent.id === recordId));
    else if (action === 'delete-agent') {
      const agent = state.agents.find(item => item.id === recordId);
      openModal('删除 Agent', `<div class="inline-notice danger">${icon('warning')} 确认删除 <strong>${esc(agent.name)}</strong>（${esc(agent.id)}）？</div><p class="muted">删除后将从注册表移除并撤销该 Agent 的全部接口权限，不能再发起调用。历史任务、审计和证据会保留；运行中的任务会阻止删除。</p><div class="form-actions"><button class="btn" data-action="close-modal">取消</button><button class="btn btn-danger" data-action="confirm-delete-agent" data-id="${esc(agent.id)}">${icon('trash')} 确认删除</button></div>`, 'AGENT SOFT DELETE');
    }
    else if (action === 'confirm-delete-agent') await busy(button, async () => { await api(`/api/agents/${encodeURIComponent(recordId)}`, { method: 'DELETE' }); closeModal(); state.bootstrap = await api('/api/bootstrap'); state.agents = state.bootstrap.agents; if (state.selectedAgent === recordId) state.selectedAgent = state.agents[0]?.id ?? ''; toast('Agent 已删除', '权限已撤销，历史任务与审计记录已保留。'); await renderRoute(); });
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

document.addEventListener('input', event => {
  if (event.target.id === 'import-content') state.importContent = event.target.value;
  if (event.target.id === 'permission-filter') filterPermissionGroups();
  if (event.target.name === 'rolePermissions') updatePermissionGroupCounts();
  if (event.target.id === 'allowed-model-input') openProviderModelDropdown('allowed');
  if (event.target.name === 'defaultModel' && event.target.closest('#default-model-combobox')) { state.providerDefaultQuery = event.target.value; openProviderModelDropdown('default'); }
});
document.addEventListener('change', async event => {
  if (event.target.id === 'model-provider-type') {
    const presets = { ollama: 'http://127.0.0.1:11434/v1', deepseek: 'https://api.deepseek.com/v1', qwen: 'https://dashscope.aliyuncs.com/compatible-mode/v1', doubao: 'https://ark.cn-beijing.volces.com/api/v3', 'azure-openai': 'https://your-resource.openai.azure.com/openai/deployments/your-deployment' };
    const input = $('[name="baseUrl"]'); if (input && !input.value) input.value = presets[event.target.value] ?? '';
  }
  const updateImportScope = () => {
    const mode = $('[name="importMode"]:checked')?.value ?? 'module';
    const moduleField = $('#import-module-field'); if (moduleField) moduleField.hidden = mode === 'service';
    const moduleNote = $('#import-module-auto-note'); if (moduleNote) moduleNote.hidden = mode !== 'service';
    const newServiceFields = $('#new-service-fields'); if (newServiceFields) newServiceFields.hidden = $('#import-service')?.value !== 'new';
    const newModuleFields = $('#new-module-fields'); if (newModuleFields) newModuleFields.hidden = mode === 'service' || $('#import-module')?.value !== 'new';
  };
  if (event.target.matches('[name="importMode"], #import-service, #import-module')) updateImportScope();
  if (event.target.id === 'interface-service') { $('#interface-module').innerHTML = moduleOptions(event.target.value, 'all'); }
  if (event.target.id === 'import-service') { $('#import-module').innerHTML = moduleOptions(event.target.value, 'module-general'); }
  if (event.target.id === 'import-file') {
    const file = event.target.files[0]; if (!file) return;
    if (file.size > 6291456) { toast('文件过大', '单个导入文件不能超过 6 MB', 'error'); event.target.value = ''; return; }
    state.importEncoding = file.name.toLowerCase().endsWith('.docx') ? 'base64' : 'utf8';
    const buffer = await file.arrayBuffer();
    if (state.importEncoding === 'base64') {
      let binary = ''; const bytes = new Uint8Array(buffer);
      for (let index = 0; index < bytes.length; index += 0x8000) binary += String.fromCharCode(...bytes.subarray(index, index + 0x8000));
      state.importContent = btoa(binary); $('#import-content').value = `[已选择 Word 文件：${file.name}]`;
    } else { state.importContent = new TextDecoder().decode(buffer); $('#import-content').value = state.importContent; }
  }
  if (event.target.matches('[data-import-code]')) {
    const item = state.importPreview?.items.find(row => row.code === event.target.dataset.importCode);
    if (item) { item.selected = event.target.checked; const count = state.importPreview.items.filter(row => row.selected).length; $('#import-selected-count').textContent = `${count} 项待导入`; }
  }
  if (event.target.id === 'permission-selected-only') filterPermissionGroups();
  if (event.target.id === 'knowledge-chunk-strategy') updateKnowledgeChunkFields();
  if (event.target.id === 'knowledge-file') { const file = event.target.files[0]; state.knowledgeImportFile = file ? await knowledgeFilePayload(file) : null; }
  if (event.target.id === 'request-schema-file') { const text = await importSchemaFile(event.target.files[0]); $('[name="requestSchema"]').value = text; }
  if (event.target.id === 'response-schema-file') { const text = await importSchemaFile(event.target.files[0]); $('[name="responseSchema"]').value = text; }
  if (event.target.id === 'agent-execution-provider') { $('#agent-execution-model').innerHTML = agentModelOptions(event.target.value); updateAgentModelDescription(event.target.value); }
  if (event.target.matches('[data-filter]')) { const form = event.target.closest('[data-filter-form]'); if (form) { updateFilters(form); await renderRoute(); } }
  if (event.target.id === 'permission-subject-type') $('#permission-subject-id').innerHTML = permissionSubjectOptions(event.target.value);
  if (event.target.id === 'business-type-select') { state.resourceType = event.target.value; state.listPages.business = { ...listState('business'), page: 1 }; state.query = ''; state.filters.business = structuredClone(filterDefaults.business); state.searchMode = 'keyword'; await renderRoute(); }
  if (event.target.id === 'base-category-select') { state.baseCategory = event.target.value; state.filters.baseData = structuredClone(filterDefaults.baseData); state.listPages.baseData = { ...listState('baseData'), page: 1 }; await renderRoute(); }
  if (event.target.id === 'audit-filter') { state.auditDecision = event.target.value; await renderRoute(); }
});

document.addEventListener('submit', async event => {
  if (event.target.id === 'login-form') return;
  if (event.target.dataset.filterForm) { event.preventDefault(); updateFilters(event.target); await renderRoute(); return; }
  event.preventDefault(); const form = event.target; const button = event.submitter; const values = formData(form);
  await busy(button, async () => {
    try {
      if (form.id === 'org-inline-form') {
        const editing = form.dataset.mode === 'edit';
        const result = await api(editing ? `/api/iam/orgs/${form.dataset.id}` : '/api/iam/orgs', { method: editing ? 'PATCH' : 'POST', body: { ...values, expectedVersion: Number(form.dataset.version) } });
        const view = orgView(); view.selectedOrgId = result.id; view.expanded.add(result.parent_id); view.expanded.add(result.id); view.editor = null;
        closeModal(); toast(editing ? '组织修改已保存' : '组织已创建', result.name); await renderRoute(); return;
      }
      if (form.id === 'org-position-form') { await api('/api/iam/positions', { method: 'POST', body: values }); closeModal(); toast('岗位已创建'); await renderRoute(); return; }
      if (form.id === 'org-position-role-form') { await api('/api/iam/position-roles', { method: 'POST', body: { ...values, expiresAt: values.expiresAt ? new Date(values.expiresAt).toISOString() : null } }); closeModal(); toast('岗位角色已绑定'); await renderRoute(); return; }
      if (form.id === 'org-assignment-form') { await api('/api/iam/org-assignments', { method: 'POST', body: { ...values, isPrimary: values.isPrimary === 'on', expiresAt: values.expiresAt ? new Date(values.expiresAt).toISOString() : null } }); closeModal(); toast('任职关系已保存'); await renderRoute(); return; }
      if (form.id === 'org-batch-grant-form') { const result = await api('/api/iam/batch-grants', { method: 'POST', body: { ...values, userIds: values.userIds.split(',').map(item => item.trim()).filter(Boolean), expiresAt: values.expiresAt ? new Date(values.expiresAt).toISOString() : null } }); closeModal(); toast(result.status === 'PENDING' ? '敏感授权已进入审批' : '批量授权已生效', result.id ?? `${result.count} 人`); await renderRoute(); return; }
      if (form.id === 'org-interface-grant-form') { const result = await api('/api/iam/role-interface-grants', { method: 'POST', body: { ...values, fields: values.fields ? values.fields.split(',').map(item => item.trim()).filter(Boolean) : [], customScope: values.recordScope === 'custom' ? JSON.parse(values.customScope) : null } }); closeModal(); toast(result.status === 'PENDING' ? '敏感数据权限已进入审批' : '角色数据权限已生效', result.id ?? ''); await renderRoute(); return; }
      if (form.id === 'org-sod-form') { await api('/api/iam/sod-rules', { method: 'POST', body: values }); closeModal(); toast('职责分离规则已创建'); await renderRoute(); return; }
      if (form.getAttribute('id') === 'operation-dry-run-form') {
        const result = await api('/api/operations:dry-run', { method: 'POST', body: { interfaceCode: values.interfaceCode, agentId: values.agentId || undefined, input: JSON.parse(values.input) } });
        closeModal(); state.filters.operations.status = 'all'; await renderRoute(); openOperationDetail(result); toast('Dry Run 已完成', `${result.id} · ${result.state}`); return;
      }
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
        const result = await api('/api/permissions', { method: 'POST', body: values });
        closeModal(); state.permissionResult = null; state.filters.permissions = structuredClone(filterDefaults.permissions); state.permissionSubjectType = 'all'; state.permissionPage = 1;
        await renderRoute(); openPermissionGroup(result.subjectType, result.subjectId);
        toast(result.updated ? '授权规则已更新' : '授权规则已生效', `${result.interfaceCode} · ${result.effect} · ${scopeLabel(result.recordScope)}`);
      }
      if (form.getAttribute('id') === 'service-form') {
        const result = await api('/api/services', { method: 'POST', body: values });
        state.selectedService = result.serviceId; state.selectedModule = 'all'; await refreshServices(); state.bootstrap = await api('/api/bootstrap'); closeModal(); toast('服务已创建', '现在可以在该服务下新增模块或登记接口。'); await renderRoute();
      }
      if (form.getAttribute('id') === 'module-form') {
        const result = await api('/api/modules', { method: 'POST', body: values });
        state.selectedService = values.serviceId; state.selectedModule = result.moduleId; await refreshServices(); state.bootstrap = await api('/api/bootstrap'); closeModal(); toast('模块已创建', '现在可以在该模块下登记接口。'); await renderRoute();
      }      if (form.getAttribute('id') === 'base-data-form') {
        const itemId = form.dataset.id;
        const payload = { ...values, sortOrder: Number(values.sortOrder), active: values.active === undefined ? true : values.active === 'true', metadata: { recordEnabled: values.recordEnabled === 'on' } };
        await api(itemId ? `/api/base-data/${encodeURIComponent(itemId)}` : '/api/base-data', { method: itemId ? 'PATCH' : 'POST', body: payload });
        closeModal(); await refreshBaseData(); toast('基础信息已保存', '各页面下拉选项和标签已统一更新。'); await renderRoute();
      }      if (form.getAttribute('id') === 'model-provider-form') {
        const providerId = form.dataset.id;
        const payload = { ...values, allowedModels: values.allowedModels.split(',').map(item => item.trim()).filter(Boolean), availableModels: state.providerFetchedModels ?? [], isDefault: values.isDefault === 'on', settings: JSON.parse(values.settings) };
        await api(providerId ? `/api/model-providers/${providerId}` : '/api/model-providers', { method: providerId ? 'PATCH' : 'POST', body: payload });
        closeModal(); await loadModelProviders(); toast('模型供应商已保存', '可继续测试连接或为 Agent 分配真实模型。'); await renderRoute();
      }      if (form.getAttribute('id') === 'interface-import-form') {
        const content = state.importContent || values.content;
        const preview = await api('/api/interfaces/import/preview', { method: 'POST', body: { format: values.format, fileName: $('#import-file').files[0]?.name ?? 'pasted.txt', content, encoding: state.importEncoding, options: { createMissingBaseTypes: values.createMissingBaseTypes === 'on', onDuplicate: values.onDuplicate, importMode: values.importMode, serviceId: values.serviceId, moduleId: values.moduleId, newServiceCode: values.newServiceCode, newServiceName: values.newServiceName, newModuleCode: values.newModuleCode, newModuleName: values.newModuleName } } });
        state.importPreview = preview; renderImportPreview();
      }      if (form.getAttribute('id') === 'middleware-config-form') { const section = form.dataset.section; const result = await api(`/api/middleware/${section}`, { method: 'PUT', body: values }); closeModal(); toast('中间件配置已保存', '请重启 MoonBridge 使新配置完成初始化并生效。'); await renderRoute(); }
      if (form.getAttribute('id') === 'interface-form') {
        const payload = { ...values, fields: values.fields.split(',').map(item => item.trim()).filter(Boolean), requestSchema: JSON.parse(values.requestSchema), responseSchema: JSON.parse(values.responseSchema), requestMapping: JSON.parse(values.requestMapping), responseMapping: JSON.parse(values.responseMapping), integrationEnabled: values.integrationEnabled === 'true', connector: { type: values.connectorType, ...(values.connectorType === 'http' ? { baseUrl: values.baseUrl } : {}) } };
        delete payload.connectorType; delete payload.baseUrl;
        const editing = form.dataset.editing === 'true'; payload.enabled = values.enabled === undefined ? true : values.enabled === 'true'; const result = await api(editing ? `/api/interfaces/${encodeURIComponent(form.dataset.code)}` : '/api/interfaces', { method: editing ? 'PATCH' : 'POST', body: payload }); state.bootstrap = await api('/api/bootstrap'); closeModal(); toast(editing ? '接口已更新' : '接口已登记', `${result.code} 现在可以配置权限并由 Agent 调用。`); await renderRoute();
      }
      if (form.getAttribute('id') === 'iam-role-form') {
        const roleId = form.dataset.id; const permissions = $$('input[name="rolePermissions"]:checked').map(input => ({ code: input.value, effect: 'allow', constraints: {} }));
        const payload = { name: values.name, code: values.code, level: Number(values.level), parentRoleId: values.parentRoleId || null, status: values.status, description: values.description, permissions, expectedVersion: Number(form.dataset.version) };
        await api(roleId ? `/api/iam/roles/${roleId}` : '/api/iam/roles', { method: roleId ? 'PATCH' : 'POST', body: payload }); closeModal(); toast('角色已保存', '权限缓存已刷新。'); await renderRoute();
      }
      if (form.getAttribute('id') === 'iam-assignment-form') {
        const userId = form.dataset.id; await api(`/api/iam/users/${userId}/roles`, { method: 'POST', body: { roleId: values.roleId, scopeType: values.scopeType, scopeId: values.scopeId, expiresAt: values.expiresAt ? new Date(values.expiresAt).toISOString() : null } });
        closeModal(); toast('角色已分配', '目标用户需要重新登录以获取最新权限。'); await openIamUserRoles(userId);
      }
      if (form.getAttribute('id') === 'chat-session-form') {
        const result = await api('/api/ai/sessions', { method: 'POST', body: { title: values.title, projectId: values.projectId } });
        state.chatSessionId = result.id; closeModal(); toast('AI 会话已创建'); await renderRoute();
      }
      if (form.getAttribute('id') === 'integration-task-form') {
        state.integrationGoal = values.goal; const result = await api('/api/integration/runs', { method: 'POST', body: { goal: values.goal } });
        state.integrationRun = result; state.integrationPlan = result.plan; toast(result.status === 'completed' ? '跨系统任务已完成' : result.status === 'partial' ? '任务部分完成' : '任务未完成', result.result?.answer ?? result.error, result.status === 'failed' ? 'error' : 'success', 8000); await renderRoute();
      }
      if (form.getAttribute('id') === 'integration-credential-form') {
        await api(`/api/integration/services/${form.dataset.id}/credential`, { method: 'PUT', body: { username: values.username, password: values.password } });
        const tested = await api(`/api/integration/services/${form.dataset.id}/credential/test`, { method: 'POST', body: {} }); closeModal(); state.integrationRun = null; toast('服务认证成功', tested.message); await renderRoute();
      }
      if (form.getAttribute('id') === 'chat-message-form') {
        const sessionId = state.chatSessionId; const run = await api(`/api/ai/sessions/${sessionId}/messages`, { method: 'POST', body: { content: values.content } });
        form.reset(); await renderRoute(); pollChatRun(run.id);
      }
      if (form.getAttribute('id') === 'tool-form') {
        await api('/api/tools', { method: 'POST', body: values }); closeModal(); toast('临时工具已登记', '使用频率达到阈值后仍需管理员审批。'); await renderRoute();
      }
      if (form.getAttribute('id') === 'tool-execute-form') {
        const result = await api(`/api/tools/${form.dataset.id}/execute`, { method: 'POST', body: { agentId: values.agentId, sessionId: values.sessionId || undefined, input: JSON.parse(values.inputJson) } });
        $('#tool-execute-result').innerHTML = `<details class="json-details" open><summary>执行结果</summary><pre>${pretty(result)}</pre></details>`; toast('工具执行完成'); await renderRoute();
      }
      if (form.getAttribute('id') === 'tool-transition-form') {
        const result = await api(`/api/tools/${form.dataset.id}/${form.dataset.transition}`, { method: 'POST', body: { comment: values.comment } }); closeModal(); toast('工具状态已更新', `${result.name} · ${result.status}`); await renderRoute();
      }
      if (form.getAttribute('id') === 'tool-version-form') {
        const result = await api(`/api/tools/${form.dataset.id}/versions`, { method: 'POST', body: values }); closeModal(); toast('工具新版本已创建', `v${result.version} · ${result.status}`); await renderRoute();
      }
      if (form.getAttribute('id') === 'knowledge-base-form') {
        const profile = state.knowledgeProfiles[Number(values.profileIndex)];
        const result = await api('/api/knowledge-bases', { method: 'POST', body: { name: values.name, description: values.description, departmentId: values.departmentId, embeddingProviderId: profile.providerId, embeddingModel: profile.model, remoteContentPolicy: values.remoteContentPolicy } });
        closeModal(); toast('知识库已创建', `${result.name} · ${result.embeddingModel} · ${result.embeddingDimension ?? '待检测'} 维`); await renderRoute();
      }
      if (form.getAttribute('id') === 'knowledge-import-form') {
        const baseId = form.dataset.id; const job = await api(`/api/knowledge-bases/${baseId}/ingest-jobs`, { method: 'POST', body: knowledgeImportPayload(form) });
        closeModal(); toast('导入任务已创建', '正在解析、切分并向量化文档。'); await renderRoute(); await openKnowledgeDetail(baseId); pollKnowledgeJob(job.id, baseId);
      }
      if (form.getAttribute('id') === 'knowledge-search-form') {
        const result = await api(`/api/knowledge-bases/${form.dataset.id}/search`, { method: 'POST', body: { query: values.query } }); $('#knowledge-search-results').innerHTML = retrievalItems(result);
      }
      if (form.getAttribute('id') === 'agent-form') {
        const agentId = form.dataset.id; const existing = state.agents.find(agent => agent.id === agentId); const payload = { ...values, config: { ...(existing?.config ?? {}), execution: { provider: values.executionProvider === 'deterministic' ? 'deterministic' : 'openai-compatible', providerId: values.executionProvider, model: values.executionModel, temperature: existing?.config?.execution?.temperature ?? 0 } } }; delete payload.executionProvider; delete payload.executionModel; const result = await api(agentId ? `/api/agents/${encodeURIComponent(agentId)}` : '/api/agents', { method: agentId ? 'PATCH' : 'POST', body: payload }); state.bootstrap = await api('/api/bootstrap'); state.selectedAgent = result.id; closeModal(); toast(agentId ? 'Agent 已更新' : 'Agent 已注册', agentId ? `已保存为 v${result.version}，后续任务立即使用新配置。` : '请继续为它配置独立的接口权限。'); await renderRoute();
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
