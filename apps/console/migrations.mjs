import fs from "node:fs";
import path from "node:path";
import { createHash } from "node:crypto";

const migrationPattern = /^(\d{3})_[a-z0-9_]+\.sql$/;
const bundleMagic = "-- moonbridge:bundle ";
const sectionBegin = "-- moonbridge:migration ";
const sectionEnd = "-- moonbridge:end ";
const hex64 = /^[0-9a-f]{64}$/;
const sha256 = (data) => createHash("sha256").update(data).digest("hex");

function parseKeyValues(line, prefix) {
  if (!line.startsWith(prefix)) throw Error("MIGRATION_BUNDLE_FORMAT_INVALID");
  const out = {};
  for (const token of line.slice(prefix.length).trim().split(" ")) {
    const index = token.indexOf("=");
    if (index <= 0) throw Error("MIGRATION_BUNDLE_FORMAT_INVALID");
    out[token.slice(0, index)] = token.slice(index + 1);
  }
  return out;
}

function parseBundle(text, bundleFile) {
  const lines = text.split("\n");
  const bundleMeta = parseKeyValues(lines[0].replace(/\r$/, ""), bundleMagic);
  const expectedCount = Number(bundleMeta.count);
  const expectedFirst = Number(bundleMeta.first);
  const expectedLast = Number(bundleMeta.last);
  if (!Number.isInteger(expectedCount) || expectedCount < 1 || bundleMeta.version !== "1")
    throw Error("MIGRATION_BUNDLE_FORMAT_INVALID");

  const entries = [];
  let index = 1;
  let closed = false;
  while (index < lines.length) {
    const rawLine = lines[index];
    const line = rawLine.replace(/\r$/, "");
    if (!line.trim()) { index += 1; continue; }
    if (line === "-- moonbridge:bundle-end") { closed = true; index += 1; break; }
    const meta = parseKeyValues(line, sectionBegin);
    const version = Number(meta.version);
    if (!Number.isInteger(version) || version < 1 || !migrationPattern.test(meta.name || "") ||
        Number(meta.name.slice(0, 3)) !== version || !hex64.test(meta.sha256 || "") ||
        !hex64.test(meta.lfsha256 || "")) {
      throw Error("MIGRATION_BUNDLE_FORMAT_INVALID");
    }
    index += 1;
    const bodyLines = [];
    let endFound = false;
    while (index < lines.length) {
      const current = lines[index].replace(/\r$/, "");
      if (current.startsWith(sectionEnd)) {
        const endMeta = parseKeyValues(current, sectionEnd);
        if (Number(endMeta.version) !== version) throw Error("MIGRATION_BUNDLE_FORMAT_INVALID");
        endFound = true;
        index += 1;
        break;
      }
      if (current.startsWith("-- moonbridge:")) throw Error("MIGRATION_BUNDLE_FORMAT_INVALID");
      bodyLines.push(current);
      index += 1;
    }
    if (!endFound) throw Error("MIGRATION_BUNDLE_FORMAT_INVALID");
    const sql = bodyLines.join("\n") + "\n";
    const lfSha256 = sha256(Buffer.from(sql, "utf8"));
    if (lfSha256 !== meta.lfsha256) throw Error("MIGRATION_BUNDLE_CHECKSUM_INVALID:" + meta.name);
    const crlfSha256 = sha256(Buffer.from(sql.replace(/\n/g, "\r\n"), "utf8"));
    entries.push({
      version,
      name: meta.name,
      sql,
      sha256: meta.sha256,
      checksums: [...new Set([meta.sha256, lfSha256, crlfSha256])],
      bundle: bundleFile,
    });
  }
  for (const rest of lines.slice(index)) {
    if (rest.trim()) throw Error("MIGRATION_BUNDLE_FORMAT_INVALID");
  }
  if (!closed || entries.length !== expectedCount || entries[0]?.version !== expectedFirst ||
      entries[entries.length - 1]?.version !== expectedLast) {
    throw Error("MIGRATION_BUNDLE_FORMAT_INVALID");
  }
  return entries;
}

export function formatMigrationBundle(files) {
  if (!files.length) throw Error("MIGRATION_BASE_MISSING");
  const ordered = [...files].sort((a, b) => a.version - b.version);
  const out = [`${bundleMagic}version=1 count=${ordered.length} first=${ordered[0].version} last=${ordered[ordered.length - 1].version}`];
  for (const file of ordered) {
    const lfSql = String(file.sql).replace(/\r\n/g, "\n");
    const bodyLf = lfSql.endsWith("\n") ? lfSql : lfSql + "\n";
    const lfSha = sha256(Buffer.from(bodyLf, "utf8"));
    // Preserve the recorded raw-file sha256 so existing moonbridge_migrations
    // ledgers match byte-for-byte while checksums[] also accepts LF/CRLF forms.
    const originalSha = file.sha256 || sha256(Buffer.from(lfSql, "utf8"));
    out.push(`${sectionBegin}version=${file.version} name=${file.name} sha256=${originalSha} lfsha256=${lfSha}`);
    out.push(bodyLf.slice(0, -1));
    out.push(`${sectionEnd}version=${file.version}`);
    out.push("");
  }
  out.push("-- moonbridge:bundle-end", "");
  return out.join("\n");
}

