import { spawn } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import https from "node:https";
import { fileURLToPath } from "node:url";
import YAML from "yaml";

const TEXT_FILES = new Set([".json", ".yaml", ".yml", ".md", ".java", ".ts", ".js", ".py", ".go", ".cs", ".php", ".xml", ".properties", ".4gl", ".per", ".4fd", ".inc", ".sql", ".wsdl", ".conf", ".txt"]);
const IGNORED = new Set([".git", "node_modules", "dist", "build", "target", "vendor", ".idea", ".vscode", "coverage", "__pycache__"]);
const SECRET_FILE = /(^|\/)(\.env|id_rsa|id_ed25519|[^/]+\.(pem|key|p12|pfx|keystore))$/i;
const SECRET_TEXT = /((?:password|passwd|secret|token|api[_-]?key|private[_-]?key)\s*[:=]\s*)([^\s,;]+)/gi;
const safeName = value => String(value || "service").replace(/[^a-zA-Z0-9._-]/g, "-").slice(0, 80);
const CONTROL_CHARS = /[\u0000-\u001f\u007f]/;
const redact = (value, secrets = []) => {
  let text = String(value || "REMOTE_COMMAND_FAILED");
  for (const secret of secrets) {
    const raw = String(secret || "");
    if (raw) text = text.replaceAll(raw, "***");
    if (raw.startsWith("password:")) {
      const password = raw.slice("password:".length);
      if (password) text = text.replaceAll(password, "***");
    }
  }
  return text.replace(/connect\s+\S+/gi, "connect [redacted]").replace(/(private key|password|token)[^\n]*/gi, "$1 [redacted]");
};
const sqlPlusField = (value, name, allowSpace = false) => {
  const text = String(value || "");
  if (!text || text.length > 4096 || CONTROL_CHARS.test(text) || (!allowSpace && /\s/.test(text))) throw Error("T100_CONNECTION_PARAMETER_INVALID:" + name);
  return text;
};
const run = (command, args, options = {}) => new Promise((resolve, reject) => {
  const child = spawn(command, args, { ...options, shell: false, windowsHide: true });
  let settled = false;
  let timer = null;
  let output = "";
  const maxOutput = options.maxOutput || 65536;
  const finish = (error, value) => {
    if (settled) return;
    settled = true;
    if (timer) clearTimeout(timer);
    if (error) reject(error);
    else resolve(value);
  };
  timer = setTimeout(() => { child.kill(); finish(Error("REMOTE_COMMAND_TIMEOUT")); }, options.timeout || 60000);
  child.stdin?.on("error", () => {});
  if (options.input !== undefined) child.stdin?.end(options.input);
  child.stdout?.on("data", chunk => { if (output.length < maxOutput) output += chunk.toString().slice(0, maxOutput - output.length); });
  child.stderr?.on("data", chunk => { if (output.length < maxOutput) output += chunk.toString().slice(0, maxOutput - output.length); });
  child.on("error", error => finish(Error("REMOTE_TOOL_UNAVAILABLE:" + error.code)));
  child.on("close", code => code === 0 ? finish(null, output) : finish(Error("REMOTE_COMMAND_FAILED:" + redact(output.slice(-1200), options.redact || []))));
});

const sourcePort = source => {
  const raw = source?.port;
  const port = raw === undefined || raw === null || raw === "" ? 22 : Number(raw);
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw Error("REMOTE_PORT_INVALID");
  return port;
};
const validGitRef = value => {
  const ref = String(value || "");
  if (!ref) return true;
  if (ref.length > 255 || ref === "@") return false;
  if (CONTROL_CHARS.test(ref) || ref.includes(" ") || ref.includes("..") || ref.includes("@{")) return false;
  if (ref.startsWith("-") || ref.startsWith("/") || ref.endsWith("/") || ref.endsWith(".") || ref.includes("//")) return false;
  if (/[~^:?*\[\\]/.test(ref)) return false;
  return ref.split("/").every(part => part && !part.startsWith(".") && !part.endsWith(".lock"));
};
const validGitRepository = value => {
  const repository = String(value || "");
  return (repository.startsWith("git@") || repository.startsWith("ssh://")) && repository.length > 4 && !CONTROL_CHARS.test(repository) && !repository.includes(" ");
};
export function sshHostKeyTarget(source) {
  const sourceType = String(source?.sourceType || "");
  let host = "";
  if (sourceType === "sftp") {
    host = String(source?.host || "");
  } else if (sourceType === "git_ssh") {
    const repository = String(source?.repository || "");
    if (!validGitRepository(repository)) throw Error("REMOTE_REPOSITORY_INVALID");
    if (repository.startsWith("ssh://")) {
      let url;
      try { url = new URL(repository); } catch { throw Error("REMOTE_REPOSITORY_INVALID"); }
      if (url.protocol !== "ssh:" || !url.hostname) throw Error("REMOTE_REPOSITORY_INVALID");
      host = url.hostname;
      if (url.port) return { host, port: sourcePort({ port: url.port }) };
    } else {
      host = repository.slice(4).split(":")[0];
    }
  } else {
    throw Error("REMOTE_HOST_KEY_SOURCE_UNSUPPORTED");
  }
  if (!/^[a-z0-9._:-]+$/i.test(host) || host.startsWith("-") || host.length > 255) throw Error("REMOTE_HOST_INVALID");
  return { host, port: sourcePort(source) };
}

export function parseSshHostKeyScan(output, target) {
  const keyRanks = new Map([["ssh-ed25519", 0], ["ecdsa-sha2-nistp256", 1], ["ecdsa-sha2-nistp384", 2], ["ecdsa-sha2-nistp521", 3], ["ssh-rsa", 4]]);
  const expectedHosts = new Set([target.host, `[${target.host}]:${target.port}`]);
  const keys = [];
  const seen = new Set();
  for (const raw of String(output || "").split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line.startsWith("#")) continue;
    const parts = line.split(/\s+/);
    if (parts.length !== 3 || !expectedHosts.has(parts[0]) || !keyRanks.has(parts[1]) || !/^[A-Za-z0-9+/]+={0,2}$/.test(parts[2]) || parts[2].length < 16) throw Error("REMOTE_HOST_KEY_RESPONSE_INVALID");
    const knownHost = parts.join(" ");
    if (seen.has(knownHost)) continue;
    seen.add(knownHost);
    const fingerprint = "SHA256:" + createHash("sha256").update(Buffer.from(parts[2], "base64")).digest("base64").replace(/=+$/, "");
    keys.push({ keyType: parts[1], fingerprint, knownHost });
    if (keys.length > 6) throw Error("REMOTE_HOST_KEY_RESPONSE_LIMIT");
  }
  if (!keys.length) throw Error("REMOTE_HOST_KEY_NOT_FOUND");
  keys.sort((left, right) => keyRanks.get(left.keyType) - keyRanks.get(right.keyType));
  return {
    host: target.host,
    port: target.port,
    knownHosts: keys.map(key => key.knownHost).join("\n") + "\n",
    fingerprint: keys[0].fingerprint,
    keyType: keys[0].keyType,
    keyCount: keys.length,
    keys,
  };
}

