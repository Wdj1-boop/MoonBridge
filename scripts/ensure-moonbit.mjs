import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";

export const PINNED_MOONBIT_VERSION = "1.0.0-rc2+ca74ebe6d";

const exe = process.platform === "win32" ? ".exe" : "";
const defaultRoot = path.join(process.env.LOCALAPPDATA || os.homedir(), "MoonBridge-dev");

function moonInHome(home) {
  return home ? path.join(home, "bin", "moon" + exe) : "";
}

function completeSdkHome(home) {
  return Boolean(home) && fs.existsSync(path.join(home, "lib", "core", "moon.mod")) && fs.existsSync(path.join(home, "include", "moonbit.h"));
}

function works(binary) {
  if (!binary || !fs.existsSync(binary)) return false;
  const binDir = path.dirname(binary);
  return spawnSync(binary, ["--version"], {
    stdio: "ignore",
    windowsHide: true,
    env: { ...process.env, PATH: binDir + path.delimiter + (process.env.PATH || "") },
  }).status === 0;
}

function moonOnPath() {
  for (const entry of (process.env.PATH || "").split(path.delimiter)) {
    if (!entry) continue;
    const candidate = path.join(entry.replace(/^"|"$/g, ""), "moon" + exe);
    if (works(candidate) && completeSdkHome(path.dirname(path.dirname(candidate)))) return candidate;
  }
  return "";
}

export function findMoonHome() {
  const candidates = [process.env.MOON_HOME, path.join(defaultRoot, "moon")].filter(Boolean);
  for (const home of candidates) {
    const binary = moonInHome(home);
    if (completeSdkHome(home) && works(binary)) return home;
  }
  const fromPath = moonOnPath();
  return fromPath ? path.dirname(path.dirname(fromPath)) : "";
}

// Breadth-first so root manifests (core/moon.mod) are found before nested test manifests.
function findFile(dir, predicate) {
  let level = [dir];
  while (level.length) {
    const next = [];
    for (const current of level) {
      for (const entry of fs.readdirSync(current, { withFileTypes: true })) {
        const full = path.join(current, entry.name);
        if (entry.isFile() && predicate(entry.name)) return full;
        if (entry.isDirectory()) next.push(full);
      }
    }
    level = next;
  }
  return "";
}

function download(url, archive) {
  fs.mkdirSync(path.dirname(archive), { recursive: true });
  if (fs.existsSync(archive) && fs.statSync(archive).size > 1000000) return;
  const partial = archive + ".part";
  try { fs.unlinkSync(partial); } catch {}
  const result = spawnSync("curl.exe", ["-L", "--fail", "--retry", "2", "--max-time", "600", url, "-o", partial], { stdio: "inherit", windowsHide: true });
  if (result.status !== 0) throw Error(`MoonBit 组件下载失败：${url}`);
  fs.renameSync(partial, archive);
}

function extract(archive, destDir, extraArgs = []) {
  fs.mkdirSync(destDir, { recursive: true });
  const systemTar = path.join(process.env.SystemRoot || "C:\\Windows", "System32", "tar.exe");
  const tarBin = process.platform === "win32" ? (fs.existsSync(systemTar) ? systemTar : "tar") : "tar";
  // Windows without Developer Mode cannot create symlinks: core tar.gz only uses
  // symlinks for doc README.md -> README.mbt.md aliases, which builds never read.
  const result = spawnSync(tarBin, ["-xf", archive, "-C", destDir, ...extraArgs], { stdio: "inherit", windowsHide: true });
  if (result.status !== 0) throw Error(`MoonBit 组件解压失败：${archive}`);
}

