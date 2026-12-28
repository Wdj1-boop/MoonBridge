import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";

const exe = process.platform === "win32" ? ".exe" : "";
const sha256 = (data) => createHash("sha256").update(data).digest("hex");
const sha256File = (file) => fs.existsSync(file) && fs.statSync(file).isFile()
  ? sha256(fs.readFileSync(file))
  : "";

const gitValue = (args, cwd = process.cwd()) => {
  const result = spawnSync("git", args, { cwd, encoding: "utf8", windowsHide: true });
  return result.status === 0 ? (result.stdout || "").trim() : "";
};

function walkFiles(base, filter, output) {
  if (!fs.existsSync(base)) return;
  for (const entry of fs.readdirSync(base, { withFileTypes: true })) {
    const full = path.join(base, entry.name);
    if (entry.isDirectory()) {
      if (["node_modules", "dist", "_build", ".git", ".cache"].includes(entry.name)) continue;
      walkFiles(full, filter, output);
    } else if (entry.isFile() && filter(full, entry.name)) {
      output.push(full);
    }
  }
}

// Hash every input that can change the native executables or console bundle.
// Unlike `git status` + HEAD, this also detects edits after a dirty build, so
// MB_LOCAL_SKIP_BUILD=1 can never silently reuse a binary from stale source.
export function sourceDigest(root = process.cwd()) {
  const files = [];
  for (const dir of ["backend", "kernel", "apps/api", "apps/worker"]) {
    walkFiles(path.join(root, dir), (_full, name) => (/\.(?:mbt|c|h)$/.test(name) && !name.endsWith("_wbtest.mbt")), files);
  }
  walkFiles(path.join(root, "apps/console"), (full, name) => {
    if (/[\\/]ui-review|[\\/]test-results|[\\/]playwright-report/.test(full)) return false;
    if (/\.(?:ts|tsx|css|html)$/.test(name) && !/\.test\./.test(name)) return true;
    if (name === "vite.config.mjs" || name === "browser.mjs") return true;
    if (["package.json", "package-lock.json", "tsconfig.json"].includes(name) && path.dirname(full) === path.join(root, "apps/console")) return true;
    return false;
  }, files);
  for (const name of ["moon.mod", "moon.pkg"]) {
    const full = path.join(root, name);
    if (fs.existsSync(full)) files.push(full);
  }
  files.sort((a, b) => a.localeCompare(b, "en"));
  const hash = createHash("sha256");
  for (const file of files) {
    hash.update(path.relative(root, file).replaceAll("\\", "/"));
    hash.update("\0");
    hash.update(sha256File(file));
    hash.update("\n");
  }
  return hash.digest("hex");
}

export function manifestPath(root = process.cwd(), { targetDir = "" } = {}) {
  return path.join(path.resolve(root, targetDir || "_build"), "build-manifest.json");
}

export function readBuildManifest(root = process.cwd(), options = {}) {
  const file = manifestPath(root, options);
  if (!fs.existsSync(file)) return null;
  try { return JSON.parse(fs.readFileSync(file, "utf8")); } catch { return null; }
}

export function currentSourceCommit(root = process.cwd()) {
  return gitValue(["rev-parse", "HEAD"], root);
}

function artifactPaths(root, targetDir, distDir) {
  const binBase = path.resolve(root, targetDir || "_build", "native/release/build/apps");
  const dist = path.resolve(root, distDir || "apps/console/dist");
  const indexFile = path.join(dist, "index.html");
  let js = "";
  let css = "";
  if (fs.existsSync(indexFile)) {
    const html = fs.readFileSync(indexFile, "utf8");
    js = html.match(/src="(\/assets\/[^"]+\.js)"/)?.[1] || "";
    css = html.match(/href="(\/assets\/[^"]+\.css)"/)?.[1] || "";
  }
  return {
    api: [binBase + "/api/api.exe", binBase + "/api/api"].find((file) => fs.existsSync(file)) || "",
    worker: [binBase + "/worker/worker.exe", binBase + "/worker/worker"].find((file) => fs.existsSync(file)) || "",
    js: js ? path.join(dist, js) : "",
    css: css ? path.join(dist, css) : "",
    jsName: js,
    cssName: css,
  };
}

export function assertBuildMatchesSource(root = process.cwd(), { targetDir = "", distDir = "" } = {}) {
  const manifest = readBuildManifest(root, { targetDir });
  if (!manifest?.sourceDigest) {
    throw Error("缺少有效的构建清单，请执行完整构建后再启动，避免运行旧二进制。");
  }
  const sourceCommit = currentSourceCommit(root);
  if (sourceCommit && manifest.sourceCommit && manifest.sourceCommit !== sourceCommit) {
    throw Error(`运行二进制构建自 ${manifest.sourceCommit}，当前源码为 ${sourceCommit}，请先重新构建。`);
  }
  if (manifest.sourceDigest !== sourceDigest(root)) {
    throw Error("当前源码内容与上次构建不一致（含未提交改动），不能使用跳过构建启动，请先完整构建。");
  }
  const artifacts = artifactPaths(root, targetDir, distDir);
  if (!artifacts.api || !artifacts.worker || !artifacts.js || !artifacts.css ||
      sha256File(artifacts.api) !== manifest.apiSha256 ||
      sha256File(artifacts.worker) !== manifest.workerSha256 ||
      sha256File(artifacts.js) !== manifest.consoleJsSha256 ||
      sha256File(artifacts.css) !== manifest.consoleCssSha256 ||
      artifacts.jsName !== manifest.consoleJs || artifacts.cssName !== manifest.consoleCss) {
    throw Error("构建产物缺失或已被改动，请重新执行完整构建后再启动。");
  }
  return manifest;
}

export function writeBuildManifest(root = process.cwd(), { targetDir = "", distDir = "" } = {}) {
  const artifacts = artifactPaths(root, targetDir, distDir);
  if (!artifacts.api || !artifacts.worker || !artifacts.js || !artifacts.css) {
    throw Error("构建产物不完整，无法写入构建清单。");
  }
  const moonHome = process.env.MOON_HOME || "";
  const moonBinary = moonHome ? path.join(moonHome, "bin", "moon" + exe) : "moon";
  const manifest = {
    schemaVersion: 1,
    sourceCommit: currentSourceCommit(root),
    sourceDirty: Boolean(gitValue(["status", "--porcelain", "--untracked-files=no"], root)),
    sourceDigest: sourceDigest(root),
    builtAt: new Date().toISOString(),
    moonVersion: (spawnSync(moonBinary, ["--version"], { encoding: "utf8", windowsHide: true }).stdout || "").trim(),
    apiSha256: sha256File(artifacts.api),
    workerSha256: sha256File(artifacts.worker),
    consoleJs: artifacts.jsName,
    consoleJsSha256: sha256File(artifacts.js),
    consoleCss: artifacts.cssName,
    consoleCssSha256: sha256File(artifacts.css),
  };
  const text = JSON.stringify(manifest, null, 2) + "\n";
  const targetManifest = manifestPath(root, { targetDir });
  fs.mkdirSync(path.dirname(targetManifest), { recursive: true });
  fs.writeFileSync(targetManifest, text);
  fs.writeFileSync(path.join(path.resolve(root, distDir || "apps/console/dist"), "build-manifest.json"), text);
  return manifest;
}
