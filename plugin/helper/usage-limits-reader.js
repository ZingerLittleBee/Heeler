#!/usr/bin/env node

import { parseArgs } from "node:util";

import { readClaudeAccounts } from "./shared/usage/accounts.js";
import { answerAgyLimitsRequest } from "./shared/usage/agy-limits.js";
import { cacheDirectory } from "./shared/usage/cache.js";
import { answerClaudeLimitsRequest } from "./shared/usage/claude-limits.js";
import { readUsageRuntime } from "./shared/usage/runtime-record.js";

try {
  const { values } = parseArgs({
    options: { program: { type: "string" }, config: { type: "string" }, accounts: { type: "string" } },
    allowPositionals: false,
  });
  const runtime = readUsageRuntime(values.config);
  if (runtime && values.program === "agy") await answerAgyLimitsRequest(runtime, cacheDirectory(runtime));
  else if (runtime && values.program === "claude" && values.accounts) {
    await answerClaudeLimitsRequest(runtime, cacheDirectory(runtime), readClaudeAccounts(values.accounts, runtime));
  }
} catch {
  process.exitCode = 1;
}