export function migrationFiles(directory = "migrations") {
  const entries = [];
  const physical = fs
    .readdirSync(directory, { withFileTypes: true })
    .filter((entry) => entry.isFile() && entry.name.endsWith(".sql"))
    .map((entry) => entry.name)
    .sort();
  for (const name of physical) {
    const raw = fs.readFileSync(path.join(directory, name));
    const text = raw.toString("utf8");
    const firstLine = text.split("\n", 1)[0].replace(/\r$/, "");
    if (firstLine.startsWith(bundleMagic)) {
      entries.push(...parseBundle(text, name));
      continue;
    }
    if (!migrationPattern.test(name)) throw Error("MIGRATION_FILE_NAME_INVALID:" + name);
    const version = Number(name.slice(0, 3));
    const lfText = text.replace(/\r\n/g, "\n");
    const rawSha = sha256(raw);
    const lfSha = sha256(Buffer.from(lfText, "utf8"));
    const crlfSha = sha256(Buffer.from(lfText.replace(/\n/g, "\r\n"), "utf8"));
    entries.push({
      version,
      name,
      sql: text,
      sha256: rawSha,
      checksums: [...new Set([rawSha, lfSha, crlfSha])],
    });
  }
  const files = entries.sort((left, right) => left.version - right.version);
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
    "bridge.personnel",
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
    "bridge.alert_deliveries",
    "bridge.alert_delivery_history",
    "bridge.model_usage",
    "bridge.outbound_rate_windows",
    "bridge.outbound_circuits",
    "bridge.outbound_bulkhead_slots",
    "bridge.assistant_intent_policies",
    "bridge.assistant_turns",
    "bridge.assistant_subtasks",
    "bridge.assistant_retrievals",
    "bridge.assistant_feedback",
    "bridge.assistant_evaluations",
    "bridge.report_templates",
    "bridge.report_template_drafts",
    "bridge.report_template_versions",
    "bridge.report_template_grants",
    "bridge.reports",
    "bridge.report_schedules",
    "bridge.report_runs",
    "bridge.report_runs_template_usage",
    "bridge.report_runs_dataset_retention",
    "bridge.report_datasets",
    "bridge.report_exports",
    "bridge.report_notifications",
    "bridge.report_subscription_overrides",
    "bridge.report_schedule_states",
    "bridge.delegation_tokens",
    "bridge.dynamic_tools",
    "bridge.dynamic_tool_events",
  ];
  const result = await db.query(
    "select $1::text[] as required, array(select item from unnest($1::text[]) item where to_regclass(item) is null) as missing",
    [required],
  );
  if (result.rows[0].missing.length)
    throw Error("MIGRATION_SURFACE_INCOMPLETE:" + result.rows[0].missing.join(","));
}

function withoutTransactionDelimiters(sql) {
  return sql.replace(/^\s*(?:BEGIN|COMMIT)\s*;\s*$/gim, "");
}

export async function backfillLegacyKnowledge(db) {
  await db.query(`insert into bridge.rag_documents(department,scope,title,file_name,split_method,embedding_model,source_ref,status)
    select k.department,k.scope,k.title,'legacy-knowledge.txt','semantic','legacy-lexical-v1',k.id,case when k.active then 'ready' else 'archived' end
    from bridge.knowledge_documents k on conflict do nothing`);
  await db.query(`update bridge.rag_documents d set status='archived' from bridge.knowledge_documents k
    where d.department=k.department and d.source_ref=k.id and not k.active and d.status<>'archived'`);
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
        const accepted = file.checksums || [file.sha256];
        if (previous.name !== file.name || !accepted.includes(previous.sha256))
          throw Error("MIGRATION_CHECKSUM_CHANGED:" + file.name);
        continue;
      }
      const started = performance.now();
      await db.query("begin");
      try {
        await db.query(withoutTransactionDelimiters(file.sql).replaceAll("mb_runtime", runtimeRole));
        const elapsed = Math.max(0, Math.round(performance.now() - started));
        await db.query(
          "insert into public.moonbridge_migrations(version,name,sha256,elapsed_ms) values($1,$2,$3,$4)",
          [file.version, file.name, file.sha256, elapsed],
        );
        await db.query("commit");
      } catch (error) {
        await db.query("rollback").catch(() => {});
        throw error;
      }
      completed.push({ version: file.version, name: file.name, sha256: file.sha256, elapsedMs: Math.max(0, Math.round(performance.now() - started)) });
    }
    await verifySurface(db);
    await backfillLegacyKnowledge(db);
    return { applied: completed, total: files.length, legacyLocal };
  } finally {
    await db.query("select pg_advisory_unlock(hashtext('moonbridge_schema_migrations'))");
  }
}
