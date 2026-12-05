#!/usr/bin/env node
import { parseArgs } from "node:util";
import { fileURLToPath } from "node:url";
import { usageReport } from "./usage/query.js";

try {
  const { values } = parseArgs({
    options: {
      tz: { type: "string" },
      "claude-limits": { type: "boolean", default: false },
      "no-codex-limits": { type: "boolean", default: false },
      "no-agy-limits": { type: "boolean", default: false },
      "limits-only": { type: "boolean", default: false },
      refresh: { type: "boolean", default: false },
    },
    allowPositionals: false,
  });
  const configDirectory = process.env.HERDR_PLUGIN_CONFIG_DIR;
  const socketEnv = process.env.HERDR_SOCKET_PATH ? { HERDR_SOCKET_PATH: process.env.HERDR_SOCKET_PATH } : {};
  console.log(JSON.stringify(usageReport({
    timeZone: values.tz,
    claudeLimits: values["claude-limits"],
    codexLimits: !values["no-codex-limits"],
    agyLimits: !values["no-agy-limits"],
    limitsOnly: values["limits-only"],
    forceRefresh: values.refresh,
    runtimeDirectory: configDirectory,
    accountDirectory: configDirectory,
    worker: {
      path: fileURLToPath(new URL("./usage-worker.js", import.meta.url)),
      args: ["--config", configDirectory],
      env: socketEnv,
    },
    limitsWorker: {
      path: fileURLToPath(new URL("./usage-limits-worker.js", import.meta.url)),
      args: ["--config", configDirectory],
      env: socketEnv,
    },
  })));
} catch {
  console.error("usage-query: invalid query");
  process.exitCode = 1;
}
