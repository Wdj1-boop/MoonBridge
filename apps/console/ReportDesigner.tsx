import { useEffect, useMemo, useState } from "react";
import {
  Activity,
  CalendarDays,
  ChartNoAxesCombined,
  Copy,
  FilePlus2,
  Filter,
  Layers3,
  Play,
  Plus,
  RefreshCw,
  Sparkles,
  Trash2,
  WandSparkles,
} from "lucide-react";
import {
  defaultReportSpec,
  reportAgentById,
  reportBucketByCode,
  reportChartLabel,
  reportDataScopeLabel,
  reportFilterOperatorsFor,
  reportFilterByField,
  reportOwnerLabel,
  reportStateLabel,
  reportStateTone,
} from "./report";
import type { ReportAgent, ReportCatalog, ReportSpec, ReportTemplateSummary, ReportVisualization } from "./report";

type DesignerProps = {
  question: string;
  setQuestion: (value: string) => void;
  catalog?: ReportCatalog;
  selectedTemplate?: ReportTemplateSummary;
  spec?: ReportSpec;
  busy?: boolean;
  generating?: boolean;
  hasRun?: boolean;
  onGenerate: () => void;
  onPreview: () => void;
  onUseTemplate?: () => void;
  onNewReport: () => void;
  onCopyTemplate?: () => void;
  onRefreshRun?: () => void;
};

const suggestions = [
  "统计我今年每月开了多少单，按客户排名，展示趋势图和明细表",
  "列出我本月开的所有有效订单，按开单时间倒序",
  "生成上月已入账毛利报表，按客户展示",
];

export function ReportDesigner({
  question,
  setQuestion,
  catalog,
  selectedTemplate,
  spec,
  busy,
  generating,
  hasRun,
  onGenerate,
  onPreview,
  onUseTemplate,
  onNewReport,
  onCopyTemplate,
  onRefreshRun,
}: DesignerProps) {
  const hasAgents = !!catalog?.agents.length;
  return (
    <section className={"report-designer " + (hasRun ? "is-compact" : "is-initial")} aria-label="报表需求区">
      <div className="report-design-head">
        <div>
          <span className="eyebrow">AI 报表助手</span>
          <h2><Sparkles />{hasRun ? "继续调整分析需求" : "用一句话生成报表"}</h2>
          <p>自动匹配当前账号可用的 Agent、指标与数据范围，生成可交互图表和业务明细。</p>
        </div>
        <div className="report-design-actions">
          <button type="button" onClick={onNewReport}><FilePlus2 />新建报表</button>
          {selectedTemplate && onCopyTemplate && <button type="button" onClick={onCopyTemplate}><Copy />复制为个人模板</button>}
        </div>
      </div>
      {selectedTemplate && !hasRun && (
        <div className="report-selected-template">
          <div>
            <strong>{selectedTemplate.name}</strong>
            <span className={"badge " + reportStateTone(selectedTemplate.status)}>{reportStateLabel(selectedTemplate.status)}</span>
            <span className="badge grey">{reportOwnerLabel(selectedTemplate.ownerType)}</span>
            <small>v{selectedTemplate.version} · {selectedTemplate.description || "模板只描述分析方式，不携带 Agent 或数据权限"}</small>
          </div>
          {onUseTemplate && <button type="button" onClick={onUseTemplate}><Play />按模板生成</button>}
        </div>
      )}
      <div className="report-requirement">
        <label htmlFor="report-question">报表需求</label>
        <textarea
          id="report-question"
          rows={hasRun ? 2 : 3}
          maxLength={3000}
          value={question}
          onChange={event => setQuestion(event.target.value)}
          placeholder="例如：统计我今年每月开了多少单，按客户排名，展示趋势图和明细表"
        />
        {hasRun ? (
          <details className="report-suggestion-disclosure">
            <summary>查看示例需求</summary>
            <div className="report-suggestion-row">{suggestions.map(text => <button type="button" className="report-suggestion" key={text} onClick={() => setQuestion(text)}>{text}</button>)}</div>
          </details>
        ) : (
          <div className="report-suggestion-row">{suggestions.map(text => <button type="button" className="report-suggestion" key={text} onClick={() => setQuestion(text)}>{text}</button>)}</div>
        )}
        <div className="report-generate-row">
          <button
            type="button"
            className="primary report-generate-button"
            disabled={busy || generating || !question.trim() || !hasAgents}
            onClick={onGenerate}
          >
            <WandSparkles />{generating ? "正在生成…" : "生成报表"}
          </button>
          {!hasRun && <button type="button" disabled={busy || !spec || !hasAgents} onClick={onPreview}>
            <RefreshCw />按当前配置预览
          </button>}
          {hasRun && onRefreshRun && <button type="button" onClick={onRefreshRun}><RefreshCw />刷新当前数据</button>}
          {!hasAgents && <span className="report-inline-warning">当前账号没有可用于报表的 Agent，请联系部门负责人授权。</span>}
        </div>
      </div>
    </section>
  );
}

