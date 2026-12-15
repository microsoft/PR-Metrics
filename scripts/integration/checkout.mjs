/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import {
  appendFileSync,
  mkdirSync,
  renameSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { join } from "node:path";

export const createCheckout = (root, env) => {
  const cwd = join(root, "checkout");
  const missingRefs = join(root, "missing-refs");
  const shallow = join(root, "shallow");
  const empty = join(root, "empty");
  mkdirSync(cwd);
  mkdirSync(empty);
  const git = (...args) =>
    execFileSync("git", args, { cwd, env, encoding: "utf8" }).trimEnd();
  const write = (path, count) =>
    writeFileSync(
      join(cwd, path),
      Array.from({ length: count }, (_, i) => `// ${path} ${i}\n`).join(""),
    );
  const commit = (message) => {
    git("add", "-A");
    git("commit", "-qm", message);
    git("update-ref", "refs/remotes/pull/42/merge", "HEAD");
  };

  git("init", "-q", "-b", "main");
  git("config", "user.name", "Fixture");
  git("config", "user.email", "fixture@example.invalid");
  git("config", "core.autocrlf", "false");
  mkdirSync(join(cwd, "initial"));
  write("initial/rename.ts", 10);
  write("rename.ts", 20);
  write("delete.ts", 10);
  write("linesToAdd.ts", 5);
  write("linesToDelete.ts", 10);
  commit("Base");
  git("update-ref", "refs/remotes/origin/main", "HEAD");
  git("switch", "-qc", "feature");
  renameSync(join(cwd, "initial/rename.ts"), join(cwd, "initial/temporary.ts"));
  renameSync(join(cwd, "rename.ts"), join(cwd, "temporary.ts"));
  unlinkSync(join(cwd, "delete.ts"));
  appendFileSync(join(cwd, "temporary.ts"), "// Added\n".repeat(5));
  write("linesToAdd.ts", 10);
  write("linesToDelete.ts", 5);
  write("add.ts", 10);
  write("file.ts", 10);
  write("file.test.ts", 30);
  write("file.ignored", 30);
  commit("Add, rename, modify, and delete files");
  git("clone", "-q", "--single-branch", ".", missingRefs);
  git("clone", "-q", "--no-local", "--depth=1", ".", shallow);
  git(
    "-C",
    shallow,
    "fetch",
    "-q",
    "--depth=1",
    "origin",
    "refs/heads/main:refs/remotes/origin/main",
    "refs/remotes/pull/42/merge:refs/remotes/pull/42/merge",
  );
  // Exit 1 means no merge base; an invalid ref produces a fatal error instead.
  assert.throws(
    () => git("-C", shallow, "merge-base", "origin/main", "pull/42/merge"),
    { status: 1 },
  );

  return {
    cwd,
    missingRefs,
    shallow,
    empty,
    head: () => git("rev-parse", "HEAD"),
    diff: () => git("diff", "origin/main...HEAD"),
    addParameters() {
      write("pipeline.yaml", 12);
      writeFileSync(join(cwd, "binary.png"), Buffer.from([0, 1, 2]));
      commit("Add configuration and binary");
    },
    removeFile() {
      unlinkSync(join(cwd, "add.ts"));
      write("pipeline.yaml", 13);
      commit("Remove an excluded file and change configuration");
    },
  };
};
