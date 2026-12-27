import { useMemo, useState } from "react";
import {
  Archive,
  BarChart3,
  Check,
  ChevronLeft,
  ChevronRight,
  Copy,
  FileClock,
  FilePlus2,
  Pencil,
  Play,
  RefreshCw,
  Search,
  Send,
  Sparkles,
  Trash2,
  Users,
  X,
} from "lucide-react";
import { Empty } from "./elements";
import {
  reportOwnerLabel,
  reportStateLabel,
  reportStateTone,
} from "./report";
import type { ReportTemplateSummary } from "./report";

type TemplateListProps = {
  templates: ReportTemplateSummary[];
  selectedId?: string;
  busy?: boolean;
  compact?: boolean;
  canReview?: boolean;
  onSelect: (template: ReportTemplateSummary) => void;
  onCopy: (template: ReportTemplateSummary) => void;
  onEdit: (template: ReportTemplateSummary) => void;
  onDelete: (template: ReportTemplateSummary) => void;
  onCreate?: () => void;
  onCreateConversation?: () => void;
  onPublish: (template: ReportTemplateSummary, action: string) => void;
  onReview: (template: ReportTemplateSummary, decision: "approve" | "reject") => void;
  onLoadVersions?: (template: ReportTemplateSummary) => Promise<ReportTemplateSummary>;
  onRefresh?: () => void;
  onManageGrants?: (template: ReportTemplateSummary) => void;
};

const ownerOrder: Record<string, number> = { PERSONAL: 0, DEPARTMENT: 1, SYSTEM: 2 };
const groupLabels: Record<string, string> = {
  PERSONAL: "我的个人模板",
  DEPARTMENT: "部门模板",
  SYSTEM: "系统模板",
};

