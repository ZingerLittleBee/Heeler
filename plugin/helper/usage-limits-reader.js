#!/usr/bin/env node

import { appendFileSync, rmSync } from "node:fs";
import { join } from "node:path";
import { parseArgs } from "node:util";

import { readClaudeAccounts } from "./shared/usage/accounts.js";
import { answerAgyLimitsRequest, keychainUsable, readAgyLimits } from "./shared/usage/agy-limits.js";
import { cacheDirectory, readJSON } from "./shared/usage/cache.js";
import { accountRuntime, answerClaudeLimitsRequest, failed, readClaudeLimits } from "./shared/usage/claude-limits.js";
import { limitsRuntimes } from "./shared/usage/limits-snapshot.js";
import { readUsageRuntime } from "./shared/usage/runtime-record.js";
import { BATCH_REQUEST, batchReadingFile } from "./usage/limits-desktop.js";

function appendLine(path, payload) {
  appendFileSync(path, `${JSON.stringify(payload)}\n`, { mode: 0o600 });
}

async function runBatch(runtime, directory, accountsDir, token) {
  const requestPath = join(directory, BATCH_REQUEST);
  const readingPath = join(directory, batchReadingFile(token));
  const request = readJSON(requestPath);
  rmSync(requestPath, { force: true });
  try {
    if (request?.token !== token) return;
    const keychainOk = process.platform === "darwin" ? await keychainUsable(runtime, directory) : true;
    const programRuntime = limitsRuntimes(runtime, directory);
    const tasks = [];

    if (request.agy) {
      tasks.push((async () => {
        try {
          const reading = await readAgyLimits(programRuntime.agy, directory, request.agy.version, { keychainOk });
          appendLine(readingPath, { token, kind: "agy", reading });
        } catch {
          appendLine(readingPath, { token, kind: "agy", reading: failed("requestFailed") });
        }
      })());
    }

    if (request.claude && Array.isArray(request.claude.accounts) && accountsDir) {
      const allowedAccounts = readClaudeAccounts(accountsDir, runtime);
      for (const entry of request.claude.accounts) {
        tasks.push((async () => {
          try {
            const account = allowedAccounts.find(candidate => candidate.state === "ok"
              && (entry.directory === null ? candidate.isDefault : !candidate.isDefault && candidate.directory === entry.directory));
            const reading = account
              ? await readClaudeLimits(accountRuntime(programRuntime.claude, account), directory, request.claude.version, { keychainOk })
              : failed("requestFailed");
            appendLine(readingPath, { token, kind: "claude", id: entry.id, reading });
          } catch {
            appendLine(readingPath, { token, kind: "claude", id: entry.id, reading: failed("requestFailed") });
          }
        })());
      }
    }

    await Promise.all(tasks);
  } finally {
    try { appendLine(readingPath, { token, kind: "done" }); } catch {}
  }
}

try {
  const { values } = parseArgs({
    options: {
      program: { type: "string" },
      config: { type: "string" },
      accounts: { type: "string" },
      batch: { type: "boolean", default: false },
      token: { type: "string" },
    },
    allowPositionals: false,
  });
  const runtime = readUsageRuntime(values.config);
  if (runtime && values.batch && typeof values.token === "string") {
    await runBatch(runtime, cacheDirectory(runtime), values.accounts, values.token);
  } else if (runtime && values.program === "agy") {
    await answerAgyLimitsRequest(runtime, cacheDirectory(runtime));
  } else if (runtime && values.program === "claude" && values.accounts) {
    await answerClaudeLimitsRequest(runtime, cacheDirectory(runtime), readClaudeAccounts(values.accounts, runtime));
  }
} catch {
  process.exitCode = 1;
}
