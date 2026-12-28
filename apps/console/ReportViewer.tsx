import { useEffect, useMemo, useState } from "react";
import {
  Activity,
  BarChart3,
  ChevronLeft,
  ChevronRight,
  FileSpreadsheet,
  FileText,
  LineChart as LineChartIcon,
  PieChart as PieChartIcon,
  RefreshCw,
  Save,
  ShieldCheck,
  TriangleAlert,
} from "lucide-react";
import { Empty, LoadingPanel, PanelError, PanelWarning } from "./elements";
import { ReportExportWorkspace, type ExportPreviewPayload } from "./ReportExportPreview";
import { errorInfo } from "./model";
import {
  formatReportCell,
  formatReportValue,
  reportChartLabel,
  reportDataScopeLabel,
  reportStateLabel,
  reportTriggerLabel,
  reportFilterSummary,
  reportStateTone,
} from "./report";
import type { ReportRun, ReportSpec, ReportVisualization } from "./report";

type DatasetPage = (page: number, pageSize: number) => Promise<any>;

type ViewerProps = {
  run?: ReportRun;
  busy?: boolean;
  showHeader?: boolean;
  loadDatasetPage?: DatasetPage;
  onRefresh?: () => void;
  onExport?: (fileType: string, exportId?: string, storageBackend?: string) => void;
  storageOptions?: { id: string; label: string }[];
  onSaveReport?: () => void;
  onSaveTemplate?: () => void;
  onDrilldown?: (dimension: string, value: string) => void;
  loadPreview?: (fileType: string, storageBackend?: string) => Promise<ExportPreviewPayload>;
};

const CHART_COLORS = ["#4de2b3", "#89baff", "#ffcd83", "#b09cff", "#ff939d", "#6ee7d8", "#f0a6ca"];
const FALLBACK_COLUMN_LABELS: Record<string, string> = {
  orderId: "订单编号",
  placedAt: "开单时间",
  orderedAt: "下单时间",
  state: "单据状态",
  status: "状态",
  amount: "订单金额（原始）",
  ownerId: "业务员",
  customerId: "客户编号",
  customerName: "客户名称",
  department: "所属部门",
  grossProfit: "毛利",
  postedGrossProfit: "已入账毛利",
  shipmentId: "出货单编号",
  shippedAt: "出货时间",
  entryId: "入账编号",
  postedAt: "入账时间",
  netRevenue: "净收入",
  cost: "成本",
  currency: "币种",
  purchaseId: "采购单编号",
  supplierId: "供应商编号",
};
const BUSINESS_STATE_LABELS: Record<string, string> = {
  CONFIRMED: "已确认",
  SHIPPED: "已出货",
  CANCELLED: "已取消",
  DRAFT: "草稿",
  POSTED: "已过账",
  COMPLETED: "已完成",
};

const formatDateTime = (value: unknown) => {
  if (!value) return "";
  const date = new Date(String(value));
  if (Number.isNaN(date.getTime())) return String(value);
  return new Intl.DateTimeFormat("zh-CN", { month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hour12: false }).format(date);
};

const formatTableCell = (column: string, value: unknown) => {
  const text = formatReportCell(value);
  if (BUSINESS_STATE_LABELS[text] && /state|status/i.test(column)) return BUSINESS_STATE_LABELS[text];
  if (/(At|Date)$/i.test(column) && text.includes("T")) return formatDateTime(text) || text;
  return text;
};

const metricMeta = (run: ReportRun | undefined, code: string) =>
  (run?.result?.metrics || []).find((item: any) => item.code === code);

const dimensionMeta = (run: ReportRun | undefined, code: string) =>
  (run?.result?.dimensions || []).find((item: any) => item.code === code);

const columnLabel = (run: ReportRun | undefined, column: string) => {
  const metric = metricMeta(run, column);
  if (metric?.label) return metric.label;
  const dimension = dimensionMeta(run, column);
  if (dimension?.label) return dimension.label;
  const schema = (run?.dataset?.schema || run?.dataset?.columns || []).find((item: any) => item.key === column);
  if (schema?.label && schema.label !== column) return schema.label;
  return FALLBACK_COLUMN_LABELS[column] || column;
};

const numeric = (value: unknown) => {
  if (typeof value === "number") return Number.isFinite(value) ? value : 0;
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : 0;
};

