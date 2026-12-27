import { useState } from "react";
import {
  Activity,
  AlarmClock,
  Bell,
  BellOff,
  Check,
  ChevronLeft,
  ChevronRight,
  Clock3,
  Download,
  Eye,
  FileSpreadsheet,
  Plus,
  RefreshCw,
  Trash2,
  X,
} from "lucide-react";
import { Empty, LoadingPanel, PanelError } from "./elements";
import {
  formatReportValue,
  reportDataScopeLabel,
  reportFileTypeLabel,
  reportOwnerLabel,
  reportStateLabel,
  reportStateTone,
  reportTriggerLabel,
} from "./report";
import type { ReportRun, ReportSchedule } from "./report";

type HistoryProps = {
  runs: ReportRun[];
  exports: any[];
  schedules?: ReportSchedule[];
  metrics?: any;
  notifications?: any[];
  notificationUnread?: number;
  busy?: boolean;
  loading?: boolean;
  error?: string;
  canManageSchedules?: boolean;
  filters: { q: string; state: string; page: number };
  pagination: { total: number; page: number; pageSize: number; pageCount: number };
  onFiltersChange: (next: { q: string; state: string; page: number }) => void;
  onRefresh: () => void;
  onOpenRun: (runId: string) => void;
  onDownloadExport: (row: any) => void;
  onCancelRun?: (run: ReportRun) => void;
  onCompare?: (runId: string, baseRunId: string) => void;
  onCreateSchedule?: () => void;
  onDeleteSchedule?: (schedule: ReportSchedule) => void;
  onToggleSchedule?: (schedule: ReportSchedule) => void;
  onReadNotification?: (notification: any) => void;
  onReadAllNotifications?: () => void;
  onToggleNotificationSubscription?: (notification: any) => void;
};

const formatDuration = (run: ReportRun) => {
  const start = Date.parse(run.createdAt || "");
  const end = Date.parse(run.completedAt || "");
  if (!Number.isFinite(start) || !Number.isFinite(end) || end < start) return "—";
  const ms = end - start;
  if (ms < 1000) return `${ms} ms`;
  if (ms < 60000) return `${(ms / 1000).toFixed(1)} 秒`;
  return `${Math.floor(ms / 60000)} 分 ${Math.round((ms % 60000) / 1000)} 秒`;
};

const runAgents = (run: ReportRun) => {
  const executions = run.evidence?.sourceExecutions || run.dataset?.sourceExecutions || [];
  const names = executions.map((item: any) => item.agentId || item.interfaceId).filter(Boolean);
  return Array.from(new Set(names)).join("、") || "—";
};

const runScope = (run: ReportRun) => {
  const scope = run.dataScopeSnapshot?.rowPolicy || run.result?.dataScope?.rowPolicy || run.spec?.dataScope?.type || "";
  const map: Record<string, string> = {
    CURRENT_USER_ONLY: "CURRENT_USER",
    CURRENT_DEPARTMENT: "CURRENT_DEPARTMENT",
    AUTHORIZED_SUBORDINATES: "AUTHORIZED_SUBORDINATES",
  };
  const key = map[scope] || scope;
  const permitted = run.dataScopeSnapshot?.permittedSubjects;
  const count = Array.isArray(permitted) ? permitted.length : 0;
  return reportDataScopeLabel(key) + (key === "AUTHORIZED_SUBORDINATES" && count ? `（${count} 人）` : "");
};

