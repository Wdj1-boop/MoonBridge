import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { migrationFiles } from "./migrations.mjs";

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
