#!/usr/bin/env node
import { runLimitsWorker } from "./shared/usage/limits-worker.js";
import { readLimitsBatchInDesktop } from "./usage/limits-desktop.js";

try {
  await runLimitsWorker({
    readDesktopBatch: process.platform === "darwin" ? readLimitsBatchInDesktop : null,
  });
} catch {
  process.exitCode = 1;
}
