import fs from "node:fs";
import path from "node:path";
import { createHash } from "node:crypto";
import { DatabaseSync } from "node:sqlite";
import pg from "pg";

const args = Object.fromEntries(process.argv.slice(2).map(value => {
  const [key, ...rest] = value.replace(/^--/, "").split("=");
  return [key, rest.join("=") || true];
}));
const mode = args.mode === "apply" ? "apply" : "report";
const tenant = String(args.tenant || "");
const sourcePath = path.resolve(String(args.source || ""));
if (!tenant || !fs.existsSync(sourcePath)) throw Error("Provide --source=<SQLite snapshot> and --tenant=<tenant_id>");
if (!["report", "apply"].includes(mode)) throw Error("Invalid mode");
if (mode === "apply" && process.env.MB_EXPECT_DATABASE !== process.env.PGDATABASE)
  throw Error("Apply requires MB_EXPECT_DATABASE to match PGDATABASE");
for (const suffix of ["-wal", "-journal"]) {
  const sidecar = sourcePath + suffix;
  if (fs.existsSync(sidecar) && fs.statSync(sidecar).size > 0)
    throw Error("Use a quiesced SQLite backup without WAL or hot journal");
}
const digest = value => createHash("sha256").update(value).digest("hex");
const sourceSha = digest(fs.readFileSync(sourcePath));
const source = new DatabaseSync(sourcePath, { readOnly: true });
source.exec("pragma query_only=on; begin;");
const tables = source.prepare("select name from sqlite_master where type='table' and name not like 'sqlite_%' order by name").all();
const rows = table => source.prepare(`select * from "${table}" where tenant_id=?`).all(tenant);
const json = (value, fallback = {}) => {
  try { return value ? JSON.parse(value) : fallback; } catch { return fallback; }
};
const sanitize = value => {
  if (Array.isArray(value)) return value.map(sanitize);
  if (typeof value === "string" && /^[{[]/.test(value.trim())) {
    try { return JSON.stringify(sanitize(JSON.parse(value))); } catch { return value; }
  }
  if (value && typeof value === "object") return Object.fromEntries(Object.entries(value).map(([key, item]) =>
    /password|secret|token|credential|encrypted/i.test(key) ? [key, "[excluded]"] : [key, sanitize(item)]));
  return value;
};
const counts = Object.fromEntries(tables.map(({ name }) => {
  const hasTenant = source.prepare(`select count(*) as count from pragma_table_info(?) where name='tenant_id'`).get(name).count;
  const count = hasTenant
    ? source.prepare(`select count(*) as count from "${name}" where tenant_id=?`).get(tenant).count
    : source.prepare(`select count(*) as count from "${name}"`).get().count;
  return [name, count];
}));
const pending = source.prepare("select state,count(*) as count from operations where tenant_id=? group by state").all(tenant);
const report = { sourceSha256: sourceSha, tenant, mode, counts, pending, applied: [], quarantined: [] };
let db;
let batchId = "";
const track = (entity, sourceId, status, reason = "", targetId = null, contentSha256 = "") => {
  const entry = { entity, sourceId, status, reason, targetId };
  if (status === "QUARANTINED") report.quarantined.push(entry);
  else report.applied.push(entry);
  if (db && mode === "apply") return db.query(
    `insert into bridge.legacy_migration_map(tenant,entity,source_id,target_id,content_sha256,status,reason,batch)
     values($1,$2,$3,$4,$5,$6,$7,$8) on conflict(tenant,entity,source_id) do update set
     target_id=excluded.target_id,content_sha256=excluded.content_sha256,status=excluded.status,
     reason=excluded.reason,batch=excluded.batch,updated=now()`,
    [tenant, entity, sourceId, targetId, contentSha256 || digest(entity + sourceId), status, reason, batchId],
  );
};
async function archive(entity, sourceId, payload) {
  await track(entity, sourceId, "ARCHIVED", "read-only evidence", null, digest(JSON.stringify(sanitize(payload))));
  if (mode === "apply") await db.query(
    `insert into bridge.legacy_migration_records(tenant,entity,source_id,payload,batch)
     values($1,$2,$3,$4,$5) on conflict(tenant,entity,source_id) do nothing`,
    [tenant, entity, sourceId, JSON.stringify(sanitize(payload)), batchId],
  );
}
async function migrate(entity, sourceId, work, sourceRecord = {}) {
  const contentSha256 = digest(JSON.stringify(sanitize(sourceRecord)));
  if (mode === "apply") {
    const existing = await db.query("select status,content_sha256 from bridge.legacy_migration_map where tenant=$1 and entity=$2 and source_id=$3", [tenant, entity, sourceId]);
    if (existing.rowCount && existing.rows[0].content_sha256 !== contentSha256) {
      await track(entity, sourceId, "QUARANTINED", "SOURCE_CHANGED_REVIEW_REQUIRED", null, contentSha256);
      return;
    }
  }
  try {
    if (mode === "apply") await work();
    await track(entity, sourceId, "MIGRATED", "", null, contentSha256);
  } catch (error) {
    await track(entity, sourceId, "QUARANTINED", error.code || error.message || "MAPPING_FAILED", null, contentSha256);
  }
}
try {
  const integrity = source.prepare("pragma integrity_check").get();
  if (integrity.integrity_check !== "ok") throw Error("SQLite integrity check failed");
  if (mode === "apply") {
    db = new pg.Client();
    await db.connect();
    const identity = await db.query("select current_database() as database");
    if (identity.rows[0].database !== process.env.MB_EXPECT_DATABASE) throw Error("Target database changed");
    const batch = await db.query("insert into bridge.legacy_migration_batches(source_sha256,tenant,mode,status) values($1,$2,$3,'RUNNING') returning id", [sourceSha, tenant, mode]);
    batchId = batch.rows[0].id;
  }
  const roles = rows("roles");
  const permissions = rows("role_permissions");
  const roleId = id => `legacy-${tenant}-${id}`;
  const remaining = new Map(roles.map(role => [role.id, role]));
  for (let depth = 0; depth < 12 && remaining.size; depth++) {
    for (const role of [...remaining.values()]) {
      if (role.parent_role_id && remaining.has(role.parent_role_id)) continue;
      const grants = permissions.filter(item => item.role_id === role.id);
      await migrate("role", role.id, async () => {
        await db.query(`insert into bridge.org_roles(id,parent_id,name,level,scopes,denied,status)
          values($1,$2,$3,$4,$5,$6,$7) on conflict(id) do nothing`, [
          roleId(role.id), role.parent_role_id ? roleId(role.parent_role_id) : null,
          role.name, Math.max(1, Math.min(100, role.level || 10)),
          grants.filter(item => item.effect === "ALLOW").map(item => item.permission_code),
          grants.filter(item => item.effect === "DENY").map(item => item.permission_code),
          role.status === "active" ? "active" : "disabled",
        ]);
        const compatible = await db.query(`select name=$2 and coalesce(parent_id,'')=coalesce($3,'') and level=$4 and scopes=$5 and denied=$6 and status=$7 as ok from bridge.org_roles where id=$1`, [
          roleId(role.id), role.name, role.parent_role_id ? roleId(role.parent_role_id) : "",
          Math.max(1, Math.min(100, role.level || 10)),
          grants.filter(item => item.effect === "ALLOW").map(item => item.permission_code),
          grants.filter(item => item.effect === "DENY").map(item => item.permission_code),
          role.status === "active" ? "active" : "disabled",
        ]);
        if (!compatible.rows[0]?.ok) throw Error("TARGET_CONFLICT");
      }, { ...role, permissions: grants });
      remaining.delete(role.id);
    }
  }
  for (const role of remaining.values()) await track("role", role.id, "QUARANTINED", "ROLE_HIERARCHY_CYCLE");
  const users = rows("users");
  const assignments = rows("user_role_assignments");
  for (const user of users) {
    const candidates = assignments.filter(item => item.user_id === user.id && (!item.expires_at || item.expires_at > new Date().toISOString()));
    const role = candidates[0]?.role_id;
    if (!role) { await track("user", user.id, "QUARANTINED", "ROLE_REQUIRED"); continue; }
    await migrate("user", user.id, async () => {
      await db.query(`insert into bridge.bindings(subject,department,client,agent,base_scopes,base_scopes_initialized,person_scopes,client_scopes,agent_scopes,active,valid_until)
        values($1,$2,'console','','{}',true,'{}','{}','{}',false,now()+interval '1 year') on conflict(subject,department,client,agent) do nothing`,
        [user.username, user.department_id]);
      await db.query(`insert into bridge.org_assignments(subject,department,role_id,updated_by)
        values($1,$2,$3,'legacy-import') on conflict(subject,department) do nothing`,
        [user.username, user.department_id, roleId(role)]);
      const compatible = await db.query("select department=$2 and not active as ok from bridge.bindings where subject=$1 and client='console' and agent=''", [user.username, user.department_id]);
      if (!compatible.rows[0]?.ok) throw Error("TARGET_CONFLICT");
    }, { ...user, role });
    for (const extra of rows("user_org_assignments").filter(item => item.user_id === user.id && item.department_id !== user.department_id && !item.revoked_at))
      await migrate("membership", extra.id, async () => {
        await db.query(`insert into bridge.bindings(subject,department,client,agent,base_scopes,base_scopes_initialized,person_scopes,client_scopes,agent_scopes,active,valid_until)
          values($1,$2,'console','','{}',true,'{}','{}','{}',false,now()+interval '1 year') on conflict(subject,department,client,agent) do nothing`,
          [user.username, extra.department_id]);
        await db.query(`insert into bridge.org_assignments(subject,department,role_id,updated_by)
          values($1,$2,$3,'legacy-import') on conflict(subject,department) do nothing`,
          [user.username, extra.department_id, roleId(role)]);
      }, { ...extra, role });
  }
  const services = rows("services");
  for (const service of services) await migrate("service", service.id, async () => {
    await db.query(`insert into bridge.service_catalog(id,name,base_url,auth_type,status)
      values($1,$2,$3,'none','disabled') on conflict(id) do nothing`,
      [`legacy-${service.id}`, service.name, service.base_url || "https://invalid.example"]);
    const compatible = await db.query("select name=$2 and base_url=$3 and auth_type='none' and status='disabled' as ok from bridge.service_catalog where id=$1", [`legacy-${service.id}`, service.name, service.base_url || "https://invalid.example"]);
    if (!compatible.rows[0]?.ok) throw Error("TARGET_CONFLICT");
  }, service);
  const interfaces = rows("interfaces");
  for (const item of interfaces) {
    if (services.length !== 1) { await track("interface", item.id, "QUARANTINED", "SERVICE_MAPPING_REQUIRED"); continue; }
    await migrate("interface", item.id, async () => {
      const id = `legacy-${item.code}`;
      await db.query(`insert into bridge.interface_catalog(id,service_id,module,name,description,method,path,action,scope,request_schema,response_mapping,status)
        values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,'disabled') on conflict(id) do nothing`, [
        id, `legacy-${services[0].id}`, item.resource_type || "legacy", item.name, "Imported disabled for contract review",
        ["GET", "POST", "PUT", "DELETE"].includes(item.method) ? item.method : "POST", item.path,
        item.action === "read" ? "read" : "write", item.code,
        json(item.request_schema_json), json(item.response_mapping_json),
      ]);
      const compatible = await db.query("select service_id=$2 and scope=$3 and status='disabled' as ok from bridge.interface_catalog where id=$1", [id, `legacy-${services[0].id}`, item.code]);
      if (!compatible.rows[0]?.ok) throw Error("TARGET_CONFLICT");
    }, item);
  }
  for (const provider of rows("model_providers")) await migrate("model_provider", provider.id, async () => {
    await db.query(`insert into bridge.model_providers(id,name,provider_type,base_url,default_model,allowed_models,available_models,status,is_default,health_status,health_error)
      values($1,$2,$3,$4,$5,$6,$7,'disabled',false,'credential-required','Credentials must be reissued') on conflict(id) do nothing`, [
      `legacy-${provider.id}`, provider.name,
      ["openai-compatible", "ollama"].includes(provider.provider_type) ? provider.provider_type : "openai-compatible",
      provider.base_url, provider.default_model, json(provider.allowed_models_json, []), json(provider.available_models_json, []),
    ]);
    const compatible = await db.query("select base_url=$2 and default_model=$3 and status='disabled' and api_key_encrypted is null as ok from bridge.model_providers where id=$1", [`legacy-${provider.id}`, provider.base_url, provider.default_model]);
    if (!compatible.rows[0]?.ok) throw Error("TARGET_CONFLICT");
  }, provider);
  for (const operation of rows("operations")) await archive("operation", operation.id, operation);
  for (const table of ["audits", "agent_runs", "integration_runs", "ai_sessions", "ai_messages", "records", "base_data"])
    if (counts[table]) for (const record of rows(table)) await archive(table, record.id, record);
  for (const table of ["sessions", "integration_credentials", "idempotency", "outbox_events"])
    if (counts[table]) await track(table, "*", "EXCLUDED", "credentials or replayable transport state");
  const knowledgeBases = rows("knowledge_bases");
  const knowledgeChunks = rows("knowledge_chunks");
  for (const document of rows("knowledge_documents")) {
    await migrate("knowledge_document", document.id, async () => {
      const base = knowledgeBases.find(item => item.id === document.knowledge_base_id);
      if (!base) throw Error("KNOWLEDGE_SCOPE_REQUIRED");
      const chunks = knowledgeChunks.filter(item => item.document_id === document.id).sort((a, b) => a.ordinal - b.ordinal);
      if (!chunks.length) throw Error("SOURCE_CONTENT_REQUIRED");
      const existing = await db.query("select id from bridge.rag_documents where department=$1 and source_ref=$2", [base.department_id, document.id]);
      const documentId = existing.rows[0]?.id || (await db.query(`insert into bridge.rag_documents(department,scope,title,file_name,split_method,embedding_model,source_ref,status)
        values($1,'legacy.knowledge',$2,$3,'semantic','legacy-lexical-v1',$4,'revoked') returning id`, [base.department_id, document.file_name, document.file_name, document.id])).rows[0].id;
      for (const chunk of chunks) {
        await db.query(`insert into bridge.rag_chunks(document_id,seq,content,embedding)
          values($1,$2,$3,'[]'::jsonb) on conflict(document_id,seq) do nothing`,
          [documentId, chunk.ordinal, chunk.content]);
      }
    }, document);
  }
  if (mode === "apply") {
    report.status = report.quarantined.length ? "PARTIAL" : "SUCCEEDED";
    await db.query("update bridge.legacy_migration_batches set status=$2,report=$3,finished=now() where id=$1", [batchId, report.status, JSON.stringify(report)]);
  }
  console.log(JSON.stringify(report, null, 2));
} catch (error) {
  if (db && batchId) await db.query("update bridge.legacy_migration_batches set status='FAILED',finished=now() where id=$1", [batchId]).catch(() => {});
  throw error;
} finally {
  source.exec("rollback");
  source.close();
  if (db) await db.end();
}
