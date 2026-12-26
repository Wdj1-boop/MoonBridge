import { useEffect, useRef, useState } from "react";
import { Code2, FileText, Play, Save, SlidersHorizontal } from "lucide-react";
import { Empty, LoadingPanel } from "./elements";
import { ReportConfigPanel } from "./ReportDesigner";
import { ReportViewer } from "./ReportViewer";
import type { ReportCatalog, ReportRun, ReportSpec } from "./report";

export type VisualTemplateEditorValue = {
  id?: string;
  name: string;
  description: string;
  ownerType: string;
  spec: ReportSpec;
  specText: string;
  changeNote: string;
  rev?: number;
  jsonMode: boolean;
  previewRun?: ReportRun;
};

export function VisualReportTemplateEditor({ value, catalog, canManage, busy, submitLabel = "保存模板", onChange, onPreview, onSubmit, onCancel }: {
  value: VisualTemplateEditorValue;
  catalog?: ReportCatalog;
  canManage: boolean;
  busy: boolean;
  submitLabel?: string;
  onChange: (next: VisualTemplateEditorValue) => void;
  onPreview: () => void;
  onSubmit: () => void;
  onCancel: () => void;
}) {
  const initialPreview = useRef(false);
  const [jsonError, setJsonError] = useState("");
  useEffect(() => {
    if (initialPreview.current || value.previewRun || value.jsonMode) return;
    initialPreview.current = true;
    onPreview();
  }, []);
  const updateSpec = (spec: ReportSpec) => onChange({ ...value, spec, specText: JSON.stringify(spec, null, 2), previewRun: undefined });
  const showVisualEditor = () => {
    try {
      const spec = JSON.parse(value.specText) as ReportSpec;
      setJsonError("");
      onChange({ ...value, spec, jsonMode: false, previewRun: undefined });
    } catch {
      setJsonError("JSON 格式尚未修正，暂时无法返回可视化设计。");
    }
  };
  return <form className="visual-template-editor" onSubmit={event => { event.preventDefault(); onSubmit(); }}>
    <div className="visual-template-editor-top">
      <div className="visual-template-basic">
        <label>模板名称<input required maxLength={120} value={value.name} onChange={event => onChange({ ...value, name: event.target.value })} /></label>
        <label>使用说明<textarea rows={2} maxLength={1000} value={value.description} onChange={event => onChange({ ...value, description: event.target.value })} placeholder="说明这个模板用于什么业务分析" /></label>
        {!value.id && <label>模板类型<select value={value.ownerType} onChange={event => onChange({ ...value, ownerType: event.target.value })}><option value="PERSONAL">个人模板（仅自己可用）</option>{canManage && <option value="DEPARTMENT">部门模板（本部门可使用）</option>}{canManage && <option value="SYSTEM">系统模板（按授权范围）</option>}</select></label>}
        {value.id && <label>变更说明<input maxLength={500} value={value.changeNote} onChange={event => onChange({ ...value, changeNote: event.target.value })} placeholder="说明本次修改内容" /></label>}
      </div>
      <div className="visual-editor-mode" role="tablist" aria-label="模板编辑方式">
        <button type="button" role="tab" aria-selected={!value.jsonMode} className={!value.jsonMode ? "active" : ""} onClick={showVisualEditor}><SlidersHorizontal />可视化设计</button>
        <button type="button" role="tab" aria-selected={value.jsonMode} className={value.jsonMode ? "active" : ""} onClick={() => { setJsonError(""); onChange({ ...value, jsonMode: true }); }}><Code2 />高级 JSON</button>
      </div>
    </div>
    {value.jsonMode ? <section className="visual-json-editor"><label>受控 ReportSpec（JSON）<textarea className="report-spec-input" aria-invalid={!!jsonError} rows={18} value={value.specText} onChange={event => { setJsonError(""); onChange({ ...value, specText: event.target.value, previewRun: undefined }); }} spellCheck={false} /><small>仅用于高级配置。仍只允许已登记 Agent 的指标、维度和筛选字段，不允许 SQL、URL、HTML/脚本或未知表达式。</small></label>{jsonError && <p role="alert" className="report-inline-error">{jsonError}</p>}</section> : <div className="visual-template-editor-grid">
      <section className="visual-template-preview" aria-label="模板实时预览">
        <div className="visual-preview-head"><div><span className="eyebrow">真实数据预览</span><h3><FileText />{value.name || "未命名模板"}</h3><p>图表、指标和明细均按当前账号权限生成。</p></div><button type="button" disabled={busy} onClick={onPreview}><Play />{value.previewRun ? "刷新预览" : "生成预览"}</button></div>
        {value.previewRun ? <ReportViewer run={value.previewRun} busy={busy} showHeader={false} loadDatasetPage={async (page, pageSize) => value.previewRun ? Promise.resolve({ rows: (value.previewRun.dataset?.rows || []).slice((page - 1) * pageSize, page * pageSize) }) : Promise.resolve({ rows: [] })} /> : busy ? <LoadingPanel text="正在生成模板的真实数据预览…" /> : <Empty title="配置已调整，等待刷新预览">点击“生成预览”确认最新图表和明细，保存不会影响任何业务数据。</Empty>}
      </section>
      <div className="visual-template-config"><ReportConfigPanel catalog={catalog} spec={value.spec} setSpec={updateSpec} selectedTemplate={undefined} onPreview={onPreview} busy={busy} /></div>
    </div>}
    <div className="actions end visual-template-actions"><button type="button" onClick={onCancel}>取消</button><button type="submit" className="primary" disabled={busy}><Save />{busy ? "保存中…" : submitLabel}</button></div>
  </form>;
}
