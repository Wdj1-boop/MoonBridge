import fs from "node:fs";
import path from "node:path";
import { createHash } from "node:crypto";
import { createRequire } from "node:module";

const packageUrl = fs.existsSync(new URL("./migration/package.json", import.meta.url))
  ? new URL("./migration/package.json", import.meta.url)
  : new URL("../apps/console/package.json", import.meta.url);
const pg = createRequire(packageUrl)("pg");
const database = process.env.PGDATABASE || "";
if (!database || process.env.MB_EXPECT_DATABASE !== database)
  throw Error("Set MB_EXPECT_DATABASE to the intended audit database");
const directory = process.env.MB_AUDIT_ARCHIVE_DIR || "";
if (!path.isAbsolute(directory)) throw Error("MB_AUDIT_ARCHIVE_DIR must be absolute");
fs.mkdirSync(directory, { recursive: true, mode: 0o700 });
const db = new pg.Client();
await db.connect();
let runId = "";
try {
  const identity = await db.query("select current_database() as database");
  if (identity.rows[0].database !== database) throw Error("AUDIT_DATABASE_CHANGED");
  const run = await db.query("insert into bridge.audit_archive_runs(status) values('RUNNING') returning id");
  runId = run.rows[0].id;
  const previous = await db.query("select coalesce(last_seq,0)::text as seq,coalesce(pending_seq,'[]'::jsonb) as pending from bridge.audit_archive_runs where status='SUCCEEDED' order by started desc limit 1");
  const previousSeq = Number(previous.rows[0]?.seq || 0);
  const previousPending = Array.isArray(previous.rows[0]?.pending) ? previous.rows[0].pending.map(Number).filter(Number.isSafeInteger) : [];
  const maximum = await db.query("select coalesce(max(seq),0)::text as seq from bridge.events");
  const currentMax = Math.max(previousSeq, Number(maximum.rows[0].seq));
  const events = await db.query(
    "with candidates as (select seq from bridge.events where seq>$1 union select value::bigint from jsonb_array_elements_text($2::jsonb)) select e.seq,e.eid,e.at,e.actor,e.ref,e.action,e.details from bridge.events e join candidates c on c.seq=e.seq order by e.seq limit 1000",
    [previousSeq, JSON.stringify(previousPending)],
  );
  const contents = events.rows.map(event => JSON.stringify(event)).join("\n") + (events.rowCount ? "\n" : "");
  const digest = createHash("sha256").update(contents).digest("hex");
  let artifact = "";
  if (events.rowCount) {
    artifact = runId + ".jsonl";
    const finalPath = path.join(directory, artifact);
    const temporaryPath = finalPath + ".tmp";
    fs.writeFileSync(temporaryPath, contents, { flag: "wx", mode: 0o600 });
    fs.renameSync(temporaryPath, finalPath);
  }
  const first = events.rows[0]?.seq ?? null;
  const last = events.rows.at(-1)?.seq ?? null;
  const archived = new Set(events.rows.map(event => Number(event.seq)));
  const pending = new Set(previousPending.filter(seq => !archived.has(seq)));
  if (currentMax > previousSeq) {
    const remaining = await db.query("select seq from bridge.events where seq>$1 and seq<=$2", [previousSeq, currentMax]);
    for (const event of remaining.rows) if (!archived.has(Number(event.seq))) pending.add(Number(event.seq));
    const gaps = await db.query("select s.seq from generate_series($1::bigint,$2::bigint) s(seq) where not exists(select 1 from bridge.events e where e.seq=s.seq)", [previousSeq + 1, currentMax]);
    for (const gap of gaps.rows) pending.add(Number(gap.seq));
  }
  const pendingSeq = [...pending].sort((left, right) => left - right);
  await db.query(
    "update bridge.audit_archive_runs set status='SUCCEEDED',finished=now(),first_seq=$2,last_seq=$3,item_count=$4,digest=$5,artifact=$6,pending_seq=$7 where id=$1",
    [runId, first, currentMax, events.rowCount, digest, artifact, JSON.stringify(pendingSeq)],
  );
  console.log(JSON.stringify({ runId, items: events.rowCount, first, last, digest, artifact, pending: pendingSeq.length }));
} catch (error) {
  if (runId) {
    await db.query(
      "update bridge.audit_archive_runs set status='FAILED',finished=now(),error='ARCHIVE_WRITE_OR_STORE_FAILED' where id=$1",
      [runId],
    ).catch(() => {});
  }
  console.error(JSON.stringify({ event: "audit.archive.failed", runId, code: error.code || "ARCHIVE_FAILED" }));
  process.exitCode = 1;
} finally {
  await db.end();
}
