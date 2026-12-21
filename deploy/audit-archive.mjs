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
  const previous = await db.query("select coalesce(max(last_seq),0)::text as seq from bridge.audit_archive_runs where status='SUCCEEDED'");
  const events = await db.query(
    "select seq,eid,at,actor,ref,action,details from bridge.events where seq>$1 order by seq limit 1000",
    [previous.rows[0].seq],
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
  await db.query(
    "update bridge.audit_archive_runs set status='SUCCEEDED',finished=now(),first_seq=$2,last_seq=$3,item_count=$4,digest=$5,artifact=$6 where id=$1",
    [runId, first, last, events.rowCount, digest, artifact],
  );
  console.log(JSON.stringify({ runId, items: events.rowCount, first, last, digest, artifact }));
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
