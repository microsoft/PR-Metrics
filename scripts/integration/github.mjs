/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";

// Preload before Octokit captures fetch. Never forward requests to GitHub.
const env = process.env;
const actions = env.GITHUB_ACTION !== undefined;
const number = actions
  ? env.GITHUB_REF.split("/")[2]
  : env.SYSTEM_PULLREQUEST_PULLREQUESTNUMBER;
assert.match(number, /^\d+$/u);
const repository = actions
  ? env.GITHUB_REPOSITORY
  : new URL(env.BUILD_REPOSITORY_URI).pathname.slice(1).replace(/\.git$/iu, "");
const repo = `/repos/${repository}`;
const pull = `${repo}/pulls/${number}`;
const issue = `${repo}/issues/${number}`;
const file = env.PR_METRICS_FIXTURE;
if (!file) {
  const input = actions
    ? "INPUT_FILE-MATCHING-PATTERNS"
    : "INPUT_FILEMATCHINGPATTERNS";
  assert.equal(
    env[input]?.trim().replaceAll("\r", ""),
    "**/*\n!dist/*\n!package-lock.json",
  );
}

const state = file
  ? JSON.parse(readFileSync(file, "utf8"))
  : {
      title: "Fixture",
      description: "",
      labels: [],
      comments: [],
      reviews: [],
      nextId: 1,
      writes: [],
      sha: env.GITHUB_SHA ?? env.BUILD_SOURCEVERSION,
      diff: "",
    };

globalThis.fetch = async (url, options = {}) => {
  if (url === "https://fixture.invalid/diff") {
    return new Response(state.diff);
  }

  const { origin, pathname } = new URL(url);
  assert.equal(origin, "https://api.github.com");
  const method = options.method ?? "GET";
  const body = options.body ? JSON.parse(options.body) : undefined;
  if (method !== "GET") {
    state.writes.push({ method, path: pathname, body });
  }

  if (state.denied) {
    return Response.json({ message: "Forbidden" }, { status: 403 });
  }

  const name = decodeURIComponent(pathname.split("/").at(-1));
  if (method === "GET" && pathname.startsWith(`${repo}/labels/`)) {
    return Response.json({ name });
  }

  if (method === "DELETE" && pathname.startsWith(`${issue}/labels/`)) {
    assert.ok(state.labels.includes(name));
    state.labels = state.labels.filter((label) => label !== name);
    return Response.json(state.labels.map((label) => ({ name: label })));
  }

  switch (`${method} ${pathname}`) {
    case `GET ${pull}`:
      return Response.json({
        title: state.title,
        body: state.description,
        diff_url: "https://fixture.invalid/diff",
      });
    case `GET ${issue}/comments`:
      return Response.json(state.comments);
    case `GET ${pull}/comments`:
      return Response.json(state.reviews);
    case `GET ${issue}/labels`:
      return Response.json(state.labels.map((label) => ({ name: label })));
    case `GET ${pull}/commits`:
      return Response.json([{ sha: state.sha }]);
    case `PATCH ${pull}`:
      state.title = body.title ?? state.title;
      state.description = body.body ?? state.description;
      return Response.json(body);
    case `POST ${issue}/comments`:
      state.comments.push({ id: state.comments.length + 1, ...body });
      return Response.json(state.comments.at(-1), { status: 201 });
    case `PATCH ${repo}/issues/comments/${name}`:
      return Response.json(
        Object.assign(
          state.comments.find(({ id }) => id === Number(name)),
          body,
        ),
      );
    case `POST ${pull}/comments`:
      assert.equal(body.commit_id, state.sha);
      state.reviews.push({ id: state.nextId++, ...body });
      return Response.json(state.reviews.at(-1), { status: 201 });
    case `DELETE ${repo}/pulls/comments/${name}`:
      assert.ok(state.reviews.some(({ id }) => id === Number(name)));
      state.reviews = state.reviews.filter(({ id }) => id !== Number(name));
      return new Response(null, { status: 204 });
    case `POST ${issue}/labels`:
      state.labels.push(...body.labels);
      return Response.json(state.labels.map((label) => ({ name: label })));
    default:
      throw new Error(`Unexpected GitHub request: ${method} ${pathname}`);
  }
};

process.on("exit", () => {
  if (file) {
    writeFileSync(file, JSON.stringify(state));
  } else if (
    !/^.+ ◾ Fixture$/u.test(state.title) ||
    !state.comments[0]?.body.startsWith("# PR Metrics\n") ||
    !state.labels.some((name) => name.startsWith("pr-metrics-"))
  ) {
    console.error("Expected PR title, metrics comment, and label updates.");
    process.exitCode = 1;
  } else if (!actions && !env.PRMETRICSTASKNODE) {
    console.log(
      `##vso[task.setvariable variable=PRMetricsTaskNode]${process.execPath}`,
    );
  }
});
