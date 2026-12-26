import http from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { createDelegationGuard } from "../moonbridge-service-sdk/index.mjs";

const CONTROL_CHARS = /[\u0000-\u001f\u007f]/;
const LOOPBACK_HOSTS = new Set(["127.0.0.1", "localhost", "::1", "[::1]"]);
const BLOCKED_HOSTS = new Set(["169.254.169.254", "metadata.google.internal", "metadata"]);
const validAdapterPortText = value => {
  if (!value || value.length > 5) return false;
  const first = value.charCodeAt(0);
  if (first < 49 || first > 57) return false;
  for (let index = 1; index < value.length; index++) {
    const code = value.charCodeAt(index);
    if (code < 48 || code > 57) return false;
  }
  return true;
};
const validAdapterToken = value => {
  if (typeof value !== "string" || value.length < 32 || value.length > 512) return false;
  for (let index = 0; index < value.length; index++) {
    const code = value.charCodeAt(index);
    if (code < 33 || code > 126) return false;
  }
  return true;
};
const validAdapterPublicUrl = raw => {
  if (typeof raw !== "string" || !raw || raw.length > 512 || CONTROL_CHARS.test(raw) || /\s/.test(raw)) return false;
  let url;
  try { url = new URL(raw); } catch { return false; }
  if (url.protocol !== "http:" && url.protocol !== "https:") return false;
  if (url.username || url.password || url.search || url.hash) return false;
  const host = url.hostname.toLowerCase();
  if (BLOCKED_HOSTS.has(host)) return false;
  if (url.protocol === "http:" && !LOOPBACK_HOSTS.has(host)) return false;
  return true;
};
export function t100AdapterStartConfig(env = process.env) {
  const rawPort = env.T100_ADAPTER_PORT;
  const portText = rawPort === undefined || rawPort === "" ? "3212" : String(rawPort);
  if (!validAdapterPortText(portText)) throw Error("T100_ADAPTER_PORT must be an integer between 1 and 65535");
  const port = Number(portText);
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw Error("T100_ADAPTER_PORT must be an integer between 1 and 65535");
  const rawDemo = env.T100_ALLOW_DEMO;
  if (rawDemo !== undefined && !["", "0", "1"].includes(String(rawDemo))) throw Error("T100_ALLOW_DEMO must be 0 or 1");
  const demo = rawDemo === "1";
  const rawToken = env.T100_ADAPTER_TOKEN;
  const token = rawToken === undefined ? "" : String(rawToken);
  if (token && !validAdapterToken(token)) throw Error("T100_ADAPTER_TOKEN must contain 32-512 printable ASCII characters without whitespace");
  if (!demo && !token) throw Error("T100_ADAPTER_TOKEN is required when T100_ALLOW_DEMO is not enabled");
  const rawUrl = env.T100_PUBLIC_URL;
  const publicUrl = rawUrl === undefined || rawUrl === "" ? `http://127.0.0.1:${port}` : String(rawUrl);
  if (!validAdapterPublicUrl(publicUrl)) throw Error("T100_PUBLIC_URL must be an http(s) URL without credentials, query or fragment; non-loopback URLs must use https");
  if (demo && !LOOPBACK_HOSTS.has(new URL(publicUrl).hostname.toLowerCase())) throw Error("T100_PUBLIC_URL must be loopback when T100_ALLOW_DEMO is enabled");
  return { port, demo, token, publicUrl };
}
const schema = (required = ["customerId", "month"]) => ({ type: "object", properties: { customerId: { type: "string" }, month: { type: "string" } }, required, additionalProperties: false });
const operations = [
  { id: "queryCustomerOrders", module: "客户经营", capability: "客户经营", name: "T100 客户订单查询", description: "由 T100 只读适配器提供订单查询", method: "POST", path: "/operations/queryCustomerOrders", action: "read", scope: "t100.customer.orders.read", requestSchema: schema(), responseMapping: { departmentField: "department" }, evidence: { type: "adapter", confidence: "confirmed" } },
  { id: "queryCustomerProfit", module: "财务结算", capability: "财务结算", name: "T100 客户利润查询", description: "由 T100 只读适配器提供利润查询", method: "POST", path: "/operations/queryCustomerProfit", action: "read", scope: "t100.finance.profit.read", requestSchema: schema(), responseMapping: { departmentField: "department" }, evidence: { type: "adapter", confidence: "confirmed" } },
];
const metadataFor = ({ publicUrl, demo }) => ({ service: { name: "T100 演示 ERP", baseUrl: publicUrl, authType: demo ? "none" : "bearer", description: "传统 ERP 只读适配器演示" }, operations, evidence: [{ path: "t100/metadata", type: "adapter", confidence: "confirmed" }] });
const rows = {
  queryCustomerOrders: [{ orderId: "T100-SO-001", department: "sales-east", customerId: "C-102", month: "2026-11", amount: "1200.00", currency: "CNY" }],
  queryCustomerProfit: [{ profitId: "T100-P-001", department: "sales-east", customerId: "C-102", month: "2026-11", profit: "650.00", currency: "CNY" }],
};
function validOperationInput(input, required) {
  if (!input || typeof input !== "object" || Array.isArray(input)) return false;
  const allowed = new Set(["customerId", "month"]);
  if (Object.keys(input).some(key => !allowed.has(key))) return false;
  return required.every(key => typeof input[key] === "string" && input[key].trim().length > 0);
}