export async function discoverSshHostKey(source) {
  const target = sshHostKeyTarget(source);
  let output;
  try {
    output = await run("ssh-keyscan", ["-T", "8", "-p", String(target.port), "-t", "ed25519,ecdsa,rsa", target.host], { timeout: 15000, maxOutput: 65536 });
  } catch (error) {
    if (String(error?.message).startsWith("REMOTE_TOOL_UNAVAILABLE")) throw Error("REMOTE_HOST_KEY_SCAN_UNAVAILABLE");
    if (String(error?.message).startsWith("REMOTE_COMMAND_TIMEOUT")) throw Error("REMOTE_HOST_KEY_SCAN_TIMEOUT");
    throw Error("REMOTE_HOST_KEY_SCAN_FAILED");
  }
  return parseSshHostKeyScan(output, target);
}

function sshFiles(directory, source) {
  if (!source.privateKey || !source.knownHosts) throw Error("SSH_PRIVATE_KEY_AND_HOST_REQUIRED");
  if (!/^[a-z_][a-z0-9_-]*$/i.test(String(source.username || ""))) throw Error("REMOTE_USERNAME_INVALID");
  if (!/^[a-z0-9._:-]+$/i.test(String(source.host || "")) || String(source.host).startsWith("-")) throw Error("REMOTE_HOST_INVALID");
  const rootPath = String(source.rootPath || "");
  if (rootPath.length > 500 || CONTROL_CHARS.test(rootPath) || rootPath.includes("..") || (source.sourceType === "sftp" && (!rootPath.trim() || rootPath.includes(" ")))) throw Error("REMOTE_PATH_INVALID");
  sourcePort(source);
  const hosts = path.join(directory, "known-hosts");
  fs.writeFileSync(hosts, source.knownHosts, { mode: 0o600 });
  if (source.privateKey.startsWith("password:")) {
    const password = source.privateKey.slice("password:".length);
    const askpass = path.join(directory, process.platform === "win32" ? "askpass.cmd" : "askpass.sh");
    const script = process.platform === "win32" ? "@echo off\r\necho %MB_SSH_PASSWORD%\r\n" : "#!/bin/sh\nprintf '%s\\n' \"$MB_SSH_PASSWORD\"\n";
    fs.writeFileSync(askpass, script, { mode: 0o700 });
    return { password, askpass, hosts };
  }
  const key = path.join(directory, "scanner-key");
  fs.writeFileSync(key, source.privateKey, { mode: 0o600 });
  return { key, hosts };
}

export function gitCloneArgs(source, destination) {
  const repository = String(source.repository || "");
  if (!repository || !validGitRepository(repository)) throw Error("REMOTE_REPOSITORY_INVALID");
  const ref = String(source.repoRef || "");
  if (!validGitRef(ref)) throw Error("REMOTE_REF_INVALID");
  return ["clone", "--depth", "1", "--single-branch", "--filter=blob:none", ...(ref ? [`--branch=${ref}`] : []), "--", repository, destination];
}

