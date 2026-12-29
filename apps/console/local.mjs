// Local development supervisor. Both HTTP and background jobs run in MoonBit Native.
import fs from "node:fs";
import path from "node:path";
import { spawn, spawnSync } from "node:child_process";
import { randomUUID, createHmac } from "node:crypto";
import { setTimeout as wait } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import net from "node:net";
import { applyMigrations, backfillLegacyKnowledge } from "./migrations.mjs";
import { ensureMoonHome } from "../../scripts/ensure-moonbit.mjs";
import { assertBuildMatchesSource, writeBuildManifest } from "./build-manifest.mjs";

process.chdir(fileURLToPath(new URL("../../", import.meta.url)));
const { env } = process;
const win = process.platform === "win32";
const isolated = env.MB_LOCAL_ISOLATED === "1";
const skipBuild = isolated && env.MB_LOCAL_SKIP_BUILD === "1";
const root = isolated && env.MB_LOCAL_ROOT ? path.resolve(env.MB_LOCAL_ROOT) : path.join(win ? env.LOCALAPPDATA : env.HOME, "MoonBridge-dev");
const buildCache = isolated && env.MB_LOCAL_BUILD_CACHE ? path.resolve(env.MB_LOCAL_BUILD_CACHE) : "";
const buildRoot = isolated ? path.join(buildCache || root, "build") : path.resolve("_build");
const buildOptions = isolated ? ["--target-dir", buildRoot] : [];
const dist = isolated ? path.join(buildCache || root, "console-dist") : path.resolve("apps/console/dist");
const buildPaths = { targetDir: buildRoot, distDir: dist };
const host = "127.0.0.1";
const port = Number(isolated && env.MB_LOCAL_PORT ? env.MB_LOCAL_PORT : 3210);
const pgPort = Number(isolated && env.MB_LOCAL_PG_PORT ? env.MB_LOCAL_PG_PORT : 55439);
const remotePort = Number(isolated && env.MB_LOCAL_REMOTE_PORT ? env.MB_LOCAL_REMOTE_PORT : 3211);
const t100Port = Number(isolated && env.MB_LOCAL_T100_PORT ? env.MB_LOCAL_T100_PORT : 3212);
if ([port, pgPort, remotePort, t100Port].some(value => !Number.isInteger(value) || value < 1 || value > 65535)) throw Error("Invalid local port configuration");
if (env.PORT && Number(env.PORT) !== port)
  throw Error(isolated ? "PORT must match the isolated test port" : "Native local demo uses fixed port 3210");
const origin = "http://" + host + ":" + port;
const remoteOrigin = "http://" + host + ":" + remotePort;
const t100Origin = "http://" + host + ":" + t100Port;
env.SMOKE_T100_ORIGIN = t100Origin;
const modelEnv = Object.fromEntries(
  ["MB_MODEL_ENABLED", "MB_MODEL_URL", "MB_MODEL_NAME", "MB_MODEL_TOKEN"].map(
    (key) => [key, env[key] || ""],
  ),
);
const modelEnabled = modelEnv.MB_MODEL_ENABLED === "true";
if (modelEnabled) {
  const url = new URL(modelEnv.MB_MODEL_URL);
  const loopback = ["127.0.0.1", "localhost", "::1"].includes(url.hostname);
  if (
    !modelEnv.MB_MODEL_NAME.trim() ||
    (url.protocol !== "https:" && !(url.protocol === "http:" && loopback))
  )
    throw Error(
      "Native model requires a name and an HTTPS chat/completions URL (HTTP is loopback-only)",
    );
}
const exe = win ? ".exe" : "";
const nativeExecutable = (name) => {
  const base = path.join(buildRoot, "native/release/build/apps", name, name);
  return [base + ".exe", base].find(candidate => fs.existsSync(candidate)) || base + ".exe";
};
const detectedPgBin = (() => {
  const probe = spawnSync("pg_config", ["--bindir"], { encoding: "utf8", windowsHide: true });
  return probe.status === 0 ? (probe.stdout || "").trim() : "";
})();
const pgBinCandidates = [env.MB_LOCAL_PG_BIN, detectedPgBin, path.join(root, "pg", "bin"), path.join(root, "pgsql", "bin")].filter(Boolean);
const pgBin = pgBinCandidates.find(dir => fs.existsSync(path.join(dir, "pg_ctl" + exe))) || pgBinCandidates[0] || path.join(root, "pg", "bin");
const libpqPath = win
  ? path.join(pgBin, "libpq.dll")
  : [path.join(pgBin, "libpq.so.5"), "/usr/lib/x86_64-linux-gnu/libpq.so.5", "/usr/lib/libpq.so.5"].find(candidate => fs.existsSync(candidate)) || "libpq.so.5";
const data = path.join(root, "db");
const database = "moonbridge_local",
  runtime = "mb_local_runtime",
  login = "mb_local_login";
