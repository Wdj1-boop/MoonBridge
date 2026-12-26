import http from "node:http";
import { createDelegationGuard } from "../moonbridge-service-sdk/index.mjs";

const port = Number(process.env.T100_ADAPTER_PORT || 3212);
const token = process.env.T100_ADAPTER_TOKEN || "demo-t100-adapter-token-123456";
const demo = process.env.T100_ALLOW_DEMO === "1";
const requireDelegation = process.env.T100_REQUIRE_DELEGATION === "1";
const authorize = createDelegationGuard({ introspectUrl: process.env.MOONBRIDGE_INTROSPECT_URL || "http://127.0.0.1:8321/api/v1/delegation/introspect", serviceId: process.env.T100_SERVICE_ID || "", serviceSecret: process.env.T100_SERVICE_SECRET || token, allowAnyAudience: demo });
const publicUrl = process.env.T100_PUBLIC_URL || `http://127.0.0.1:${port}`;
const schema = (required = ["customerId", "month"]) => ({ type: "object", properties: { customerId: { type: "string" }, month: { type: "string" } }, required, additionalProperties: false });
const operations = [
  { id: "queryCustomerOrders", module: "客户经营", capability: "客户经营", name: "T100 客户订单查询", description: "由 T100 只读适配器提供订单查询", method: "POST", path: "/operations/queryCustomerOrders", action: "read", scope: "t100.customer.orders.read", requestSchema: schema(), responseMapping: { departmentField: "department" }, evidence: { type: "adapter", confidence: "confirmed" } },
  { id: "queryCustomerProfit", module: "财务结算", capability: "财务结算", name: "T100 客户利润查询", description: "由 T100 只读适配器提供利润查询", method: "POST", path: "/operations/queryCustomerProfit", action: "read", scope: "t100.finance.profit.read", requestSchema: schema(), responseMapping: { departmentField: "department" }, evidence: { type: "adapter", confidence: "confirmed" } },
];
const metadata = { service: { name: "T100 演示 ERP", baseUrl: publicUrl, authType: "none", description: "传统 ERP 只读适配器演示" }, operations, evidence: [{ path: "t100/metadata", type: "adapter", confidence: "confirmed" }] };
const rows = {
  queryCustomerOrders: [{ orderId: "T100-SO-001", department: "sales-east", customerId: "C-102", month: "2026-11", amount: "1200.00", currency: "CNY" }],
  queryCustomerProfit: [{ profitId: "T100-P-001", department: "sales-east", customerId: "C-102", month: "2026-11", profit: "650.00", currency: "CNY" }],
};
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
      let identity;
      if (requireDelegation) identity = await authorize(req.headers, operations.find(item => item.id === match[1])?.scope);
      const input = JSON.parse(body || "{}");
      if (!input.customerId || !input.month) return send(422, { error: "CUSTOMER_AND_MONTH_REQUIRED" });
      const department = identity?.department || "sales-east";
      return send(200, { items: rows[match[1]].filter(row => row.customerId === input.customerId && row.month === input.month && row.department === department), department, complete: true });
    } catch (error) { return send(error.status || 400, { error: error.code || "INVALID_JSON" }); }
  }
  return send(404, { error: "T100_OPERATION_NOT_FOUND" });
});
server.listen(port, "127.0.0.1", () => console.log(`T100 readonly adapter | http://127.0.0.1:${port}`));
for (const signal of ["SIGINT", "SIGTERM"]) process.once(signal, () => server.close(() => process.exit(0)));
