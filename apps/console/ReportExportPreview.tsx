import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { BarChart3, Download, FileSpreadsheet, FileText, LoaderCircle, RefreshCw } from "lucide-react";
import { unzipSync } from "fflate";
import { Empty, LoadingPanel, PanelError } from "./elements";
import { errorInfo } from "./model";

export type ExportPreviewPayload = {
  exportId: string;
  csv: string;
  contentBase64: string;
  filename: string;
  rowCount: number;
  fileType: string;
  expiresAt: string;
  downloadUrl?: string;
  storageBackend?: string;
  objectSyncStatus?: string;
};

export type ReportStorageOption = { id: string; label: string };

let pdfjsModulePromise: Promise<any> | undefined;
const loadPdfjs = () => {
  if (!pdfjsModulePromise) {
    pdfjsModulePromise = import("pdfjs-dist/legacy/build/pdf.min.mjs").then((pdfjs: any) => {
      pdfjs.GlobalWorkerOptions.workerSrc = new URL("pdfjs-dist/legacy/build/pdf.worker.min.mjs", import.meta.url).toString();
      return pdfjs;
    });
  }
  return pdfjsModulePromise;
};

const fromBase64 = (base64: string) => Uint8Array.from(atob(base64), ch => ch.charCodeAt(0));

const columnIndex = (reference: string) => {
  const letters = reference.match(/^[A-Z]+/)?.[0] || "A";
  let value = 0;
  for (const ch of letters) value = value * 26 + ch.charCodeAt(0) - 64;
  return Math.max(0, value - 1);
};

function parseXlsx(bytes: Uint8Array): string[][] {
  const files = unzipSync(bytes);
  const decode = (name: string) => new TextDecoder().decode(files[name] || new Uint8Array());
  const parser = new DOMParser();
  const sharedXml = files["xl/sharedStrings.xml"] ? parser.parseFromString(decode("xl/sharedStrings.xml"), "application/xml") : null;
  if (sharedXml?.querySelector("parsererror")) throw new Error("invalid sharedStrings XML");
  const shared = sharedXml ? Array.from(sharedXml.getElementsByTagName("si")).map(si => si.textContent || "") : [];
  const sheetPath = Object.keys(files)
    .filter(name => /^xl\/worksheets\/sheet\d+\.xml$/.test(name))
    .sort((a, b) => Number(a.match(/\d+/)?.[0] || 0) - Number(b.match(/\d+/)?.[0] || 0))[0];
  if (!sheetPath) return [];
  const sheet = parser.parseFromString(decode(sheetPath), "application/xml");
  if (sheet.querySelector("parsererror")) throw new Error("invalid worksheet XML");
  const rows: string[][] = [];
  for (const row of Array.from(sheet.getElementsByTagName("row"))) {
    const cells: string[] = [];
    for (const cell of Array.from(row.getElementsByTagName("c"))) {
      const index = columnIndex(cell.getAttribute("r") || "A1");
      const type = cell.getAttribute("t") || "";
      const text = type === "inlineStr"
        ? Array.from(cell.getElementsByTagName("t")).map(node => node.textContent || "").join("")
        : cell.getElementsByTagName("v")[0]?.textContent || "";
      cells[index] = type === "s" ? (shared[Number(text)] || "") : text;
    }
    rows.push(Array.from({ length: cells.length }, (_, i) => cells[i] ?? ""));
  }
  return rows;
}

function parseCsv(text: string): string[][] {
  const input = text.replace(/^\uFEFF/, "");
  const rows: string[][] = [];
  let row: string[] = [];
  let value = "";
  let quoted = false;
  for (let index = 0; index < input.length; index++) {
    const ch = input[index];
    if (quoted) {
      if (ch === '"' && input[index + 1] === '"') { value += '"'; index++; }
      else if (ch === '"') quoted = false;
      else value += ch;
    } else if (ch === '"') quoted = true;
    else if (ch === ",") { row.push(value); value = ""; }
    else if (ch === "\n" || ch === "\r") {
      if (ch === "\r" && input[index + 1] === "\n") index++;
      row.push(value); rows.push(row); row = []; value = "";
    } else value += ch;
  }
  if (value || row.length) { row.push(value); rows.push(row); }
  return rows.filter(line => line.some(cell => cell !== ""));
}