const children = [];
const run = (cmd, args, failureLog = "") => {
  const { status, error } = spawnSync(cmd, args, {
    stdio: "inherit",
    windowsHide: true,
  });
  if (error) throw error;
  if (status !== 0) {
    if (failureLog && fs.existsSync(failureLog)) {
      const lines = fs.readFileSync(failureLog, "utf8").split(/\r?\n/);
      console.error("Recent PostgreSQL startup log (" + failureLog + "):\n" + lines.slice(-80).join("\n"));
    }
    throw Error(cmd + " exited " + status);
  }
};
const npm = (...args) =>
  win
    ? run("cmd.exe", ["/d", "/c", "npm", "--prefix", "apps/console", ...args])
    : run("npm", ["--prefix", "apps/console", ...args]);
function secret(name) {
  const file = path.join(root, name);
  if (!fs.existsSync(file))
    fs.writeFileSync(file, randomUUID() + "\n", { flag: "wx", mode: 0o600 });
  const value = fs.readFileSync(file, "utf8").trim();
  if (value.length < 20) throw Error("Invalid local credential file " + name);
  return value;
}
async function provision() {
  const { default: pg } = await import("pg");
  const { default: YAML } = await import("yaml");
  if (
    fs.existsSync(path.join(data, "PG_VERSION")) &&
    !fs.existsSync(path.join(root, "dbpass"))
  )
    throw Error("Missing dbpass for local cluster");
  const password = secret("dbpass");
  const pgctl = path.join(pgBin, "pg_ctl" + exe);
  if (!fs.existsSync(pgctl))
    throw Error("Set MB_LOCAL_PG_BIN to the PostgreSQL 17 bin directory");
  if (!fs.existsSync(path.join(data, "PG_VERSION"))) {
    run(path.join(pgBin, "initdb" + exe), [
      "-D",
      data,
      "-U",
      "mbtest",
      "--pwfile=" + path.join(root, "dbpass"),
      "--auth=scram-sha-256",
      "--encoding=UTF8",
      "--locale=C",
    ]);
  }
  if (
    spawnSync(pgctl, ["-D", data, "status"], { windowsHide: true }).status !== 0
  )
    run(pgctl, [
      "-D",
      data,
      "-l",
      path.join(root, "db.log"),
      "-o",
      // Debian/Ubuntu defaults point Unix sockets at /var/run/postgresql,
      // which is not writable by an unprivileged CI runner. Keep the socket
      // inside the isolated, writable root; clients still use loopback TCP.
      "-h 127.0.0.1 -p " + pgPort + (win ? "" : " -k " + root),
      "-w",
      "start",
    ], path.join(root, "db.log"));
  const connect = async (database) => {
    const c = new pg.Client({
      host,
      port: pgPort,
      database,
      user: "mbtest",
      password,
      ssl: false,
      connectionTimeoutMillis: 4000,
    });
    await c.connect();
    return c;
  };
  const admin = await connect("postgres");
  try {
    if (
      !(
        await admin.query("select 1 from pg_database where datname=$1", [
          database,
        ])
      ).rowCount
    )
      await admin.query("create database " + database);
  } finally {
    await admin.end();
  }
  const db = await connect(database);
  const key = secret("local-key");
  const derive = (name) => createHmac("sha256", key).update(name).digest("hex");
  const dbPassword = derive("runtime");
  const tokens = {};
  try {
    await applyMigrations(db, { runtimeRole: runtime, legacyLocal: true });
    await db.query("begin");
    if (
      !(await db.query("select 1 from pg_roles where rolname=$1", [login]))
        .rowCount
    )
      await db.query("create role " + login + " login in role " + runtime);
    await db.query("alter role " + login + " password '" + dbPassword + "'");
    const sales = [
      "sales.customer_month",
      "crm.customer_note_update",
      "procurement.supplier_month",
    ];
    const model = ["model"];
    const roles = {
      admin: [
        ...sales,
        ...model,
        "approve",
        "operate",
        "resolve",
        "catalog",
        "publish",
        "audit",
      ],
      sales: [...sales, ...model],
      finance: [...sales, ...model, "approve", "publish", "audit"],
    };
    for (const [name, scopes] of Object.entries(roles)) {
      const token = derive("user:" + name);
      const delegated = [...scopes, "org.manage"];
      tokens["MB_LOCAL_" + name.toUpperCase()] = token;
      await db.query(
        "insert into bridge.bindings as b(subject,department,client,token_hash,person_scopes,client_scopes,agent_scopes,valid_until) values($1,'sales-east','console',sha256(convert_to($2,'UTF8')),$3,$4,$4,'infinity') " +
          "on conflict(subject,department,client,agent) do update set token_hash=excluded.token_hash,person_scopes=excluded.person_scopes,client_scopes=excluded.client_scopes,agent_scopes=excluded.agent_scopes " +
          "where b.token_hash is distinct from excluded.token_hash or b.person_scopes is distinct from excluded.person_scopes or b.client_scopes is distinct from excluded.client_scopes or b.agent_scopes is distinct from excluded.agent_scopes",
        [name, token, scopes, delegated],
      );
      await db.query(
        "insert into bridge.personnel(subject,display_name,department,created_by) values($1,$2,'sales-east','local-seed') on conflict(subject) do nothing",
        [name, name === "admin" ? "系统管理员" : name === "sales" ? "业务员" : "审批员"],
      );
      if (name === "admin") {
        const financeIdentity = ["sales.customer_month", "model", "approve", "audit"];
        await db.query(
          "insert into bridge.bindings as b(subject,department,client,token_hash,person_scopes,client_scopes,agent_scopes,valid_until) values($1,'finance-only','console',sha256(convert_to($2,'UTF8')),$3,$4,$4,'infinity') " +
            "on conflict(subject,department,client,agent) do update set token_hash=excluded.token_hash,person_scopes=excluded.person_scopes,client_scopes=excluded.client_scopes,agent_scopes=excluded.agent_scopes " +
            "where b.token_hash is distinct from excluded.token_hash or b.person_scopes is distinct from excluded.person_scopes or b.client_scopes is distinct from excluded.client_scopes or b.agent_scopes is distinct from excluded.agent_scopes",
          [name, token, financeIdentity, delegated],
        );
      }
    }
    // Rehydrate application grants after restoring the built-in demo scopes.
    // Publishing grants client/agent scopes department-wide and person scopes to
    // the original publisher; replay the same rule instead of widening everyone.
    const publishedApplications = await db.query(
      "select a.permission_scopes,a.department,i.binding from bridge.orchestration_apps a join bridge.integration_imports i on i.id=a.source_import where a.status='active'",
    );
    for (const application of publishedApplications.rows) {
      await db.query("select bridge.expand_application_scopes($1,$2,$3)", [JSON.stringify(application.permission_scopes), application.department, application.binding]);
    }
    await db.query(
      "create schema if not exists sandbox; " +
        "create table if not exists sandbox.samples(source text primary key,payload jsonb not null); " +
        "create table if not exists sandbox.customer(id int primary key,version int not null,note text not null); " +
        "create table if not exists sandbox.receipts(id text primary key,receipt jsonb not null); " +
        "insert into sandbox.customer values (1,7,'每月末对账') on conflict do nothing; " +
        "grant usage on schema sandbox to mb_local_runtime; grant select on all tables in schema sandbox to mb_local_runtime; " +
        "grant update on sandbox.customer to mb_local_runtime; grant insert on sandbox.receipts to mb_local_runtime;",
    );
    const knowledge = [
      { id: "demo-customer-guide", scope: "sales.customer_month", title: "客户经营查询口径", content: "中兴公司演示客户编号 C-102。订单按 placedAt 统计，出货单按 shippedAt 统计，毛利按已过账日期 postedAt 统计；月份使用 Asia/Shanghai 时区。" },
      { id: "demo-note-policy", scope: "crm.customer_note_update", title: "客户备注变更规则", content: "客户备注修改属于 R2 高风险写操作。AI 只能生成预检，必须由有权限的独立审批人复核后才能提交，结果未知时只查证不重复写入。" },
      { id: "demo-supplier-guide", scope: "procurement.supplier_month", title: "供应商采购查询口径", content: "演示供应商编号 V-102，采购数量按采购订单统计，只允许查询当前员工与 Agent 交集权限内的数据。" },
      { id: "demo-finance-private", scope: "sales.customer_month", department: "finance-only", title: "财务隔离文档", content: "该文档用于验证部门隔离，不属于 sales-east 员工可见知识。" },
    ];
    for (const doc of knowledge) await db.query("insert into bridge.knowledge_documents(id,department,scope,title,content) values($1,$2,$3,$4,$5) on conflict(id) do update set department=excluded.department,scope=excluded.scope,title=excluded.title,content=excluded.content", [doc.id, doc.department || "sales-east", doc.scope, doc.title, doc.content]);
    await db.query("update bridge.conversations c set deleted=true,updated=now() where c.title='员工 AI 助手' and not c.deleted and not exists(select 1 from bridge.assistant_messages m where m.conversation=c.id)");

    const orgRoles = [
      { id: "role-employee", parentId: null, name: "企业业务员", level: 10, scopes: [...sales, ...model], denied: [] },
      { id: "role-manager", parentId: "role-employee", name: "部门负责人", level: 50, scopes: ["org.manage"], denied: [] },
      { id: "role-admin", parentId: "role-manager", name: "系统管理员", level: 100, scopes: ["approve", "operate", "resolve", "catalog", "publish", "audit", "model"], denied: [] },
    ];
    for (const role of orgRoles) await db.query("insert into bridge.org_roles(id,parent_id,name,level,scopes,denied) values($1,$2,$3,$4,$5,$6) on conflict(id) do nothing", [role.id, role.parentId, role.name, role.level, role.scopes, role.denied]);
    const agents = [
      { id: "agent-coordinator", name: "任务编排器", role: "coordinator", scopes: sales },
      { id: "agent-executor", name: "业务接口执行 Agent", role: "executor", scopes: sales },
      { id: "agent-summarizer", name: "结果汇总 Agent", role: "summarizer", scopes: sales },
    ];
    for (const agent of agents) await db.query("insert into bridge.agent_registry(id,name,role,scopes) values($1,$2,$3,$4) on conflict(id) do nothing", [agent.id, agent.name, agent.role, agent.scopes]);
    const reportCapability = {
      enabled: true,
      entities: [
        { code: "order", label: "订单", interfaceId: "demo.sales.orders", defaultInput: { customerId: "C-102", month: "2026-11" }, ownerField: "ownerId", departmentField: "department", fields: ["orderId", "customerId", "ownerId", "placedAt", "state", "amount"] },
        { code: "shipment", label: "出货单", interfaceId: "demo.sales.shipments", defaultInput: { customerId: "C-102", month: "2026-11" }, ownerField: "ownerId", departmentField: "department", fields: ["shipmentId", "customerId", "ownerId", "shippedAt", "state"] },
        { code: "posting", label: "财务入账", interfaceId: "demo.finance.postings", defaultInput: { customerId: "C-102", month: "2026-11" }, ownerField: "ownerId", departmentField: "department", fields: ["entryId", "customerId", "ownerId", "postedAt", "state", "currency", "netRevenue", "cost"] },
        { code: "purchase", label: "采购单", interfaceId: "demo.procurement.purchases", defaultInput: { supplierId: "V-102", month: "2026-11" }, ownerField: "ownerId", departmentField: "department", fields: ["purchaseId", "supplierId", "ownerId", "orderedAt", "state"] },
      ],
      metrics: [
        { code: "order_count", label: "订单量", description: "有效订单数量", unit: "笔", timeField: "placedAt", formulaVersion: "v1", aggregation: "COUNT", sourceAgentCapability: "order", entityCode: "order", permissionScope: "sales.customer_month", exportable: true, field: "orderId", rowFilter: { field: "state", operator: "IN", value: ["CONFIRMED", "SHIPPED"] } },
        { code: "order_amount", label: "订单金额", description: "有效订单金额", unit: "元", currency: "CNY", timeField: "placedAt", formulaVersion: "v1", aggregation: "SUM", sourceAgentCapability: "order", entityCode: "order", permissionScope: "sales.customer_month", exportable: true, field: "amount", rowFilter: { field: "state", operator: "IN", value: ["CONFIRMED", "SHIPPED"] } },
        { code: "shipment_count", label: "出货单量", description: "有效出货单数量", unit: "笔", timeField: "shippedAt", formulaVersion: "v1", aggregation: "COUNT", sourceAgentCapability: "shipment", entityCode: "shipment", permissionScope: "sales.customer_month", exportable: true, field: "shipmentId", rowFilter: { field: "state", operator: "IN", value: ["SHIPPED"] } },
        { code: "posted_gross_profit", label: "已入账毛利", description: "按已过账日期统计的毛利", unit: "元", currency: "CNY", timeField: "postedAt", formulaVersion: "v1", aggregation: "SUM", sourceAgentCapability: "posting", entityCode: "posting", permissionScope: "sales.customer_month", exportable: true, expression: { op: "SUBTRACT", left: "netRevenue", right: "cost" }, rowFilter: { field: "state", operator: "IN", value: ["POSTED"] } },
        { code: "purchase_count", label: "采购单量", description: "有效采购单数量", unit: "笔", timeField: "orderedAt", formulaVersion: "v1", aggregation: "COUNT", sourceAgentCapability: "purchase", entityCode: "purchase", permissionScope: "procurement.supplier_month", exportable: true, field: "purchaseId", rowFilter: { field: "state", operator: "IN", value: ["CONFIRMED"] } },
      ],
      dimensions: [
        { code: "order_month", label: "月份", dataType: "string", sourceField: "placedAt", sourceFields: { order: "placedAt", shipment: "shippedAt", posting: "postedAt", purchase: "orderedAt" }, transform: "MONTH", permissionScope: "sales.customer_month", defaultSort: "asc", groupable: true, drilldownAllowed: true, allowedValuesSource: "" },
        { code: "customer", label: "客户", dataType: "string", sourceField: "customerId", permissionScope: "sales.customer_month", defaultSort: "asc", groupable: true, drilldownAllowed: true, allowedValuesSource: "" },
        { code: "owner", label: "业务员", dataType: "string", sourceField: "ownerId", permissionScope: "sales.customer_month", defaultSort: "asc", groupable: true, drilldownAllowed: true, allowedValuesSource: "" },
        { code: "status", label: "状态", dataType: "string", sourceField: "state", permissionScope: "sales.customer_month", defaultSort: "asc", groupable: true, drilldownAllowed: true, allowedValuesSource: "" },
        { code: "supplier", label: "供应商", dataType: "string", sourceField: "supplierId", sourceFields: { purchase: "supplierId" }, permissionScope: "procurement.supplier_month", defaultSort: "asc", groupable: true, drilldownAllowed: true, allowedValuesSource: "" },
      ],
      filters: [
        { field: "orderedAt", label: "业务时间", dataType: "date", operators: ["BETWEEN", "GTE", "LTE", "EQ"], permissionScope: "sales.customer_month", sourceFields: { order: "placedAt", shipment: "shippedAt", posting: "postedAt", purchase: "orderedAt" } },
        { field: "customerId", label: "客户", dataType: "string", operators: ["EQ", "IN"], permissionScope: "sales.customer_month", sourceField: "customerId" },
        { field: "supplierId", label: "供应商", dataType: "string", operators: ["EQ", "IN"], permissionScope: "procurement.supplier_month", sourceField: "supplierId" },
        { field: "state", label: "状态", dataType: "string", operators: ["EQ", "IN"], permissionScope: "sales.customer_month", sourceField: "state" },
      ],
      defaultDataScope: "CURRENT_USER",
      allowedDataScopes: ["CURRENT_USER", "CURRENT_DEPARTMENT", "AUTHORIZED_SUBORDINATES"],
      exportAllowed: true,
      scheduleAllowed: true,
      sourceExecution: { kind: "AGENT_INTERFACE", ownerField: "ownerId", departmentField: "department", defaultInput: { customerId: "C-102", month: "2026-11" } },
      ownerField: "ownerId",
      departmentField: "department",
      fields: ["orderId", "customerId", "ownerId", "placedAt", "state", "amount", "shipmentId", "shippedAt", "entryId", "postedAt", "netRevenue", "cost", "currency", "purchaseId", "supplierId", "orderedAt"],
      defaultInput: {},
    };
    await db.query("update bridge.agent_registry set report_capability=$1::jsonb,version=version+1,updated=now() where id='agent-executor' and report_capability is distinct from $1::jsonb", [JSON.stringify(reportCapability)]);
    const demoTemplateId = "00000000-0000-4000-8000-000000000101";
    const demoTemplateSpec = {
      schemaVersion: "moonbridge.report/v1",
      name: "部门月度经营分析",
      description: "按月与客户查看订单量、订单金额和已入账毛利。",
      agentBindings: [{ agentId: "agent-executor", capability: "agent.report", version: 1 }],
      dataScope: { type: "CURRENT_USER" },
      filters: [{ field: "orderedAt", operator: "BETWEEN", value: ["{{currentYearStart}}", "{{currentYearEnd}}"] }],
      metrics: [
        { code: "order_count", aggregation: "COUNT" },
        { code: "order_amount", aggregation: "SUM" },
        { code: "posted_gross_profit", aggregation: "SUM" },
      ],
      dimensions: ["order_month", "customer"],
      visualizations: [
        { type: "KPI", metrics: ["order_count", "order_amount", "posted_gross_profit"] },
        { type: "LINE", x: "order_month", y: ["order_count", "order_amount"] },
        { type: "BAR", x: "customer", y: ["order_count"], limit: 10 },
        { type: "TABLE", columns: ["order_month", "customer", "orderId", "placedAt", "state", "amount", "order_count"] },
      ],
    };
    const templateRow = await db.query("insert into bridge.report_templates(id,name,description,owner_type,owner_id,department,spec,status,version,created_by,reviewed_by) values($1,$2,$3,'SYSTEM','system','',$4::jsonb,'ACTIVE',1,'system','system') on conflict(id) do update set name=excluded.name,description=excluded.description,spec=excluded.spec,status='ACTIVE',updated_at=now() returning version", [demoTemplateId, demoTemplateSpec.name, demoTemplateSpec.description, JSON.stringify(demoTemplateSpec)]);
    await db.query("insert into bridge.report_template_versions(template_id,version,name,description,spec,status,change_note,created_by) values($1,$2,$3,$4,$5::jsonb,'ACTIVE','系统演示模板','system') on conflict(template_id,version) do update set spec=excluded.spec,name=excluded.name,description=excluded.description", [demoTemplateId, templateRow.rows[0].version, demoTemplateSpec.name, demoTemplateSpec.description, JSON.stringify(demoTemplateSpec)]);
    await db.query("insert into bridge.report_template_grants(template_id,subject_type,subject_id,department,actions,granted_by) select $1,'DEPARTMENT','sales-east','sales-east',array['VIEW','USE','COPY'],'system' on conflict(template_id,subject_type,subject_id,department) do update set actions=excluded.actions", [demoTemplateId]);
    await db.query("insert into bridge.service_catalog(id,name,base_url) values('demo-erp','本地 ERP 沙箱',$1) on conflict(id) do nothing", [origin]);
    const objectSchema = (subject) => ({ type: "object", properties: { [subject]: { type: "string" }, month: { type: "string" } }, required: [subject, "month"], additionalProperties: false });
    const interfaces = [
      { id: "demo.customer.resolve", module: "客户", name: "客户信息定位", description: "根据客户编号定位客户信息", path: "/resolve", schema: { type: "object", properties: { customerId: { type: "string" } }, required: ["customerId"], additionalProperties: false } },
      { id: "demo.sales.orders", module: "销售", name: "客户订单查询", description: "查询客户订单和出货订单数据", path: "/orders", schema: objectSchema("customerId") },
      { id: "demo.sales.shipments", module: "销售", name: "客户出货查询", description: "查询客户出货单和发货数据", path: "/shipments", schema: objectSchema("customerId") },
      { id: "demo.finance.postings", module: "财务", name: "客户毛利查询", description: "查询客户利润、毛利和财务入账数据", path: "/postings", schema: objectSchema("customerId") },
      { id: "demo.procurement.purchases", module: "采购", name: "供应商采购查询", description: "查询供应商采购订单", path: "/purchases", scope: "procurement.supplier_month", schema: objectSchema("supplierId") },
    ];
    for (const item of interfaces) await db.query("insert into bridge.interface_catalog(id,service_id,module,name,description,method,path,scope,request_schema) values($1,'demo-erp',$2,$3,$4,'POST',$5,$6,$7) on conflict(id) do nothing", [item.id, item.module, item.name, item.description, item.path, item.scope || "sales.customer_month", JSON.stringify(item.schema)]);
    await db.query("update bridge.interface_catalog set response_mapping=jsonb_build_object('departmentField','department') where service_id='demo-erp' and response_mapping='{}'::jsonb");
    await db.query("insert into bridge.definitions(code,version,spec,status,author,reviewer) select id,1,jsonb_build_object('type','registered','name',name,'risk','R1','subject','interfaceId','metrics','[]'::jsonb,'period',false),'PUBLISHED','system','system' from bridge.interface_catalog where service_id='demo-erp' on conflict(code,version) do nothing");
    const demoDocumentId = "00000000-0000-4000-8000-000000000001";
    const demoContent = "客户订单按 placedAt 统计，出货单按 shippedAt 统计，毛利和利润按已过账日期 postedAt 统计。查询必须使用员工所属部门和权限范围内的数据。";
    const demoVector = ["订单", "出货", "利润", "客户", "供应商", "权限", "模型", "备注", "采购", "财务", "合同", "库存", "员工", "部门", "任务", "知识"].map(keyword => demoContent.includes(keyword) ? 1000 : 0);
    await db.query("insert into bridge.rag_documents(id,department,scope,title,file_name,split_method,embedding_model) values($1,'sales-east','sales.customer_month','客户经营统计口径','customer-guide.md','semantic','local-keywords-v1') on conflict(id) do nothing", [demoDocumentId]);
    await db.query("insert into bridge.rag_chunks(document_id,seq,content,embedding) values($1,0,$2,$3) on conflict(document_id,seq) do nothing", [demoDocumentId, demoContent, JSON.stringify(demoVector)]);
    await backfillLegacyKnowledge(db);
    await db.query("insert into bridge.setup_state(id,completed,completed_by) values(true,true,'local-demo') on conflict(id) do update set completed=true,completed_by='local-demo'");

    const { rows } = YAML.parse(
      fs.readFileSync("docs/erp-pilot.yaml", "utf8"),
    );
    rows.purchases = [
      {
        supplierId: "V-102",
        ownerId: "sales",
        department: "sales-east",
        purchaseId: "P1",
        state: "CONFIRMED",
        orderedAt: rows.orders[0].placedAt,
      },
    ];
    for (const [source, items] of Object.entries(rows))
      await db.query(
        "insert into sandbox.samples values($1,$2) on conflict(source) do update set payload=excluded.payload",
        [source, JSON.stringify(items)],
      );
    await db.query("commit");
  } finally {
    await db.end();
  }
  return { tokens, dbPassword };
}
function stop() {
  for (const child of children)
    if (child.exitCode === null && !child.killed) {
      if (win && child.pid) spawnSync("taskkill", ["/pid", String(child.pid), "/T", "/F"], { windowsHide: true, stdio: "ignore" });
      else child.kill("SIGTERM");
    }
}
async function health() {
  try {
    return await (
      await fetch(origin + "/health", { signal: AbortSignal.timeout(1200) })
    ).json();
  } catch {
    return null;
  }
}
async function remoteHealth() {
  try {
    return await (await fetch(remoteOrigin + "/health", { signal: AbortSignal.timeout(1200) })).json();
  } catch {
    return null;
  }
}
async function main() {
  if (env.MB_MODE === "production")
    throw Error("Local demo disabled in production. Use deploy/README.md");
  const existing = await health();
  if (!isolated && existing?.localDemo && existing?.service === "MoonBridge" && existing?.version === "1.0.0") {
    if ((await remoteHealth())?.service !== "MoonBridge Remote Worker") {
      const child = spawn(process.execPath, ["apps/remote-worker/index.mjs"], {
        windowsHide: true,
        stdio: "inherit",
        env: { ...env, MB_REMOTE_WORKER_TOKEN: secret("remote-worker-token"), MB_REMOTE_WORKER_PORT: String(remotePort), MB_REMOTE_ALLOW_LOCAL: "1" },
      });
      children.push(child);
      for (let i = 0; i < 40 && (await remoteHealth())?.service !== "MoonBridge Remote Worker"; i++) await wait(100);
      if ((await remoteHealth())?.service !== "MoonBridge Remote Worker") throw Error("Remote worker readiness timeout");
    }
    if (process.argv.includes("--smoke")) {
      const { smoke, modelSmoke } = await import("./local-smoke.mjs");
      const { enterpriseSmoke } = await import("./enterprise-smoke.mjs");
      if (env.ADVANCED_ONLY !== "1") {
        await smoke(origin);
        await modelSmoke(origin);
        await enterpriseSmoke(origin);
      }
      const { advancedSmoke } = await import("./advanced-smoke.mjs");
      await advancedSmoke(origin);
    }
    console.log("MoonBridge already running at " + origin);
    return;
  }
  if (existing?.localDemo) throw Error("Port " + port + " serves an incompatible MoonBridge version; stop that identified instance first");
  await new Promise((resolve, reject) => {
    const probe = net.createServer();
    probe.once("error", () =>
      reject(
        Error(
          "Port " + port + " is occupied by another service. Identify and stop that service before starting MoonBridge.",
        ),
      ),
    );
    probe.listen(port, host, () => probe.close(resolve));
  });
  for (const k of Object.keys(env)) if (/^(PG|MB_)/i.test(k)) delete env[k];
  fs.mkdirSync(root, { recursive: true, mode: 0o700 });
  if (!skipBuild) {
    const moonHome = await ensureMoonHome({ root });
    env.MOON_HOME = moonHome;
    env.PATH = path.join(moonHome, "bin") + path.delimiter + env.PATH;
  } else {
    assertBuildMatchesSource(process.cwd(), buildPaths);
  }
  const moon = env.MOON || "moon";
  if (process.argv.includes("--test") && !skipBuild) {
    run(moon, ["check", "--target", "native", "--deny-warn", ...buildOptions]);
    run(moon, ["test", "--target", "native", ...buildOptions, "kernel", "backend"]);
    run(moon, ["test", "--target", "wasm", ...buildOptions, "kernel"]);
  }
  if (!skipBuild) run(moon, [
    "build",
    "--target",
    "native",
    "--release",
    ...buildOptions,
    "apps/api",
    "apps/worker",
  ]);
  const lockState = "apps/console/node_modules/.moonbridge-package-lock.sha256";
  const lockDigest = (await import("node:crypto")).createHash("sha256")
    .update(fs.readFileSync("apps/console/package-lock.json"))
    .digest("hex");
  const dependenciesReady = [
    "apps/console/node_modules/.bin/vite",
    "apps/console/node_modules/pdfjs-dist/package.json",
    "apps/console/node_modules/fflate/package.json",
  ].every((file) => fs.existsSync(file)) &&
    fs.existsSync(lockState) && fs.readFileSync(lockState, "utf8") === lockDigest;
  if (!dependenciesReady) {
    npm("ci", "--include=dev", "--no-audit", "--no-fund");
    fs.writeFileSync(lockState, lockDigest);
  }
  if (!skipBuild) npm("run", "build", "--", "--outDir", dist, "--emptyOutDir");
  const buildInfo = skipBuild ? assertBuildMatchesSource(process.cwd(), buildPaths) : writeBuildManifest(process.cwd(), buildPaths);
  const index = fs.readFileSync(path.join(dist, "index.html"), "utf8");
  const js = index.match(/src="(\/assets\/[\w-]+\.js)"/)?.[1],
    css = index.match(/href="(\/assets\/[\w-]+\.css)"/)?.[1];
  if (!js || !css) throw Error("Missing console build assets");
  const { tokens, dbPassword } = await provision();
  // Each isolated smoke phase is an independent acceptance suite. Do not let the
  // preceding suite consume the next suite's per-minute request budget.
  const resetIsolatedSmokeLimits = async () => {
    if (!isolated) return;
    const { default: pg } = await import("pg");
    const client = new pg.Client({ host, port: pgPort, database, user: "mbtest", password: secret("dbpass"), ssl: false });
    await client.connect();
    try { await client.query("delete from bridge.limits"); }
    finally { await client.end(); }
  };
  const shared = {
    ...env,
    PGHOST: host,
    PGPORT: String(pgPort),
    PGDATABASE: database,
    PGUSER: login,
    PGPASSWORD: dbPassword,
    MB_LIBPQ: libpqPath,
    MB_MODE: "test",
    MB_BUILD_VERSION: "1.0.0",
    MB_BUILD_COMMIT: buildInfo?.sourceCommit || "",
    MB_BUILD_TIME: buildInfo?.builtAt || "",
    MB_BUILD_DIRTY: buildInfo?.sourceDirty ? "1" : "0",
    MB_LOCAL_DEMO: "1",
    MB_LOCAL_DIST: dist,
    MB_LISTEN: host + ":" + port,
    MB_ORIGIN: origin,
    MB_ERP_ID: "local",
    MB_WRITE_CONTRACT: "verified",
    MB_MODEL_ENABLED: modelEnabled ? "true" : "false",
    MB_MODEL_URL: modelEnabled ? modelEnv.MB_MODEL_URL : "",
    MB_MODEL_NAME: modelEnabled ? modelEnv.MB_MODEL_NAME : "",
    MB_MODEL_TOKEN: modelEnabled ? modelEnv.MB_MODEL_TOKEN : "",
    MB_MODEL_CONFIG_KEY: secret("model-config-key"),
    MB_REMOTE_WORKER_TOKEN: secret("remote-worker-token"),
    MB_REMOTE_WORKER_URL: remoteOrigin,
    MB_REMOTE_WORKER_PORT: String(remotePort),
    MB_REMOTE_ALLOW_LOCAL: "1",
    T100_ALLOW_DEMO: "1",
    T100_ADAPTER_PORT: String(t100Port),
    T100_PUBLIC_URL: t100Origin,
    T100_ADAPTER_TOKEN: "demo-t100-adapter-token-1234567890",
    T100_REQUIRE_DELEGATION: "1",
    T100_SERVICE_SECRET: "demo-t100-adapter-token-1234567890",
    MOONBRIDGE_INTROSPECT_URL: origin + "/api/v1/delegation/introspect",
  };
  const launch = (name, extra = {}) => {
    const child = spawn(
      ["remote-worker", "t100-adapter"].includes(name) ? process.execPath : nativeExecutable(name),
      name === "remote-worker" ? ["apps/remote-worker/index.mjs"] : name === "t100-adapter" ? ["examples/t100-adapter/index.mjs"] : [],
      { windowsHide: true, stdio: "inherit", env: { ...shared, ...extra } },
    );
    children.push(child);
    child.on("error", (err) => {
      console.error(err.message);
      process.exitCode = 1;
      stop();
    });
    child.on("exit", (code) => {
      if (!child.killed) {
        console.error(name + " exited " + code);
        process.exitCode = 1;
        stop();
      }
    });
  };
  process.once("SIGINT", stop);
  process.once("SIGTERM", stop);
  launch("remote-worker");
  launch("t100-adapter");
  launch("api", {
    ...tokens,
    MB_LOCAL_PASSWORD: "Demo@12345",
    MB_LOCAL_JS: js,
    MB_LOCAL_CSS: css,
  });
  for (let i = 0; i < 60; i++) {
    if (children.some((c) => c.killed || c.exitCode !== null))
      throw Error("Native API exited");
    if ((await health())?.localDemo && (await fetch(origin + "/ready")).ok) {
      launch("worker");
      console.log(
        "MoonBridge | " +
          origin +
          " | local demo: admin / Demo@12345 | Ctrl+C to stop",
      );
      if (process.argv.includes("--smoke")) {
        const { smoke, modelSmoke } = await import("./local-smoke.mjs");
        const { enterpriseSmoke } = await import("./enterprise-smoke.mjs");
        if (env.ADVANCED_ONLY !== "1") {
          await smoke(origin);
          await resetIsolatedSmokeLimits();
          await modelSmoke(origin);
          await resetIsolatedSmokeLimits();
          await enterpriseSmoke(origin);
          await resetIsolatedSmokeLimits();
        }
        const { advancedSmoke } = await import("./advanced-smoke.mjs");
        await advancedSmoke(origin);
        stop();
      }
      return;
    }
    await wait(150);
  }
  throw Error("Native readiness timeout");
}
main().catch((error) => {
  stop();
  console.error(error.message);
  process.exitCode = 1;
});
