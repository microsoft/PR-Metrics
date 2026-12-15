/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import test from "node:test";
import { pathToFileURL } from "node:url";
import { startAzureRepos } from "./azure-repos.mjs";
import { createCheckout } from "./checkout.mjs";

const target = process.argv[2] ?? "all";
assert.ok(["all", "azure", "github"].includes(target));
const read = (file) => JSON.parse(readFileSync(file, "utf8"));
const github = pathToFileURL(resolve("scripts/integration/github.mjs")).href;
const notice = "❗ **This file doesn't require review.**";

const checkMetrics = (state, indicator, product, ignored, status) => {
  assert.equal(state.title, `${indicator} ◾ Fixture`);
  const labels = ["human", `pr-metrics-${indicator.replace(/✔|⚠️/gu, "")}`];
  if (indicator.endsWith("✔")) {
    labels.push("pr-metrics-tests-sufficient");
  } else if (indicator.endsWith("⚠️")) {
    labels.push("pr-metrics-tests-insufficient");
  }

  assert.deepEqual([...state.labels].sort(), labels.sort());
  const comments = state.threads
    ? state.threads.filter((thread) => !thread.threadContext)
    : state.comments;
  assert.equal(comments.length, 1);
  const [comment] = comments;
  assert.equal(comment.id, 1);
  if (state.threads) {
    assert.equal(comment.status, status);
  }

  const content = comment.body ?? comment.comments[0].content;
  assert.match(content, /^# PR Metrics\n/u);
  assert.match(
    content,
    status === 4
      ? /Thanks for keeping your pull request small/u
      : /smaller than 4 lines/u,
  );
  assert.equal(
    content.includes("Thanks for adding tests"),
    indicator.endsWith("✔"),
  );
  assert.equal(
    content.includes("Consider adding additional tests"),
    indicator.endsWith("⚠️"),
  );
  const subtotal = product + 30;
  assert.ok(
    content.includes(
      `Product Code|${product}\nTest Code|30\n**Subtotal**|**${subtotal}**\n` +
        `Ignored Code|${ignored}\n**Total**|**${subtotal + ignored}**\n`,
    ),
    content,
  );
};

const checkFiles = (state, removed = false) => {
  const paths = removed
    ? ["temporary.ts"]
    : ["add.ts", "linesToAdd.ts", "temporary.ts"];
  if (state.threads) {
    paths.push(
      "binary.png",
      "delete.ts",
      "initial/temporary.ts",
      "linesToDelete.ts",
    );
    const files = state.threads.filter(
      (thread) => thread.threadContext && !thread.comments[0].isDeleted,
    );
    assert.deepEqual(
      files.map((t) => t.threadContext.filePath).sort(),
      paths.map((p) => `/${p}`).sort(),
    );
    for (const { threadContext, status, comments } of files) {
      assert.equal(status, 4);
      assert.equal(comments[0].content, notice);
      const left = ["/delete.ts", "/linesToDelete.ts"].includes(
        threadContext.filePath,
      );
      assert.deepEqual(
        left ? threadContext.leftFileStart : threadContext.rightFileStart,
        {
          line: 1,
          offset: 1,
        },
      );
    }
  } else {
    // GitHub can anchor the hunk in a shortened file, but not a deleted file.
    paths.push("linesToDelete.ts");
    const reviews = state.reviews.filter((comment) => !comment.in_reply_to_id);
    assert.deepEqual(reviews.map(({ path }) => path).sort(), paths.sort());
    for (const { body, line, path } of reviews) {
      assert.equal(body, notice);
      assert.equal(
        line,
        {
          "add.ts": 1,
          "linesToAdd.ts": 3,
          "linesToDelete.ts": 3,
          "temporary.ts": 18,
        }[path],
      );
    }
  }
};

const exercise = async (t, actions, azureRepos) => {
  const root = mkdtempSync(join(tmpdir(), "pr-metrics-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  // Do not inherit credentials, runner variables, or the caller's Git settings.
  const env = {
    PATH: process.env.PATH,
    HOME: root,
    TMPDIR: root,
    TEMP: root,
    TMP: root,
    GIT_CONFIG_NOSYSTEM: "1",
    AGENT_TEMPDIRECTORY: root,
  };
  if (process.platform === "win32") {
    env.PATHEXT = process.env.PATHEXT;
    env.SystemRoot = process.env.SystemRoot;
    env.USERPROFILE = root;
  }

  const checkout = createCheckout(root, env);
  const server = azureRepos ? await startAzureRepos() : null;
  if (server) {
    t.after(server.close);
  }

  const file = join(root, "github.json");
  const state = server?.state ?? {
    title: "Fixture",
    description: "",
    labels: [],
    comments: [],
    reviews: [],
    nextId: 1,
    writes: [],
  };
  state.labels.push("human");
  const entry = actions
    ? resolve("dist/index.mjs")
    : resolve(
        "release/task",
        read("release/task/task.json").execution.Node24.target,
      );
  const runner = actions
    ? {
        GITHUB_ACTION: "pr-metrics",
        GITHUB_BASE_REF: "main",
        GITHUB_REF: "refs/pull/42/merge",
        GITHUB_API_URL: "https://api.github.com",
        GITHUB_REPOSITORY_OWNER: "example",
        GITHUB_REPOSITORY: "example/project",
      }
    : {
        BUILD_REPOSITORY_PROVIDER: azureRepos ? "TfsGit" : "GitHub",
        BUILD_REPOSITORY_URI: "https://github.com/example/project",
        BUILD_REPOSITORY_ID: "11111111-1111-4111-8111-111111111111",
        SYSTEM_TEAMPROJECT: "Project",
        SYSTEM_TEAMFOUNDATIONCOLLECTIONURI: server?.url,
        SYSTEM_PULLREQUEST_PULLREQUESTNUMBER: "42",
        SYSTEM_PULLREQUEST_PULLREQUESTID: azureRepos ? "42" : "123",
        SYSTEM_PULLREQUEST_TARGETBRANCH: "refs/heads/main",
      };

  const run = async ({
    cwd = checkout.cwd,
    inputs = {},
    skip,
    error,
    token = "fixture",
    denied = false,
  } = {}) => {
    const variables = { ...env, ...runner, PR_METRICS_ACCESS_TOKEN: token };
    if (skip) {
      delete variables.GITHUB_BASE_REF;
      delete variables.SYSTEM_PULLREQUEST_PULLREQUESTID;
    }

    for (const [name, value] of Object.entries(inputs)) {
      const key = actions ? name : name.replaceAll("-", "");
      variables[`INPUT_${key}`] = value;
    }

    state.writes.length = 0;
    state.denied = denied;
    const args = [];
    if (!azureRepos) {
      variables.PR_METRICS_FIXTURE = file;
      state.sha = checkout.head();
      state.diff = checkout.diff();
      writeFileSync(file, JSON.stringify(state));
      args.push("--import", github);
    }

    // Azure reports failure through the agent protocol, not necessarily the exit code.
    const { failure, output } = await new Promise((done) => {
      execFile(
        process.execPath,
        [...args, entry],
        { cwd, env: variables, timeout: 30000 },
        (failure, stdout, stderr) => done({ failure, output: stdout + stderr }),
      );
    });
    assert.ok(
      !failure?.killed && !failure?.signal,
      `Task was terminated (${failure?.signal ?? "no signal"}).\n${output.slice(-1200)}`,
    );
    if (server) {
      assert.deepEqual(state.errors, []);
    } else {
      Object.assign(state, read(file));
    }

    const result = error ? "Failed" : skip ? "Skipped" : "Succeeded";
    const message =
      error ??
      (skip
        ? "The build is not running against a pull request."
        : "PR Metrics succeeded");
    const expected = actions
      ? `${error ? "::error::" : ""}${message}`
      : `##vso[task.complete result=${result};]${message}`;
    assert.ok(output.includes(expected), output.slice(-2200));
    if (!error || actions) {
      assert.equal(failure?.code ?? 0, error ? 1 : 0, output.slice(-1200));
    }

    if (skip || error) {
      assert.deepEqual(state.writes, []);
    }
  };

  await run({ skip: true });
  await run({
    token: "",
    error: azureRepos
      ? "Could not access the Workload Identity Federation"
      : "Could not access the Personal Access Token",
  });
  await run({ cwd: checkout.empty, error: "No Git repo present." });
  await run({
    cwd: checkout.missingRefs,
    error: "Could not access sufficient Git history.",
  });
  await run({
    cwd: checkout.shallow,
    error: "Could not access sufficient Git history.",
  });
  await run({ denied: true, error: "Could not access the resources." });
  await run();
  checkMetrics(state, "XS✔", 30, 30, 4);
  assert.equal(
    azureRepos ? state.threads.length : state.reviews.length,
    azureRepos ? 1 : 0,
  );
  assert.equal(state.description, "❌ **Add a description.**");
  await run();
  assert.deepEqual(state.writes, []);

  state.description = "Keep this description";
  checkout.addParameters();
  const inputs = {
    "BASE-SIZE": "2",
    "GROWTH-RATE": "2",
    "TEST-FACTOR": "100",
    "FILE-MATCHING-PATTERNS": "**/file*\n**/pipeline*",
    "CODE-FILE-EXTENSIONS": "ts",
  };
  await run({ inputs });
  checkMetrics(state, "L⚠️", 10, 62, 1);
  checkFiles(state);
  inputs["TEST-FACTOR"] = "0";
  await run({ inputs });
  checkMetrics(state, "L", 10, 62, 1);
  checkFiles(state);

  if (azureRepos) {
    const thread = state.threads.find(
      (item) => item.threadContext?.filePath === "/linesToAdd.ts",
    );
    thread.comments.push({ id: 2, content: "Human reply" });
  } else {
    const parent = state.reviews.find(({ path }) => path === "linesToAdd.ts");
    state.reviews.push({
      id: state.nextId++,
      path: parent.path,
      in_reply_to_id: parent.id,
      body: "Human reply",
    });
  }

  checkout.removeFile();
  inputs["FILE-MATCHING-PATTERNS"] += "\n**/linesToAdd*";
  await run({ inputs });
  checkMetrics(state, "L", 15, 48, 1);
  checkFiles(state, true);
  assert.equal(state.description, "Keep this description");
  const comments = azureRepos
    ? state.threads.flatMap((thread) => thread.comments)
    : state.reviews;
  assert.ok(
    comments.some(
      (comment) => (comment.content ?? comment.body) === "Human reply",
    ),
  );
};

if (target !== "azure") {
  test("GitHub Actions with GitHub", (t) => exercise(t, true, false));
}

if (target !== "github") {
  test("Azure Pipelines with GitHub", (t) => exercise(t, false, false));
  test("Azure Pipelines with Azure Repos", (t) => exercise(t, false, true));
}
