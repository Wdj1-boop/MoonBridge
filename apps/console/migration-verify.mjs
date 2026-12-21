import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import pg from "pg";
import { applyMigrations, migrationFiles } from "./migrations.mjs";

assert.equal(process.env.PGHOST, "127.0.0.1");
const suffix = randomUUID().replaceAll("-", "");
const freshName = "mb_fresh_" + suffix;
const upgradeName = "mb_upgrade_" + suffix;
const admin = new pg.Client({ database: "postgres" });
const databases = [];
const roles = [];
await admin.connect();
async function structure(db) {
  const result = await db.query(`select table_name,column_name,data_type,udt_name
    from information_schema.columns where table_schema='bridge'
    order by table_name,column_name`);
  return result.rows;
}
try {
  for (const name of [freshName, upgradeName]) {
    await admin.query("create database " + name);
    databases.push(name);
  }
  const fresh = new pg.Client({ database: freshName });
  await fresh.connect();
  try {
    const freshRole = "mb_fresh_runtime_" + suffix;
    roles.push(freshRole);
    await applyMigrations(fresh, { runtimeRole: freshRole });
    const again = await applyMigrations(fresh, { runtimeRole: freshRole });
    assert.equal(again.applied.length, 0);
  } finally {
    await fresh.end();
  }
  const upgrade = new pg.Client({ database: upgradeName });
  await upgrade.connect();
  try {
    const upgradeRole = "mb_upgrade_runtime_" + suffix;
    roles.push(upgradeRole);
    for (const file of migrationFiles().filter(file => file.version <= 4))
      await upgrade.query(file.sql.replaceAll("mb_runtime", upgradeRole));
    await assert.rejects(
      applyMigrations(upgrade, { runtimeRole: upgradeRole }),
      /MIGRATION_BASELINE_REQUIRED/,
    );
    await applyMigrations(upgrade, { runtimeRole: upgradeRole, legacyLocal: true });
    const fresh = new pg.Client({ database: freshName });
    await fresh.connect();
    try {
      assert.deepEqual(await structure(upgrade), await structure(fresh));
    } finally {
      await fresh.end();
    }
    await upgrade.query("update public.moonbridge_migrations set sha256='tampered' where version=1");
    await assert.rejects(
      applyMigrations(upgrade, { runtimeRole: upgradeRole }),
      /MIGRATION_CHECKSUM_CHANGED/,
    );
  } finally {
    await upgrade.end();
  }
  console.log(JSON.stringify({ fresh: "passed", upgrade004: "passed", repeat: "passed", checksum: "passed" }));
} finally {
  for (const name of databases)
    await admin.query("drop database if exists " + name);
  for (const role of roles)
    await admin.query("drop role if exists " + role).catch(() => {});
  await admin.end();
}