type ConfigProps = {
  catalog?: ReportCatalog;
  spec?: ReportSpec;
  setSpec: (next: ReportSpec) => void;
  selectedTemplate?: ReportTemplateSummary;
  onPreview: () => void;
  busy?: boolean;
};

const asText = (value: unknown) => {
  if (Array.isArray(value)) return value.map(String).join(", ");
  return value == null ? "" : String(value);
};

const parseFilterValue = (operator: string, raw: string, previous: unknown) => {
  if (operator === "BETWEEN") {
    const existing = Array.isArray(previous) ? previous : ["", ""];
    return [raw, String(existing[1] ?? "")];
  }
  if (operator === "IN") {
    return raw.split(/[,，]/).map(item => item.trim()).filter(Boolean);
  }
  return raw;
};

const dateInputValue = (value: unknown) => String(value ?? "").match(/^\d{4}-\d{2}-\d{2}/)?.[0] || "";
const shiftDate = (value: string, days: number) => {
  const match = value.match(/^(\d{4})-(\d{2})-(\d{2})$/);
  if (!match) return value;
  const date = new Date(Date.UTC(Number(match[1]), Number(match[2]) - 1, Number(match[3])));
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
};
const exclusiveEndDisplay = (value: unknown) => {
  const text = String(value ?? "");
  return /^\d{4}-\d{2}-\d{2}$/.test(text) ? shiftDate(text, -1) : dateInputValue(value);
};
const isDateFilter = (field: string, dataType?: string) => /date|time/i.test(dataType || "") || /(At|Date|Time|Day)$/i.test(field);
const supportsManualDate = (operator: string) => operator === "BETWEEN";
const currentYearRange = () => {
  const year = new Date().getFullYear();
  return [`${year}-01-01`, `${year + 1}-01-01`];
};