export function createT100AdapterServer(config) {
  const { demo, token } = config;
  const requireDelegation = config.requireDelegation === true;
  const authorize = requireDelegation ? createDelegationGuard({
    introspectUrl: config.introspectUrl,
    serviceId: config.serviceId || "",
    serviceSecret: config.serviceSecret || token,
    allowAnyAudience: demo,
  }) : null;
  const metadata = metadataFor(config);
  const server = http.createServer(async (req, res) => {
  const send = (status, value) => { res.writeHead(status, { "Content-Type": "application/json", "Cache-Control": "no-store" }); res.end(JSON.stringify(value)); };
  if (req.url === "/health") return send(200, { status: "ok", service: "T100 Readonly Adapter", operations: operations.length, delegationRequired: requireDelegation });
  if (!demo && req.headers.authorization !== `Bearer ${token}`) return send(401, { error: "T100_ADAPTER_UNAUTHORIZED" });
  if (req.url === "/metadata") return send(200, metadata);
  const match = req.url.match(/^\/operations\/(queryCustomerOrders|queryCustomerProfit)$/) || req.url.match(/^\/(queryCustomerOrders|queryCustomerProfit)$/);
  if (match && req.method === "POST") {
    let body = "";
    for await (const chunk of req) body += chunk;
    try {
      const identity = authorize ? await authorize(req.headers, operations.find(item => item.id === match[1])?.scope) : null;
      const input = JSON.parse(body || "{}");
      if (!validOperationInput(input, ["customerId", "month"])) return send(422, { error: "CUSTOMER_AND_MONTH_REQUIRED" });
      const department = identity?.department || "sales-east";
      return send(200, { items: rows[match[1]].filter(row => row.customerId === input.customerId && row.month === input.month && row.department === department), department, complete: true });
    } catch (error) { return send(error.status || 400, { error: error.code || "INVALID_JSON" }); }
  }
  return send(404, { error: "T100_OPERATION_NOT_FOUND" });
  });
  return server;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const baseConfig = t100AdapterStartConfig(process.env);
    const rawDelegation = process.env.T100_REQUIRE_DELEGATION;
    if (rawDelegation !== undefined && !["", "0", "1"].includes(String(rawDelegation))) throw Error("T100_REQUIRE_DELEGATION must be 0 or 1");
    const requireDelegation = rawDelegation === "1";
    const serviceId = String(process.env.T100_SERVICE_ID || "");
    const serviceSecret = String(process.env.T100_SERVICE_SECRET || baseConfig.token);
    const introspectUrl = String(process.env.MOONBRIDGE_INTROSPECT_URL || "");
    if (requireDelegation && !baseConfig.demo && !serviceId) throw Error("T100_SERVICE_ID is required outside demo mode when delegation is enabled");
    if (requireDelegation && !validAdapterToken(serviceSecret)) throw Error("T100_SERVICE_SECRET must contain 32-512 printable ASCII characters without whitespace");
    if (requireDelegation && !validAdapterPublicUrl(introspectUrl)) throw Error("MOONBRIDGE_INTROSPECT_URL must be a valid http(s) URL when delegation is enabled");
    const config = { ...baseConfig, requireDelegation, serviceId, serviceSecret, introspectUrl };
    const server = createT100AdapterServer(config);
    server.listen(config.port, "127.0.0.1", () => console.log(`T100 readonly adapter | http://127.0.0.1:${config.port}`));
    for (const signal of ["SIGINT", "SIGTERM"]) process.once(signal, () => server.close(() => process.exit(0)));
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
