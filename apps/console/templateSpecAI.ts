import type { ReportAgent, ReportBucket, ReportCatalog, ReportSpec, ReportVisualization } from "./report";

export const safeDetailField = (field: string) => !!field && !/password|secret|token|credential|apikey|api_key|private_key|connection_string/i.test(field);

export const fieldsForAgent = (agent: ReportAgent) => {
  const fields = new Set<string>();
  const add = (field?: string) => { if (field && safeDetailField(field)) fields.add(field); };
  for (const field of agent.fields || []) add(field);
  for (const entity of agent.entities || []) {
    for (const field of entity.fields || []) add(field);
    add(entity.ownerField);
    add(entity.departmentField);
  }
  for (const bucket of [...agent.metrics, ...agent.dimensions, ...agent.filters]) {
    add(bucket.field);
    add(bucket.timeField);
    add(bucket.sourceField);
    for (const field of Object.values(bucket.sourceFields || {})) add(String(field));
  }
  return [...fields];
};

const escapeRegExp = (value: string) => value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
const unique = <T,>(items: T[]) => [...new Set(items)];

const metricAliases = (metric: ReportBucket) => {
  const aliases = [metric.code, metric.label];
  if (metric.code.includes("order_count")) aliases.push("订单量", "订单数", "开单量");
  if (metric.code.includes("order_amount")) aliases.push("订单金额", "销售额");
  if (metric.code.includes("shipment")) aliases.push("出货单量", "出货量", "发货单量");
  if (metric.code.includes("gross_profit") || metric.code.includes("profit")) aliases.push("毛利", "利润", "已入账毛利");
  if (metric.code.includes("purchase")) aliases.push("采购单量", "采购量");
  return unique(aliases.filter(Boolean)).sort((a, b) => b.length - a.length);
};

const dimensionAliases = (dimension: ReportBucket) => {
  const aliases = [dimension.code, dimension.label];
  if (dimension.code.includes("month")) aliases.push("月份", "月度");
  if (dimension.code.includes("customer")) aliases.push("客户");
  if (dimension.code.includes("owner") || dimension.code.includes("employee")) aliases.push("业务员", "人员", "员工");
  if (dimension.code.includes("supplier")) aliases.push("供应商");
  if (dimension.code.includes("status") || dimension.code.includes("state")) aliases.push("状态", "单据状态");
  return unique(aliases.filter(Boolean)).sort((a, b) => b.length - a.length);
};

const mentioned = (instruction: string, aliases: string[]) => aliases.some(alias => alias && instruction.toLowerCase().includes(alias.toLowerCase()));
const aliasPosition = (instruction: string, aliases: string[]) => Math.min(...aliases.map(alias => instruction.toLowerCase().indexOf(alias.toLowerCase())).filter(index => index >= 0), Number.MAX_SAFE_INTEGER);
const removed = (instruction: string, aliases: string[]) => aliases.some(alias => {
  const value = escapeRegExp(alias);
  return new RegExp(`(?:去掉|删除|移除|取消|不要|不显示)\\s*${value}`, "i").test(instruction) || new RegExp(`${value}\\s*(?:去掉|删除|移除|取消|不要)`, "i").test(instruction);
});
const replaced = (instruction: string, source: string[], target: string[]) => source.some(left => target.some(right => new RegExp(`(?:把|将)?\\s*${escapeRegExp(left)}\\s*(?:改成|改为|换成|替换为|调整为)\\s*${escapeRegExp(right)}`, "i").test(instruction)));

const CHARTS = [
  { type: "LINE", aliases: ["趋势折线图", "折线图", "趋势图"] },
  { type: "AREA", aliases: ["面积趋势图", "面积图"] },
  { type: "BAR", aliases: ["排名柱状图", "柱状图", "条形图", "排名图"] },
  { type: "PIE", aliases: ["占比饼图", "饼图", "占比图"] },
  { type: "TABLE", aliases: ["明细表", "表格"] },
  { type: "KPI", aliases: ["KPI 指标卡", "KPI", "指标卡"] },
];

