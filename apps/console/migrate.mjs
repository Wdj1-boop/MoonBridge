import pg from "pg";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { applyMigrations } from "./migrations.mjs";

const env = process.env;
const database = env.PGDATABASE || "";
if (!database || env.MB_MIGRATE_EXPECT_DATABASE !== database)
  throw Error("Set MB_MIGRATE_EXPECT_DATABASE to the intended PGDATABASE");
const loopback = ["127.0.0.1", "localhost", "::1"].includes(env.PGHOST || "");
if (!loopback && env.MB_MIGRATE_ALLOW_REMOTE !== "yes")
  throw Error("Remote migration requires MB_MIGRATE_ALLOW_REMOTE=yes");
const repair = env.MB_MIGRATE_REPAIR === "1";
if (repair && env.MB_MIGRATE_EXPECT_DATABASE !== database)
  throw Error("Controlled migration repair requires an explicit matching MB_MIGRATE_EXPECT_DATABASE");
const legacyLocal = env.MB_MIGRATE_LEGACY_LOCAL === "1" || repair;
if (legacyLocal && !repair && (!loopback || database !== "moonbridge_local"))
  throw Error("Legacy baseline adoption is limited to the local demo database");
if (repair && !loopback && env.MB_MIGRATE_ALLOW_REMOTE !== "yes")
  throw Error("Remote migration repair additionally requires MB_MIGRATE_ALLOW_REMOTE=yes");
const db = new pg.Client();
await db.connect();
try {
  const identity = await db.query(
    "select current_database() as database,current_user as actor,inet_server_addr()::text as host,inet_server_port() as port",
  );
  if (identity.rows[0].database !== database) throw Error("MIGRATION_DATABASE_CHANGED");
  // Both repository apps/console and release deploy/migration sit exactly two
  // levels below the root migrations/ directory. Resolve script-relative first
  // so invoking migrate.mjs from another working directory never misses Bundle.
  const scriptDir = path.dirname(fileURLToPath(import.meta.url));
  const candidateDirs = [path.resolve(scriptDir, "../../migrations"), path.resolve(process.cwd(), "migrations")];
  const directory = candidateDirs.find(dir =>
    fs.existsSync(dir) && fs.readdirSync(dir).some(name => name.endsWith(".sql")),
  ) || candidateDirs[0];
  const result = await applyMigrations(db, {
    directory,
    runtimeRole: env.MB_MIGRATE_RUNTIME_ROLE || "mb_runtime",
    legacyLocal,
  });
  console.log(JSON.stringify({ database, applied: result.applied, total: result.total }));
} finally {
  await db.end();
}
