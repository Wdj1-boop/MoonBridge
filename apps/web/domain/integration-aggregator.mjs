import { centsToDecimal, decimalToCents } from './integration-executor.mjs';

export class IntegrationAggregator {
  aggregate(plan, execution) {
    const { outputs, failures } = execution; const customer = outputs.customer?.selected;
    const metrics = {}; const details = {}; const currencies = new Set();
    if (outputs.orders) {
      const rows = outputs.orders.items; const unique = new Set(rows.map(row => row.orderId ?? row.id).filter(Boolean));
      metrics.orderCount = unique.size || rows.length; details.orders = rows;
    }
    if (outputs.shipments) {
      const rows = outputs.shipments.items; const unique = new Set(rows.map(row => row.shipmentId ?? row.id).filter(Boolean));
      metrics.shipmentCount = unique.size || rows.length; details.shipments = rows;
    }
    if (outputs.finance) {
      const totals = new Map();
      for (const row of outputs.finance.items) {
        const currency = row.currency ?? 'CNY'; currencies.add(currency);
        totals.set(currency, (totals.get(currency) ?? 0n) + decimalToCents(row.profit ?? 0));
      }
      metrics.profitByCurrency = Object.fromEntries([...totals].map(([currency, value]) => [currency, centsToDecimal(value)]));
      if (totals.size === 1) metrics.profit = centsToDecimal([...totals.values()][0]);
      metrics.currency = totals.size === 1 ? [...totals.keys()][0] : 'MULTIPLE'; details.finance = outputs.finance.items;
    }
    const requested = plan.goalSpec.metrics; const succeededMetrics = requested.filter(metric => metric === 'orderCount' ? metrics.orderCount !== undefined : metric === 'shipmentCount' ? metrics.shipmentCount !== undefined : metrics.profitByCurrency !== undefined);
    const status = !customer || (!succeededMetrics.length && !plan.goalSpec.customerOnly) ? 'failed' : failures.length || execution.skipped.length ? 'partial' : 'completed';
    const result = { customer, metrics, requestedMetrics: requested, succeededMetrics, status, failures, skipped: execution.skipped, details, evidenceRunId: null };
    result.answer = this.answer(plan, result); return result;
  }
  answer(plan, result) {
    if (!result.customer) return `跨系统任务未能完成：${result.failures.map(item => item.message).join('；') || '未定位到客户'}。可在集成任务页查看步骤证据。`;
    const lines = [`已查询客户“${result.customer.name ?? result.customer.customerName ?? plan.goalSpec.customerName}”（客户编号：${result.customer.customerId ?? result.customer.id ?? '未返回'}）。`];
    if (result.metrics.orderCount !== undefined) lines.push(`订单共 ${result.metrics.orderCount} 笔。`);
    if (result.metrics.shipmentCount !== undefined) lines.push(`出货单共 ${result.metrics.shipmentCount} 笔。`);
    if (result.metrics.profitByCurrency) lines.push(`利润合计：${Object.entries(result.metrics.profitByCurrency).map(([currency, value]) => `${value} ${currency}`).join('；')}。`);
    if (plan.goalSpec.customerOnly && !result.metrics.orderCount && !result.metrics.shipmentCount) lines.push(`客户资料已通过实时接口返回。`);
    if (result.failures.length) lines.push(`部分步骤未完成：${result.failures.map(item => `${item.interfaceCode}：${item.message}`).join('；')}。请联系部门负责人或系统管理员检查权限、服务认证和接口状态。`);
    lines.push('以上数字来自本次实时接口响应，不是知识库或模型估算；详细请求与响应可在集成任务证据中核对。');
    return lines.join('\n');
  }
}
