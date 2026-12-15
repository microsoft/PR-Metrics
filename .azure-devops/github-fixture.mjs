/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import assert from "node:assert/strict";

// Exercise Azure's task SDK and the real merge checkout without writing to GitHub.
const number = process.env.SYSTEM_PULLREQUEST_PULLREQUESTNUMBER;
assert.match(number, /^\d+$/u);
const { pathname } = new URL(process.env.BUILD_REPOSITORY_URI);
const repo = `/repos${pathname.replace(/\.git$/iu, "")}`;
const pull = `${repo}/pulls/${number}`;
const issue = `${repo}/issues/${number}`;
const pending = new Set(["title", "comment", "labels"]);

globalThis.fetch = async (url, options) => {
  const { pathname } = new URL(url);
  const method = options?.method ?? "GET";
  if (method === "GET" && pathname.startsWith(`${repo}/labels/`)) {
    return Response.json({ name: pathname.split("/").at(-1) });
  }

  switch (`${method} ${pathname}`) {
    case `GET ${pull}`:
      return Response.json({
        title: "Fixture",
        body: "Test pull request",
        diff_url: "https://fixture.invalid/diff",
      });
    case `GET ${issue}/comments`:
    case `GET ${pull}/comments`:
    case `GET ${issue}/labels`:
      return Response.json([]);
    case `GET ${pull}/commits`:
      return Response.json([{ sha: process.env.BUILD_SOURCEVERSION }]);
    case "GET /diff":
      return new Response("");
    case `PATCH ${pull}`:
      assert.match(JSON.parse(options.body).title, /^.+ ◾ Fixture$/u);
      pending.delete("title");
      return Response.json({});
    case `POST ${issue}/comments`:
      assert.ok(JSON.parse(options.body).body);
      pending.delete("comment");
      return Response.json({ id: 1 }, { status: 201 });
    case `POST ${issue}/labels`:
      assert.ok(
        JSON.parse(options.body).labels.some((name) =>
          name.startsWith("pr-metrics-"),
        ),
      );
      pending.delete("labels");
      return Response.json([]);
    default:
      throw new Error(`Unexpected GitHub request: ${method} ${pathname}`);
  }
};

process.on("exit", () => {
  if (pending.size > 0) {
    console.error(`Missing PR updates: ${[...pending].join(", ")}`);
    process.exitCode = 1;
  } else if (!process.env.PRMETRICSTASKNODE) {
    console.log(
      `##vso[task.setvariable variable=PRMetricsTaskNode]${process.execPath}`,
    );
  }
});
