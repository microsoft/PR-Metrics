/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import {
  type IncomingMessage,
  type ServerResponse,
  createServer,
} from "node:http";
import { once } from "node:events";
import { text } from "node:stream/consumers";

const git = "/Project/_apis/git";
const repository = "11111111-1111-4111-8111-111111111111";
const pullRequest = `${git}/repositories/${repository}/pullRequests/42`;
const template =
  "{project}/_apis/git/repositories/{repositoryId}/pullRequests/{pullRequestId}";

interface FilePosition {
  line: number;
  offset: number;
}

interface ThreadContext {
  filePath: string;
  leftFileStart?: FilePosition;
  rightFileStart?: FilePosition;
}

interface AzureComment {
  content?: string;
  id: number;
  isDeleted?: boolean;
}

interface Thread {
  comments: AzureComment[];
  id: number;
  status: number;
  threadContext: ThreadContext | null;
}

export interface AzureState {
  denied: boolean;
  description: string;
  errors: string[];
  labels: string[];
  threads: Thread[];
  title: string;
  writes: { body: unknown; method: string; path: string }[];
}

interface AzureMutation {
  comments?: { content: string }[];
  content?: string;
  description?: string;
  name?: string;
  status?: number;
  threadContext?: ThreadContext;
  title?: string;
}

interface AzureServer {
  close: () => Promise<void>;
  state: AzureState;
  url: string;
}

// The SDK looks up each route by resource ID before it sends the request.
const location = (
  id: string,
  routeTemplate: string,
): {
  id: string;
  maxVersion: string;
  releasedVersion: string;
  resourceVersion: number;
  routeTemplate: string;
} => ({
  id,
  maxVersion: "7.2",
  releasedVersion: "7.1",
  resourceVersion: 2,
  routeTemplate,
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

const list = <T>(value: T[]): { count: number; value: T[] } => ({
  count: value.length,
  value,
});
const details = ({
  description,
  title,
}: AzureState): Pick<AzureState, "description" | "title"> => ({
  description,
  title,
});

// Save writes in memory so the next run sees the PR as the previous run left it.
const mutate = (
  state: AzureState,
  method: string,
  path: string,
  body: AzureMutation,
  nextThreadId: () => number,
): unknown => {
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
      return undefined;
    }
  }

  if (
    method === "POST" &&
    path === `${pullRequest}/threads` &&
    typeof body.comments?.[0]?.content === "string" &&
    (body.status === 1 || body.status === 4)
  ) {
    const thread = {
      comments: body.comments.map(({ content }, index) => ({
        content,
        id: index + 1,
      })),
      id: nextThreadId(),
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
      (body.status === 1 || body.status === 4)
    ) {
      thread.status = body.status;
      return thread;
    }

    const comment = thread.comments.find(
      ({ id }) => path === `${threadPath}/comments/${id}`,
    );
    if (!comment || comment.isDeleted === true) {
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
      if (thread.comments.every(({ isDeleted }) => isDeleted === true)) {
        state.threads.splice(state.threads.indexOf(thread), 1);
      }

      return undefined;
    }
  }

  throw new Error("Unexpected mutation");
};

// Use a loopback server so the real Azure Repos SDK can perform route discovery and send HTTP requests.
export const startAzureRepos = async (): Promise<AzureServer> => {
  const state: AzureState = {
    denied: false,
    description: "",
    errors: [],
    labels: [],
    threads: [],
    title: "Fixture",
    writes: [],
  };

  // Do not reuse a thread ID after deletion; later assertions distinguish old and new threads.
  let lastThreadId = 0;
  const nextThreadId = (): number => {
    lastThreadId =
      Math.max(lastThreadId, ...state.threads.map(({ id }) => id)) + 1;
    return lastThreadId;
  };

  const handle = async (
    request: IncomingMessage,
    response: ServerResponse,
    url: string,
  ): Promise<void> => {
    const method = request.method ?? "";
    const path = new URL(request.url ?? "", url).pathname;
    const send = (value: unknown, status = 200): void => {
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
        const body = JSON.parse((await text(request)) || "{}") as AzureMutation;
        const result = mutate(state, method, path, body, nextThreadId);
        state.writes.push({ body, method, path });
        return send(result, result === undefined ? 204 : 200);
      }

      throw new Error("Unexpected request");
    } catch (error) {
      const message = `${method} ${path}: ${error instanceof Error ? error.message : String(error)}`;
      state.errors.push(message);
      return send({ message }, 400);
    }
  };
  let url = "";
  const server = createServer((request, response) => {
    handle(request, response, url).catch((error: unknown) => {
      state.errors.push(String(error));
      response.destroy();
    });
  });

  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const address = server.address();
  if (address === null || typeof address === "string") {
    throw new Error("Fixture server did not bind to a TCP port.");
  }
  url = `http://127.0.0.1:${address.port}/`;
  const close = async (): Promise<void> => {
    server.close();
    await once(server, "close");
  };

  return { close, state, url };
};
