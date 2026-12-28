import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { defineConfig } from "vite";

const consoleDir = path.dirname(fileURLToPath(import.meta.url));
const pdfCmapsDir = path.join(consoleDir, "node_modules/pdfjs-dist/cmaps");

// PDF.js ships non-Latin predefined CMaps (such as UniGB-UCS2-H used by the
// backend PDF exporter) as external .bcmap files. Emit them with stable names
// under /assets/cmaps so local static serving and any Vite outDir serve them
// without fetching from a CDN or committing binary assets into git.
function pdfjsCmapsPlugin() {
  const serve = (req, res, next) => {
    const url = (req.url || "").split("?")[0];
    if (!url.startsWith("/assets/cmaps/") || url.includes("..")) return next();
    const name = path.basename(url);
    const file = path.join(pdfCmapsDir, name);
    if (!name.endsWith(".bcmap") || !fs.existsSync(file)) return next();
    res.statusCode = 200;
    res.setHeader("Content-Type", "application/octet-stream");
    res.end(fs.readFileSync(file));
  };
  return {
    name: "pdfjs-cmaps-assets",
    configureServer(server) { server.middlewares.use(serve); },
    generateBundle() {
      if (!fs.existsSync(pdfCmapsDir)) throw new Error("pdfjs-dist cmaps directory not found");
      for (const name of fs.readdirSync(pdfCmapsDir)) {
        if (name.endsWith(".bcmap")) {
          this.emitFile({ type: "asset", fileName: `assets/cmaps/${name}`, source: fs.readFileSync(path.join(pdfCmapsDir, name)) });
        }
      }
    },
  };
}

export default defineConfig({
  plugins: [pdfjsCmapsPlugin()],
  server: {
    proxy: { "/api": { target: "http://127.0.0.1:8321", changeOrigin: true } },
  },
});
