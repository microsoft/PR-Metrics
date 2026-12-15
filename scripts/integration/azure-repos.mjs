/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import { once } from "node:events";
import { createServer } from "node:http";
import { text } from "node:stream/consumers";

const git = "/Project/_apis/git";
const repository = "11111111-1111-4111-8111-111111111111";
const pullRequest = `${git}/repositories/${repository}/pullRequests/42`;
const template =
  "{project}/_apis/git/repositories/{repositoryId}/pullRequests/{pullRequestId}";

// The SDK looks up each route by resource ID before it sends the request.
const location = (id, routeTemplate) => ({
  id,
  routeTemplate,
  releasedVersion: "7.1",
  maxVersion: "7.2",
  resourceVersion: 2,
});

const gitRoutes = [
  location(
    "01a46dea-7d46-4d40-bc84-319e7c260d99",
    "{project}/_apis/git/pullRequests/{pullRequestId}",
  ),
  location("9946fd70-0d40-406e-b686-b4744cbbcc37", template),
  location(
    "f22387e3-984e-4c52-9c6d-fbb8f14c812d",
    `${template}/labels/{labelIdOrName}`,
  ),
  location(
    "ab6e2e5d-a0b7-4153-b64a-a4efe0d49449",
    `${template}/threads/{threadId}`,
  ),
  location(
    "965a3ec7-5ed8-455a-bdcb-835a5ea7fe7b",
    `${template}/threads/{threadId}/comments/{commentId}`,
  ),
];

const list = (value) => ({ count: value.length, value });
const details = ({ title, description }) => ({ title, description });

const mutate = (state, method, path, body, nextThreadId) => {
  if (
    method === "PATCH" &&
    path === pullRequest &&
    (typeof body.title === "string" || typeof body.description === "string")
  ) {
    state.title = body.title ?? state.title;
    state.description = body.description ?? state.description;
    return details(state);
  }

  if (
    method === "POST" &&
    path === `${pullRequest}/labels` &&
    typeof body.name === "string"
  ) {
    if (!state.labels.includes(body.name)) {
      state.labels.push(body.name);
    }

    return body;
  }

  if (method === "DELETE" && path.startsWith(`${pullRequest}/labels/`)) {
    const name = decodeURIComponent(
      path.slice(`${pullRequest}/labels/`.length),
    );
    const index = state.labels.indexOf(name);
    if (index !== -1) {
      state.labels.splice(index, 1);
      return;
    }
  }

  if (
    method === "POST" &&
    path === `${pullRequest}/threads` &&
    typeof body.comments?.[0]?.content === "string" &&
    [1, 4].includes(body.status)
  ) {
    const thread = {
      id: nextThreadId(),
      comments: body.comments.map(({ content }, index) => ({
        id: index + 1,
        content,
      })),
      status: body.status,
      threadContext: body.threadContext ?? null,
    };
    state.threads.push(thread);
    return thread;
  }

  for (const thread of state.threads) {
    const threadPath = `${pullRequest}/threads/${thread.id}`;
    if (
      method === "PATCH" &&
      path === threadPath &&
      [1, 4].includes(body.status)
    ) {
      thread.status = body.status;
      return thread;
    }

    const comment = thread.comments.find(
      ({ id }) => path === `${threadPath}/comments/${id}`,
    );
    if (!comment || comment.isDeleted) {
      continue;
    }

    if (method === "PATCH" && typeof body.content === "string") {
      comment.content = body.content;
      return comment;
    }

    if (method === "DELETE") {
      // Keep a deleted root in place so a reply cannot become the root.
      comment.isDeleted = true;
      delete comment.content;
      if (thread.comments.every(({ isDeleted }) => isDeleted)) {
        state.threads.splice(state.threads.indexOf(thread), 1);
      }

      return;
    }
  }

  throw new Error("Unexpected mutation");
};

export const startAzureRepos = async () => {
  const state = {
    title: "Fixture",
    description: "",
    labels: [],
    threads: [],
    writes: [],
    denied: false,
    errors: [],
  };

  let lastThreadId = 0;
  const nextThreadId = () => {
    lastThreadId =
      Math.max(lastThreadId, ...state.threads.map(({ id }) => id)) + 1;
    return lastThreadId;
  };

  const server = createServer(async (request, response) => {
    const { method } = request;
    const path = new URL(request.url, url).pathname;
    const send = (value, status = 200) => {
      response.writeHead(status, { "Content-Type": "application/json" });
      response.end(JSON.stringify(value));
    };

    try {
      if (method === "OPTIONS" && path === "/_apis/Location") {
        return send(
          list([
            location(
              "e81700f7-3be2-46de-8624-2eb35882fcaa",
              "_apis/resourceAreas",
            ),
          ]),
        );
      }

      if (method === "GET" && path === "/_apis/resourceAreas") {
        return send(
          list([
            { id: "4e080c62-fa21-4fbc-8fef-2a10a2b38049", locationUrl: url },
          ]),
        );
      }

      if (method === "OPTIONS" && path === "/_apis/git") {
        return send(list(gitRoutes));
      }

      if (state.denied && method === "GET" && path.startsWith(`${git}/`)) {
        return send({ message: "Forbidden" }, 403);
      }

      if (method === "GET" && path === `${git}/pullRequests/42`) {
        return send(details(state));
      }

      if (method === "GET" && path === `${pullRequest}/labels`) {
        return send(list(state.labels.map((name) => ({ name }))));
      }

      if (method === "GET" && path === `${pullRequest}/threads`) {
        return send(list(state.threads));
      }

      if (["POST", "PATCH", "DELETE"].includes(method)) {
        const body = JSON.parse((await text(request)) || "null");
        const result = mutate(state, method, path, body, nextThreadId);
        state.writes.push({ method, path, body });
        return send(result, result === undefined ? 204 : 200);
      }

      throw new Error("Unexpected request");
    } catch (error) {
      const message = `${method} ${path}: ${error.message}`;
      state.errors.push(message);
      send({ message }, 400);
    }
  });

  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const url = `http://127.0.0.1:${server.address().port}/`;
  const close = async () => {
    server.close();
    await once(server, "close");
  };

  return { url, state, close };
};
