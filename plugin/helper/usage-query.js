#!/usr/bin/env node
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

import { normalizeSessionName } from "./core/session-name.js";
import { usageReport } from "./shared/usage/query.js";
import { normalizeTmuxSocketName } from "./tmux/socket-name.js";
import { rexRuntimeDirectory, sessionRuntimeDirectory, tmuxRuntimeDirectory } from "./usage/layout.js";

try {
  const { values } = parseArgs({
    options: {
      tz: { type: "string" },
      session: { type: "string" },
      tmux: { type: "string" },
      rex: { type: "boolean", default: false },
      "claude-limits": { type: "boolean", default: false },
      "no-codex-limits": { type: "boolean", default: false },
      "no-agy-limits": { type: "boolean", default: false },
      "limits-only": { type: "boolean", default: false },
      refresh: { type: "boolean", default: false },
    },
    allowPositionals: false,
  });
  const directory = fileURLToPath(new URL("..", import.meta.url));
  let runtimeDirectory;
  if (values.rex) {
    if (values.tmux !== undefined || values.session !== undefined) throw new Error("ambiguous runtime target");
    runtimeDirectory = rexRuntimeDirectory(directory);
  } else if (values.tmux !== undefined) {
    if (values.session !== undefined) throw new Error("ambiguous runtime target");
    const socket = normalizeTmuxSocketName(values.tmux);
    if (socket === null) throw new Error("invalid tmux socket");
    runtimeDirectory = tmuxRuntimeDirectory(directory, socket);
  } else {
    const session = normalizeSessionName(values.session ?? "");
    if (session === null) throw new Error("invalid session");
    runtimeDirectory = sessionRuntimeDirectory(directory, session);
  }
  const workerArgs = ["--config", runtimeDirectory, "--accounts", directory];
  console.log(JSON.stringify(usageReport({
    timeZone: values.tz,
    claudeLimits: values["claude-limits"],
    codexLimits: !values["no-codex-limits"],
    agyLimits: !values["no-agy-limits"],
    limitsOnly: values["limits-only"],
    forceRefresh: values.refresh,
    runtimeDirectory,
    accountDirectory: directory,
    worker: {
      path: fileURLToPath(new URL("./usage-worker.js", import.meta.url)),
      args: workerArgs,
      env: {},
    },
    limitsWorker: {
      path: fileURLToPath(new URL("./usage-limits-worker.js", import.meta.url)),
      args: workerArgs,
      env: {},
    },
  })));
} catch {
  console.error("usage-query: invalid query");
  process.exitCode = 1;
}
