import { mkdirSync, readdirSync, rmSync } from "node:fs";
import { setPriority } from "node:os";
import { join } from "node:path";
import { parseArgs } from "node:util";
import { programAccounts, readAccountFiles } from "./accounts.js";
import { agyAtOrBefore, agyVersion, cacheAgyLimits, keychainUsable, readAgyLimits } from "./agy-limits.js";
import { activeLock, cacheDirectory, readJSON, releaseLimitsWorker, writeJSON } from "./cache.js";
import { accountRuntime, cacheClaudeLimits, claudeVersion, readClaudeLimits } from "./claude-limits.js";
import { codexAccountRuntime, codexLimitsWithFallback, readCodexLimits } from "./codex-limits.js";
import { agyExecutable } from "./runtime-record.js";
import {
  buildLimitsSnapshot,
  hasDueLimits,
  limitsRuntimes,
  normalizeLimits,
  overlayUsageLimits,
  readCodexFallback,
  readLimitsPrefs,
  readRuntimeDirectories,
  registerRuntimeDirectory,
  writeLimitsSnapshotFiles,
} from "./limits-snapshot.js";
import { ACCOUNT_PROGRAMS } from "./programs.js";
import { readUsageRuntime } from "./runtime-record.js";
import { VERCEL_PROGRAM, readVercelLimits, vercelLimitsEnabled } from "./vercel-limits.js";

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const unavailable = reason => ({ state: "unavailable", reason });

function syncBucketsWithLimits(directory, limits, codexFallback, accountsByProgram) {
  if (activeLock(directory)) return;
  const bucketsPath = join(directory, "buckets.json");
  const snapshot = readJSON(bucketsPath);
  if (!snapshot) return;
  const overlay = overlayUsageLimits(snapshot, limits, codexFallback, accountsByProgram);
  try {
    writeJSON(bucketsPath, {
      ...snapshot,
      limitsVersion: 1,
      usageLimits: overlay.usageLimits,
      nextLimitsAt: overlay.nextLimitsAt,
      nextClaudeLimitsAt: overlay.nextClaudeLimitsAt,
      nextAgyLimitsAt: overlay.nextAgyLimitsAt,
    });
  } catch {}
}

