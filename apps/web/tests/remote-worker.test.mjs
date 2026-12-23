import test from "node:test";
import assert from "node:assert/strict";
import { gitCloneArgs, scanSource } from "../../remote-worker/index.mjs";

const baseSource = {
  sourceType: "git_ssh",
  repository: "git@example.com:team/project.git",
  repoRef: "main",
  username: "scanner",
  host: "example.com",
  privateKey: "-----BEGIN OPENSSH PRIVATE KEY-----\nTEST\n-----END OPENSSH PRIVATE KEY-----\n",
  knownHosts: "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest",
};

test("git clone arguments keep the --depth value and place the branch before the separator", () => {
  const destination = "/tmp/moonbridge-snapshot";
  const args = gitCloneArgs(baseSource, destination);
  assert.deepEqual(args, [
    "clone", "--depth", "1", "--single-branch", "--filter=blob:none",
    "--branch=main", "--", baseSource.repository, destination,
  ]);
  assert.equal(args[args.indexOf("--depth") + 1], "1");
  assert.ok(args.indexOf("--branch=main") > args.indexOf("--depth"));
  assert.ok(args.indexOf("--branch=main") < args.indexOf("--"));
  assert.equal(args.at(-2), baseSource.repository);
  assert.equal(args.at(-1), destination);
});

test("git clone omits the branch for an empty ref and rejects unsafe refs or repositories", () => {
  const args = gitCloneArgs({ ...baseSource, repoRef: "" }, "/tmp/out");
  assert.equal(args.some(arg => arg.startsWith("--branch")), false);
  assert.deepEqual(args.slice(-3), ["--", baseSource.repository, "/tmp/out"]);
  for (const ref of ["bad ref", " main", "bad\nref", "-main", "a..b", "a".repeat(256)]) {
    assert.throws(() => gitCloneArgs({ ...baseSource, repoRef: ref }, "/tmp/out"), /REMOTE_REF_INVALID/, ref);
  }
  assert.throws(
    () => gitCloneArgs({ ...baseSource, repository: "git@example.com:repo\n.git" }, "/tmp/out"),
    /REMOTE_REPOSITORY_INVALID/,
  );
});

test("git ssh scans reject password credentials and invalid refs before spawning git", async () => {
  await assert.rejects(
    scanSource({ ...baseSource, privateKey: "password:secret" }),
    error => {
      assert.equal(error.message, "GIT_SSH_KEY_REQUIRED");
      return true;
    },
  );
  await assert.rejects(
    scanSource({ ...baseSource, repoRef: "bad ref" }),
    error => {
      assert.equal(error.message, "REMOTE_REF_INVALID");
      return true;
    },
  );
});

test("git ref validation mirrors backend ref rules", () => {
  for (const ref of ["feature/demo-1.0", "feature@2"]) {
    const args = gitCloneArgs({ ...baseSource, repoRef: ref }, "/tmp/out");
    assert.ok(args.includes(`--branch=${ref}`), ref);
  }
  for (const ref of [
    "@", "~main", "main^", "a:b", "a?b", "a*b", "a[b", "a\\b",
    "/main", "main/", "main.", "a//b", ".hidden", "a/.hidden", "a.lock",
    "a/b.lock", "a@{b", "a..b", "bad ref", "-main", "a".repeat(256),
  ]) {
    assert.throws(() => gitCloneArgs({ ...baseSource, repoRef: ref }, "/tmp/out"), /REMOTE_REF_INVALID/, ref);
  }
});

test("repository, sftp credential and endpoint validation fail closed before spawning", async () => {
  for (const repository of ["https://example.com/team/project.git", "git@example.com:team project.git", "git@"]) {
    assert.throws(() => gitCloneArgs({ ...baseSource, repository }, "/tmp/out"), /REMOTE_REPOSITORY_INVALID/, repository);
  }
  await assert.rejects(scanSource({ ...baseSource, sourceType: "sftp", rootPath: "../secret" }), /REMOTE_PATH_INVALID/);
  await assert.rejects(scanSource({ ...baseSource, sourceType: "sftp", rootPath: "my project" }), /REMOTE_PATH_INVALID/);
  await assert.rejects(scanSource({ ...baseSource, sourceType: "sftp", rootPath: "/opt/app", port: 70000 }), /REMOTE_PORT_INVALID/);
  await assert.rejects(scanSource({ ...baseSource, sourceType: "t100_adapter", repository: "https://user:pass@example.com/" }), /T100_ENDPOINT_INVALID/);
  await assert.rejects(scanSource({ ...baseSource, sourceType: "t100_adapter", repository: "https://example.com/api?token=1" }), /T100_ENDPOINT_INVALID/);
});
