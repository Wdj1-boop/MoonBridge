export async function documentText(file: File) {
  if (file.size > 10 * 1024 * 1024) throw Error("单个文件不能超过 10 MiB");
  const extension = file.name.split(".").pop()?.toLowerCase() || "";
  if (["txt", "md", "markdown", "json", "csv", "log"].includes(extension)) return file.text();
  if (extension === "html" || extension === "htm") {
    return new DOMParser().parseFromString(await file.text(), "text/html").body.textContent || "";
  }
  if (extension === "pdf") {
    const pdfjs: any = await import("pdfjs-dist/legacy/build/pdf.min.mjs");
    // PDF.js v6 always creates a real worker; use the minified entrypoints
    // rather than relying on the unsupported disableWorker option.
    pdfjs.GlobalWorkerOptions.workerSrc = new URL("pdfjs-dist/legacy/build/pdf.worker.min.mjs", import.meta.url).toString();
    const pdf = await pdfjs.getDocument({ data: new Uint8Array(await file.arrayBuffer()), useSystemFonts: true, isEvalSupported: false }).promise;
    if (pdf.numPages > 200) throw Error("PDF 不能超过 200 页");
    const pages: string[] = [];
    for (let index = 1; index <= pdf.numPages; index++) {
      const page = await pdf.getPage(index);
      const content = await page.getTextContent();
      pages.push(content.items.map((item: any) => item.str).join(" "));
    }
    return pages.join("\n\n");
  }
  if (extension === "docx") {
    const { unzipSync, strFromU8 } = await import("fflate");
    const files = unzipSync(new Uint8Array(await file.arrayBuffer()));
    const expanded = Object.values(files).reduce((sum, item) => sum + item.length, 0);
    if (expanded > 10 * 1024 * 1024) throw Error("DOCX 解压后不能超过 10 MiB");
    if (!files["word/document.xml"]) throw Error("DOCX 缺少 word/document.xml");
    const xml = new DOMParser().parseFromString(strFromU8(files["word/document.xml"]), "application/xml");
    return Array.from(xml.getElementsByTagName("w:p")).map(node => node.textContent || "").join("\n");
  }
  throw Error("支持 TXT、Markdown、HTML、JSON、CSV、PDF、DOCX");
}
