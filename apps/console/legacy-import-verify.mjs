import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { DatabaseSync } from "node:sqlite";
import pg from "pg";
import { applyMigrations } from "./migrations.mjs";

assert.equal(process.env.PGHOST, "127.0.0.1");
const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "mb-legacy-import-"));
const sourcePath = path.join(temporary, "legacy.sqlite");
const source = new DatabaseSync(sourcePath);
const tenant = "fixture";
const schema = {
  roles: "id,tenant_id,parent_role_id,name,level,status",
  role_permissions: "id,tenant_id,role_id,permission_code,effect",
  users: "id,tenant_id,username,department_id",
  user_role_assignments: "id,tenant_id,user_id,role_id,expires_at",
  user_org_assignments: "id,tenant_id,user_id,department_id,revoked_at",
  services: "id,tenant_id,name,base_url",
  interfaces: "id,tenant_id,code,name,resource_type,action,method,path,request_schema_json,response_mapping_json",
  model_providers: "id,tenant_id,name,provider_type,base_url,default_model,allowed_models_json,available_models_json,api_key_encrypted",
  operations: "id,tenant_id,state,request_json",
  audits: "id,tenant_id,details_json",
  agent_runs: "id,tenant_id,status",
  integration_runs: "id,tenant_id,status",
  ai_sessions: "id,tenant_id,title",
  ai_messages: "id,tenant_id,content",
  records: "id,tenant_id,content",
  base_data: "id,tenant_id,name",
  sessions: "id,tenant_id,token_hash",
  integration_credentials: "id,tenant_id,token_encrypted",
  idempotency: "id,tenant_id,key",
  outbox_events: "id,tenant_id,payload_json",
  knowledge_documents: "id,tenant_id,knowledge_base_id,file_name,active_chunk_set_id",
  knowledge_bases: "id,tenant_id,department_id",
  knowledge_chunks: "id,tenant_id,document_id,ordinal,content",
};
for (const [table, columns] of Object.entries(schema)) source.exec(`create table ${table}(${columns})`);
const insert = (table, values) => {
  const columns = Object.keys(values);
  source.prepare(`insert into ${table}(${columns.join(",")}) values(${columns.map(() => "?").join(",")})`).run(...Object.values(values));
};
insert("roles", { id: "employee", tenant_id: tenant, parent_role_id: null, name: "员工", level: 10, status: "active" });
insert("roles", { id: "manager", tenant_id: tenant, parent_role_id: "employee", name: "负责人", level: 20, status: "active" });
insert("role_permissions", { id: "rp1", tenant_id: tenant, role_id: "employee", permission_code: "sales.customer_month", effect: "ALLOW" });
insert("users", { id: "u1", tenant_id: tenant, username: "legacy-user", department_id: "sales-east" });
insert("user_role_assignments", { id: "ua1", tenant_id: tenant, user_id: "u1", role_id: "manager", expires_at: null });
insert("user_org_assignments", { id: "ua2", tenant_id: tenant, user_id: "u1", department_id: "finance-only", revoked_at: null });
insert("services", { id: "erp", tenant_id: tenant, name: "旧 ERP", base_url: "https://erp.example.invalid" });
insert("interfaces", { id: "i1", tenant_id: tenant, code: "sales.customer_month", name: "订单", resource_type: "销售", action: "read", method: "POST", path: "/orders", request_schema_json: "{}", response_mapping_json: "{}" });
insert("model_providers", { id: "m1", tenant_id: tenant, name: "旧模型", provider_type: "openai-compatible", base_url: "https://model.example.invalid", default_model: "old", allowed_models_json: "[]", available_models_json: "[]", api_key_encrypted: "must-not-copy" });
insert("operations", { id: "op1", tenant_id: tenant, state: "UNKNOWN", request_json: '{"token":"must-not-copy","target":"C1"}' });
insert("knowledge_bases", { id: "kb1", tenant_id: tenant, department_id: "sales-east" });
insert("knowledge_documents", { id: "doc1", tenant_id: tenant, knowledge_base_id: "kb1", file_name: "guide.md", active_chunk_set_id: "chunks" });
insert("knowledge_chunks", { id: "kc1", tenant_id: tenant, document_id: "doc1", ordinal: 0, content: "客户订单与毛利规则" });
source.close();
const database = "mb_import_" + randomUUID().replaceAll("-", "");
const runtime = database + "_runtime";
const admin = new pg.Client({ database: "postgres" });
await admin.connect();
try {
  await admin.query("create database " + database);
  const target = new pg.Client({ database });
  await target.connect();
  await applyMigrations(target, { runtimeRole: runtime });
  await target.end();
  const env = { ...process.env, PGDATABASE: database, MB_EXPECT_DATABASE: database };
  for (let iteration = 0; iteration < 2; iteration++) {
    const imported = spawnSync(process.execPath, ["apps/console/legacy-import.mjs", "--mode=apply", "--tenant=fixture", "--source=" + sourcePath], { env, encoding: "utf8" });
    assert.equal(imported.status, 0, imported.stderr);
    const report = JSON.parse(imported.stdout);
    assert.equal(report.tenant, tenant);
  }
  const check = new pg.Client({ database });
  await check.connect();
  try {
    assert.equal((await check.query("select count(*)::int as count from bridge.org_roles")).rows[0].count, 2);
    assert.equal((await check.query("select count(*)::int as count from bridge.bindings where subject='legacy-user' and not active")).rows[0].count, 2);
    assert.equal((await check.query("select count(*)::int as count from bridge.service_catalog where id='legacy-erp' and status='disabled'")).rows[0].count, 1);
    assert.equal((await check.query("select count(*)::int as count from bridge.model_providers where id='legacy-m1' and api_key_encrypted is null")).rows[0].count, 1);
    const archived = await check.query("select payload from bridge.legacy_migration_records where entity='operation' and source_id='op1'");
    assert.equal(JSON.stringify(archived.rows[0].payload).includes("must-not-copy"), false);
    assert.equal((await check.query("select count(*)::int as count from bridge.legacy_migration_map where entity='operation'")).rows[0].count, 1);
    assert.equal((await check.query("select count(*)::int as count from bridge.rag_documents where source_ref='doc1' and status='revoked'")).rows[0].count, 1);
    assert.equal((await check.query("select count(*)::int as count from bridge.rag_chunks where content='客户订单与毛利规则'")).rows[0].count, 1);
  await check.query("update bridge.org_roles set name='目标端被修改' where id='legacy-fixture-employee'");
  let drift = spawnSync(process.execPath, ["apps/console/legacy-import.mjs", "--mode=apply", "--tenant=fixture", "--source=" + sourcePath], { env, encoding: "utf8" });
  assert.equal(drift.status, 0, drift.stderr);
  assert.equal((await check.query("select reason from bridge.legacy_migration_map where entity='role' and source_id='employee'")).rows[0].reason, "TARGET_CONFLICT");
  const changed = new DatabaseSync(sourcePath);
  changed.prepare("update roles set name='源端已变化' where id='employee'").run();
  changed.close();
  drift = spawnSync(process.execPath, ["apps/console/legacy-import.mjs", "--mode=apply", "--tenant=fixture", "--source=" + sourcePath], { env, encoding: "utf8" });
  assert.equal(drift.status, 0, drift.stderr);
  assert.equal((await check.query("select reason from bridge.legacy_migration_map where entity='role' and source_id='employee'")).rows[0].reason, "SOURCE_CHANGED_REVIEW_REQUIRED");
  } finally {
    await check.end();
  }
  console.log(JSON.stringify({ import: "passed", repeat: "idempotent", secrets: "excluded", drift: "quarantined" }));
} finally {
  await admin.query("drop database if exists " + database);
  await admin.query("drop role if exists " + runtime).catch(() => {});
  await admin.end();
  const resolved = path.resolve(temporary);
  assert.ok(resolved.startsWith(path.resolve(os.tmpdir()) + path.sep));
  fs.rmSync(resolved, { recursive: true, force: true });
}
