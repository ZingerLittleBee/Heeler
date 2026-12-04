#!/usr/bin/env node
// The Helper's Usage worker, which its query starts detached.

import { runUsageWorker } from "./shared/usage/worker.js";
import { readAgyLimitsInDesktop, readClaudeLimitsInDesktop } from "./usage/limits-desktop.js";

try {
  await runUsageWorker({
    readClaudeLimitsElsewhere: process.platform === "darwin" ? readClaudeLimitsInDesktop : null,
    readAgyLimitsElsewhere: process.platform === "darwin" ? readAgyLimitsInDesktop : null,
  });
} catch {
  process.exitCode = 1;
}
