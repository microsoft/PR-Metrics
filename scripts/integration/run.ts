/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import { type AzureState, startAzureRepos } from "./azure-repos.ts";
import { type ExecFileException, execFile } from "node:child_process";
import { join, resolve } from "node:path";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import test, { type TestContext } from "node:test";
import type { GitHubState } from "./github.ts";
import assert from "node:assert/strict";
import { createCheckout } from "./checkout.ts";
import { pathToFileURL } from "node:url";
import { tmpdir } from "node:os";

const target = process.argv[2] ?? "all";
assert.ok(["all", "azure", "github"].includes(target));
const read = (file: string): unknown => JSON.parse(readFileSync(file, "utf8"));
const github = pathToFileURL(resolve("scripts/integration/github.ts")).href;
const notice = "❗ **This file doesn't require review.**";

type State = AzureState | GitHubState;

interface RunOptions {
  cwd?: string;
  denied?: boolean;
  error?: string;
  inputs?: Record<string, string>;
  skip?: boolean;
  token?: string;
}

interface TaskManifest {
  execution: { Node24: { target: string } };
}

// Check the PR summary separately from inline file notices, which use different API shapes.
const checkMetrics = (
  state: State,
  indicator: string,
  product: number,
  ignored: number,
  status: number,
): void => {
  assert.equal(state.title, `${indicator} ◾ Fixture`);
  const labels = ["human", `pr-metrics-${indicator.replace(/✔|⚠️/gu, "")}`];
  if (indicator.endsWith("✔")) {
    labels.push("pr-metrics-tests-sufficient");
  } else if (indicator.endsWith("⚠️")) {
    labels.push("pr-metrics-tests-insufficient");
  }

  assert.deepEqual([...state.labels].sort(), labels.sort());
  let content: string | undefined;
  if ("threads" in state) {
    const threads = state.threads.filter((thread) => !thread.threadContext);
    assert.equal(threads.length, 1);
    assert.equal(threads[0]?.id, 1);
    assert.equal(threads[0].status, status);
    content = threads[0].comments[0]?.content;
  } else {
    assert.equal(state.comments.length, 1);
    assert.equal(state.comments[0]?.id, 1);
    content = state.comments[0].body;
  }

  assert.ok(content !== undefined);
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

const checkFiles = (state: State, removed = false): void => {
  const paths = removed
    ? ["temporary.ts"]
    : ["add.ts", "linesToAdd.ts", "temporary.ts"];
  if ("threads" in state) {
    paths.push(
      "binary.png",
      "delete.ts",
      "initial/temporary.ts",
      "linesToDelete.ts",
    );
    const files = state.threads.filter(
      (thread) =>
        thread.threadContext !== null && thread.comments[0]?.isDeleted !== true,
    );
    assert.deepEqual(
      files.map(({ threadContext }) => threadContext?.filePath ?? "").sort(),
      paths.map((path) => `/${path}`).sort(),
    );
    for (const { threadContext, status, comments } of files) {
      assert.equal(status, 4);
      assert.equal(comments[0]?.content, notice);
      assert.ok(threadContext);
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
    const reviews = state.reviews.filter(
      ({ in_reply_to_id: parentId }) => parentId === undefined,
    );
    assert.deepEqual(reviews.map(({ path }) => path).sort(), paths.sort());
    const lines: Record<string, number> = {
      "add.ts": 1,
      "linesToAdd.ts": 3,
      "linesToDelete.ts": 3,
      "temporary.ts": 18,
    };
    for (const { body, line, path } of reviews) {
      assert.equal(body, notice);
      assert.equal(line, lines[path]);
    }
  }
};

// Run the same PR lifecycle against each runner and repository combination.
const exercise = async (
  context: TestContext,
  actions: boolean,
  azureRepos: boolean,
): Promise<void> => {
  const root = mkdtempSync(join(tmpdir(), "pr-metrics-"));
  context.after(() => rmSync(root, { force: true, recursive: true }));
  // Do not inherit credentials, runner variables, or the caller's Git settings.
  const env: typeof process.env = {
    AGENT_TEMPDIRECTORY: root,
    GIT_CONFIG_NOSYSTEM: "1",
    HOME: root,
    PATH: process.env.PATH,
    TEMP: root,
    TMP: root,
    TMPDIR: root,
  };
  if (process.platform === "win32") {
    env.PATHEXT = process.env.PATHEXT;
    env.SystemRoot = process.env.SystemRoot;
    env.USERPROFILE = root;
  }

  const checkout = createCheckout(root, env);
  const server = azureRepos ? await startAzureRepos() : null;
  if (server) {
    context.after(async () => server.close());
  }

  const file = join(root, "github.json");
  const state: State = server?.state ?? {
    comments: [],
    description: "",
    diff: "",
    labels: [],
    nextId: 1,
    reviews: [],
    title: "Fixture",
    writes: [],
  };
  state.labels.push("human");
  const entry = actions
    ? resolve("dist/index.mjs")
    : resolve(
        "release/task",
        (read("release/task/task.json") as TaskManifest).execution.Node24
          .target,
      );
  const runner = actions
    ? {
        GITHUB_ACTION: "pr-metrics",
        GITHUB_API_URL: "https://api.github.com",
        GITHUB_BASE_REF: "main",
        GITHUB_REF: "refs/pull/42/merge",
        GITHUB_REPOSITORY: "example/project",
        GITHUB_REPOSITORY_OWNER: "example",
      }
    : {
        BUILD_REPOSITORY_ID: "11111111-1111-4111-8111-111111111111",
        BUILD_REPOSITORY_PROVIDER: azureRepos ? "TfsGit" : "GitHub",
        BUILD_REPOSITORY_URI: "https://github.com/example/project",
        SYSTEM_PULLREQUEST_PULLREQUESTID: azureRepos ? "42" : "123",
        SYSTEM_PULLREQUEST_PULLREQUESTNUMBER: "42",
        SYSTEM_PULLREQUEST_TARGETBRANCH: "refs/heads/main",
        SYSTEM_TEAMFOUNDATIONCOLLECTIONURI: server?.url,
        SYSTEM_TEAMPROJECT: "Project",
      };

  const run = async ({
    cwd = checkout.cwd,
    inputs = {},
    skip = false,
    error,
    token = "fixture",
    denied = false,
  }: RunOptions = {}): Promise<void> => {
    const variables: typeof process.env = {
      ...env,
      ...runner,
      PR_METRICS_ACCESS_TOKEN: token,
    };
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

    // Each run starts a new process. Pass the current GitHub state to its preload and read it back after exit.
    const args: string[] = [];
    if ("reviews" in state) {
      variables.PR_METRICS_FIXTURE = file;
      state.sha = checkout.head();
      state.diff = checkout.diff();
      writeFileSync(file, JSON.stringify(state));
      args.push("--import", github);
    }

    // Azure reports failure through the agent protocol, not necessarily the exit code.
    const { failure, output } = await new Promise<{
      failure: ExecFileException | null;
      output: string;
    }>((done) => {
      execFile(
        process.execPath,
        [...args, entry],
        { cwd, env: variables, timeout: 30000 },
        (executionError, stdout, stderr) =>
          done({ failure: executionError, output: stdout + stderr }),
      );
    });
    assert.ok(
      failure?.killed !== true && (failure?.signal ?? null) === null,
      `Task was terminated (${failure?.signal ?? "no signal"}).\n${output.slice(-1200)}`,
    );
    if ("errors" in state) {
      assert.deepEqual(state.errors, []);
    } else {
      Object.assign(state, read(file) as GitHubState);
    }

    const failed = error !== undefined;
    let result = "Succeeded";
    if (failed) {
      result = "Failed";
    } else if (skip) {
      result = "Skipped";
    }
    const message =
      error ??
      (skip
        ? "The build is not running against a pull request."
        : "PR Metrics succeeded");
    const expected = actions
      ? `${failed ? "::error::" : ""}${message}`
      : `##vso[task.complete result=${result};]${message}`;
    assert.ok(output.includes(expected), output.slice(-2200));
    if (!failed || actions) {
      assert.equal(failure?.code ?? 0, failed ? 1 : 0, output.slice(-1200));
    }

    if (skip || failed) {
      assert.deepEqual(state.writes, []);
    }
  };

  // Check skip and failure paths before the first successful update.
  await run({ skip: true });
  await run({
    error: azureRepos
      ? "Could not access the Workload Identity Federation"
      : "Could not access the Personal Access Token",
    token: "",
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
    "threads" in state ? state.threads.length : state.reviews.length,
    azureRepos ? 1 : 0,
  );
  assert.equal(state.description, "❌ **Add a description.**");

  // A retry against the unchanged PR must not write anything.
  await run();
  assert.deepEqual(state.writes, []);

  state.description = "Keep this description";
  checkout.addParameters();
  const inputs = {
    "BASE-SIZE": "2",
    "CODE-FILE-EXTENSIONS": "ts",
    "FILE-MATCHING-PATTERNS": "**/file*\n**/pipeline*",
    "GROWTH-RATE": "2",
    "TEST-FACTOR": "100",
  };
  await run({ inputs });
  checkMetrics(state, "L⚠️", 10, 62, 1);
  checkFiles(state);
  inputs["TEST-FACTOR"] = "0";
  await run({ inputs });
  checkMetrics(state, "L", 10, 62, 1);
  checkFiles(state);

  // Add a human reply before the next change makes the automated notice obsolete.
  if ("threads" in state) {
    const thread = state.threads.find(
      (item) => item.threadContext?.filePath === "/linesToAdd.ts",
    );
    assert.ok(thread);
    thread.comments.push({ content: "Human reply", id: 2 });
  } else {
    const parent = state.reviews.find(({ path }) => path === "linesToAdd.ts");
    assert.ok(parent);
    state.reviews.push({
      body: "Human reply",
      id: state.nextId,
      in_reply_to_id: parent.id,
      path: parent.path,
    });
    state.nextId += 1;
  }

  checkout.removeFile();
  inputs["FILE-MATCHING-PATTERNS"] += "\n**/linesToAdd*";
  await run({ inputs });
  checkMetrics(state, "L", 15, 48, 1);
  checkFiles(state, true);
  assert.equal(state.description, "Keep this description");
  const replies =
    "threads" in state
      ? state.threads.flatMap((thread) =>
          thread.comments.map(({ content }) => content),
        )
      : state.reviews.map(({ body }) => body);
  assert.ok(replies.includes("Human reply"));
};

if (target !== "azure") {
  await test("GitHub Actions with GitHub", async (context) =>
    exercise(context, true, false));
}

if (target !== "github") {
  await test("Azure Pipelines with GitHub", async (context) =>
    exercise(context, false, false));
  await test("Azure Pipelines with Azure Repos", async (context) =>
    exercise(context, false, true));
}
