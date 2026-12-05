#!/usr/bin/env node
import { runUsageWorker } from "./shared/usage/worker.js";

try {
  await runUsageWorker();
} catch {
  process.exitCode = 1;
}
