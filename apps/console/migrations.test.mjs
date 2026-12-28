import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { migrationFiles, formatMigrationBundle } from "./migrations.mjs";

test("migration manifest rejects gaps and hashes exact file contents", () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "mb-migrations-"));
  try {
    fs.writeFileSync(path.join(directory, "001_start.sql"), "select 1;\n");
    fs.writeFileSync(path.join(directory, "003_later.sql"), "select 2;\n");
    assert.throws(() => migrationFiles(directory), /MIGRATION_SEQUENCE_INVALID/);
    fs.writeFileSync(path.join(directory, "002_middle.sql"), "select 3;\n");
    const files = migrationFiles(directory);
    assert.deepEqual(files.map((file) => file.version), [1, 2, 3]);
    const digest = files[0].sha256;
    fs.writeFileSync(path.join(directory, "001_start.sql"), "select 9;\n");
    assert.notEqual(migrationFiles(directory)[0].sha256, digest);
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test("repository migration manifest has unique contiguous versions", () => {
  const files = migrationFiles(path.resolve("migrations"));
  assert.deepEqual(
    files.map((file) => file.version),
    files.map((_, index) => index + 1),
  );
});

test("consolidated migration bundle preserves logical versions and rejects tampering", () => {
  const source = path.resolve("migrations/baseline_bundle.sql");
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "mb-bundle-test-"));
  try {
    const bundleFile = path.join(directory, "baseline_bundle.sql");
    fs.copyFileSync(source, bundleFile);
    const files = migrationFiles(directory);
    assert.equal(files.length, 59);
    assert.deepEqual(files.map(file => file.version), Array.from({ length: 59 }, (_, i) => i + 1));
    assert.equal(files[0].name, "001_bridge.sql");
    assert.ok(files.every(file => file.name.startsWith(String(file.version).padStart(3, "0") + "_")));

    // A later standalone migration can follow a bundle without renumbering it.
    fs.writeFileSync(path.join(directory, "060_follow_up.sql"), "select 60;\n");
    assert.deepEqual(migrationFiles(directory).map(file => file.version), Array.from({ length: 60 }, (_, i) => i + 1));
    fs.unlinkSync(path.join(directory, "060_follow_up.sql"));

    // Changing SQL body bytes must fail closed before touching PostgreSQL.
    const text = fs.readFileSync(bundleFile, "utf8");
    fs.writeFileSync(bundleFile, text.replace("CREATE TABLE IF NOT EXISTS definitions", "CREATE TABLE IF NOT EXISTS definitions_tampered"), "utf8");
    assert.throws(() => migrationFiles(directory), /MIGRATION_BUNDLE_CHECKSUM_INVALID/);

    // Round-trip serializer produces a verifiable bundle as well.
    const roundTrip = formatMigrationBundle(files.slice(0, 3));
    fs.writeFileSync(bundleFile, roundTrip, "utf8");
    assert.deepEqual(migrationFiles(directory).map(file => file.version), [1, 2, 3]);
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});