export async function refreshLimits({
  runtime,
  directory,
  configDirectory,
  accountDirectory,
  runtimeDirectories,
  claudeLimits = false,
  codexLimits = true,
  agyLimits = true,
  forceRefresh = false,
  readClaudeLimitsElsewhere = null,
  readAgyLimitsElsewhere = null,
  readDesktopBatch = null,
  readVercel = readVercelLimits,
  onHeartbeat = () => {},
  onProvidersChanged = () => {},
}) {
  mkdirSync(directory, { recursive: true, mode: 0o700 });
  try {
    for (const name of readdirSync(directory)) {
      if (/^limits\.json\..+\.tmp$/.test(name)) rmSync(join(directory, name), { force: true });
    }
  } catch {}
  const accountDir = accountDirectory ?? configDirectory;
  const vercelLimits = vercelLimitsEnabled(accountDir);
  const accountFiles = readAccountFiles(accountDir, ACCOUNT_PROGRAMS);
  const accountsByProgram = Object.fromEntries(
    ACCOUNT_PROGRAMS.map(program => [program, programAccounts(runtime, accountFiles[program], program)]),
  );
  const codexAddedOk = accountsByProgram.codex.filter(account => account.state === "ok" && !account.isDefault);
  const codexFallback = readCodexFallback(directory);
  const savedPrefs = readLimitsPrefs(directory);
  const prefs = {
    claude: savedPrefs.claude || claudeLimits,
    codex: savedPrefs.codex || codexLimits,
    agy: savedPrefs.agy || agyLimits,
  };
  const knownRuntimeDirs = Array.isArray(runtimeDirectories) && runtimeDirectories.length > 0
    ? [...new Set([...readRuntimeDirectories(directory), ...runtimeDirectories])]
    : registerRuntimeDirectory(directory, configDirectory);
  const programRuntime = limitsRuntimes(runtime, directory, knownRuntimeDirs);

  const limits = normalizeLimits(readJSON(join(directory, "limits.json")) || {}, accountsByProgram);
  const limitNow = Date.now();
  const due = hasDueLimits({
    limits,
    accountsByProgram,
    claudeLimits,
    codexLimits,
    agyLimits,
    vercelLimits,
    forceRefresh,
    now: limitNow,
  });

  const publishSnapshot = (inFlightSet, isRefreshing) => {
    const refreshingProviders = [...inFlightSet];
    onProvidersChanged(refreshingProviders);
    const snapshot = buildLimitsSnapshot({
      limits,
      accountsByProgram,
      codexFallback,
      prefs,
      now: Date.now(),
      vercelLimits,
      refreshingProviders,
      limitsRefreshing: isRefreshing,
    });
    writeLimitsSnapshotFiles({ directory, runtimeDirectories: knownRuntimeDirs, snapshot });
  };

  if (!due.anyDue) {
    publishSnapshot(new Set(), false);
    return limits;
  }

  const inFlight = new Set(due.dueProviders);
  if (due.dueCodexDefault) limits.codex = { ...limits.codex, nextAllowedAt: limitNow + 60_000 };
  for (const account of due.dueCodexAdded) {
    limits.codexAccounts[account.id] = { ...limits.codexAccounts[account.id], nextAllowedAt: limitNow + 60_000 };
  }
  for (const account of due.dueClaudeAccounts) {
    limits.claude[account.id] = { ...limits.claude[account.id], nextAllowedAt: limitNow + 60_000 };
  }
  if (due.dueAgy) limits.agy = { ...limits.agy, nextAllowedAt: limitNow + 60_000 };
  if (due.dueVercel) limits.vercel = { ...limits.vercel, nextAllowedAt: limitNow + 60_000 };
  writeJSON(join(directory, "limits.json"), limits);
  publishSnapshot(inFlight, true);

  let remainingCodex = (due.dueCodexDefault ? 1 : 0) + due.dueCodexAdded.length;
  let remainingClaude = due.dueClaudeAccounts.length;
  let remainingAgy = due.dueAgy ? 1 : 0;

  const commitProgress = () => {
    if (remainingCodex === 0) inFlight.delete("codex");
    if (remainingClaude === 0) inFlight.delete("claude");
    if (remainingAgy === 0) inFlight.delete("agy");
    if (codexLimits) {
      if (limits.codex && (limits.codex.service || limits.codex.report || (!inFlight.has("codex") && codexFallback.default))) {
        limits.codex.report = codexLimitsWithFallback(
          limits.codex.service || limits.codex.report || { state: "error", reason: "requestFailed" },
          codexFallback.default || undefined,
        );
      }
      for (const { id } of codexAddedOk) {
        const entry = limits.codexAccounts[id];
        if (entry && (entry.service || entry.report || (!inFlight.has("codex") && codexFallback.accounts[id]))) {
          entry.report = codexLimitsWithFallback(
            entry.service || entry.report || { state: "error", reason: "requestFailed" },
            codexFallback.accounts[id] || undefined,
          );
        }
      }
    }
    writeJSON(join(directory, "limits.json"), limits);
    onHeartbeat();
    publishSnapshot(inFlight, inFlight.size > 0);
  };

  const applyCodexDefault = service => {
    limits.codex = { service, nextAllowedAt: Date.now() + 60_000 };
    remainingCodex = Math.max(0, remainingCodex - 1);
    commitProgress();
  };

  const applyCodexAdded = (id, service) => {
    limits.codexAccounts[id] = { service, nextAllowedAt: Date.now() + 60_000 };
    remainingCodex = Math.max(0, remainingCodex - 1);
    commitProgress();
  };

  const applyClaudeReading = (id, reading) => {
    limits.claude[id] = cacheClaudeLimits(limits.claude[id], reading);
    remainingClaude = Math.max(0, remainingClaude - 1);
    commitProgress();
  };

  const applyAgyReading = reading => {
    limits.agy = cacheAgyLimits(limits.agy, reading);
    remainingAgy = Math.max(0, remainingAgy - 1);
    commitProgress();
  };

  const tasks = [];

  if (due.dueVercel) {
    tasks.push((async () => {
      const reading = await readVercel(programRuntime.fx, directory);
      limits.vercel = { report: reading, nextAllowedAt: Date.now() + 60_000 };
      inFlight.delete(VERCEL_PROGRAM);
      commitProgress();
    })());
  }

  if (due.dueCodexDefault) {
    tasks.push((async () => {
      const service = await readCodexLimits(programRuntime.codex, directory);
      applyCodexDefault(service);
    })());
  }

  for (const account of due.dueCodexAdded) {
    tasks.push((async () => {
      const service = await readCodexLimits(codexAccountRuntime(programRuntime.codex, account), directory);
      applyCodexAdded(account.id, service);
    })());
  }

  const hasDesktopWork = due.dueClaudeAccounts.length > 0 || due.dueAgy;
  if (hasDesktopWork && readDesktopBatch) {
    tasks.push((async () => {
      const [claudeVer, agyVer] = await Promise.all([
        due.dueClaudeAccounts.length > 0 ? claudeVersion(programRuntime.claude, directory, limits.claudeVersion) : Promise.resolve(null),
        due.dueAgy ? agyVersion(programRuntime.agy, directory, limits.agyVersion) : Promise.resolve(null),
      ]);
      if (due.dueClaudeAccounts.length > 0) limits.claudeVersion = claudeVer ?? undefined;
      if (due.dueAgy) limits.agyVersion = agyVer ?? undefined;

      const handledClaude = new Set();
      let handledAgy = false;

      const claudeHasBinary = typeof programRuntime.claude.claude === "string" && programRuntime.claude.claude.startsWith("/");
      const claudeTooOld = Array.isArray(claudeVer?.version)
        && (claudeVer.version[0] < 2
          || (claudeVer.version[0] === 2 && (claudeVer.version[1] < 1 || (claudeVer.version[1] === 1 && claudeVer.version[2] <= 12))));
      if (due.dueClaudeAccounts.length > 0 && (!claudeHasBinary || claudeTooOld)) {
        const earlyReason = !claudeHasBinary ? "programMissing" : "programTooOld";
        for (const account of due.dueClaudeAccounts) {
          handledClaude.add(account.id);
          applyClaudeReading(account.id, unavailable(earlyReason));
        }
      }

      const agyHasBinary = Boolean(agyExecutable(programRuntime.agy));
      const agyUsableVersion = Array.isArray(agyVer?.version) && !agyAtOrBefore(agyVer.version);
      if (due.dueAgy && (!agyHasBinary || !agyUsableVersion)) {
        handledAgy = true;
        applyAgyReading(unavailable(!agyHasBinary ? "programMissing" : "programTooOld"));
      }

      const pendingClaude = due.dueClaudeAccounts.filter(account => !handledClaude.has(account.id));
      const pendingAgy = due.dueAgy && !handledAgy;
      if (pendingClaude.length === 0 && !pendingAgy) return;

      const batchOutcome = await readDesktopBatch(runtime, directory, {
        configDirectory,
        accountsDirectory: accountDir,
        runtimes: programRuntime,
        claude: pendingClaude.length > 0 ? { version: claudeVer?.version ?? null, accounts: pendingClaude } : null,
        agy: pendingAgy ? { version: agyVer?.version ?? null } : null,
        onHeartbeat,
        onResult: item => {
          if (item.kind === "agy" && !handledAgy) {
            handledAgy = true;
            applyAgyReading(item.reading);
          } else if (item.kind === "claude" && typeof item.id === "string" && !handledClaude.has(item.id)) {
            handledClaude.add(item.id);
            applyClaudeReading(item.id, item.reading);
          }
        },
      });

      if (batchOutcome?.bootstrapFailed) {
        for (const account of pendingClaude) {
          if (!handledClaude.has(account.id)) {
            handledClaude.add(account.id);
            applyClaudeReading(account.id, unavailable("keychainUnavailable"));
          }
        }
        if (pendingAgy && !handledAgy) {
          handledAgy = true;
          applyAgyReading(unavailable("keychainUnavailable"));
        }
        return;
      }

      const fallbackTasks = [];
      const keychainOk = batchOutcome?.keychainOk;
      for (const account of pendingClaude) {
        if (handledClaude.has(account.id)) continue;
        fallbackTasks.push((async () => {
          const reading = await readClaudeLimits(accountRuntime(programRuntime.claude, account), directory, claudeVer?.version, { keychainOk });
          handledClaude.add(account.id);
          applyClaudeReading(account.id, reading);
        })());
      }
      if (pendingAgy && !handledAgy) {
        fallbackTasks.push((async () => {
          const reading = await readAgyLimits(programRuntime.agy, directory, agyVer?.version, { keychainOk });
          handledAgy = true;
          applyAgyReading(reading);
        })());
      }
      await Promise.all(fallbackTasks);
    })());
  } else {
    if (due.dueClaudeAccounts.length > 0) {
      tasks.push((async () => {
        const version = await claudeVersion(programRuntime.claude, directory, limits.claudeVersion);
        limits.claudeVersion = version ?? undefined;
        const uniqueFile = due.dueClaudeAccounts.length > 1;
        let cachedKeychainOk;
        const getKeychainOk = async () => {
          if (cachedKeychainOk === undefined) {
            cachedKeychainOk = process.platform === "darwin" ? await keychainUsable(runtime, directory) : true;
          }
          return cachedKeychainOk;
        };
        await Promise.all(due.dueClaudeAccounts.map(async account => {
          const elsewhere = readClaudeLimitsElsewhere ? await readClaudeLimitsElsewhere(programRuntime.claude, directory, version?.version, {
            account,
            configDirectory,
            accountsDirectory: accountDir,
            uniqueFile,
            onHeartbeat,
          }) : null;
          const reading = elsewhere ?? await readClaudeLimits(
            accountRuntime(programRuntime.claude, account),
            directory,
            version?.version,
            { keychainOk: process.platform === "darwin" ? await getKeychainOk() : true },
          );
          applyClaudeReading(account.id, reading);
        }));
      })());
    }

    if (due.dueAgy) {
      tasks.push((async () => {
        const agyVer = await agyVersion(programRuntime.agy, directory, limits.agyVersion);
        limits.agyVersion = agyVer ?? undefined;
        const elsewhere = readAgyLimitsElsewhere ? await readAgyLimitsElsewhere(programRuntime.agy, directory, agyVer?.version, {
          configDirectory,
          onHeartbeat,
        }) : null;
        const reading = elsewhere ?? await readAgyLimits(programRuntime.agy, directory, agyVer?.version);
        applyAgyReading(reading);
      })());
    }
  }

  await Promise.all(tasks);
  inFlight.clear();
  commitProgress();
  syncBucketsWithLimits(directory, limits, codexFallback, accountsByProgram);
  return limits;
}