export function ReportHistory({
  runs,
  exports,
  schedules,
  metrics,
  notifications,
  notificationUnread,
  busy,
  loading,
  error,
  canManageSchedules,
  filters,
  pagination,
  onFiltersChange,
  onRefresh,
  onOpenRun,
  onDownloadExport,
  onCancelRun,
  onCompare,
  onCreateSchedule,
  onDeleteSchedule,
  onToggleSchedule,
  onReadNotification,
  onReadAllNotifications,
  onToggleNotificationSubscription,
}: HistoryProps) {
  const [section, setSection] = useState<"runs" | "exports" | "schedules" | "notifications">("runs");
  const terminal = new Set(["COMPLETED", "PARTIAL", "FAILED", "PERMISSION_DENIED", "EXPIRED", "CANCELLED"]);
  const completedRuns = runs.filter(run => run.templateId && terminal.has(run.state));
  const previousRunFor = (run: ReportRun) => {
    const currentTime = Date.parse(run.createdAt || "");
    return completedRuns
      .filter(other => other.id !== run.id && other.templateId === run.templateId && Date.parse(other.createdAt || "") < currentTime)
      .sort((left, right) => Date.parse(right.createdAt || "") - Date.parse(left.createdAt || ""))[0];
  };
  return (
    <section className="report-history">
      <div className="report-history-head">
        <div>
          <span className="eyebrow">生成与导出记录</span>
          <h2><Clock3 />报表运行记录</h2>
          <p>记录报表名称、模板版本、使用 Agent、数据范围、状态与证据入口；历史数据集受当时权限快照和数据过期时间约束。</p>
        </div>
        <div className="report-history-actions">
          <button type="button" onClick={onRefresh}><RefreshCw />刷新</button>
          {canManageSchedules && section === "schedules" && onCreateSchedule && (
            <button type="button" className="primary" onClick={onCreateSchedule}><Plus />新建定时 / 异常任务</button>
          )}
          {section === "notifications" && onReadAllNotifications && (notificationUnread || 0) > 0 && (
            <button type="button" disabled={busy} onClick={onReadAllNotifications}><Check />全部已读</button>
          )}
        </div>
      </div>
      {metrics && <div className="report-metrics-strip" aria-label="报表运行质量指标">
        <span>运行 <strong>{metrics.totalRuns}</strong></span>
        <span>成功率 <strong>{metrics.successRate}%</strong></span>
        <span>P95 <strong>{Number(metrics.p95Seconds || 0).toFixed(1)}s</strong></span>
        <span>模板复用 <strong>{metrics.templateUses}</strong></span>
        <span>导出 <strong>{metrics.exports}</strong></span>
        <span>定时任务 <strong>{metrics.activeSchedules}</strong></span>
        <span>未读通知 <strong>{metrics.unreadNotifications}</strong></span>
      </div>}
      <div className="agent-subtabs report-history-tabs" role="tablist" aria-label="记录类型">
        <button type="button" role="tab" aria-selected={section === "runs"} className={section === "runs" ? "active" : ""} onClick={() => setSection("runs")}><Activity />生成记录 <span>{pagination.total}</span></button>
        <button type="button" role="tab" aria-selected={section === "exports"} className={section === "exports" ? "active" : ""} onClick={() => setSection("exports")}><FileSpreadsheet />导出记录 <span>{exports.length}</span></button>
        <button type="button" role="tab" aria-selected={section === "schedules"} className={section === "schedules" ? "active" : ""} onClick={() => setSection("schedules")}><AlarmClock />定时与异常任务 <span>{schedules?.length || 0}</span></button>
        <button type="button" role="tab" aria-selected={section === "notifications"} className={section === "notifications" ? "active" : ""} onClick={() => setSection("notifications")}><Bell />通知 <span>{notificationUnread ?? (notifications || []).filter(item => item.status === "UNREAD").length}</span></button>
      </div>
      {error && <PanelError title="记录加载失败" message={error} onRetry={onRefresh} />}
      {section === "runs" && (
        <>
          <div className="report-history-filters">
            <label>搜索报表<input value={filters.q} onChange={event => onFiltersChange({ ...filters, q: event.target.value, page: 1 })} placeholder="报表名称、问题或运行编号" /></label>
            <label>生成状态
              <select value={filters.state} onChange={event => onFiltersChange({ ...filters, state: event.target.value, page: 1 })}>
                <option value="">全部状态</option>
                <option value="QUEUED">排队中</option>
                <option value="RUNNING">生成中</option>
                <option value="COMPLETED">已完成</option>
                <option value="PARTIAL">部分成功</option>
                <option value="NEEDS_INPUT">需要补充条件</option>
                <option value="PERMISSION_DENIED">权限不足</option>
                <option value="FAILED">失败</option>
                <option value="EXPIRED">已过期</option>
                <option value="CANCELLED">已取消</option>
              </select>
            </label>
            <span>{pagination.total} 条记录</span>
          </div>
          {loading ? <LoadingPanel text="正在加载生成记录…" /> : (
            <div className="report-table-scroll">
              <table className="report-table report-history-table">
                <caption>报表生成记录</caption>
                <thead>
                  <tr>
                    <th scope="col">报表 / 模板版本</th>
                    <th scope="col">状态</th>
                    <th scope="col">Agent</th>
                    <th scope="col">数据范围</th>
                    <th scope="col">生成 / 完成 / 耗时</th>
                    <th scope="col">操作与证据</th>
                  </tr>
                </thead>
                <tbody>
                  {runs.map(run => {
                    const previous = previousRunFor(run);
                    const failed = ["FAILED", "PERMISSION_DENIED", "NEEDS_INPUT", "CANCELLED", "EXPIRED"].includes(run.state);
                    return (
                      <tr key={run.id}>
                        <td>
                          <strong>{run.templateName || run.question || "临时报表"}</strong>
                          <small className="report-cell-sub">
                            {run.templateId ? `模板 v${run.templateVersion}` : "临时生成"} · {reportTriggerLabel(run.trigger || "")} · #{run.runId.slice(0, 8)}
                          </small>
                          {run.question && <small className="report-cell-sub">{run.question}</small>}
                        </td>
                        <td>
                          <span className={"badge " + reportStateTone(run.state)}>{reportStateLabel(run.state)}</span>
                          {failed && run.errorMessage && <small className="report-cell-sub report-cell-error">{run.errorMessage}</small>}
                        </td>
                        <td>{runAgents(run)}</td>
                        <td>{runScope(run)}</td>
                        <td>
                          <span>{run.createdAt || "—"}</span>
                          <small className="report-cell-sub">完成 {run.completedAt || "—"} · 耗时 {formatDuration(run)}</small>
                        </td>
                        <td>
                          <div className="report-row-actions">
                            <button type="button" onClick={() => onOpenRun(run.id)}><Eye />查看结果</button>
                            {["QUEUED", "RUNNING"].includes(run.state) && onCancelRun && (
                              <button type="button" onClick={() => onCancelRun(run)}><X />取消</button>
                            )}
                            {previous && onCompare && ["COMPLETED", "PARTIAL"].includes(run.state) && (
                              <button type="button" onClick={() => onCompare(run.id, previous.id)}>对比上次</button>
                            )}
                          </div>
                        </td>
                      </tr>
                    );
                  })}
                  {!runs.length && (
                    <tr><td colSpan={6} className="report-table-empty">暂无生成记录。请先在报表工作台生成一份报表。</td></tr>
                  )}
                </tbody>
              </table>
            </div>
          )}
          <div className="report-pagination">
            <button type="button" disabled={pagination.page <= 1} onClick={() => onFiltersChange({ ...filters, page: pagination.page - 1 })}><ChevronLeft />上一页</button>
            <span>{pagination.page} / {pagination.pageCount} · 共 {pagination.total} 条</span>
            <button type="button" disabled={pagination.page >= pagination.pageCount} onClick={() => onFiltersChange({ ...filters, page: pagination.page + 1 })}>下一页<ChevronRight /></button>
          </div>
        </>
      )}
      {section === "exports" && (
        <div className="report-table-scroll">
          <table className="report-table report-history-table">
            <caption>报表导出记录</caption>
            <thead>
              <tr>
                <th scope="col">文件</th>
                <th scope="col">类型</th>
                <th scope="col">状态</th>
                <th scope="col">对应运行</th>
                <th scope="col">行数</th>
                <th scope="col">导出时间 / 过期时间</th>
                <th scope="col">操作</th>
              </tr>
            </thead>
            <tbody>
              {exports.map((row: any) => {
                const expired = row.expired || row.fileStatus === "EXPIRED" || Date.parse(row.expiresAt || "") <= Date.now();
                return (
                  <tr key={row.id}>
                    <td><strong>{row.filename || "report.csv"}</strong><small className="report-cell-sub">#{row.runId?.slice(0, 8)}</small></td>
                    <td>{reportFileTypeLabel(row.fileType || "CSV")}</td>
                    <td><span className={"badge " + (expired ? "amber" : reportStateTone(row.fileStatus || "READY"))}>{expired ? "已过期" : reportStateLabel(row.fileStatus || "READY")}</span></td>
                    <td>{row.runId}</td>
                    <td>{row.rowCount ?? 0}</td>
                    <td><span>{row.completedAt || row.createdAt || "—"}</span><small className="report-cell-sub">过期 {row.expiresAt || "—"}</small></td>
                    <td>
                      <button type="button" disabled={busy || expired || !row.downloadUrl} onClick={() => onDownloadExport(row)}><Download />下载 {row.fileType || "CSV"}</button>
                    </td>
                  </tr>
                );
              })}
              {!exports.length && (
                <tr><td colSpan={7} className="report-table-empty">暂无导出记录。生成报表后可在结果区导出当前权限内数据。</td></tr>
              )}
            </tbody>
          </table>
        </div>
      )}
      {section === "notifications" && (
        <div className="report-table-scroll">
          <table className="report-table report-history-table">
            <caption>报表通知与订阅</caption>
            <thead><tr><th scope="col">通知</th><th scope="col">类型</th><th scope="col">时间</th><th scope="col">状态</th><th scope="col">操作</th></tr></thead>
            <tbody>
              {(notifications || []).map(notification => <tr key={notification.id}>
                <td><strong>{notification.title}</strong><small className="report-cell-sub">{notification.content}</small></td>
                <td>{notification.kind === "ANOMALY" ? "异常提醒" : "定时报表"}{notification.payload?.errorCode ? " · 未完成" : ""}</td>
                <td>{notification.createdAt || "—"}</td>
                <td><span className={"badge " + (notification.status === "UNREAD" ? "amber" : "grey")}>{notification.status === "UNREAD" ? "未读" : "已读"}</span></td>
                <td><div className="report-row-actions">
                  {notification.runId && <button type="button" onClick={() => onOpenRun(notification.runId)}><Eye />查看报表</button>}
                  {notification.status === "UNREAD" && onReadNotification && <button type="button" disabled={busy} onClick={() => onReadNotification(notification)}><Check />标记已读</button>}
                  {onToggleNotificationSubscription && notification.scheduleId && <button type="button" disabled={busy} onClick={() => onToggleNotificationSubscription(notification)}>{notification.subscribed === false ? <Bell /> : <BellOff />}{notification.subscribed === false ? "恢复订阅" : "取消订阅"}</button>}
                </div></td>
              </tr>)}
              {!(notifications || []).length && <tr><td colSpan={5} className="report-table-empty">暂无报表通知。定时报表或异常任务完成或执行未完成时，通知会显示在这里。</td></tr>}
            </tbody>
          </table>
        </div>
      )}
      {section === "schedules" && (
        <>
          {!canManageSchedules && (
            <Empty title="仅部门负责人或管理员可配置定时与异常任务">
              普通员工可在报表工作台保存个人报表并手动刷新；定时报表与异常检查由管理员配置。
            </Empty>
          )}
          {canManageSchedules && (
            <div className="report-table-scroll">
              <table className="report-table report-history-table">
                <caption>定时报表与异常检查任务</caption>
                <thead>
                  <tr>
                    <th scope="col">任务名称</th>
                    <th scope="col">类型</th>
                    <th scope="col">周期</th>
                    <th scope="col">接收人</th>
                    <th scope="col">下次运行 / 上次运行</th>
                    <th scope="col">异常规则 / 最近状态</th>
                    <th scope="col">操作</th>
                  </tr>
                </thead>
                <tbody>
                  {(schedules || []).map(schedule => (
                    <tr key={schedule.id}>
                      <td><strong>{schedule.name}</strong><small className="report-cell-sub">创建人 {schedule.owner || "—"}</small></td>
                      <td>{schedule.kind === "ANOMALY" ? "异常检查" : "定时报表"}</td>
                      <td>{({ DAILY: "每日", WEEKLY: "每周", MONTHLY: "每月" } as Record<string, string>)[schedule.cadence] || schedule.cadence} {String(schedule.hour).padStart(2, "0")}:00</td>
                      <td>{(schedule.recipients || []).join("、") || "创建人"}</td>
                      <td><span>下次 {schedule.nextRunAt || "—"}</span><small className="report-cell-sub">上次 {schedule.lastRunAt || "—"}</small></td>
                      <td>
                        {schedule.kind === "ANOMALY"
                          ? <small>{`${schedule.anomaly?.metric || "指标"} ${schedule.anomaly?.comparator || ""} ${schedule.anomaly?.threshold ?? ""} · 最近值 ${schedule.lastState || "—"}`}</small>
                          : <small>{schedule.lastState || "—"}</small>}
                      </td>
                      <td>
                        <div className="report-row-actions">
                          {onToggleSchedule && <button type="button" disabled={busy} onClick={() => onToggleSchedule(schedule)}>{schedule.enabled ? "停用" : "启用"}</button>}
                          {onDeleteSchedule && <button type="button" className="danger" disabled={busy} onClick={() => onDeleteSchedule(schedule)}><Trash2 />删除</button>}
                        </div>
                      </td>
                    </tr>
                  ))}
                  {!(schedules || []).length && (
                    <tr><td colSpan={7} className="report-table-empty">暂无定时或异常检查任务。管理员可将高频报表转为部门定时任务，主动任务会按接收人权限执行。</td></tr>
                  )}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
    </section>
  );
}