function PdfPreview({ base64 }: { base64: string }) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const [pdf, setPdf] = useState<any>();
  const [page, setPage] = useState(1);
  const [pages, setPages] = useState(1);
  const [zoom, setZoom] = useState(1);
  const [error, setError] = useState("");
  const [docLoading, setDocLoading] = useState(true);

  useEffect(() => {
    let alive = true;
    let loadingTask: any;
    setPdf(undefined);
    setPages(1);
    setPage(1);
    setError("");
    setDocLoading(true);
    void (async () => {
      try {
        const pdfjs = await loadPdfjs();
        if (!alive) return;
        loadingTask = pdfjs.getDocument({
          data: fromBase64(base64),
          // UniGB-UCS2-H is an external predefined CMap in PDF.js; without
          // cMapUrl font translation fails and the PDF renders blank pages.
          cMapUrl: new URL("/assets/cmaps/", window.location.origin).toString(),
          cMapPacked: true,
          useSystemFonts: true,
          isEvalSupported: false,
        });
        const loaded = await loadingTask.promise;
        if (!alive) return;
        setPdf(loaded);
        setPages(loaded.numPages || 1);
      } catch (reason) {
        if (alive) setError(errorInfo(reason).message || "PDF 文件加载失败");
      } finally {
        if (alive) setDocLoading(false);
      }
    })();
    return () => {
      alive = false;
      // PDFDocumentProxy exposes cleanup(), while destroy() belongs to the
      // loading task. Always tear down through loadingTask.destroy() so React
      // effect cleanup never throws on a non-existent method.
      try {
        if (loadingTask && typeof loadingTask.destroy === "function") {
          void Promise.resolve(loadingTask.destroy()).catch(() => undefined);
        }
      } catch { /* worker already torn down */ }
    };
  }, [base64]);

  useEffect(() => {
    let cancelled = false;
    let renderTask: any;
    void (async () => {
      if (!pdf || !canvasRef.current) return;
      try {
        const pdfPage = await pdf.getPage(page);
        if (cancelled || !canvasRef.current) return;
        const viewport = pdfPage.getViewport({ scale: 1.2 * zoom });
        const canvas = canvasRef.current;
        canvas.width = Math.floor(viewport.width);
        canvas.height = Math.floor(viewport.height);
        const context = canvas.getContext("2d");
        if (!context) throw new Error("Canvas unavailable");
        renderTask = pdfPage.render({ canvasContext: context, viewport });
        await renderTask.promise;
      } catch (reason: any) {
        if (!cancelled && reason?.name !== "RenderingCancelledException") {
          setError(errorInfo(reason).message || "PDF 页面渲染失败");
        }
      }
    })();
    return () => { cancelled = true; renderTask?.cancel?.(); };
  }, [pdf, page, zoom]);

  return <div className="report-pdf-preview">
    <div className="report-format-preview-tools">
      <button type="button" disabled={page <= 1 || docLoading} onClick={() => setPage(p => Math.max(1, p - 1))}>上一页</button>
      <span aria-live="polite">{page} / {pages}</span>
      <button type="button" disabled={page >= pages || docLoading} onClick={() => setPage(p => Math.min(pages, p + 1))}>下一页</button>
      <button type="button" disabled={docLoading} onClick={() => setZoom(z => Math.max(0.6, Number((z - 0.2).toFixed(2))))}>缩小</button>
      <span>{Math.round(zoom * 100)}%</span>
      <button type="button" disabled={docLoading} onClick={() => setZoom(z => Math.min(2, Number((z + 0.2).toFixed(2))))}>放大</button>
    </div>
    {error && <PanelError title="PDF 预览失败" message={error} />}
    <div className="report-pdf-canvas-wrap" aria-busy={docLoading}>
      {docLoading && <div className="report-pdf-loading" role="status"><LoaderCircle className="spin" />正在加载 PDF…</div>}
      <canvas ref={canvasRef} aria-label={`PDF 第 ${page} 页预览`} hidden={!!error || docLoading} />
    </div>
  </div>;
}