async function acquire(source, directory) {
  const destination = path.join(directory, "snapshot");
  if (source.sourceType === "local") {
    if (process.env.MB_REMOTE_ALLOW_LOCAL !== "1") throw Error("LOCAL_SOURCE_DISABLED");
    const root = path.resolve(process.cwd(), source.rootPath);
    return { root: fs.realpathSync(root), commitSha: "" };
  }
  const credentials = sshFiles(directory, source);
  const port = sourcePort(source);
  const passwordAuth = !!credentials.password;
  if (source.sourceType === "git_ssh" && passwordAuth) throw Error("GIT_SSH_KEY_REQUIRED");
  const optionList = [
    `BatchMode=${passwordAuth ? "no" : "yes"}`,
    "StrictHostKeyChecking=yes",
    `UserKnownHostsFile=${credentials.hosts}`,
    ...(passwordAuth ? ["PreferredAuthentications=password", "PubkeyAuthentication=no"] : ["IdentitiesOnly=yes"]),
    "ConnectTimeout=10",
  ];
  if (source.sourceType === "git_ssh") {
    const sshCommand = ["ssh", "-i", shellQuote(credentials.key), ...optionList.flatMap(value => ["-o", shellQuote(value)])].join(" ");
    const args = gitCloneArgs(source, destination);
    await run("git", args, { env: { ...process.env, GIT_TERMINAL_PROMPT: "0", GIT_SSH_COMMAND: sshCommand }, timeout: 90000 });
    const commitSha = (await run("git", ["-C", destination, "rev-parse", "HEAD"])).trim();
    return { root: destination, commitSha };
  }
  if (source.sourceType === "sftp") {
    fs.mkdirSync(destination);
    const environment = passwordAuth ? { ...process.env, MB_SSH_PASSWORD: credentials.password, SSH_ASKPASS: credentials.askpass, SSH_ASKPASS_REQUIRE: "force", DISPLAY: "moonbridge" } : process.env;
    const optionArgs = optionList.flatMap(value => ["-o", value]);
    // Never recursively download an ERP installation. Discover a bounded candidate
    // list remotely, then fetch only small text files needed for static analysis.
    const command = remoteFindCommand(source.rootPath);
    const listing = await run("ssh", [...(credentials.key ? ["-i", credentials.key] : []), "-p", String(port), ...optionArgs, "-l", source.username, source.host, command], { env: environment, timeout: 60000, maxOutput: 4 * 1024 * 1024 });
    const selected = selectRemoteFiles(listing);
    if (!selected.length) throw Error("REMOTE_PROJECT_EMPTY");
    const root = source.rootPath.replace(/\/+$/, "") || "/";
    const batch = selected.map(file => {
      const local = path.join(destination, ...file.path.split("/"));
      fs.mkdirSync(path.dirname(local), { recursive: true });
      const remote = (root === "/" ? "" : root) + "/" + file.path;
      return `get ${sftpQuote(remote)} ${sftpQuote(local)}`;
    }).join("\n") + "\n";
    // OpenSSH batch mode disables password authentication. Password sessions
    // consume the same commands through stdin; key sessions retain -b safety.
    const args = [...(passwordAuth ? [] : ["-b", "-"]), ...(credentials.key ? ["-i", credentials.key] : []), "-P", String(port), ...optionArgs, `${source.username}@${source.host}`];
    await run("sftp", args, { input: batch, env: environment, timeout: 180000 });
    for (const file of selected) {
      const local = path.join(destination, ...file.path.split("/"));
      if (!fs.existsSync(local) || fs.statSync(local).size !== file.size) throw Error("REMOTE_SNAPSHOT_INCOMPLETE");
    }
    return { root: destination, commitSha: "" };
  }
  throw Error("REMOTE_SOURCE_TYPE_INVALID");
}