export function ReportConfigPanel({ catalog, spec, setSpec, selectedTemplate, onPreview, busy }: ConfigProps) {
  const [chartType, setChartType] = useState("BAR");
  const [metricToAdd, setMetricToAdd] = useState("");
  const [dimensionToAdd, setDimensionToAdd] = useState("");
  const [metricAddOpen, setMetricAddOpen] = useState(false);
  const [dimensionAddOpen, setDimensionAddOpen] = useState(false);
  const agentId = spec?.agentBindings?.[0]?.agentId || "";
  const agent: ReportAgent | undefined = reportAgentById(catalog, agentId) || catalog?.agents[0];
  const fallbackAgent = agent || catalog?.agents[0];
  const availableMetrics = fallbackAgent?.metrics || [];
  const availableDimensions = fallbackAgent?.dimensions || [];
  const availableFilters = fallbackAgent?.filters || [];
  const metricCodes = spec?.metrics?.map(item => item.code) || [];
  const dimensionCodes = spec?.dimensions || [];
  const addableMetrics = availableMetrics.filter(metric => !metricCodes.includes(metric.code));
  const addableDimensions = availableDimensions.filter(dimension => !dimensionCodes.includes(dimension.code) && dimension.groupable !== false);

  useEffect(() => {
    setMetricToAdd("");
    setDimensionToAdd("");
    setMetricAddOpen(false);
    setDimensionAddOpen(false);
  }, [agentId]);

  const metricDefs = useMemo(() => {
    const map: Record<string, { label: string; unit?: string; currency?: string; description?: string }> = {};
    for (const metric of availableMetrics) {
      map[metric.code] = { label: metric.label, unit: metric.unit, currency: metric.currency, description: metric.description };
    }
    return map;
  }, [availableMetrics]);

  if (!spec) {
    return (
      <aside className="report-config card" aria-label="报表配置栏">
        <h3><Layers3 />报表配置</h3>
        <p className="report-config-empty">生成报表或选择模板后，可在这里调整指标、维度、筛选条件、图表类型和数据范围。</p>
      </aside>
    );
  }

  if (!availableMetrics.length) {
    return (
      <aside className="report-config card" aria-label="报表配置栏">
        <h3><Layers3 />报表配置</h3>
        <p className="report-config-empty">当前账号没有可用的报表 Agent 与指标，请联系部门负责人调整 Agent 报表能力或授权。</p>
      </aside>
    );
  }

  const update = (patch: Partial<ReportSpec>) => setSpec({ ...spec, ...patch });

  const selectAgent = (nextAgentId: string) => {
    const next = reportAgentById(catalog, nextAgentId);
    if (!next) return;
    setSpec(defaultReportSpec(next));
  };

  const toggleMetric = (code: string, checked: boolean) => {
    const definition = reportBucketByCode(availableMetrics, code);
    const nextMetrics = checked
      ? [...spec.metrics.filter(item => item.code !== code), { code, aggregation: definition?.aggregation || "COUNT" }]
      : spec.metrics.filter(item => item.code !== code);
    const remaining = new Set(nextMetrics.map(item => item.code));
    const visualizations: ReportVisualization[] = [];
    for (const visualization of spec.visualizations) {
      if (visualization.type === "KPI") {
        const metrics = (visualization.metrics || []).filter(item => remaining.has(item));
        if (metrics.length) visualizations.push({ ...visualization, metrics });
      } else if (visualization.type === "TABLE") {
        const columns = (visualization.columns || []).filter(column => !metricDefs[column] || remaining.has(column));
        if (columns.length) visualizations.push({ ...visualization, columns });
      } else {
        const y = (visualization.y || []).filter(item => remaining.has(item));
        if (y.length) visualizations.push({ ...visualization, y });
      }
    }
    if (checked) {
      let included = false;
      const withPreview = visualizations.map(visualization => {
        if (!included && visualization.type === "KPI" && !(visualization.metrics || []).includes(code) && (visualization.metrics || []).length < 6) {
          included = true;
          return { ...visualization, metrics: [...(visualization.metrics || []), code] };
        }
        return visualization;
      });
      if (!included) withPreview.push({ type: "KPI", metrics: [code] });
      update({ metrics: nextMetrics, visualizations: withPreview });
      return;
    }
    update({ metrics: nextMetrics, visualizations });
  };

  const toggleDimension = (code: string, checked: boolean) => {
    const nextDimensions = checked
      ? [...spec.dimensions.filter(item => item !== code), code]
      : spec.dimensions.filter(item => item !== code);
    const remaining = new Set(nextDimensions);
    const visualizations: ReportVisualization[] = [];
    for (const visualization of spec.visualizations) {
      if (visualization.type === "TABLE") {
        const columns = (visualization.columns || []).filter(column => column !== code || remaining.has(code));
        visualizations.push({ ...visualization, columns });
      } else if (["LINE", "BAR", "AREA", "PIE"].includes(visualization.type)) {
        if (visualization.x && remaining.has(visualization.x)) visualizations.push(visualization);
      } else {
        visualizations.push(visualization);
      }
    }
    if (checked) {
      let included = false;
      const withPreview = visualizations.map(visualization => {
        if (!included && visualization.type === "TABLE" && !(visualization.columns || []).includes(code)) {
          included = true;
          return { ...visualization, columns: [...(visualization.columns || []), code].slice(0, 30) };
        }
        return visualization;
      });
      if (!included) withPreview.push({ type: "TABLE", columns: [code, ...spec.metrics.map(item => item.code)] });
      update({ dimensions: nextDimensions, visualizations: withPreview });
      return;
    }
    update({ dimensions: nextDimensions, visualizations });
  };

  const addFilter = () => {
    const first = availableFilters[0];
    const field = first?.field || "";
    if (!field) return;
    const operators = reportFilterOperatorsFor(fallbackAgent, field);
    update({
      filters: [...spec.filters, { field, operator: operators[0] || "EQ", value: operators[0] === "BETWEEN" ? ["", ""] : "" }],
    });
  };

  const updateFilter = (index: number, patch: Partial<{ field: string; operator: string; value: unknown }>) => {
    const filters = spec.filters.map((item, itemIndex) => {
      if (itemIndex !== index) return item;
      const next = { ...item, ...patch };
      if (patch.field && patch.field !== item.field) {
        const operators = reportFilterOperatorsFor(fallbackAgent, patch.field);
        next.operator = operators[0] || "EQ";
        next.value = next.operator === "BETWEEN" ? ["", ""] : "";
      }
      if (patch.operator && patch.operator !== item.operator) {
        if (patch.operator === "BETWEEN") next.value = ["", ""];
        else if (patch.operator === "IN") next.value = Array.isArray(item.value) ? item.value : asText(item.value).split(/[,，]/).map(text => text.trim()).filter(Boolean);
        else next.value = Array.isArray(item.value) ? item.value.join(",") : item.value;
      }
      return next;
    });
    update({ filters });
  };

  const removeFilter = (index: number) => {
    update({ filters: spec.filters.filter((_, itemIndex) => itemIndex !== index) });
  };

  const addVisualization = () => {
    const metric = spec.metrics[0]?.code;
    const dimension = spec.dimensions[0];
    if (!metric) return;
    let next: ReportVisualization | undefined;
    if (chartType === "KPI") {
      next = { type: "KPI", metrics: spec.metrics.slice(0, 4).map(item => item.code) };
    } else if (["LINE", "BAR", "AREA", "PIE"].includes(chartType)) {
      if (!dimension) return;
      next = { type: chartType, x: dimension, y: [metric], ...(chartType === "BAR" || chartType === "PIE" ? { limit: 10 } : {}) };
    } else if (chartType === "TABLE") {
      const fields = (fallbackAgent?.fields || []).filter(field => !/password|secret|token|credential|key/i.test(field)).slice(0, 6);
      const columns = [...spec.dimensions, ...fields, ...spec.metrics.map(item => item.code)].filter((item, index, all) => all.indexOf(item) === index).slice(0, 12);
      next = { type: "TABLE", columns };
    }
    if (next) update({ visualizations: [...spec.visualizations, next] });
  };

  const removeVisualization = (index: number) => {
    update({ visualizations: spec.visualizations.filter((_, itemIndex) => itemIndex !== index) });
  };

  const allowedScopes = fallbackAgent?.allowedDataScopes || ["CURRENT_USER"];

  return (
    <aside className="report-config card" aria-label="报表配置栏">
      <h3><Layers3 />报表配置</h3>
      <div className="report-config-section">
        <label>报表 Agent
          <select value={agent?.agentId || ""} onChange={event => selectAgent(event.target.value)}>
            {(catalog?.agents || []).map(item => (
              <option key={item.agentId} value={item.agentId}>{item.name} · v{item.version}</option>
            ))}
          </select>
        </label>
        <small>只显示当前账号有权限使用的报表 Agent。模板不会携带创建人的权限。</small>
      </div>
      <div className="report-config-section">
        <label>数据范围
          <select value={spec.dataScope?.type || "CURRENT_USER"} onChange={event => update({ dataScope: { type: event.target.value } })}>
            {allowedScopes.map(scope => <option key={scope} value={scope}>{reportDataScopeLabel(scope)}</option>)}
          </select>
        </label>
        <small>“我”由服务端解析为当前登录员工；下级范围仅包含当前领导已获授权的成员。</small>
      </div>
      <div className="report-config-section">
        <div className="report-config-title"><span><ChartNoAxesCombined />指标</span><span className="report-config-title-actions"><small>已选 {spec.metrics.length} 项</small><button type="button" className="icon ghost report-add-toggle" aria-label="展开添加指标" aria-expanded={metricAddOpen} title="添加指标" onClick={() => setMetricAddOpen(open => !open)}><Plus /></button></span></div>
        <div className="report-check-list">
          {availableMetrics.map(metric => {
            const checked = metricCodes.includes(metric.code);
            return (
              <label className={"report-check " + (checked ? "checked" : "")} key={metric.code}>
                <input type="checkbox" checked={checked} onChange={event => toggleMetric(metric.code, event.target.checked)} />
                <span>
                  <strong>{metric.label}</strong>
                  <small>{metric.description || `${metric.aggregation || "指标"} · ${metric.unit || metric.currency || "数值"}`}</small>
                </span>
              </label>
            );
          })}
        </div>
        {metricAddOpen && <div className="report-config-add-panel">
          {addableMetrics.length ? (
            <div className="report-config-add">
              <select aria-label="选择要添加的指标" value={metricToAdd} onChange={event => setMetricToAdd(event.target.value)}>
                <option value="">选择要添加的指标</option>
                {addableMetrics.map(metric => <option key={metric.code} value={metric.code}>{metric.label}</option>)}
              </select>
              <button type="button" className="report-mini-button" disabled={!metricToAdd} onClick={() => { toggleMetric(metricToAdd, true); setMetricToAdd(""); }}><Plus />添加指标</button>
            </div>
          ) : <small>当前 Agent 的授权指标已全部添加。</small>}
          <small>只能添加当前 Agent 已授权的指标，添加后会同步进入报表预览。</small>
        </div>}
      </div>
      <div className="report-config-section">
        <div className="report-config-title"><span><Layers3 />维度</span><span className="report-config-title-actions"><small>已选 {spec.dimensions.length} 项</small><button type="button" className="icon ghost report-add-toggle" aria-label="展开添加维度" aria-expanded={dimensionAddOpen} title="添加维度" onClick={() => setDimensionAddOpen(open => !open)}><Plus /></button></span></div>
        <div className="report-check-list report-dimension-list">
          {availableDimensions.map(dimension => {
            const checked = dimensionCodes.includes(dimension.code);
            return (
              <label className={"report-check " + (checked ? "checked" : "")} key={dimension.code}>
                <input type="checkbox" checked={checked} disabled={dimension.groupable === false} onChange={event => toggleDimension(dimension.code, event.target.checked)} />
                <span><strong>{dimension.label}</strong><small>{dimension.transform === "MONTH" ? "按月分组" : dimension.dataType || "维度"}</small></span>
              </label>
            );
          })}
        </div>
        {dimensionAddOpen && <div className="report-config-add-panel">
          {addableDimensions.length ? (
            <div className="report-config-add">
              <select aria-label="选择要添加的维度" value={dimensionToAdd} onChange={event => setDimensionToAdd(event.target.value)}>
                <option value="">选择要添加的维度</option>
                {addableDimensions.map(dimension => <option key={dimension.code} value={dimension.code}>{dimension.label}</option>)}
              </select>
              <button type="button" className="report-mini-button" disabled={!dimensionToAdd} onClick={() => { toggleDimension(dimensionToAdd, true); setDimensionToAdd(""); }}><Plus />添加维度</button>
            </div>
          ) : <small>当前 Agent 的可用维度已全部添加。</small>}
          <small>维度只能来自授权能力，添加后会加入明细表，也可用于图表配置。</small>
        </div>}
      </div>
      <div className="report-config-section">
        <div className="report-config-title"><span><Filter />筛选条件</span><button type="button" className="report-mini-button" disabled={!availableFilters.length} onClick={addFilter}><Plus />添加</button></div>
        {spec.filters.map((filter, index) => {
          const definition = reportFilterByField(fallbackAgent, filter.field);
          const operators = reportFilterOperatorsFor(fallbackAgent, filter.field);
          const valueArray = Array.isArray(filter.value) ? filter.value : [];
          const dateFilter = isDateFilter(filter.field, definition?.dataType);
          const manualDateAvailable = dateFilter && supportsManualDate(filter.operator);
          const manualDate = manualDateAvailable && (filter.operator === "BETWEEN"
            ? valueArray.every(value => !String(value ?? "").includes("{{"))
            : !asText(filter.value).includes("{{"));
          return (
            <div className="report-filter-row" key={index}>
              <div className="report-filter-line">
                <select aria-label="筛选字段" value={filter.field} onChange={event => updateFilter(index, { field: event.target.value })}>
                  {availableFilters.map(item => <option key={item.field} value={item.field}>{item.label || item.field}</option>)}
                </select>
                <select aria-label="筛选操作" value={filter.operator} onChange={event => updateFilter(index, { operator: event.target.value })}>
                  {operators.map(operator => <option key={operator} value={operator}>{reportOperatorHint(operator)}</option>)}
                </select>
                <button type="button" className="icon ghost" aria-label="移除筛选条件" onClick={() => removeFilter(index)}><Trash2 /></button>
              </div>
              {manualDateAvailable && <div className="report-filter-mode">
                <button type="button" onClick={() => {
                  if (manualDate) {
                    updateFilter(index, { value: filter.operator === "BETWEEN" ? ["{{currentYearStart}}", "{{currentYearEnd}}"] : filter.operator === "LTE" ? "{{currentYearEnd}}" : "{{currentYearStart}}" });
                  } else {
                    const [start, end] = currentYearRange();
                    updateFilter(index, { value: filter.operator === "BETWEEN" ? [start, end] : filter.operator === "LTE" ? end : start });
                  }
                }}><CalendarDays />{manualDate ? "使用动态变量" : "手动选择日期"}</button>
              </div>}
              {filter.operator === "BETWEEN" ? (
                <div className="report-filter-range">
                  {manualDate ? <input type="date" aria-label="开始日期" max={exclusiveEndDisplay(valueArray[1]) || undefined} value={dateInputValue(valueArray[0])} onChange={event => updateFilter(index, { value: [event.target.value, valueArray[1] ?? ""] })} /> : <input aria-label="起始值" value={asText(valueArray[0])} onChange={event => updateFilter(index, { value: [parseFilterValue("BETWEEN", event.target.value, valueArray)[0], valueArray[1] ?? ""] })} placeholder="起始值，如 {{currentYearStart}}" />}
                  <span>至</span>
                  {manualDate ? <input type="date" aria-label="结束日期" min={dateInputValue(valueArray[0]) || undefined} value={exclusiveEndDisplay(valueArray[1])} onChange={event => updateFilter(index, { value: [valueArray[0] ?? "", shiftDate(event.target.value, 1)] })} /> : <input aria-label="结束值" value={asText(valueArray[1])} onChange={event => updateFilter(index, { value: [valueArray[0] ?? "", event.target.value] })} placeholder="结束值，如 {{currentYearEnd}}" />}
                </div>
              ) : manualDate ? (
                <input type="date" aria-label="筛选日期" value={dateInputValue(filter.value)} onChange={event => updateFilter(index, { value: event.target.value })} />
              ) : (
                <input
                  aria-label="筛选值"
                  value={filter.operator === "IN" && Array.isArray(filter.value) ? filter.value.map(String).join(", ") : asText(filter.value).replace(/^\[|\]$/g, "")}
                  onChange={event => updateFilter(index, { value: parseFilterValue(filter.operator, event.target.value, filter.value) })}
                  placeholder={filter.operator === "IN" ? "多个值用逗号分隔" : definition?.defaultValue != null ? asText(definition.defaultValue) : "输入筛选值"}
                />
              )}
              <small>{manualDate ? "手动日期由服务端按业务时区解析，结束日期包含当天。" : "支持服务端变量：{{currentUser}}、{{currentYearStart}}、{{currentYearEnd}}、{{currentMonth}}"}</small>
            </div>
          );
        })}
        {!spec.filters.length && <p className="report-config-empty-line">未设置附加筛选条件，将按指标时间口径与数据范围查询。</p>}
      </div>
      <div className="report-config-section">
        <div className="report-config-title"><span><Activity />图表与表格</span></div>
        <div className="report-viz-list">
          {spec.visualizations.map((visualization, index) => (
            <div className="report-viz-row" key={index}>
              <span>{reportChartLabel(visualization.type)}</span>
              <small>
                {visualization.type === "KPI"
                  ? (visualization.metrics || []).map(code => metricDefs[code]?.label || code).join("、")
                  : visualization.type === "TABLE"
                    ? `${(visualization.columns || []).length} 列`
                    : `${visualization.x || "—"} · ${(visualization.y || []).join("、")}`}
              </small>
              {visualization.type === "KPI" && (
                <input
                  className="report-viz-limit"
                  aria-label="KPI 指标数量"
                  type="number"
                  min={1}
                  max={6}
                  value={(visualization.metrics || []).length}
                  readOnly
                />
              )}
              <button type="button" className="icon ghost" aria-label="移除图表" onClick={() => removeVisualization(index)}><Trash2 /></button>
            </div>
          ))}
        </div>
        <div className="report-viz-add">
          <select aria-label="选择图表类型" value={chartType} onChange={event => setChartType(event.target.value)}>
            {(catalog?.chartTypes || ["KPI", "LINE", "BAR", "TABLE", "AREA", "PIE"]).map(type => (
              <option key={type} value={type}>{reportChartLabel(type)}</option>
            ))}
          </select>
          <button type="button" className="report-mini-button" onClick={addVisualization}><Plus />添加图表</button>
        </div>
        <small>折线图、柱状图和饼图需要先选择一个分析维度；明细表固定分页展示。</small>
      </div>
      <div className="report-config-actions">
        <button type="button" className="primary" disabled={busy} onClick={onPreview}><RefreshCw />校验并预览当前配置</button>
        {selectedTemplate && <small>当前基于模板：{selectedTemplate.name} v{selectedTemplate.version}</small>}
      </div>
    </aside>
  );
}

const reportOperatorHint = (operator: string) =>
  ({
    BETWEEN: "介于",
    EQ: "等于",
    NE: "不等于",
    IN: "包含任一",
    GTE: "大于等于",
    LTE: "小于等于",
    GT: "大于",
    LT: "小于",
    CONTAINS: "包含文本",
  } as Record<string, string>)[operator] || operator;
