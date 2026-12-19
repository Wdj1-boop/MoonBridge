import http from 'node:http';
import { randomBytes } from 'node:crypto';
import { pathToFileURL } from 'node:url';

const records = [
  { id: 'EXT-SALES', resourceType: 'external', title: '本部门老系统记录', content: '来自 9001 示例老系统的销售记录', departmentId: 'dept-sales', status: 'active', owner: '林悦 · 客户运营', version: 1, createdBy: 'user-sales', createdAt: '2026-12-19T00:00:00.000Z', updatedAt: '2026-12-19T00:00:00.000Z' },
  { id: 'EXT-FINANCE', resourceType: 'external', title: '财务老系统记录', content: '来自 9001 示例老系统的财务记录', departmentId: 'dept-finance', status: 'active', owner: '周明 · 财务结算', version: 1, createdBy: 'user-finance', createdAt: '2026-12-19T00:00:00.000Z', updatedAt: '2026-12-19T00:00:00.000Z' },
  { id: 'EXT-IMPORT-001', resourceType: 'ui-import-1797562276997', title: '老系统导入业务记录', content: '这是通过 MoonBridge 查询到的真实老系统数据，当前用户只能查看其权限范围内的记录。', departmentId: 'dept-finance', status: 'active', owner: '周明 · 财务结算', version: 1, createdBy: 'user-finance', createdAt: '2026-12-19T00:00:00.000Z', updatedAt: '2026-12-19T00:00:00.000Z' },
];
const scope = { departmentId: 'dept-sales', createdBy: 'user-sales' };
const customers = [
  { id: 'ZTE-001', customerId: 'ZTE-001', name: '中兴公司', aliases: ['中兴', '中兴通讯'], status: 'active', ...scope },
  { id: 'ZTE-ENERGY', customerId: 'ZTE-ENERGY', name: '中兴能源公司', aliases: ['中兴能源'], status: 'active', ...scope },
  { id: 'YH-001', customerId: 'YH-001', name: '远航零售集团', aliases: ['远航'], status: 'active', departmentId: 'dept-finance', createdBy: 'user-finance' },
];
const orders = [
  { orderId: 'SO-2026-001', customerId: 'ZTE-001', orderDate: '2026-11-03', amount: '120000.00', currency: 'CNY', ...scope },
  { orderId: 'SO-2026-002', customerId: 'ZTE-001', orderDate: '2026-11-18', amount: '80000.50', currency: 'CNY', ...scope },
  { orderId: 'SO-2026-003', customerId: 'ZTE-001', orderDate: '2026-12-06', amount: '50000.25', currency: 'CNY', ...scope },
];
const shipments = [
  { shipmentId: 'SH-2026-001', orderId: 'SO-2026-001', customerId: 'ZTE-001', shipDate: '2026-11-08', ...scope },
  { shipmentId: 'SH-2026-002', orderId: 'SO-2026-002', customerId: 'ZTE-001', shipDate: '2026-11-25', ...scope },
];
const finance = [
  { orderId: 'SO-2026-001', customerId: 'ZTE-001', revenue: '120000.00', cost: '97000.00', profit: '23000.00', currency: 'CNY', ...scope },
  { orderId: 'SO-2026-002', customerId: 'ZTE-001', revenue: '80000.50', cost: '68000.00', profit: '12000.50', currency: 'CNY', ...scope },
  { orderId: 'SO-2026-003', customerId: 'ZTE-001', revenue: '50000.25', cost: '51000.50', profit: '-1000.25', currency: 'CNY', ...scope },
];
const accounts = new Map([
  ['admin', { password: 'admin123', userId: 'user-admin', departmentId: null }],
  ['sales', { password: 'sales123', userId: 'user-sales', departmentId: 'dept-sales' }],
  ['finance', { password: 'finance123', userId: 'user-finance', departmentId: 'dept-finance' }],
]);

async function body(request) {
  const chunks = []; let size = 0;
  for await (const chunk of request) { size += chunk.length; if (size > 1024 * 1024) throw new Error('PAYLOAD_TOO_LARGE'); chunks.push(chunk); }
  if (!chunks.length) return {};
  return JSON.parse(Buffer.concat(chunks).toString('utf8'));
}