const shellQuote = value => "'" + String(value).replaceAll("'", "'\"'\"'") + "'";
const sftpQuote = value => '"' + String(value).replace(/[\\"]/g, "\\$&") + '"';
const remoteFileLimit = file => /\.(?:4gl|inc)$/i.test(file) ? 1024 * 1024 : 200 * 1024;
function remoteFindCommand(rootPath) {
  const root = shellQuote(rootPath);
  const ignored = [...IGNORED].map(name => `-name ${shellQuote(name)}`).join(" -o ");
  const extensions = [...TEXT_FILES].map(extension => `-iname ${shellQuote("*" + extension)}`).join(" -o ");
  return `if [ ! -d ${root} ]; then printf '%s\\n' 'REMOTE_ROOT_NOT_FOUND' >&2; exit 1; fi; find ${root} \\( -type d \\( ${ignored} \\) -prune \\) -o \\( -type f -size -1048577c \\( ${extensions} -o -name Dockerfile -o -iname 'docker-compose*' \\) -printf '%s\\t%P\\n' \\) | head -n 4000`;
}
function remotePriority(file) {
  const name = file.toLowerCase();
  if (/openapi|swagger|wsdl|route|controller|dto|request|response/.test(name)) return 0;
  if (/docker|compose|readme|\.xml$|\.properties$/.test(name)) return 1;
  if (/\.4gl$|\.per$|\.4fd$|\.inc$/.test(name)) return 2;
  return 3;
}
function selectRemoteFiles(listing) {
  const candidates = [];
  const seen = new Set();
  for (const line of listing.split(/\r?\n/)) {
    const match = /^(\d+)\t([^\r\n]+)$/.exec(line);
    if (!match) continue;
    const size = Number(match[1]), name = match[2].replaceAll("\\", "/").replace(/^\/+/, "");
    const parts = name.split("/");
    if (!name || size <= 0 || size > remoteFileLimit(name) || parts.some(part => !part || part === "." || part === ".." || IGNORED.has(part)) || seen.has(name) || !candidate(name) || SECRET_FILE.test(name)) continue;
    seen.add(name);
    candidates.push({ path: name, size });
  }
  candidates.sort((a, b) => remotePriority(a.path) - remotePriority(b.path) || a.path.localeCompare(b.path));
  const selected = [];
  let bytes = 0;
  for (const file of candidates) {
    if (selected.length >= 500 || bytes + file.size > 2 * 1024 * 1024) continue;
    selected.push(file);
    bytes += file.size;
  }
  return selected;
}

function candidate(file) {
  const base = path.basename(file).toLowerCase();
  return TEXT_FILES.has(path.extname(base)) || base === "dockerfile" || base.startsWith("docker-compose");
}
function walk(root) {
  const files = [];
  let bytes = 0;
  const visit = directory => {
    for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
      if (files.length >= 500 || bytes >= 2 * 1024 * 1024) return;
      if (entry.isSymbolicLink() || IGNORED.has(entry.name)) continue;
      const absolute = path.join(directory, entry.name);
      if (entry.isDirectory()) visit(absolute);
      else if (entry.isFile() && candidate(absolute) && !SECRET_FILE.test(absolute.replaceAll("\\", "/"))) {
        const size = fs.statSync(absolute).size;
        if (size > remoteFileLimit(absolute) || bytes + size > 2 * 1024 * 1024) continue;
        bytes += size;
        files.push({ absolute, path: path.relative(root, absolute).replaceAll("\\", "/"), size, sha256: createHash("sha256").update(fs.readFileSync(absolute)).digest("hex") });
      }
    }
  };
  visit(root);
  return { files, bytes };
}
function ruleMatcher(rule) {
  const escaped = rule.replace(/[.+^${}()|[\]\\]/g, "\\$&").replaceAll("*", ".*");
  return new RegExp(`(^|/)${escaped}$`, "i");
}
function filterRules(files, source) {
  const includes = (source.includeRules || []).filter(Boolean).map(ruleMatcher);
  const excludes = (source.excludeRules || []).filter(Boolean).map(ruleMatcher);
  return files.filter(file => {
    const name = file.path.replaceAll("\\", "/");
    return (!includes.length || includes.some(rule => rule.test(name))) && !excludes.some(rule => rule.test(name));
  });
}
const readSafe = file => fs.readFileSync(file.absolute, "utf8").replace(SECRET_TEXT, "$1[redacted]").replace(/\0/g, "");
const composeServices = files => files.flatMap(file => {
  if (!/^(docker-)?compose.*\.ya?ml$/i.test(path.basename(file.path))) return [];
  try {
    const parsed = YAML.parse(readSafe(file));
    return Object.entries(parsed?.services || {}).map(([name, service]) => ({ name, image: service.image || "", build: typeof service.build === "string" ? service.build : service.build?.context || ".", ports: (service.ports || []).map(String), environmentNames: Array.isArray(service.environment) ? service.environment.map(item => String(item).split("=")[0]) : Object.keys(service.environment || {}) }));
  } catch { return []; }
});
const scopeName = (service, operation, method, route) => {
  const repositoryName = service.repository?.split("/").pop()?.replace(/\.git$/i, "") || service.host || service.name || "remote";
  const namespace = safeName(repositoryName).replace(/^-+|-+$/g, "") || "remote";
  return `${namespace.toLowerCase()}.${safeName(operation || `${method}-${route}`).toLowerCase()}`;
};
function openApiInterfaces(files, source) {
  const interfaces = [];
  for (const file of files) {
    if (!/(openapi|swagger).*\.(json|ya?ml)$/i.test(file.path)) continue;
    let document;
    try { document = YAML.parse(readSafe(file)); } catch { continue; }
    for (const [route, operations] of Object.entries(document?.paths || {})) {
      for (const [method, operation] of Object.entries(operations || {})) {
        if (!["get", "post", "put", "patch", "delete"].includes(method)) continue;
        const text = `${operation.operationId || ""} ${operation.summary || ""} ${operation.description || ""}`;
        const action = operation["x-moonbridge-action"] || (method === "get" || /query|list|search|get|查询|获取|列表/i.test(text) ? "read" : "write");
        const bodySchema = operation.requestBody?.content?.["application/json"]?.schema;
        const properties = { ...(bodySchema?.properties || {}) };
        const required = [...(bodySchema?.required || [])];
        for (const parameter of operation.parameters || []) {
          if (parameter.in === "query" || parameter.in === "path") {
            properties[parameter.name] = parameter.schema || { type: "string" };
            if (parameter.required) required.push(parameter.name);
          }
        }
        interfaces.push({
          id: operation.operationId || `${method}-${route}`,
          module: operation.tags?.[0] || "默认模块",
          capability: operation.tags?.[0] || "业务能力",
          name: operation.summary || operation.operationId || `${method.toUpperCase()} ${route}`,
          description: operation.description || operation.summary || "由 OpenAPI 静态解析",
          method: method.toUpperCase(), path: route, action,
          scope: scopeName(source, operation.operationId, method, route),
          requestSchema: { type: "object", properties, required: [...new Set(required)], additionalProperties: false },
          responseMapping: { departmentField: "department" },
          evidence: { file: file.path, sha256: file.sha256, confidence: bodySchema || Object.keys(properties).length ? "confirmed" : "inferred" },
        });
      }
    }
  }
  return interfaces.slice(0, 100);
}
const generoType = value => /INT|INTEGER|BIGINT|SMALLINT/i.test(value) ? "integer" : /DECIMAL|NUMERIC|FLOAT|DOUBLE|MONEY/i.test(value) ? "number" : /BOOL/i.test(value) ? "boolean" : "string";
function generoPurpose(operation, serviceName) {
  const xml = /XML$/i.test(operation);
  if (/HrmService/i.test(serviceName)) {
    const subject = /Subcompany/i.test(operation) ? "公司/子公司" : /Department/i.test(operation) ? "部门组织" : /JobTitle/i.test(operation) ? "职务岗位" : /User|HrmResource/i.test(operation) ? "员工与用户" : "人力资源";
    if (/^checkUser/i.test(operation)) return "校验员工账号、用户身份及登录信息是否有效，供外部系统进行访问前验证。";
    if (/^changeUserPassword/i.test(operation)) return "修改指定员工的系统登录密码；属于敏感写操作，必须审批并复核参数。";
    if (/^Syn/i.test(operation)) return `同步${subject}基础信息到 T100 人力资源系统，用于创建或更新组织人事主数据。`;
    if (/^get/i.test(operation)) return `查询 T100 中的${subject}信息${xml ? "，并以 XML 结构返回给外部系统" : "，供外部系统读取和后续业务处理"}。`;
    return `执行 T100 ${subject}相关业务操作，具体写入内容和业务结果需管理员复核。`;
  }
  if (/Workflow/i.test(serviceName)) {
    if (/^getLeaveDays/i.test(operation)) return "根据员工、日期和请假类型等参数计算并查询可用请假天数。";
    if (/^writeWorkflowReadFlag/i.test(operation)) return "将指定工作流申请标记为已读；属于写操作，执行前必须审批。";
    if (/^deleteRequest/i.test(operation)) return "删除指定工作流申请；属于高风险写操作，必须审批并确认申请标识。";
    if (/^submitWorkflow/i.test(operation)) return "提交新的工作流申请及相关审批信息，启动 T100 工作流审批过程。";
    if (/^doCreateWorkflow/i.test(operation)) return "创建工作流申请并生成流程实例，具体申请类型和参数需管理员复核。";
    if (/^forwardWorkflow/i.test(operation)) return "转发指定工作流申请给后续处理人员，属于审批写操作。";
    const subject = /Log/i.test(operation) ? "工作流处理日志" : /Type/i.test(operation) ? "可发起的工作流类型" : /NewFlag/i.test(operation) ? "工作流新消息标记" : "工作流申请";
    const scope = /ToDo/i.test(operation) ? "当前用户待办的" : /Processed|Hendled/i.test(operation) ? "当前用户已处理的" : /CC/i.test(operation) ? "抄送给当前用户的" : /My/i.test(operation) ? "当前用户本人的" : "";
    const suffix = /Count/i.test(operation) ? "数量" : /List/i.test(operation) ? "列表" : /Info/i.test(operation) ? "详情" : "信息";
    if (/^get/i.test(operation)) return `查询${scope}${subject}${suffix}，供员工或外部系统跟踪审批进度与处理状态。`;
    return `执行${subject}相关业务操作，具体业务含义和写入结果需管理员复核。`;
  }
  return `执行 ${operation} 对应的 T100 业务功能；由静态代码语义生成，详细用途需管理员复核。`;
}
const escapePattern = value => value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
function generoInterfaces(files, source) {
  const interfaces = [];
  const seenContent = new Set(), seenOperations = new Set();
  for (const file of files) {
    if (!/\.4gl$/i.test(file.path) || seenContent.has(file.sha256)) continue;
    seenContent.add(file.sha256);
    const text = readSafe(file);
    const serviceName = text.match(/#\s*Service:\s*([A-Za-z_][\w.]*)/i)?.[1] || path.basename(file.path, ".4gl");
    const operations = [...text.matchAll(/#\s*Operation:\s*([A-Za-z_][\w]*)/gi)];
    for (const item of operations) {
      const operation = item[1];
      const key = `${serviceName}.${operation}`;
      if (seenOperations.has(key)) continue;
      seenOperations.add(key);
      const declaration = new RegExp(`FUNCTION\\s+${escapePattern(operation)}\\s*\\(([^)]*)\\)`, "i").exec(text);
      const body = declaration ? text.slice(declaration.index + declaration[0].length, declaration.index + declaration[0].length + 5000) : "";
      const properties = {}, required = [];
      for (const define of body.matchAll(/DEFINE\s+(p_in\d+)\s+([A-Za-z_][\w]*)/gi)) {
        properties[define[1]] = { type: generoType(define[2]), description: `T100 ${define[2]} 输入参数，业务含义需管理员复核` };
        required.push(define[1]);
      }
      const action = /^(?:get|query|list|find|check|read)/i.test(operation) ? "read" : "write";
      interfaces.push({
        id: key,
        module: serviceName,
        capability: serviceName.replace(/Service(?:Xml)?$/i, "") || "T100 业务",
        name: operation,
        description: generoPurpose(operation, serviceName) + " 服务路径、SOAPAction、XML 映射和部门字段必须经管理员复核。",
        method: "POST",
        path: "/" + serviceName,
        action,
        scope: scopeName(source, operation, "post", serviceName),
        requestSchema: { type: "object", properties, required, additionalProperties: false },
        responseMapping: { departmentField: "department", transport: "genero-soap", operation, namespace: "http://tempuri.org/", itemTag: "item", soapAction: "", endpointVerified: false },
        evidence: { file: file.path, sha256: file.sha256, confidence: declaration ? "confirmed" : "inferred" },
      });
      if (interfaces.length >= 100) return interfaces;
    }
  }
  return interfaces;
}

function codeEvidence(files) {
  const evidence = [];
  const routePattern = /@(?:Get|Post|Put|Delete|Request)Mapping|(?:app|router)\.(?:get|post|put|delete|patch)\s*\(|@(app|router)\.(?:get|post|put|delete|patch)\s*\(/i;
  for (const file of files) {
    const relevant = /route|controller|api|dto|model|request|response|docker|readme|\.(?:4gl|per|4fd|inc)$/i.test(file.path);
    if (!relevant) continue;
    const lines = readSafe(file).split(/\r?\n/);
    const indexes = [];
    lines.forEach((line, index) => { if (routePattern.test(line) || (/\.(?:4gl|inc)$/i.test(file.path) && /^\s*(?:PRIVATE\s+)?FUNCTION\s+\w+/i.test(line)) || /docker|openapi|swagger/i.test(file.path)) indexes.push(index); });
    if (indexes.length || /docker|openapi|swagger/i.test(file.path)) {
      const first = indexes[0] || 0;
      evidence.push({ file: file.path, line: first + 1, sha256: file.sha256, content: lines.slice(first, first + 24).join("\n").slice(0, 5000) });
    }
    if (evidence.length >= 12) break;
  }
  return evidence;
}


function remoteDocumentRequest(url, source, suffix = "") {
  return new Promise((resolve, reject) => {
    let base;
    try {
      base = new URL(url);
    } catch {
      return reject(Error("T100_URL_INVALID"));
    }
    if (base.username || base.password || base.search || base.hash) return reject(Error("T100_ENDPOINT_INVALID"));
    if (base.protocol !== "http:" && base.protocol !== "https:") return reject(Error("T100_URL_INVALID"));
    if (base.protocol === "http:" && !["127.0.0.1", "localhost", "::1"].includes(base.hostname) && process.env.MB_MODE === "production") {
      return reject(Error("T100_HTTPS_REQUIRED"));
    }
    let target;
    try {
      target = suffix ? new URL(suffix, base.href.endsWith("/") ? base.href : base.href + "/") : base;
    } catch {
      return reject(Error("T100_URL_INVALID"));
    }
    if (source.privateKey && CONTROL_CHARS.test(String(source.privateKey))) return reject(Error("T100_CONNECTION_PARAMETER_INVALID:token"));
    const client = target.protocol === "https:" ? https : http;
    let settled = false;
    let request;
    const finish = (error, value) => {
      if (settled) return;
      settled = true;
      if (error) {
        request?.destroy();
        reject(error);
      } else {
        resolve(value);
      }
    };
    try {
      request = client.request(target, {
        method: "GET",
        headers: { Accept: "application/json,text/xml,application/xml,text/plain", ...(source.privateKey ? { Authorization: `Bearer ${source.privateKey}` } : {}) },
        ...(target.protocol === "https:" && source.knownHosts ? { ca: source.knownHosts } : {}),
        timeout: 20000,
      }, response => {
        let body = "", bytes = 0;
        response.on("error", error => finish(Error("T100_CONNECTION_FAILED:" + (error?.code || "STREAM"))));
        response.on("aborted", () => finish(Error("T100_CONNECTION_FAILED:ABORTED")));
        response.on("close", () => { if (!response.complete) finish(Error("T100_CONNECTION_FAILED:ABORTED")); });
        response.on("data", chunk => {
          if (settled) return;
          bytes += chunk.length;
          if (bytes > 4 * 1024 * 1024) return finish(Error("T100_METADATA_LIMIT"));
          body += chunk;
        });
        response.on("end", () => {
          if (settled) return;
          if (response.statusCode < 200 || response.statusCode >= 300) return finish(Error(`T100_HTTP_${response.statusCode}`));
          finish(null, body);
        });
      });
    } catch (error) {
      return finish(Error("T100_CONNECTION_FAILED:" + (error?.code || "REQUEST")));
    }
    request.on("timeout", () => finish(Error("T100_CONNECTION_TIMEOUT")));
    request.on("error", error => finish(Error("T100_CONNECTION_FAILED:" + (error?.code || "NETWORK"))));
    request.end();
  });
}

function t100Operation(row, source) {
  const id = String(row.id || row.operationId || row.name).slice(0, 120);
  const action = row.action || "read";
  return {
    id,
    module: row.module || "T100 业务",
    capability: row.capability || row.module || "T100 业务",
    name: row.name || id,
    description: row.description || "T100 元数据操作",
    method: row.method || "POST",
    path: row.path || `/operations/${id}`,
    action,
    scope: row.scope || `t100.${safeName(id).toLowerCase()}.${action}`,
    requestSchema: row.requestSchema || { type: "object", properties: {}, required: [], additionalProperties: false },
    responseMapping: row.responseMapping || { departmentField: row.departmentField || "department" },
    evidence: row.evidence || { type: "t100_metadata", confidence: "inferred" },
  };
}

function t100Result(source, project, files = 1) {
  const operations = (project.operations || project.openApiInterfaces || []).map(row => t100Operation(row, source));
  const document = JSON.stringify({ projectScan: true, t100: true, service: project.service || { name: source.name, baseUrl: source.baseUrl, authType: source.authType || "none", description: source.description || "T100 传统 ERP 服务" }, openApiInterfaces: operations, codeEvidence: project.evidence || [], notes: ["T100 仅使用元数据或适配器，不直接执行数据库写入。"] });
  return {
    commitSha: "",
    snapshotHash: createHash("sha256").update(document).digest("hex"),
    filesScanned: files,
    bytesScanned: document.length,
    interfacesFound: operations.length,
    dockerServices: [],
    evidence: project.evidence || [],
    document,
    scanId: randomUUID(),
  };
}

async function sqlPlusMetadata(source) {
  if (process.env.MB_T100_SQLPLUS_ENABLED !== "1") throw Error("T100_SQLPLUS_DISABLED");
  const schema = String(source.rootPath || "").toUpperCase();
  if (!/^[A-Z][A-Z0-9_]*$/.test(schema)) throw Error("T100_SCHEMA_INVALID");
  const username = sqlPlusField(source.username, "username");
  const password = sqlPlusField(source.privateKey, "password", true);
  const host = sqlPlusField(source.host, "host");
  const repository = sqlPlusField(source.repository, "repository");
  const port = Number(source.port || 1521);
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw Error("T100_CONNECTION_PARAMETER_INVALID:port");
  const script = `connect ${username}/${password}@${host}:${port}/${repository}\nset pagesize 0 linesize 32767 feedback off heading off\nselect object_type||'|'||object_name from all_objects where owner='${schema}' and object_type in ('TABLE','VIEW','PROCEDURE','FUNCTION','PACKAGE');\nselect table_name||'|'||column_name||'|'||data_type from all_tab_columns where owner='${schema}';\nexit\n`;
  const output = await run("sqlplus", ["-S", "/nolog"], { input: script, timeout: 60000, redact: [source.privateKey] });
  if (/ORA-\d+|SP2-\d+/.test(output)) throw Error("T100_METADATA_QUERY_FAILED");
  const objects = [], columns = [];
  for (const line of output.split(/\r?\n/)) {
    const parts = line.trim().split("|");
    if (parts.length === 2) objects.push({ type: parts[0], name: parts[1] });
    if (parts.length === 3) columns.push({ table: parts[0], name: parts[1], type: parts[2] });
  }
  const operations = objects.filter(row => row.type === "VIEW").map(row => ({
    id: `query_${row.name.toLowerCase()}`,
    module: "T100 查询",
    capability: "T100 查询",
    name: `${row.name} 查询`,
    description: "由 T100 只读视图元数据生成，发布前需确认组织字段",
    action: "read",
    requestSchema: { type: "object", properties: { limit: { type: "integer" }, offset: { type: "integer" } }, required: [], additionalProperties: false },
    responseMapping: { departmentField: columns.find(column => column.table === row.name && /DEPARTMENT|DEPT|SITE|COMPANY|ORG/i.test(column.name))?.name || "department" },
    evidence: { type: "view", object: row.name, confidence: "inferred" },
  }));
  return { operations, evidence: [{ path: `${schema}.metadata`, type: "sqlplus", objects: objects.length, columns: columns.length }] };
}

function wsdlOperations(xml, source) {
  const names = [...xml.matchAll(/<(?:[\w-]+:)?operation\s+name=["']([^"']+)["']/gi)].map(match => match[1]);
  const elements = [...xml.matchAll(/<(?:[\w-]+:)?element\s+name=["']([^"']+)["'][^>]*type=["']([^"']+)["']/gi)].map(match => ({ name: match[1], type: match[2] }));
  return [...new Set(names)].slice(0, 100).map(name => ({
    id: name,
    module: "T100 WebService",
    capability: "T100 WebService",
    name,
    description: "由 WSDL 操作定义解析，需管理员确认请求与组织字段",
    action: /query|get|list|find|read|查询|获取/i.test(name) ? "read" : "write",
    path: `/soap/${name}`,
    requestSchema: { type: "object", properties: Object.fromEntries(elements.slice(0, 30).map(element => [element.name, { type: "string" }])), required: [], additionalProperties: false },
    responseMapping: { departmentField: elements.find(element => /department|dept|site|company|org/i.test(element.name))?.name || "department" },
    evidence: { type: "wsdl", confidence: "inferred" },
  }));
}

async function scanT100Source(source) {
  if (source.sourceType === "t100_adapter") {
    await remoteDocumentRequest(source.repository, source, "health");
    const body = await remoteDocumentRequest(source.repository, source, "metadata");
    let metadata;
    try { metadata = JSON.parse(body); } catch { throw Error("T100_METADATA_INVALID"); }
    return t100Result(source, metadata, metadata.evidence?.length || 1);
  }
  if (source.sourceType === "t100_webservice") {
    const xml = await remoteDocumentRequest(source.repository, source);
    return t100Result(source, { operations: wsdlOperations(xml, source), evidence: [{ path: source.repository, type: "wsdl" }] });
  }
  if (source.sourceType === "t100_metadata") {
    if (process.env.MB_REMOTE_ALLOW_LOCAL === "1" && source.rootPath.endsWith(".json")) {
      const metadata = JSON.parse(fs.readFileSync(path.resolve(process.cwd(), source.rootPath), "utf8"));
      return t100Result(source, metadata);
    }
    return t100Result(source, await sqlPlusMetadata(source));
  }
  throw Error("REMOTE_SOURCE_TYPE_INVALID");
}

export async function scanSource(source) {
  if (["t100_adapter", "t100_metadata", "t100_webservice"].includes(source.sourceType)) return scanT100Source(source);
  if (!["local", "git_ssh", "sftp"].includes(source.sourceType)) throw Error("REMOTE_SOURCE_TYPE_INVALID");
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "moonbridge-scan-"));
  try {
    const { root, commitSha } = await acquire(source, directory);
    const collected = walk(root);
    const files = filterRules(collected.files, source);
    const bytes = files.reduce((sum, file) => sum + file.size, 0);
    if (!files.length) throw Error("REMOTE_PROJECT_EMPTY");
    const dockerServices = composeServices(files);
    const interfaces = [...openApiInterfaces(files, source), ...generoInterfaces(files, source)].slice(0, 100);
    const evidence = codeEvidence(files);
    const project = {
      projectScan: true,
      service: { name: source.name, baseUrl: source.baseUrl, authType: source.authType || "none", description: source.description || "远程项目扫描服务" },
      dockerServices,
      openApiInterfaces: interfaces,
      codeEvidence: evidence,
      notes: ["仅分析只读项目快照，未执行项目代码。部门字段和写操作必须由管理员复核。", "Genero SOAP 接口由 4GL 静态提取时，服务路径、SOAPAction 与 XML 映射必须在发布前复核。"],
    };
    const document = JSON.stringify(project);
    if (document.length > 60000) {
      project.codeEvidence = project.codeEvidence.slice(0, 5);
      project.notes.push("代码证据已按上下文限制截断");
    }
    return {
      commitSha,
      snapshotHash: createHash("sha256").update(files.map(file => `${file.path}:${file.sha256}`).join("\n")).digest("hex"),
      filesScanned: files.length,
      bytesScanned: bytes,
      interfacesFound: interfaces.length,
      dockerServices,
      evidence: files.slice(0, 80).map(file => ({ path: file.path, sha256: file.sha256, size: file.size })),
      document: JSON.stringify(project),
      scanId: randomUUID(),
    };
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
}

async function readJson(req) {
  let body = "";
  let tooLarge = false;
  for await (const chunk of req) {
    if (tooLarge) continue;
    if (body.length + chunk.length > 2 * 1024 * 1024) { tooLarge = true; body = ""; continue; }
    body += chunk;
  }
  if (tooLarge) { const error = Error("REMOTE_WORKER_BODY_LIMIT"); error.statusCode = 413; throw error; }
  try { return JSON.parse(body || "{}"); } catch { throw Error("REMOTE_WORKER_BODY_INVALID"); }
}
const validRemoteWorkerPortText = value => {
  if (!value || value.length > 5) return false;
  const first = value.charCodeAt(0);
  if (first < 49 || first > 57) return false;
  for (let index = 1; index < value.length; index++) {
    const code = value.charCodeAt(index);
    if (code < 48 || code > 57) return false;
  }
  return true;
};
const validRemoteWorkerToken = value => {
  if (typeof value !== "string" || value.length < 32 || value.length > 512) return false;
  for (let index = 0; index < value.length; index++) {
    const code = value.charCodeAt(index);
    if (code < 33 || code > 126) return false;
  }
  return true;
};
export function remoteWorkerStartConfig(env = process.env) {
  const rawPort = env.MB_REMOTE_WORKER_PORT;
  const portText = rawPort === undefined || rawPort === "" ? "3211" : String(rawPort);
  if (!validRemoteWorkerPortText(portText)) throw Error("MB_REMOTE_WORKER_PORT must be an integer between 1 and 65535");
  const port = Number(portText);
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw Error("MB_REMOTE_WORKER_PORT must be an integer between 1 and 65535");
  const token = typeof env.MB_REMOTE_WORKER_TOKEN === "string" ? env.MB_REMOTE_WORKER_TOKEN : "";
  if (!validRemoteWorkerToken(token)) {
    throw Error("MB_REMOTE_WORKER_TOKEN must contain 32-512 printable ASCII characters without whitespace");
  }
  return { port, token };
}
export function createRemoteWorker(token) {
  const config = remoteWorkerStartConfig({ MB_REMOTE_WORKER_TOKEN: token });
  const expectedToken = config.token;
  return http.createServer(async (req, res) => {
    const send = (status, value) => { res.writeHead(status, { "Content-Type": "application/json", "Cache-Control": "no-store" }); res.end(JSON.stringify(value)); };
    let source = null;
    try {
      if (req.url === "/health" && req.method === "GET") return send(200, { status: "ok", service: "MoonBridge Remote Worker" });
      if (req.headers.authorization !== `Bearer ${expectedToken}`) return send(401, { error: "REMOTE_WORKER_UNAUTHORIZED" });
      if (req.method !== "POST") return send(405, { error: "REMOTE_WORKER_METHOD_NOT_ALLOWED" });
      source = await readJson(req);
      if (!source || typeof source !== "object" || Array.isArray(source)) throw Error("REMOTE_WORKER_BODY_INVALID");
      if (req.url === "/host-key") {
        return send(200, await discoverSshHostKey(source));
      }
      if (req.url === "/test") {
        const result = await scanSource(source);
        return send(200, { healthy: true, services: result.dockerServices, filesScanned: result.filesScanned, interfacesFound: result.interfacesFound });
      }
      if (req.url === "/snapshot") return send(200, await scanSource(source));
      return send(404, { error: "REMOTE_WORKER_NOT_FOUND" });
    } catch (error) {
      const status = Number.isInteger(error?.statusCode) ? error.statusCode : 422;
      const detail = error instanceof Error ? error.message : String(error || "REMOTE_WORKER_FAILED");
      try {
        if (res.headersSent) res.end();
        else send(status, { error: redact(detail, [source?.privateKey]) });
      } catch {
        res.destroy();
      }
    }
  });
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const config = remoteWorkerStartConfig(process.env);
    const server = createRemoteWorker(config.token);
    server.listen(config.port, "127.0.0.1", () => console.log(`MoonBridge Remote Worker | http://127.0.0.1:${config.port}`));
    for (const signal of ["SIGINT", "SIGTERM"]) process.once(signal, () => server.close(() => process.exit(0)));
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