export function ReportExportWorkspace({
  runId,
  canExport,
  loadPreview,
  onDownload,
  storageOptions = [],
  children,
}: {
  runId: string;
  canExport: boolean;
  loadPreview?: (fileType: string, storageBackend?: string) => Promise<ExportPreviewPayload>;
  onDownload?: (fileType: string, exportId?: string, storageBackend?: string) => void;
  storageOptions?: ReportStorageOption[];
  children: ReactNode;
}) {
  const [mode, setMode] = useState("VISUAL");
  const [downloadType, setDownloadType] = useState("CSV");
  const [storageBackend, setStorageBackend] = useState("auto");
  const [payload, setPayload] = useState<ExportPreviewPayload>();
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");
  const [rawText, setRawText] = useState(false);
  const [reloadKey, setReloadKey] = useState(0);
  const loadPreviewRef = useRef(loadPreview);
  loadPreviewRef.current = loadPreview;
  const cacheRef = useRef<{ runId: string; items: Map<string, ExportPreviewPayload> }>({ runId, items: new Map() });
  if (cacheRef.current.runId !== runId) cacheRef.current = { runId, items: new Map() };

  useEffect(() => { setMode("VISUAL"); setPayload(undefined); setError(""); setRawText(false); }, [runId]);
  useEffect(() => { setRawText(false); }, [mode, storageBackend]);
  useEffect(() => {
    if (mode === "VISUAL" || !loadPreviewRef.current) return;
    if (!canExport) { setMode("VISUAL"); return; }
    const cacheKey = `${storageBackend}:${mode}`;
    const cached = cacheRef.current.items.get(cacheKey);
    if (cached && reloadKey === 0) {
      setPayload(cached);
      setError("");
      setLoading(false);
      return;
    }
    let alive = true;
    setLoading(true); setError(""); setPayload(undefined);
    loadPreviewRef.current(mode, storageBackend)
      .then(value => {
        if (!alive) return;
        cacheRef.current.items.set(cacheKey, value);
        setPayload(value);
      })
      .catch(reason => { if (alive) setError(errorInfo(reason).message); })
      .finally(() => { if (alive) setLoading(false); });
    return () => { alive = false; };
  }, [mode, storageBackend, runId, reloadKey, canExport]);

  const parsed = useMemo((): { rows: string[][]; error: string } => {
    if (!payload) return { rows: [], error: "" };
    if (mode === "PDF") return { rows: [], error: "" };
    try {
      return { rows: mode === "CSV" ? parseCsv(payload.csv || "") : parseXlsx(fromBase64(payload.contentBase64 || "")), error: "" };
    } catch {
      return { rows: [], error: `${mode} 预览内容解析失败，请重新加载预览或直接下载文件查看。` };
    }
  }, [payload, mode]);

  const downloadCandidate = cacheRef.current.items.get(`${storageBackend}:${downloadType}`) || (payload?.fileType === downloadType ? payload : undefined);
  const syncingObject = payload?.objectSyncStatus === "pending" || payload?.objectSyncStatus === "retry";
  const storageHint = !payload || storageBackend === "database"
    ? ""
    : payload.storageBackend === "minio" && payload.objectSyncStatus === "synced"
      ? "已归档至对象存储，下载与预览均从对象存储读取"
      : syncingObject
        ? "文件已生成，后台正在转存至对象存储，不影响立即预览或下载"
        : payload.objectSyncStatus === "fallback"
          ? "对象存储暂不可用，文件已安全保留在内置存储"
          : "";
  const downloadHint = !canExport
    ? "当前账号无导出权限，请联系负责人授权"
    : storageHint || (downloadCandidate ? "下载已预览的同一文件" : "将按所选格式生成并下载");
  const backendChoices = storageOptions.length ? storageOptions : [{ id: "auto", label: "自动存储（优先对象存储）" }];
  const storageMetaLabel = !payload || payload.storageBackend !== "minio"
    ? ""
    : payload.objectSyncStatus === "synced" ? "对象存储文件" : "内置暂存";

  return <div className="report-export-workspace">
    {loadPreview && <div className="report-format-switcher" aria-label="导出格式预览与下载">
      <div className="report-format-tabs" role="tablist" aria-label="预览模式">
        <button type="button" role="tab" aria-selected={mode === "VISUAL"} className={mode === "VISUAL" ? "active" : ""} onClick={() => setMode("VISUAL")}><BarChart3 />可视化</button>
        {["CSV", "XLSX", "PDF"].map(type => <button
          type="button"
          role="tab"
          key={type}
          aria-selected={mode === type}
          aria-label={`预览 ${type}`}
          className={mode === type ? "active" : ""}
          disabled={!canExport}
          title={!canExport ? "当前账号无导出权限，请联系负责人授权" : `在线预览 ${type} 文件，不触发下载`}
          onClick={() => { setDownloadType(type); setMode(type); }}
        >{type === "XLSX" ? <FileSpreadsheet /> : <FileText />}{type}</button>)}
      </div>
      <div className="report-download-group">
        <div className="report-download-options">
          <label className="report-storage-select"><span>存储位置</span><select aria-label="存储位置" value={storageBackend} onChange={event => setStorageBackend(event.target.value)}>
            {backendChoices.map(option => <option key={option.id} value={option.id}>{option.label}</option>)}
          </select></label>
          <div className="report-download-control">
            <select aria-label="下载格式" value={downloadType} onChange={event => setDownloadType(event.target.value)}>
              <option value="CSV">CSV</option><option value="XLSX">XLSX</option><option value="PDF">PDF</option>
            </select>
            <button type="button" aria-label={`导出 ${downloadType}`} disabled={!canExport || !onDownload} onClick={() => onDownload?.(downloadType, downloadCandidate?.exportId, storageBackend)}><Download />下载文件</button>
          </div>
        </div>
        <small className="report-download-hint">{downloadHint}</small>
      </div>
    </div>}
    {mode === "VISUAL" || !loadPreview ? children : <section className="report-format-preview" aria-label={`${mode} 文件预览`}>
      <div className="report-format-preview-meta">
        <span><strong>{payload?.filename || `${mode} 预览`}</strong>{payload ? ` · ${payload.rowCount} 行 · ${mode}` : ""}{storageMetaLabel ? ` · ${storageMetaLabel}` : ""}</span>
        <div>
          {mode === "CSV" && payload && <button type="button" onClick={() => setRawText(!rawText)}>{rawText ? "表格视图" : "原始 CSV"}</button>}
          <button type="button" disabled={loading} onClick={() => setReloadKey(key => key + 1)}><RefreshCw />重新加载预览</button>
        </div>
      </div>
      {loading && <LoadingPanel text={`正在生成并加载 ${mode} 预览…`} />}
      {!loading && error && <PanelError title={`${mode} 预览失败`} message={error} onRetry={() => setReloadKey(key => key + 1)} />}
      {!loading && !error && parsed.error && <PanelError title={`${mode} 预览解析失败`} message={parsed.error} onRetry={() => setReloadKey(key => key + 1)} />}
      {payload && !loading && !error && !parsed.error && mode !== "PDF" && (rawText && mode === "CSV"
        ? <pre className="report-csv-raw">{payload.csv}</pre>
        : parsed.rows.length
          ? <div className="report-table-scroll"><table className="report-table"><tbody>
              {parsed.rows.slice(0, 80).map((row, index) => <tr key={index}>{row.map((cell, cellIndex) => index === 0 ? <th scope="col" key={cellIndex}>{cell}</th> : <td key={cellIndex}>{cell}</td>)}</tr>)}
            </tbody></table><small>预览最多显示前 80 行；下载文件包含完整导出内容。</small></div>
          : <Empty title="预览文件没有数据">可调整筛选条件后重新生成。</Empty>)}
      {payload && !loading && !error && mode === "PDF" && <PdfPreview base64={payload.contentBase64} />}
    </section>}
  </div>;
}
