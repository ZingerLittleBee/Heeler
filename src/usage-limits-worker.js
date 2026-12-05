#!/usr/bin/env node
import { readAgyLimitsInServer } from "./usage/agy-limits-server.js";
import { readClaudeLimitsInServer } from "./usage/claude-limits-server.js";
import { runLimitsWorker } from "./usage/limits-worker.js";

try {
  await runLimitsWorker({
    readClaudeLimitsElsewhere: process.platform === "darwin"
      ? (runtime, directory, version, options) => readClaudeLimitsInServer(runtime, directory, version, {
        ...options, socketPath: process.env.HERDR_SOCKET_PATH })
      : null,
    readAgyLimitsElsewhere: process.platform === "darwin"
      ? (runtime, directory, version, options) => readAgyLimitsInServer(runtime, directory, version, {
        ...options, socketPath: process.env.HERDR_SOCKET_PATH })
      : null,
  });
} catch {
  process.exitCode = 1;
}