export async function runLimitsWorker({
  readClaudeLimitsElsewhere = null,
  readAgyLimitsElsewhere = null,
  readDesktopBatch = null,
} = {}) {
  const { values } = parseArgs({
    options: {
      config: { type: "string" },
      accounts: { type: "string" },
      "lock-token": { type: "string" },
      "claude-limits": { type: "boolean", default: false },
      "no-codex-limits": { type: "boolean", default: false },
      "no-agy-limits": { type: "boolean", default: false },
      refresh: { type: "boolean", default: false },
    },
  });
  try { setPriority(10); } catch {}
  const runtime = readUsageRuntime(values.config);
  if (!runtime) return;
  const directory = cacheDirectory(runtime);
  const lockPath = join(directory, "limits.lock");
  let lock;
  for (let i = 0; i < 500; i++) {
    lock = readJSON(lockPath);
    if (lock?.token !== values["lock-token"]) return;
    if (lock.pid === process.pid) break;
    await sleep(2);
  }
  if (lock?.pid !== process.pid) return;

  const writeLock = providers => {
    if (readJSON(lockPath)?.token !== lock.token) return;
    lock.heartbeat = Date.now();
    if (providers !== undefined) lock.providers = providers;
    try { writeJSON(lockPath, lock); } catch {}
  };
  const maintainHeartbeat = () => {
    if (Date.now() - lock.heartbeat >= 1000) writeLock();
  };

  try {
    await refreshLimits({
      runtime,
      directory,
      configDirectory: values.config,
      accountDirectory: values.accounts ?? values.config,
      claudeLimits: values["claude-limits"],
      codexLimits: !values["no-codex-limits"],
      agyLimits: !values["no-agy-limits"],
      forceRefresh: values.refresh,
      readClaudeLimitsElsewhere,
      readAgyLimitsElsewhere,
      readDesktopBatch,
      onHeartbeat: maintainHeartbeat,
      onProvidersChanged: providers => writeLock(providers),
    });
  } finally {
    releaseLimitsWorker(directory, values["lock-token"]);
  }
}