export function reconcileTemplateSpec(spec: ReportSpec, catalog: ReportCatalog | undefined, instruction: string) {
  const boundAgents = (catalog?.agents || []).filter(agent => spec.agentBindings.some(binding => binding.agentId === agent.agentId));
  const metricDefs = boundAgents.flatMap(agent => agent.metrics);
  const dimensionDefs = boundAgents.flatMap(agent => agent.dimensions);
  let metrics = [...spec.metrics];
  let dimensions = [...spec.dimensions];
  let visualizations: ReportVisualization[] = spec.visualizations.map(item => ({ ...item, metrics: item.metrics ? [...item.metrics] : undefined, y: item.y ? [...item.y] : undefined, columns: item.columns ? [...item.columns] : undefined }));
  const removedMetrics = new Set<string>();
  const replacedSources = new Set<string>();

  for (const source of metricDefs) {
    for (const target of metricDefs) {
      if (source.code === target.code || !replaced(instruction, metricAliases(source), metricAliases(target))) continue;
      removedMetrics.add(source.code);
      replacedSources.add(source.code);
      metrics = metrics.filter(item => item.code !== source.code);
      if (!metrics.some(item => item.code === target.code)) metrics.push({ code: target.code, aggregation: target.aggregation || "COUNT" });
      visualizations = visualizations.map(item => ({
        ...item,
        metrics: item.metrics?.map(code => code === source.code ? target.code : code),
        y: item.y?.map(code => code === source.code ? target.code : code),
        columns: item.columns?.map(code => code === source.code ? target.code : code),
      }));
    }
  }
  for (const metric of metricDefs) {
    if (!removed(instruction, metricAliases(metric))) continue;
    removedMetrics.add(metric.code);
    metrics = metrics.filter(item => item.code !== metric.code);
  }
  const mentionedMetrics = metricDefs.filter(metric => mentioned(instruction, metricAliases(metric))).sort((left, right) => aliasPosition(instruction, metricAliases(left)) - aliasPosition(instruction, metricAliases(right)));
  if (/(只看|仅看|只统计|仅统计)/.test(instruction) && mentionedMetrics.length) {
    const keep = new Set(mentionedMetrics.map(item => item.code));
    for (const metric of metrics) if (!keep.has(metric.code)) removedMetrics.add(metric.code);
    metrics = mentionedMetrics.map(metric => ({ code: metric.code, aggregation: metric.aggregation || "COUNT" }));
  } else {
    for (const metric of mentionedMetrics) {
      if (removedMetrics.has(metric.code) || replacedSources.has(metric.code)) continue;
      if (!metrics.some(item => item.code === metric.code)) metrics.push({ code: metric.code, aggregation: metric.aggregation || "COUNT" });
    }
  }

  for (const dimension of dimensionDefs) {
    const aliases = dimensionAliases(dimension);
    if (removed(instruction, aliases)) {
      dimensions = dimensions.filter(code => code !== dimension.code);
      continue;
    }
    if (aliases.some(alias => new RegExp(`(?:按|以|按照)\\s*${escapeRegExp(alias)}`, "i").test(instruction)) && !dimensions.includes(dimension.code)) dimensions.push(dimension.code);
  }

  for (const source of CHARTS) {
    for (const target of CHARTS) {
      if (source.type === target.type || !replaced(instruction, source.aliases, target.aliases)) continue;
      visualizations = visualizations.map(item => item.type === source.type ? { ...item, type: target.type } : item);
    }
  }
  for (const chart of CHARTS) {
    if (removed(instruction, chart.aliases)) visualizations = visualizations.filter(item => item.type !== chart.type);
  }
  if (/只保留|仅保留/.test(instruction)) {
    const keep = CHARTS.filter(chart => mentioned(instruction, chart.aliases)).map(chart => chart.type);
    if (keep.length) visualizations = visualizations.filter(item => keep.includes(item.type));
  }

  const primaryMetric = mentionedMetrics[0]?.code || metrics[0]?.code || "";
  const requestedDimension = dimensionDefs.find(dimension => dimensionAliases(dimension).some(alias => new RegExp(`(?:按|以|按照)\\s*${escapeRegExp(alias)}`, "i").test(instruction)))?.code || dimensions[0] || "";
  const metricNear = (keyword: string) => {
    const position = instruction.toLowerCase().indexOf(keyword.toLowerCase());
    if (position < 0) return primaryMetric;
    return [...mentionedMetrics].sort((left, right) => Math.abs(aliasPosition(instruction, metricAliases(left)) - position) - Math.abs(aliasPosition(instruction, metricAliases(right)) - position))[0]?.code || primaryMetric;
  };
  const dimensionNear = (keyword: string) => {
    const position = instruction.toLowerCase().indexOf(keyword.toLowerCase());
    if (position < 0) return requestedDimension;
    return [...dimensionDefs].sort((left, right) => Math.abs(aliasPosition(instruction, dimensionAliases(left)) - position) - Math.abs(aliasPosition(instruction, dimensionAliases(right)) - position))[0]?.code || requestedDimension;
  };
  for (const chart of CHARTS) {
    if (!mentioned(instruction, chart.aliases) || !/(增加|添加|补充|新增|生成|展示|查看)/.test(instruction)) continue;
    if (visualizations.some(item => item.type === chart.type) && !/(增加一个|添加一个|新增一个|新增|增加|添加|补充)/.test(instruction)) continue;
    const chartAlias = chart.aliases.map(alias => instruction.toLowerCase().indexOf(alias.toLowerCase())).filter(index => index >= 0).sort((a, b) => a - b)[0];
    const chartKeyword = chartAlias >= 0 ? instruction.slice(chartAlias, chartAlias + 12) : chart.aliases[0];
    const chartMetric = metricNear(chartKeyword);
    const chartDimension = dimensionNear(chartKeyword);
    if (chart.type === "KPI") visualizations.push({ type: "KPI", metrics: metrics.map(item => item.code).slice(0, 6) });
    else if (chart.type === "TABLE") visualizations.push({ type: "TABLE", columns: [...dimensions, ...metrics.map(item => item.code)] });
    else if (chartDimension && chartMetric) {
      const metric = metricDefs.find(item => item.code === chartMetric);
      const dimension = dimensionDefs.find(item => item.code === chartDimension);
      visualizations.push({ type: chart.type, x: chartDimension, y: [chartMetric], title: `${metric?.label || chartMetric}${dimension?.label ? `按${dimension.label}` : ""}${chart.aliases[0]}`, ...(chart.type === "BAR" || chart.type === "PIE" ? { limit: 10 } : {}) });
    }
  }

  const selectedCodes = new Set(metrics.map(item => item.code));
  let comparisons = [...(spec.comparisons || [])];
  if (/(同比|YOY)/i.test(instruction) && !/(去掉|删除|移除|取消|不要)[^，。；]*同比/.test(instruction)) {
    const metric = metricNear("同比");
    if (metric && !comparisons.some(item => item.metric === metric && item.type === "YOY")) comparisons.push({ metric, type: "YOY" });
  }
  if (/(环比|MOM)/i.test(instruction) && !/(去掉|删除|移除|取消|不要)[^，。；]*环比/.test(instruction)) {
    const metric = metricNear("环比");
    if (metric && !comparisons.some(item => item.metric === metric && item.type === "MOM")) comparisons.push({ metric, type: "MOM" });
  }
  if (/(去掉|删除|移除|取消|不要)[^，。；]*同比/.test(instruction)) comparisons = comparisons.filter(item => item.type !== "YOY");
  if (/(去掉|删除|移除|取消|不要)[^，。；]*环比/.test(instruction)) comparisons = comparisons.filter(item => item.type !== "MOM");
  comparisons = comparisons.filter((item, index, all) => selectedCodes.has(item.metric) && all.findIndex(other => other.metric === item.metric && other.type === item.type) === index).slice(0, 6);

  const selectedDimensions = new Set(dimensions);
  visualizations = visualizations.map(item => {
    if (item.type === "KPI") return { ...item, metrics: unique([...(item.metrics || []), ...selectedCodes].filter(code => selectedCodes.has(code))).slice(0, 6) };
    if (item.type === "TABLE") {
      const columns = unique((item.columns || []).filter(column => !removedMetrics.has(column) && (selectedCodes.has(column) || selectedDimensions.has(column) || boundAgents.some(agent => fieldsForAgent(agent).includes(column)))));
      for (const metric of metrics) if (!columns.includes(metric.code)) columns.push(metric.code);
      return { ...item, columns: columns.slice(0, 30) };
    }
    const y = unique((item.y || []).filter(code => selectedCodes.has(code)));
    const x = item.x && selectedDimensions.has(item.x) ? item.x : requestedDimension;
    return { ...item, x, y: y.length ? y : primaryMetric ? [primaryMetric] : [] };
  }).filter(item => {
    if (item.type === "KPI") return !!(item.metrics || []).length;
    if (item.type === "TABLE") return !!(item.columns || []).length;
    return !!item.x && !!(item.y || []).length;
  });
  if (!visualizations.length && metrics.length) visualizations.push({ type: "KPI", metrics: metrics.map(item => item.code).slice(0, 6) });
  const notices = metrics.length ? [] : ["模板至少需要保留一项授权指标。"];
  if (visualizations.length > 10) notices.push("单个模板最多保留10个视图，超出部分已忽略。");
  visualizations = visualizations.slice(0, 10);

  const nextSpec: ReportSpec = { ...spec, metrics, dimensions, visualizations, comparisons };
  return {
    spec: nextSpec,
    changed: JSON.stringify(nextSpec) !== JSON.stringify(spec),
    canProvide: metrics.length > 0 && visualizations.length > 0,
    notices,
  };
}