export async function ensureMoonHome({ root = defaultRoot } = {}) {
  const found = findMoonHome();
  if (found) return found;
  if (process.platform !== "win32") throw Error("请安装 MoonBit 工具链并设置 MOON_HOME，或参考 .github/workflows/bridge-native.yml 的官方安装脚本。");
  const versionPath = PINNED_MOONBIT_VERSION.replace("+", "%2B");
  // Official Windows binary zip contains compiler/runtime binaries but not lib/core sources;
  // core sources ship in the platform-independent cores/core-<version>.tar.gz (same as unix.sh).
  const binUrl = `https://cli.moonbitlang.com/binaries/${versionPath}/moonbit-windows-x86_64.zip`;
  const coreUrl = `https://cli.moonbitlang.com/cores/core-${versionPath}.tar.gz`;
  const downloadDir = path.join(root, "downloads");
  const binArchive = path.join(downloadDir, `moonbit-windows-x86_64-${versionPath}.zip`);
  const legacyBinArchive = path.join(downloadDir, `moonbit-${versionPath}.zip`);
  const coreArchive = path.join(downloadDir, `core-${versionPath}.tar.gz`);
  if (!fs.existsSync(binArchive) && fs.existsSync(legacyBinArchive) && fs.statSync(legacyBinArchive).size > 1000000) {
    fs.copyFileSync(legacyBinArchive, binArchive);
  }
  download(binUrl, binArchive);
  download(coreUrl, coreArchive);

  const target = path.join(root, "moon");
  const staging = fs.mkdtempSync(path.join(os.tmpdir(), "moonbridge-moon-install-"));
  try {
    const sdkDir = path.join(staging, "sdk");
    extract(binArchive, sdkDir);
    const moonBinary = findFile(sdkDir, name => name.toLowerCase() === "moon.exe");
    if (!moonBinary || !fs.existsSync(moonBinary)) throw Error("工具链压缩包中未找到 moon.exe");
    const sourceHome = path.dirname(path.dirname(moonBinary));

    const coreStage = path.join(staging, "core-unpack");
    extract(coreArchive, coreStage, ["--exclude=README.md"]);
    const coreMod = findFile(coreStage, name => name === "moon.mod");
    if (!coreMod) throw Error("标准库压缩包中未找到 moon.mod");
    const coreSource = path.dirname(coreMod);
    if (!fs.readFileSync(coreMod, "utf8").includes('"moonbitlang/core"')) throw Error("定位到的 moon.mod 不是标准库主清单");
    const coreDest = path.join(sourceHome, "lib", "core");
    fs.rmSync(coreDest, { recursive: true, force: true });
    fs.cpSync(coreSource, coreDest, { recursive: true });

    // Bundle core exactly like the official installer so both native and wasm builds work.
    const env = { ...process.env, PATH: path.join(sourceHome, "bin") + path.delimiter + (process.env.PATH || "") };
    delete env.MOON_HOME;
    delete env.MOON_TOOLCHAIN_ROOT;
    const stageMoon = path.join(sourceHome, "bin", "moon" + exe);
    for (const args of [
      ["-C", coreDest, "bundle", "--warn-list", "-a", "--all"],
      ["-C", coreDest, "bundle", "--warn-list", "-a", "--target", "wasm-gc", "--quiet"],
    ]) {
      const r = spawnSync(stageMoon, args, { stdio: "inherit", windowsHide: true, env });
      if (r.status !== 0) throw Error("标准库预编译失败：moon " + args.join(" "));
    }

    fs.rmSync(target, { recursive: true, force: true });
    fs.cpSync(sourceHome, target, { recursive: true });
  } finally {
    fs.rmSync(staging, { recursive: true, force: true });
  }
  const binary = moonInHome(target);
  if (!completeSdkHome(target) || !works(binary)) throw Error("安装后的 MoonBit 工具链自检未通过");
  return target;
}

if (process.argv[1] && path.resolve(process.argv[1]).endsWith("ensure-moonbit.mjs")) {
  ensureMoonHome({ root: defaultRoot }).then(home => console.log("MoonBit ready:", home)).catch(error => { console.error(error.message); process.exitCode = 1; });
}
