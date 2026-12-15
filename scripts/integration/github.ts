/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import { readFileSync, writeFileSync } from "node:fs";
import assert from "node:assert/strict";

interface GitHubComment {
  body: string;
  id: number;
}

interface GitHubReview extends GitHubComment {
  line?: number;
  path: string;
  in_reply_to_id?: number;
}

export interface GitHubState {
  comments: GitHubComment[];
  denied?: boolean;
  description: string;
  diff: string;
  labels: string[];
  nextId: number;
  reviews: GitHubReview[];
  sha?: string;
  title: string;
  writes: { body: unknown; method: string; path: string }[];
}

interface GitHubMutation {
  body?: string;
  commit_id?: string;
  labels?: string[];
  line?: number;
  path?: string;
  title?: string;
}

// Preload before Octokit captures fetch. Never forward requests to GitHub.
const { env } = process;
const actions = env.GITHUB_ACTION !== undefined;
const number = actions
  ? env.GITHUB_REF?.split("/")[2]
  : env.SYSTEM_PULLREQUEST_PULLREQUESTNUMBER;
assert.ok(number !== undefined, "Expected a pull request number.");
assert.match(number, /^\d+$/u);
const repositoryUri = actions
  ? env.GITHUB_REPOSITORY
  : env.BUILD_REPOSITORY_URI;
assert.ok(
  repositoryUri !== undefined && repositoryUri !== "",
  "Expected a repository identifier.",
);
const repository = actions
  ? repositoryUri
  : new URL(repositoryUri).pathname.slice(1).replace(/\.git$/iu, "");
const repo = `/repos/${repository}`;
const pull = `${repo}/pulls/${number}`;
const issue = `${repo}/issues/${number}`;
const file = env.PR_METRICS_FIXTURE;
if (file === undefined || file === "") {
  const input = actions
    ? "INPUT_FILE-MATCHING-PATTERNS"
    : "INPUT_FILEMATCHINGPATTERNS";
  assert.equal(
    env[input]?.trim().replaceAll("\r", ""),
    "**/*\n!dist/*\n!package-lock.json",
  );
}

// The integration runner shares state through a file. Pipeline smoke checks use in-memory state.
const state: GitHubState =
  file !== undefined && file !== ""
    ? (JSON.parse(readFileSync(file, "utf8")) as GitHubState)
    : {
        comments: [],
        description: "",
        diff: "",
        labels: [],
        nextId: 1,
        reviews: [],
        sha: env.GITHUB_SHA ?? env.BUILD_SOURCEVERSION,
        title: "Fixture",
        writes: [],
      };

globalThis.fetch = async (input, options): Promise<Response> => {
  const request = new Request(input, options);
  if (request.url === "https://fixture.invalid/diff") {
    return new Response(state.diff);
  }

  const { origin, pathname } = new URL(request.url);
  assert.equal(origin, "https://api.github.com");
  const { method } = request;
  const body =
    request.body === null ? {} : ((await request.json()) as GitHubMutation);
  if (method !== "GET") {
    state.writes.push({ body, method, path: pathname });
  }

  if (state.denied === true) {
    return Response.json({ message: "Forbidden" }, { status: 403 });
  }

  const name = decodeURIComponent(pathname.split("/").at(-1) ?? "");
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
        body: state.description,
        diff_url: "https://fixture.invalid/diff",
        title: state.title,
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
      assert.ok(typeof body.body === "string");
      state.comments.push({
        ...body,
        body: body.body,
        id: state.comments.length + 1,
      });
      return Response.json(state.comments.at(-1), { status: 201 });
    case `PATCH ${repo}/issues/comments/${name}`: {
      const comment = state.comments.find(({ id }) => id === Number(name));
      assert.ok(comment);
      return Response.json(Object.assign(comment, body));
    }
    case `POST ${pull}/comments`:
      assert.equal(body.commit_id, state.sha);
      assert.ok(typeof body.body === "string" && typeof body.path === "string");
      state.reviews.push({
        ...body,
        body: body.body,
        id: state.nextId,
        path: body.path,
      });
      state.nextId += 1;
      return Response.json(state.reviews.at(-1), { status: 201 });
    case `DELETE ${repo}/pulls/comments/${name}`:
      assert.ok(state.reviews.some(({ id }) => id === Number(name)));
      state.reviews = state.reviews.filter(({ id }) => id !== Number(name));
      return new Response(null, { status: 204 });
    case `POST ${issue}/labels`:
      assert.ok(body.labels);
      state.labels.push(...body.labels);
      return Response.json(state.labels.map((label) => ({ name: label })));
    default:
      throw new Error(`Unexpected GitHub request: ${method} ${pathname}`);
  }
};

// Save state for the next child process, or check the expected writes for a standalone pipeline run.
process.on("exit", () => {
  if (file !== undefined && file !== "") {
    writeFileSync(file, JSON.stringify(state));
  } else if (
    !/^.+ ◾ Fixture$/u.test(state.title) ||
    state.comments[0]?.body.startsWith("# PR Metrics\n") !== true ||
    !state.labels.some((name) => name.startsWith("pr-metrics-"))
  ) {
    process.stderr.write(
      "Expected PR title, metrics comment, and label updates.\n",
    );
    process.exitCode = 1;
  } else if (!actions && (env.PRMETRICSTASKNODE ?? "") === "") {
    // The following Azure step uses the installed task's Node executable to run the candidate.
    process.stdout.write(
      `##vso[task.setvariable variable=PRMetricsTaskNode]${process.execPath}\n`,
    );
  }
});
