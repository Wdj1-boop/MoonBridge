import { centsToDecimal, decimalToCents } from './integration-executor.mjs';

export class IntegrationAggregator {
  aggregate(plan, execution) {
    const { outputs, failures } = execution; const rootStep = plan.steps.find(step => step.required) ?? plan.steps[0];
    const customer = outputs[rootStep?.id]?.selected; const metrics = {}; const details = {}; const metricCards = [];
    for (const step of plan.steps.filter(item => item.metric && outputs[item.id])) {
      const definition = step.metricDefinition ?? { code: step.metric, label: step.metric, kind: 'count', idFields: ['id'] };
      const rows = outputs[step.id].items ?? []; details[step.id] = rows;
      if (definition.kind === 'sum') {
        const totals = new Map();
        for (const row of rows) {
          const currency = row[definition.currencyField ?? 'currency'] ?? 'CNY';
          totals.set(currency, (totals.get(currency) ?? 0n) + decimalToCents(row[definition.field] ?? 0));
        }
        metrics[`${definition.code}ByCurrency`] = Object.fromEntries([...totals].map(([currency, value]) => [currency, centsToDecimal(value)]));
        if (totals.size === 1) metrics[definition.code] = centsToDecimal([...totals.values()][0]);
        metrics.currency = totals.size === 1 ? [...totals.keys()][0] : 'MULTIPLE';
        metricCards.push({ code: definition.code, kind: 'sum', label: definition.displayLabel ?? definition.label ?? definition.code, value: metrics[definition.code] ?? Object.values(metrics[`${definition.code}ByCurrency`]).join(' / '), currency: metrics.currency });
      } else {
        const fields = definition.idFields ?? ['id'];
        const unique = new Set(rows.map(row => fields.map(field => row[field]).find(value => value !== undefined && value !== null)).filter(value => value !== undefined));
        metrics[definition.code] = unique.size || rows.length;
        metricCards.push({ code: definition.code, kind: 'count', label: definition.displayLabel ?? definition.label ?? definition.code, value: metrics[definition.code], unit: definition.unit ?? '笔' });
      }
    }
    const requested = plan.goalSpec.metrics;
    const succeededMetrics = requested.filter(code => metrics[code] !== undefined || metrics[`${code}ByCurrency`] !== undefined);
    const status = !customer || (!succeededMetrics.length && !plan.goalSpec.customerOnly) ? 'failed' : failures.length || execution.skipped.length ? 'partial' : 'completed';
    const result = { customer, metrics, metricCards, requestedMetrics: requested, succeededMetrics, status, failures, skipped: execution.skipped, details, evidenceRunId: null };
    result.answer = this.answer(plan, result); return result;
  }
  answer(plan, result) {
    if (!result.customer) return `跨系统任务未能完成：${result.failures.map(item => item.message).join('；') || '未定位到查询主体'}。可在集成任务页查看步骤证据。`;
    const lines = [`已查询“${result.customer.name ?? result.customer.customerName ?? plan.goalSpec.customerName}”（编号：${result.customer.customerId ?? result.customer.id ?? '未返回'}）。`];
    for (const card of result.metricCards) {
      if (card.kind === 'sum') {
        const values = result.metrics[`${card.code}ByCurrency`] ?? { [card.currency]: card.value };
        lines.push(`${card.label}合计：${Object.entries(values).map(([currency, value]) => `${value} ${currency}`).join('；')}。`);
      } else lines.push(`${card.label.replace(/（.*$/, '')}共 ${card.value} ${card.unit}。`);
    }
    if (plan.goalSpec.customerOnly && !result.metricCards.length) lines.push('主体资料已通过实时接口返回。');
    if (result.failures.length) lines.push(`部分步骤未完成：${result.failures.map(item => `${item.interfaceCode}：${item.message}`).join('；')}。请联系部门负责人或系统管理员检查权限、服务认证和接口状态。`);
    lines.push('以上数字来自本次实时接口响应，不是知识库或模型估算；详细请求与响应可在集成任务证据中核对。');
    return lines.join('\n');
  }
}