export function ReportTemplateList({
  templates,
  selectedId,
  busy,
  compact,
  canReview,
  onSelect,
  onCopy,
  onEdit,
  onDelete,
  onCreate,
  onCreateConversation,
  onPublish,
  onReview,
  onLoadVersions,
  onRefresh,
  onManageGrants,
}: TemplateListProps) {
  const [query, setQuery] = useState("");
  const [filter, setFilter] = useState("");
  const [page, setPage] = useState(1);
  const [versionView, setVersionView] = useState<Record<string, any[]>>({});
  const pageSize = compact ? 6 : 8;

  const filtered = useMemo(() => {
    const keyword = query.trim().toLowerCase();
    return [...templates]
      .filter(template => {
        if (filter === "PENDING_REVIEW" && template.status !== "PENDING_REVIEW") return false;
        if (["PERSONAL", "DEPARTMENT", "SYSTEM"].includes(filter) && template.ownerType !== filter) return false;
        if (!keyword) return true;
        return `${template.name} ${template.description}`.toLowerCase().includes(keyword);
      })
      .sort((left, right) => {
        const ownerDiff = (ownerOrder[left.ownerType] ?? 9) - (ownerOrder[right.ownerType] ?? 9);
        if (ownerDiff !== 0) return ownerDiff;
        return (right.usageCount || 0) - (left.usageCount || 0) || String(right.updatedAt || "").localeCompare(String(left.updatedAt || ""));
      });
  }, [templates, query, filter]);

  const pageCount = Math.max(1, Math.ceil(filtered.length / pageSize));
  const currentPage = Math.min(page, pageCount);
  const visible = filtered.slice((currentPage - 1) * pageSize, currentPage * pageSize);

  const loadVersions = async (template: ReportTemplateSummary) => {
    if (!onLoadVersions) return;
    if (versionView[template.id]) {
      setVersionView(current => {
        const next = { ...current };
        delete next[template.id];
        return next;
      });
      return;
    }
    try {
      const detail = await onLoadVersions(template);
      setVersionView(current => ({ ...current, [template.id]: detail.versions || [] }));
    } catch {
      // Parent displays the API error through its feedback region.
    }
  };

  return (
    <div className={"report-template-list " + (compact ? "compact" : "full")}>
      <div className="report-template-toolbar">
        <label className="report-search-box">
          <Search />
          <input aria-label="搜索模板" value={query} onChange={event => { setQuery(event.target.value); setPage(1); }} placeholder="搜索模板名称或说明" />
        </label>
        <select aria-label="筛选模板类型" value={filter} onChange={event => { setFilter(event.target.value); setPage(1); }}>
          <option value="">全部模板</option>
          <option value="PERSONAL">个人模板</option>
          <option value="DEPARTMENT">部门模板</option>
          <option value="SYSTEM">系统模板</option>
          <option value="PENDING_REVIEW">待审模板</option>
        </select>
        {onCreate && <button type="button" className="primary" onClick={onCreate}><FilePlus2 />{compact ? "新建" : "新建模板"}</button>}
        {onCreateConversation && <button type="button" className={compact ? "icon" : ""} aria-label={compact ? "AI 生成模板" : undefined} title="AI 生成模板" onClick={onCreateConversation}><Sparkles />{!compact && "AI 生成"}</button>}
        {onRefresh && <button type="button" className={compact ? "icon" : ""} aria-label={compact ? "刷新模板列表" : undefined} onClick={onRefresh} title="刷新模板列表"><RefreshCw />{!compact && "刷新"}</button>}
      </div>
      <div className="report-template-cards">
        {visible.map(template => {
          const actions = template.actions || [];
          const canUse = template.canUse ?? actions.includes("USE");
          const canCopy = template.canCopy ?? actions.includes("COPY");
          const canEdit = template.canEdit ?? actions.includes("EDIT");
          const canPublish = template.canPublish ?? actions.includes("PUBLISH");
          const active = template.id === selectedId;
          const versions = versionView[template.id];
          if (compact) {
            return (
              <article className={"report-template-card compact-card " + (active ? "active" : "")} key={template.id}>
                <button
                  type="button"
                  className="report-template-select"
                  disabled={busy || !canUse}
                  aria-label={`使用模板 ${template.name}`}
                  aria-pressed={active}
                  onClick={() => onSelect(template)}
                >
                  <span className="report-template-glyph"><BarChart3 /></span>
                  <span className="report-template-copy">
                    <span className="report-template-title"><strong>{template.name}</strong><small>{reportOwnerLabel(template.ownerType)} · v{template.version}</small></span>
                    <span className="report-template-description">{template.description || "按模板生成权限内报表"}</span>
                  </span>
                  <Play />
                </button>
              </article>
            );
          }
          return (
            <article className={"report-template-card " + (active ? "active" : "")} key={template.id}>
              <div className="report-template-card-head">
                <span className="report-owner-tag">{reportOwnerLabel(template.ownerType)}</span>
                <span className={"badge " + reportStateTone(template.status)}>{reportStateLabel(template.status)}</span>
                <span className="report-version-tag">v{template.version}</span>
              </div>
              <h4>{template.name}</h4>
              <p>{template.description || "暂无使用说明"}</p>
              <div className="report-template-meta">
                <span>创建人 {template.createdBy || "—"}</span>
                {template.department && <span>部门 {template.department}</span>}
                <span>使用 {template.usageCount ?? 0} 次</span>
              </div>
              {template.reviewNote && <small className="report-template-note">审核说明：{template.reviewNote}</small>}
              <div className="report-template-actions">
                {canUse && <button type="button" className="primary" disabled={busy} onClick={() => onSelect(template)}><Play />使用</button>}
                {canCopy && <button type="button" disabled={busy} onClick={() => onCopy(template)}><Copy />复制</button>}
                {canEdit && !["PENDING_REVIEW", "ARCHIVED"].includes(template.status) && <button type="button" disabled={busy} onClick={() => onEdit(template)}><Pencil />编辑</button>}
                {onLoadVersions && <button type="button" disabled={busy} onClick={() => void loadVersions(template)}><FileClock />版本</button>}
                {onManageGrants && canPublish && <button type="button" disabled={busy} onClick={() => onManageGrants(template)}><Users />授权</button>}
                {template.ownerType === "PERSONAL" && template.status === "ACTIVE" && canEdit && (
                  <button type="button" disabled={busy} onClick={() => onPublish(template, "submit")}><Send />提交部门发布</button>
                )}
                {canPublish && ["DEPARTMENT", "SYSTEM"].includes(template.ownerType) && ["DRAFT", "DISABLED", "PENDING_REVIEW"].includes(template.status) && (
                  <button type="button" disabled={busy} onClick={() => onPublish(template, "publish")}><Check />发布</button>
                )}
                {canPublish && template.status === "ACTIVE" && (
                  <button type="button" disabled={busy} onClick={() => onPublish(template, "disable")}><X />停用</button>
                )}
                {canPublish && template.status === "DISABLED" && (
                  <button type="button" disabled={busy} onClick={() => onPublish(template, "enable")}><Check />启用</button>
                )}
                {canPublish && ["ACTIVE", "DISABLED"].includes(template.status) && (
                  <button type="button" disabled={busy} onClick={() => onPublish(template, "archive")}><Archive />归档</button>
                )}
                {template.status === "PENDING_REVIEW" && canReview && (
                  <>
                    <button type="button" className="primary" disabled={busy} onClick={() => onReview(template, "approve")}><Check />通过</button>
                    <button type="button" disabled={busy} onClick={() => onReview(template, "reject")}><X />退回</button>
                  </>
                )}
                {canEdit && <button type="button" className="danger" disabled={busy} onClick={() => onDelete(template)}><Trash2 />删除</button>}
              </div>
              {versions && (
                <div className="report-template-versions">
                  <strong>版本记录</strong>
                  {versions.map((version: any) => (
                    <div key={`${version.version}-${version.createdAt}`}>
                      <span>v{version.version}</span>
                      <small>{version.changeNote || "无变更说明"} · {version.createdBy || "—"} · {version.createdAt || ""}</small>
                    </div>
                  ))}
                  {!versions.length && <small>暂无版本记录</small>}
                </div>
              )}
            </article>
          );
        })}
        {!visible.length && (
          <Empty title="没有匹配的报表模板">
            调整搜索关键词或模板类型筛选，也可以把当前配置另存为个人模板。
          </Empty>
        )}
      </div>
      <div className="report-pagination">
        <button type="button" disabled={currentPage <= 1} onClick={() => setPage(currentPage - 1)}><ChevronLeft />上一页</button>
        <span>{currentPage} / {pageCount} · 共 {filtered.length} 个模板</span>
        <button type="button" disabled={currentPage >= pageCount} onClick={() => setPage(currentPage + 1)}>下一页<ChevronRight /></button>
      </div>
    </div>
  );
}