function ChartDataTable({ rows, x, y, run }: { rows: any[]; x: string; y: string[]; run?: ReportRun }) {
  return (
    <details className="report-chart-data">
      <summary>查看图表数据表（文本替代）</summary>
      <div className="report-table-scroll">
        <table className="report-table">
          <caption>{reportChartLabel("BAR")} 数据明细</caption>
          <thead>
            <tr>
              <th scope="col">{columnLabel(run, x)}</th>
              {y.map(code => <th scope="col" key={code}>{columnLabel(run, code)}</th>)}
            </tr>
          </thead>
          <tbody>
            {rows.map((row, index) => (
              <tr key={index}>
                <th scope="row">{formatReportCell(row[x])}</th>
                {y.map(code => <td key={code}>{formatReportValue(numeric(row[code]), metricMeta(run, code)?.unit, metricMeta(run, code)?.currency)}</td>)}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </details>
  );
}

function LineAreaChart({ rows, x, y, run, area }: { rows: any[]; x: string; y: string[]; run?: ReportRun; area?: boolean }) {
  const sorted = useMemo(() => {
    const copy = [...rows];
    if (/month|date|日|月/.test(x) || /month|date/i.test(dimensionMeta(run, x)?.dataType || "")) {
      copy.sort((left, right) => String(left[x] ?? "").localeCompare(String(right[x] ?? "")));
    }
    return copy.slice(0, 100);
  }, [rows, x, run]);
  if (!sorted.length) return <Empty title="暂无可绘制的数据">调整筛选条件后重新生成报表。</Empty>;
  const width = 640;
  const height = 300;
  const pad = { left: 64, right: 24, top: 22, bottom: 52 };
  const values = sorted.flatMap(row => y.map(code => numeric(row[code])));
  const max = Math.max(...values, 0);
  const min = Math.min(...values, 0);
  const span = max === min ? 1 : max - min;
  const xAt = (index: number) => pad.left + (sorted.length <= 1 ? (width - pad.left - pad.right) / 2 : index * (width - pad.left - pad.right) / (sorted.length - 1));
  const yAt = (value: number) => pad.top + (height - pad.top - pad.bottom) * (1 - (value - min) / span);
  const gridLines = [0, 0.25, 0.5, 0.75, 1];
  const labelEvery = sorted.length > 12 ? Math.ceil(sorted.length / 10) : 1;
  return (
    <figure className="report-chart">
      <figcaption className="sr-only">
        {y.map(code => columnLabel(run, code)).join("、")} 按 {columnLabel(run, x)} 的{area ? "面积" : "趋势"}图
      </figcaption>
      <svg viewBox={`0 0 ${width} ${height}`} role="img" aria-label={`${y.map(code => columnLabel(run, code)).join("、")} 按 ${columnLabel(run, x)} 的${area ? "面积" : "折线"}图`}>
        {gridLines.map(ratio => {
          const yPos = pad.top + (height - pad.top - pad.bottom) * ratio;
          const label = max - span * ratio;
          return (
            <g key={ratio}>
              <line x1={pad.left} x2={width - pad.right} y1={yPos} y2={yPos} stroke="#2b3d55" strokeDasharray="3 5" />
              <text x={pad.left - 8} y={yPos + 4} textAnchor="end" className="report-axis-text">{formatReportValue(label)}</text>
            </g>
          );
        })}
        {sorted.map((row, index) => (
          index % labelEvery === 0 ? (
            <text key={index} x={xAt(index)} y={height - 22} textAnchor="middle" className="report-axis-text">
              {String(row[x] ?? "—").slice(0, 10)}
            </text>
          ) : null
        ))}
        {y.map((code, seriesIndex) => {
          const color = CHART_COLORS[seriesIndex % CHART_COLORS.length];
          const points = sorted.map((row, index) => [xAt(index), yAt(numeric(row[code]))] as const);
          const line = points.map(([px, py], index) => `${index === 0 ? "M" : "L"}${px.toFixed(1)},${py.toFixed(1)}`).join(" ");
          const areaPath = points.length > 1
            ? `${line} L${points[points.length - 1][0].toFixed(1)},${(height - pad.bottom).toFixed(1)} L${points[0][0].toFixed(1)},${(height - pad.bottom).toFixed(1)} Z`
            : "";
          return (
            <g key={code}>
              {area && areaPath && <path d={areaPath} fill={color} opacity="0.16" />}
              <path d={line} fill="none" stroke={color} strokeWidth="2.5" strokeLinecap="round" strokeLinejoin="round" />
              {points.map(([px, py], index) => (
                <circle key={index} cx={px} cy={py} r={sorted.length > 30 ? 2.2 : 3.5} fill={color}>
                  <title>{`${columnLabel(run, x)} ${String(sorted[index][x] ?? "")}：${columnLabel(run, code)} ${formatReportValue(numeric(sorted[index][code]), metricMeta(run, code)?.unit, metricMeta(run, code)?.currency)}`}</title>
                </circle>
              ))}
            </g>
          );
        })}
      </svg>
      <div className="report-legend">
        {y.map((code, index) => (
          <span key={code}><i style={{ background: CHART_COLORS[index % CHART_COLORS.length] }} />{columnLabel(run, code)}</span>
        ))}
      </div>
      <ChartDataTable rows={sorted} x={x} y={y} run={run} />
    </figure>
  );
}

function BarRankChart({ rows, x, y, limit, run, onDrilldown }: { rows: any[]; x: string; y: string[]; limit?: number; run?: ReportRun; onDrilldown?: (dimension: string, value: string) => void }) {
  const metric = y[0];
  const sorted = useMemo(() => {
    const copy = [...rows].sort((left, right) => numeric(right[metric]) - numeric(left[metric]));
    return copy.slice(0, Math.max(1, Math.min(limit || 10, 100)));
  }, [rows, metric, limit]);
  if (!sorted.length) return <Empty title="暂无可排名的数据">调整筛选条件后重新生成报表。</Empty>;
  const width = 640;
  const rowHeight = sorted.length <= 3 ? 48 : 34;
  const left = 120;
  const right = 70;
  const height = Math.max(190, 28 + sorted.length * rowHeight);
  const top = (height - sorted.length * rowHeight) / 2;
  const max = Math.max(...sorted.map(row => numeric(row[metric])), 1);
  return (
    <figure className="report-chart">
      <figcaption className="sr-only">{columnLabel(run, metric)} 按 {columnLabel(run, x)} 的排名柱状图</figcaption>
      <svg viewBox={`0 0 ${width} ${height}`} role="img" aria-label={`${columnLabel(run, metric)} 按 ${columnLabel(run, x)} 的排名`}>
        {sorted.map((row, index) => {
          const value = numeric(row[metric]);
          const barWidth = Math.max(2, (width - left - right) * value / max);
          const yPos = top + index * rowHeight;
          const label = String(row[x] ?? "—");
          const clickable = !!onDrilldown;
          return (
            <g
              key={index}
              className={clickable ? "report-chart-clickable" : ""}
              onClick={clickable ? () => onDrilldown?.(x, label) : undefined}
            >
              <title>{`${label}：${formatReportValue(value, metricMeta(run, metric)?.unit, metricMeta(run, metric)?.currency)}`}</title>
              <text x={left - 10} y={yPos + 27} textAnchor="end" className="report-axis-text">{label.length > 16 ? label.slice(0, 15) + "…" : label}</text>
              <rect x={left} y={yPos + 9} width={barWidth} height={24} rx={5} fill={CHART_COLORS[index % CHART_COLORS.length]} opacity={0.88} />
              <text x={left + barWidth + 8} y={yPos + 27} className="report-axis-text">
                {formatReportValue(value, metricMeta(run, metric)?.unit, metricMeta(run, metric)?.currency)}
              </text>
            </g>
          );
        })}
      </svg>
      <ChartDataTable rows={sorted} x={x} y={[metric]} run={run} />
    </figure>
  );
}

function PieShareChart({ rows, x, y, limit, run, onDrilldown }: { rows: any[]; x: string; y: string[]; limit?: number; run?: ReportRun; onDrilldown?: (dimension: string, value: string) => void }) {
  const metric = y[0];
  const sorted = useMemo(() => {
    const copy = [...rows].sort((left, right) => numeric(right[metric]) - numeric(left[metric]));
    return copy.slice(0, Math.max(1, Math.min(limit || 10, 30)));
  }, [rows, metric, limit]);
  const total = sorted.reduce((sum, row) => sum + Math.max(0, numeric(row[metric])), 0);
  if (!sorted.length || total <= 0) return <Empty title="暂无占比数据">当前筛选结果中该指标为 0。</Empty>;
  let angle = -Math.PI / 2;
  const radius = 96;
  const center = 120;
  const slices = sorted.map((row, index) => {
    const value = Math.max(0, numeric(row[metric]));
    const sweep = total === 0 ? 0 : value / total * Math.PI * 2;
    const start = angle;
    angle += sweep;
    const end = angle;
    const x1 = center + radius * Math.cos(start);
    const y1 = center + radius * Math.sin(start);
    const x2 = center + radius * Math.cos(end);
    const y2 = center + radius * Math.sin(end);
    const large = sweep > Math.PI ? 1 : 0;
    const d = sweep >= Math.PI * 2 - 1e-6
      ? `M ${center - radius} ${center} A ${radius} ${radius} 0 1 1 ${center + radius} ${center} A ${radius} ${radius} 0 1 1 ${center - radius} ${center}`
      : `M ${center} ${center} L ${x1.toFixed(1)} ${y1.toFixed(1)} A ${radius} ${radius} 0 ${large} 1 ${x2.toFixed(1)} ${y2.toFixed(1)} Z`;
    return { row, value, percent: value / total * 100, d, color: CHART_COLORS[index % CHART_COLORS.length], label: String(row[x] ?? "—") };
  });
  return (
    <figure className="report-chart report-pie">
      <svg viewBox="0 0 620 250" role="img" aria-label={`${columnLabel(run, metric)} 按 ${columnLabel(run, x)} 的占比饼图`}>
        {slices.map((slice, index) => (
          <path
            key={index}
            d={slice.d}
            fill={slice.color}
            className={onDrilldown ? "report-chart-clickable" : ""}
            onClick={onDrilldown ? () => onDrilldown(x, slice.label) : undefined}
          >
            <title>{`${slice.label}：${formatReportValue(slice.value, metricMeta(run, metric)?.unit, metricMeta(run, metric)?.currency)}（${slice.percent.toFixed(1)}%）`}</title>
          </path>
        ))}
      </svg>
      <ul className="report-pie-legend">
        {slices.map((slice, index) => (
          <li key={index}>
            <i style={{ background: slice.color }} />
            <span>{slice.label}</span>
            <strong>{slice.percent.toFixed(1)}%</strong>
            <small>{formatReportValue(slice.value, metricMeta(run, metric)?.unit, metricMeta(run, metric)?.currency)}</small>
          </li>
        ))}
      </ul>
      <ChartDataTable rows={sorted} x={x} y={[metric]} run={run} />
    </figure>
  );
}

function DetailTable({ visualization, run, loadDatasetPage, onDrilldown, sourceDataset, titleOverride }: { visualization: ReportVisualization; run: ReportRun; loadDatasetPage?: DatasetPage; onDrilldown?: (dimension: string, value: string) => void; sourceDataset?: any; titleOverride?: string }) {
  const pageSize = Math.max(1, Math.min(visualization.pageSize || 10, 100));
  const data = sourceDataset || run.dataset || {};
  const [page, setPage] = useState(1);
  const [rows, setRows] = useState<any[]>(() => (data.rows || []).slice(0, pageSize));
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");
  const totalRows = Number(data.totalRows ?? data.rowCount ?? (data.rows || []).length);
  const pageSourceCount = sourceDataset ? (data.rows || []).length : totalRows;
  const pageCount = Math.max(1, Math.ceil(pageSourceCount / pageSize));
  const schemaKeys = (data.schema || data.columns || []).map((item: any) => String(item.key || "")).filter(Boolean);
  const requested = visualization.columns || [];
  const columns: string[] = (requested.length ? requested.filter(column => schemaKeys.includes(column)) : schemaKeys).slice(0, 30);
  const dimensionCodes = new Set((run.result?.dimensions || []).map((item: any) => item.code));

  useEffect(() => {
    let alive = true;
    const load = async () => {
      if (!loadDatasetPage || sourceDataset) {
        const start = (page - 1) * pageSize;
        setRows((data.rows || []).slice(start, start + pageSize));
        return;
      }
      setLoading(true);
      setError("");
      try {
        const result = await loadDatasetPage(page, pageSize);
        if (alive) setRows(result.rows || []);
      } catch (reason) {
        if (alive) setError(errorInfo(reason).message);
      } finally {
        if (alive) setLoading(false);
      }
    };
    void load();
    return () => { alive = false; };
  }, [page, pageSize, run.runId, loadDatasetPage, sourceDataset]);

  if (!columns.length) return <Empty title="没有可展示的明细列">请在配置栏为明细表选择列。</Empty>;
  return (
    <div className="report-detail">
      <div className="report-detail-head">
        <strong>{titleOverride || visualization.title || "明细数据"}</strong>
        <span>共 {totalRows} 行 · 第 {Math.min(page, pageCount)} / {pageCount} 页</span>
      </div>
      {error && <p role="alert" className="report-inline-error">{error}</p>}
      <div className="report-table-scroll" aria-busy={loading}>
        <table className="report-table">
          <caption>{visualization.title || "报表明细数据"}</caption>
          <thead>
            <tr>
              {columns.map(column => <th scope="col" key={column}>{columnLabel(run, column)}</th>)}
            </tr>
          </thead>
          <tbody>
            {rows.map((row, index) => (
              <tr key={index}>
                {columns.map(column => {
                  const text = formatTableCell(column, row[column]);
                  const clickable = !!onDrilldown && dimensionCodes.has(column) && text !== "";
                  return (
                    <td key={column}>
                      {clickable ? (
                        <button type="button" className="report-drill-link" onClick={() => onDrilldown?.(column, text)} title={`查看“${text}”的明细`}>
                          {text}
                        </button>
                      ) : text}
                    </td>
                  );
                })}
              </tr>
            ))}
            {!rows.length && !loading && (
              <tr><td colSpan={columns.length} className="report-table-empty">当前筛选条件下没有明细数据。</td></tr>
            )}
          </tbody>
        </table>
      </div>
      <div className="report-pagination">
        <button type="button" disabled={loading || page <= 1} onClick={() => setPage(page - 1)}><ChevronLeft />上一页</button>
        <span>{page} / {pageCount}</span>
        <button type="button" disabled={loading || page >= pageCount} onClick={() => setPage(page + 1)}>下一页<ChevronRight /></button>
      </div>
    </div>
  );
}

function EvidencePanel({ run }: { run: ReportRun }) {
  const evidence = run.evidence || {};
  const result = run.result || {};
  const spec: ReportSpec | undefined = run.resolvedSpec || run.spec;
  const executions = evidence.sourceExecutions || run.dataset?.sourceExecutions || [];
  const metrics = result.metrics || [];
  const partialErrors = result.partialErrors || [];
  return (
    <details className="report-evidence">
      <summary><ShieldCheck />数据来源、统计口径与执行证据</summary>
      <div className="report-evidence-grid">
        <div>
          <h4>数据范围与时间</h4>
          <dl>
            <div><dt>数据范围</dt><dd>{reportDataScopeLabel(result.dataScope?.rowPolicy === "CURRENT_USER_ONLY" ? "CURRENT_USER" : spec?.dataScope?.type || "")}</dd></div>
            <div><dt>生成时间</dt><dd>{run.completedAt || "—"}</dd></div>
            <div><dt>数据截止</dt><dd>{result.dataAsOf || "—"}</dd></div>
            <div><dt>完整性</dt><dd>{result.completeness === "PARTIAL" ? "部分成功（缺失部分见下方）" : "完整"}</dd></div>
            <div><dt>模板版本</dt><dd>{run.templateId ? `${run.templateName || run.templateId} · v${run.templateVersion}` : "临时报表"}</dd></div>
            <div><dt>执行编号</dt><dd className="report-mono">{run.runId}</dd></div>
          </dl>
        </div>
        <div>
          <h4>统计口径</h4>
          <ul className="report-definition-list">
            {metrics.map((metric: any) => (
              <li key={metric.code}>
                <strong>{metric.label}</strong>
                <code>{metric.code}</code>
                <small>{metric.aggregation} · {metric.unit || metric.currency || "数值"} · 口径 v{metric.formulaVersion || "1"} · 权限 {metric.permissionScope}</small>
              </li>
            ))}
            {!metrics.length && <li>本次结果未返回指标定义。</li>}
          </ul>
          <h4>筛选条件</h4>
          <p className="report-evidence-line">{reportFilterSummary(spec?.filters) || "无附加筛选条件"}</p>
          {!!partialErrors.length && (
            <div className="report-partial-note">
              <TriangleAlert />
              <div>
                <strong>缺失指标</strong>
                <ul>{partialErrors.map((item: any, index: number) => <li key={index}>{item.message || item.metric}（{item.error}）</li>)}</ul>
              </div>
            </div>
          )}
        </div>
      </div>
      <div className="report-table-scroll">
        <table className="report-table report-evidence-table">
          <caption>Agent 执行证据</caption>
          <thead><tr><th>执行编号</th><th>Agent</th><th>接口能力</th><th>状态</th><th>行数</th><th>快照 / 证据</th></tr></thead>
          <tbody>
            {executions.map((item: any) => (
              <tr key={item.executionId || Math.random()}>
                <td className="report-mono">{String(item.executionId || "").slice(0, 22)}</td>
                <td>{item.agentId || "—"}</td>
                <td>{item.interfaceId || item.capability || "—"}</td>
                <td><span className={"badge " + (item.state === "SUCCEEDED" ? "green" : "red")}>{item.state === "SUCCEEDED" ? "成功" : "失败"}</span></td>
                <td>{item.rowCount ?? 0}</td>
                <td>{[item.snapshot && `快照 ${item.snapshot}`, item.evidenceId && `证据 ${String(item.evidenceId).slice(0, 12)}`].filter(Boolean).join(" · ") || "—"}</td>
              </tr>
            ))}
            {!executions.length && <tr><td colSpan={6}>暂无来源执行证据。</td></tr>}
          </tbody>
        </table>
      </div>
    </details>
  );
}

export function ReportViewer({ run, busy, showHeader = true, loadDatasetPage, onRefresh, onExport, onSaveReport, onSaveTemplate, onDrilldown, loadPreview, storageOptions }: ViewerProps) {
  if (!run) {
    return (
      <section className="report-viewer report-viewer-idle" aria-live="polite">
        <Empty title="还没有生成报表">
          在上方输入一句业务需求，例如“统计我今年每月开了多少单，按客户排名”，或从左侧选择报表模板。
        </Empty>
      </section>
    );
  }
  const state = run.state;
  if (["QUEUED", "RUNNING", "VALIDATING", "DRAFT"].includes(state)) {
    return (
      <section className="report-viewer" aria-live="polite" aria-busy="true">
        <LoadingPanel text={state === "QUEUED" ? "报表任务已排队，正在等待 Worker 按当前权限生成…" : "正在通过已授权 Agent 获取数据并计算指标…"} />
        <p className="report-run-hint">运行编号 <code>{run.runId}</code> · {reportTriggerLabel(run.trigger || "")}</p>
      </section>
    );
  }
  if (run.accessRevoked || state === "PERMISSION_DENIED") {
    return (
      <section className="report-viewer" aria-live="polite">
        <Empty title="当前权限不足或授权已变化" actions={onRefresh ? <button type="button" onClick={onRefresh}><RefreshCw />重新校验</button> : undefined}>
          {run.message || run.errorMessage || "当前账号无权查看该报表数据，请联系部门负责人确认 Agent、指标和数据范围授权。"}
        </Empty>
      </section>
    );
  }
  if (state === "NEEDS_INPUT") {
    return (
      <section className="report-viewer" aria-live="polite">
        <Empty title="还需要补充一个关键条件">
          {run.message || run.errorMessage || "请补充业务对象、统计时间或指标后重新生成。"}
        </Empty>
      </section>
    );
  }
  if (state === "FAILED") {
    const info = errorInfo({ code: run.errorCode || "REPORT_EXECUTION_FAILED", message: run.errorMessage || run.message });
    const failedItems: any[] = run.failureDetails || run.result?.partialErrors || run.evidence?.partialErrors || [];
    return (
      <section className="report-viewer" aria-live="polite">
        <PanelError
          title="报表生成失败"
          message={run.errorMessage || run.message || info.message}
          detail={run.errorCode ? `错误码 ${run.errorCode}` : info.detail}
          onRetry={onRefresh}
        />
        {!!failedItems.length && (
          <div className="report-failure-diagnostics">
            <strong>失败指标明细</strong>
            <div className="report-table-scroll">
              <table className="report-table">
                <thead><tr><th>指标</th><th>来源接口</th><th>错误码</th><th>处理建议</th><th>执行编号</th></tr></thead>
                <tbody>
                  {failedItems.map((item: any, index: number) => (
                    <tr key={item.executionId || index}>
                      <td>{item.label || item.metric || item}</td>
                      <td>{item.interfaceId || "—"}</td>
                      <td className="report-mono">{item.error || item.errorCode || "—"}</td>
                      <td>{item.hint || item.message || "请重试或检查参数"}</td>
                      <td className="report-mono">{item.executionId || "—"}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        )}
      </section>
    );
  }
  if (state === "EXPIRED") {
    return (
      <section className="report-viewer" aria-live="polite">
        <Empty title="报表数据集已过期" actions={onRefresh ? <button type="button" className="primary" onClick={onRefresh}><RefreshCw />重新生成</button> : undefined}>
          为避免长期保留敏感数据，临时数据集已过期。请重新生成以获取最新数据。
        </Empty>
      </section>
    );
  }
  if (state === "CANCELLED") {
    return (
      <section className="report-viewer" aria-live="polite">
        <Empty title="报表生成已取消" actions={onRefresh ? <button type="button" onClick={onRefresh}><RefreshCw />重新生成</button> : undefined}>
          已取消的报表不会继续执行；历史记录仍可追溯。
        </Empty>
      </section>
    );
  }
  const result = run.result || {};
  const spec: ReportSpec | undefined = run.resolvedSpec || run.spec;
  const kpiList: any[] = result.kpiList?.length
    ? result.kpiList
    : Object.entries(result.kpi || {}).map(([code, item]: [string, any]) => ({ ...item, code }));
  const aggregatedRows: any[] = result.aggregatedRows || [];
  const visualizations: ReportVisualization[] = spec?.visualizations || [];
  const chartViz = visualizations.filter(item => item.type !== "KPI");
  const partialErrors = result.partialErrors || [];
  const detailDatasets: any[] = result.detailDatasets || [];
  const empty = !!result.empty || Number(run.dataset?.totalRows ?? 0) === 0;
  const hasPreviewStructure = kpiList.length > 0 || chartViz.length > 0;
  return (
    <section className="report-viewer" aria-busy={busy}>
      {busy && <div className="report-viewer-busy" role="status"><RefreshCw className="spin" />正在刷新数据，当前结果暂时保留…</div>}
      {showHeader && <div className="report-viewer-head">
        <div>
          <span className="eyebrow">报表预览</span>
          <h3>{spec?.name || run.templateName || "报表结果"}</h3>
          <p>
            <span className={"badge " + reportStateTone(state)}>{reportStateLabel(state)}</span>
            {run.trigger && <span className="report-meta-chip">{reportTriggerLabel(run.trigger)}</span>}
            {run.completedAt && <time className="report-meta-chip" dateTime={run.completedAt} title={run.completedAt}>生成于 {formatDateTime(run.completedAt)}</time>}
            {result.dataAsOf && <time className="report-meta-chip" dateTime={result.dataAsOf} title={result.dataAsOf}>数据截至 {formatDateTime(result.dataAsOf)}</time>}
          </p>
        </div>
        <div className="report-viewer-actions">
          {onSaveReport && <button type="button" onClick={onSaveReport}><Save />保存报表</button>}
          {onSaveTemplate && <button type="button" onClick={onSaveTemplate}><FileText />存为模板</button>}
        </div>
      </div>}
      <ReportExportWorkspace runId={run.runId} canExport={!!run.canExport} loadPreview={loadPreview} onDownload={onExport} storageOptions={storageOptions}>
      {state === "PARTIAL" && (
        <PanelWarning
          message="部分指标获取失败，当前仅展示成功部分，不能作为完整经营结论。"
          detail={partialErrors.map((item: any) => item.message || item.metric).join("；") || "可重试生成或导出当前部分结果。"}
        />
      )}
      {run.dataRestricted && <PanelWarning message="当前账号仅可查看生成记录与执行证据，报表数据仅对报表所有者开放。" />}
      {!run.dataRestricted && empty && hasPreviewStructure && (
        <div className="report-empty-preview-note" role="status">
          <FileSpreadsheet />
          <div>
            <strong>当前范围暂无业务数据，已保留完整报表版式</strong>
            <span>已按 {reportDataScopeLabel(spec?.dataScope?.type || "")} 与当前权限过滤。KPI 为真实零值，图表和明细将在有数据后自动填充。</span>
          </div>
        </div>
      )}
      {!run.dataRestricted && empty && !hasPreviewStructure && (
        <Empty title="当前筛选条件下没有数据">
          已按 {reportDataScopeLabel(spec?.dataScope?.type || "")} 与当前权限过滤。可调整时间范围或筛选条件后重新生成。
        </Empty>
      )}
      {!run.dataRestricted && (!empty || hasPreviewStructure) && (
        <>
          {!!kpiList.length && (
            <div className="report-kpi-grid" aria-label="关键指标">
              {kpiList.map((item: any) => (
                <article className="report-kpi-card" key={item.code}>
                  <span>{item.label || item.code}</span>
                  <strong>{formatReportValue(Number(item.value ?? 0), item.unit || "", item.currency || "")}</strong>
                  <small>{item.description || `${item.aggregation || "指标"} · 口径 v${item.formulaVersion || "1"}`}</small>
                </article>
              ))}
            </div>
          )}
          {Array.isArray(result.comparisons) && result.comparisons.length > 0 && (
            <div className="report-comparison-grid" aria-label="同比与环比">
              {result.comparisons.map((item: any, index: number) => {
                const label = metricMeta(run, item.metric)?.label || item.metric;
                const unit = metricMeta(run, item.metric)?.unit;
                const currency = metricMeta(run, item.metric)?.currency;
                return (
                  <article className="report-comparison-card" key={item.metric + item.type + index}>
                    <span>{label} · {item.type === "YOY" ? "同比" : "环比"}</span>
                    {item.available ? (
                      <>
                        <strong>{formatReportValue(Number(item.current ?? 0), unit, currency)}</strong>
                        <small>{item.basePeriod} → {item.currentPeriod} · 基准 {formatReportValue(Number(item.base ?? 0), unit, currency)} · 变化 {item.deltaPercent || "—"}</small>
                      </>
                    ) : (
                      <small>{item.reason || "当前数据范围不包含上一周期"}</small>
                    )}
                  </article>
                );
              })}
            </div>
          )}
          {!!chartViz.length && (
            <div className="report-chart-grid">
              {chartViz.map((visualization, index) => {
                const title = visualization.title || reportChartLabel(visualization.type);
                const y = visualization.y || [];
                const x = visualization.x || "";
                let content: React.ReactNode = null;
                if (visualization.type === "TABLE") {
                  content = <DetailTable visualization={visualization} run={run} loadDatasetPage={loadDatasetPage} onDrilldown={onDrilldown} />;
                } else if (visualization.type === "LINE") {
                  content = <LineAreaChart rows={aggregatedRows} x={x} y={y} run={run} />;
                } else if (visualization.type === "AREA") {
                  content = <LineAreaChart rows={aggregatedRows} x={x} y={y} run={run} area />;
                } else if (visualization.type === "BAR") {
                  content = <BarRankChart rows={aggregatedRows} x={x} y={y} limit={visualization.limit} run={run} onDrilldown={onDrilldown} />;
                } else if (visualization.type === "PIE") {
                  content = <PieShareChart rows={aggregatedRows} x={x} y={y} limit={visualization.limit} run={run} onDrilldown={onDrilldown} />;
                }
                if (!content) return null;
                return (
                  <article className={"report-card report-chart-card " + (visualization.type === "TABLE" ? "report-table-card" : "")} key={index}>
                    <div className="report-card-head">
                      <h4>
                        {visualization.type === "LINE" ? <LineChartIcon /> : visualization.type === "BAR" ? <BarChart3 /> : visualization.type === "PIE" ? <PieChartIcon /> : visualization.type === "TABLE" ? <FileSpreadsheet /> : <Activity />}
                        {title}
                      </h4>
                      {visualization.x && <small>维度：{columnLabel(run, visualization.x)}{y.length ? ` · 指标：${y.map(code => columnLabel(run, code)).join("、")}` : ""}</small>}
                    </div>
                    {content}
                  </article>
                );
              })}
              {chartViz.every(item => item.type !== "TABLE") && !!aggregatedRows.length && (
                <article className="report-card report-table-card">
                  <div className="report-card-head"><h4><FileSpreadsheet />汇总数据表</h4></div>
                  <div className="report-table-scroll">
                    <table className="report-table">
                      <thead>
                        <tr>
                          {Object.keys(aggregatedRows[0]).map(column => <th key={column} scope="col">{columnLabel(run, column)}</th>)}
                        </tr>
                      </thead>
                      <tbody>
                        {aggregatedRows.map((row, index) => (
                          <tr key={index}>
                            {Object.keys(aggregatedRows[0]).map(column => <td key={column}>{typeof row[column] === "number" ? formatReportValue(row[column], metricMeta(run, column)?.unit, metricMeta(run, column)?.currency) : formatReportCell(row[column])}</td>)}
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                </article>
              )}
            </div>
          )}
          {detailDatasets.slice(1).map((source, index) => (
            <article className="report-card report-table-card" key={source.sourceKey || index}>
              <div className="report-card-head"><h4><FileSpreadsheet />来源明细 · {source.entityLabel || source.entity || source.interfaceId}</h4><small>{source.interfaceId} · 共 {source.totalRows} 行</small></div>
              <DetailTable visualization={{ type: "TABLE", title: `来源明细 · ${source.entityLabel || source.entity || ""}` }} run={run} sourceDataset={source} titleOverride={`来源明细 · ${source.entityLabel || source.entity || source.interfaceId}`} onDrilldown={onDrilldown} />
            </article>
          ))}
          <EvidencePanel run={run} />
        </>
      )}
      {run.dataRestricted && <EvidencePanel run={run} />}
      </ReportExportWorkspace>
    </section>
  );
}