export function createLegacyDemoServer() {
  const tokens = new Map();
  const send = (response, status, payload) => { response.writeHead(status); response.end(JSON.stringify(payload)); };
  return http.createServer(async (request, response) => {
    response.setHeader('content-type', 'application/json; charset=utf-8'); response.setHeader('cache-control', 'no-store');
    try {
      const url = new URL(request.url, 'http://127.0.0.1');
      if (url.pathname === '/health') { send(response, 200, { ok: true, service: 'MoonBridge legacy demo', records: records.length, integration: true }); return; }
      if (url.pathname === '/integration/login') {
        if (request.method !== 'POST') { send(response, 405, { error: 'METHOD_NOT_ALLOWED' }); return; }
        const input = await body(request); const account = accounts.get(String(input.username ?? ''));
        if (!account || account.password !== input.password) { send(response, 401, { error: 'AUTH_INVALID', message: '用户名或密码错误' }); return; }
        const token = `demo.${randomBytes(24).toString('base64url')}`; tokens.set(token, { ...account, expiresAt: Date.now() + 3600_000 });
        send(response, 200, { data: { token, tokenType: 'Bearer', expiresIn: 3600 } }); return;
      }
      if (url.pathname.startsWith('/integration/')) {
        if (request.method !== 'POST') { send(response, 405, { error: 'METHOD_NOT_ALLOWED' }); return; }
        const token = String(request.headers.authorization ?? '').replace(/^Bearer\s+/i, ''); const identity = tokens.get(token);
        if (!identity || identity.expiresAt <= Date.now()) { tokens.delete(token); send(response, 401, { error: 'TOKEN_INVALID', message: 'Token 缺失、无效或已过期' }); return; }
        const input = await body(request); const scoped = rows => rows.filter(row => !identity.departmentId || row.departmentId === identity.departmentId);
        const list = rows => { const items = scoped(rows); send(response, 200, { items, total: items.length, requestId: request.headers['x-moonbridge-request-id'] ?? null }); };
        if (url.pathname === '/integration/customers/search') {
          const keyword = String(input.keyword ?? '').trim().toLowerCase(); const code = String(input.customerCode ?? '').trim();
          list(customers.filter(row => (!code || row.customerId === code) && (!keyword || [row.name, ...row.aliases].some(name => name.toLowerCase().includes(keyword) || keyword.includes(name.toLowerCase()))))); return;
        }
        if (url.pathname === '/integration/orders/search') {
          if (!input.customerId) { send(response, 400, { error: 'CUSTOMER_ID_REQUIRED' }); return; }
          list(orders.filter(row => row.customerId === input.customerId)); return;
        }
        if (url.pathname === '/integration/shipments/search') {
          if (!input.customerId) { send(response, 400, { error: 'CUSTOMER_ID_REQUIRED' }); return; }
          list(shipments.filter(row => row.customerId === input.customerId)); return;
        }
        if (url.pathname === '/integration/finance/profit') {
          if (!input.customerId) { send(response, 400, { error: 'CUSTOMER_ID_REQUIRED' }); return; }
          list(finance.filter(row => row.customerId === input.customerId)); return;
        }
        send(response, 404, { error: 'INTEGRATION_API_NOT_FOUND' }); return;
      }
      if (request.method !== 'GET') { send(response, 405, { error: 'METHOD_NOT_ALLOWED' }); return; }
      if (url.pathname === '/records') { send(response, 200, records); return; }
      const resourceType = decodeURIComponent(url.pathname.slice(1)); send(response, 200, records.filter(record => record.resourceType === resourceType));
    } catch (error) { send(response, 400, { error: 'BAD_REQUEST', message: error.message }); }
  });
}
if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const port = Number(process.env.LEGACY_PORT || 9001);
  createLegacyDemoServer().listen(port, '127.0.0.1', () => console.log(`MoonBridge legacy demo is ready: http://127.0.0.1:${port}`));
}
