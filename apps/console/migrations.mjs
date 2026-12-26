import fs from "node:fs";
import path from "node:path";
import { createHash } from "node:crypto";

const migrationPattern = /^(\d{3})_[a-z0-9_]+\.sql$/;

export function migrationFiles(directory = "migrations") {
  const files = fs
    .readdirSync(directory, { withFileTypes: true })
    .filter((entry) => entry.isFile() && migrationPattern.test(entry.name))
    .map((entry) => {
      const version = Number(entry.name.slice(0, 3));
      const contents = fs.readFileSync(path.join(directory, entry.name));
      return {
        version,
        name: entry.name,
        sql: contents.toString("utf8"),
        sha256: createHash("sha256").update(contents).digest("hex"),
      };
    })
    .sort((left, right) => left.version - right.version);
  if (!files.length || files[0].version !== 1)
    throw Error("MIGRATION_BASE_MISSING");
  for (let index = 1; index < files.length; index++) {
    if (files[index].version !== files[index - 1].version + 1)
      throw Error("MIGRATION_SEQUENCE_INVALID");
  }
  return files;
}

async function verifySurface(db) {
  const required = [
    "bridge.settings",
    "bridge.bindings",
    "bridge.resources",
    "bridge.steps",
    "bridge.conversations",
    "bridge.model_providers",
    "bridge.org_roles",
    "bridge.org_assignments",
    "bridge.rag_documents",
    "bridge.rag_chunks",
    "bridge.service_catalog",
    "bridge.interface_catalog",
    "bridge.orchestration_runs",
    "bridge.orchestration_steps",
    "bridge.rag_uploads",
    "bridge.rag_upload_chunks",
    "bridge.worker_heartbeats",
    "bridge.audit_archive_runs",
    "bridge.legacy_migration_batches",
    "bridge.legacy_migration_map",
    "bridge.legacy_migration_records",
    "bridge.setup_state",
    "bridge.integration_imports",
    "bridge.orchestration_apps",
    "bridge.remote_source_configs",
    "bridge.remote_scan_jobs",
    "bridge.remote_service_results",
    "bridge.delegation_tokens",
    "bridge.dynamic_tools",
    "bridge.dynamic_tool_events",
    "bridge.report_templates",
    "bridge.report_runs",
  ];
  const result = await db.query(
    "select $1::text[] as required, array(select item from unnest($1::text[]) item where to_regclass(item) is null) as missing",
    [required],
  );
  if (result.rows[0].missing.length)
    throw Error("MIGRATION_SURFACE_INCOMPLETE:" + result.rows[0].missing.join(","));
}

export async function backfillLegacyKnowledge(db) {
  await db.query(`insert into bridge.rag_documents(department,scope,title,file_name,split_method,embedding_model,source_ref)
    select k.department,k.scope,k.title,'legacy-knowledge.txt','semantic','legacy-lexical-v1',k.id
    from bridge.knowledge_documents k on conflict do nothing`);
  await db.query(`insert into bridge.rag_chunks(document_id,seq,content,embedding)
    select d.id,0,k.content,'[]'::jsonb from bridge.knowledge_documents k
    join bridge.rag_documents d on d.department=k.department and d.source_ref=k.id
    on conflict(document_id,seq) do nothing`);
}

export async function applyMigrations(
  db,
  { directory = "migrations", runtimeRole = "mb_runtime", legacyLocal = false } = {},
) {
  if (!/^[a-z_][a-z0-9_]*$/.test(runtimeRole))
    throw Error("MIGRATION_ROLE_INVALID");
  const files = migrationFiles(directory);
  await db.query("select pg_advisory_lock(hashtext('moonbridge_schema_migrations'))");
  let failure;
  try {
    await db.query(`create table if not exists public.moonbridge_migrations (
      version integer primary key,
      name text not null unique,
      sha256 text not null,
      elapsed_ms integer not null,
      applied_at timestamptz not null default now()
    )`);
    const bridgeExists = await db.query("select to_regclass('bridge.settings') is not null as present");
    const applied = await db.query(
      "select version,name,sha256 from public.moonbridge_migrations order by version",
    );
    if (bridgeExists.rows[0].present && !applied.rowCount && !legacyLocal)
      throw Error("MIGRATION_BASELINE_REQUIRED");
    const byVersion = new Map(applied.rows.map((row) => [row.version, row]));
    for (const row of applied.rows) {
      if (!files.some((file) => file.version === row.version))
        throw Error("MIGRATION_DATABASE_UNKNOWN:" + row.version);
    }
    const completed = [];
    for (const file of files) {
      const previous = byVersion.get(file.version);
      if (previous) {
        if (previous.name !== file.name || previous.sha256 !== file.sha256)
          throw Error("MIGRATION_CHECKSUM_CHANGED:" + file.name);
        continue;
      }
      const started = performance.now();
      await db.query(file.sql.replaceAll("mb_runtime", runtimeRole));
      const elapsed = Math.max(0, Math.round(performance.now() - started));
      await db.query(
        "insert into public.moonbridge_migrations(version,name,sha256,elapsed_ms) values($1,$2,$3,$4)",
        [file.version, file.name, file.sha256, elapsed],
      );
      completed.push({ version: file.version, name: file.name, sha256: file.sha256, elapsedMs: elapsed });
    }
    await verifySurface(db);
    await backfillLegacyKnowledge(db);
    return { applied: completed, total: files.length, legacyLocal };
  } catch (error) {
    failure = error;
    throw error;
  } finally {
    // A failed migration may leave its explicit transaction aborted. Roll back
    // before unlocking, and never replace the original SQL error with a
    // secondary "current transaction is aborted" error from the unlock query.
    if (failure) await db.query("rollback").catch(() => {});
    await db.query("select pg_advisory_unlock(hashtext('moonbridge_schema_migrations'))").catch(() => {});
  }
}
