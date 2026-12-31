import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { join } from "node:path";
import {
  activeLimitsLock,
  activeLock,
  cacheDirectory,
  processStart,
  readJSON,
  refreshFailures,
  releaseLimitsWorker,
  releaseWorker,
  reserveLimitsWorker,
  reserveWorker,
  writeJSON,
} from "./cache.js";
import { reportFromSnapshot } from "./buckets.js";
import { expireLimitWindows } from "./codex-limits.js";
import { VERCEL_PROGRAM, vercelLimitsEnabled } from "./vercel-limits.js";
import { checkpointCurrent } from "./checkpoint.js";
import { readUsageRuntime } from "./runtime-record.js";
import { programAccounts, readAccountFiles } from "./accounts.js";
import { accountSuggestions } from "./account-suggestions.js";
import { agentDirectories } from "./agent-directories.js";
import { ACCOUNT_PROGRAMS, TOKEN_USAGE_PROGRAMS } from "./programs.js";
import {
  buildLimitsSnapshot,
  hasDueLimits,
  LIMITS_SNAPSHOT,
  normalizeLimits,
  overlayUsageLimits,
  readCodexFallback,
  registerRuntimeDirectory,
  writeLimitsPrefs,
  writeLimitsSnapshotFiles,
} from "./limits-snapshot.js";

const sameAccounts = (before, now) => Array.isArray(before) && before.length === now.length && now.every(id => before.includes(id));

function startWorker(runtime, directory, claudeLimits, codexLimits, agyLimits, worker) {
  const lock = reserveWorker(directory);
  if (!lock) return Boolean(activeLock(directory));
  try {
    const child = spawn(runtime.node, [
      worker.path,
      ...worker.args,
      "--lock-token",
      lock.token,
      ...(claudeLimits ? ["--claude-limits"] : []),
      ...(!codexLimits ? ["--no-codex-limits"] : []),
      ...(!agyLimits ? ["--no-agy-limits"] : []),
    ], {
      detached: true, stdio: "ignore", env: {
        ...Object.fromEntries(Object.entries(runtime.env).filter(([, value]) => typeof value === "string")),
        ...worker.env,
      },
    });
    child.on("error", () => { try { releaseWorker(directory, lock.token); } catch {} });
    if (!child.pid) throw new Error("The worker did not start.");
    lock.pid = child.pid;
    lock.processStart = processStart(child.pid);
    writeJSON(join(directory, "worker.lock"), lock);
    child.unref();
    return true;
  } catch (error) {
    try { releaseWorker(directory, lock.token); } catch {}
    throw error;
  }
}

function startLimitsWorker(runtime, directory, {
  claudeLimits, codexLimits, agyLimits, forceRefresh, dueProviders, onReserved, onLaunchFailed,
}, limitsWorker) {
  const lock = reserveLimitsWorker(directory);
  if (!lock) {
    const existing = activeLimitsLock(directory);
    return { started: Boolean(existing), providers: Array.isArray(existing?.providers) ? existing.providers : [] };
  }
  try {
    onReserved?.();
    const child = spawn(runtime.node, [
      limitsWorker.path,
      ...limitsWorker.args,
      "--lock-token",
      lock.token,
      ...(claudeLimits ? ["--claude-limits"] : []),
      ...(!codexLimits ? ["--no-codex-limits"] : []),
      ...(!agyLimits ? ["--no-agy-limits"] : []),
      ...(forceRefresh ? ["--refresh"] : []),
    ], {
      detached: true, stdio: "ignore", env: {
        ...Object.fromEntries(Object.entries(runtime.env).filter(([, value]) => typeof value === "string")),
        ...limitsWorker.env,
      },
    });
    child.on("error", () => { try { releaseLimitsWorker(directory, lock.token); } catch {} });
    if (!child.pid) throw new Error("The limits worker did not start.");
    lock.pid = child.pid;
    lock.processStart = processStart(child.pid);
    lock.providers = [...dueProviders];
    writeJSON(join(directory, "limits.lock"), lock);
    child.unref();
    return { started: true, providers: [...dueProviders] };
  } catch (error) {
    try { onLaunchFailed?.(); } catch {}
    try { releaseLimitsWorker(directory, lock.token); } catch {}
    throw error;
  }
}

function validateTimeZone(timeZone) {
  if (!timeZone || !/^[A-Za-z_+-]+(?:\/[A-Za-z0-9_+-]+)*$/.test(timeZone)) {
    throw new Error("invalid time zone");
  }
  new Intl.DateTimeFormat("en", { timeZone }).format();
}

export function usageReport({
  timeZone,
  claudeLimits = false,
  codexLimits = true,
  agyLimits = true,
  limitsOnly = false,
  forceRefresh = false,
  runtimeDirectory,
  accountDirectory,
  worker,
  limitsWorker,
}) {
  if (!limitsOnly || timeZone !== undefined) validateTimeZone(timeZone);
  const runtime = readUsageRuntime(runtimeDirectory);
  if (!runtime) return { version: 1, runtime: "missing" };
  const directory = cacheDirectory(runtime);
  const vercelLimits = vercelLimitsEnabled(accountDirectory);
  const now = Date.now();
  const files = readAccountFiles(accountDirectory, ACCOUNT_PROGRAMS);
  const programs = Object.fromEntries(ACCOUNT_PROGRAMS.map(program => [program, programAccounts(runtime, files[program], program)]));
  const prefs = writeLimitsPrefs(directory, { claude: claudeLimits, codex: codexLimits, agy: agyLimits }, now);
  const knownRuntimeDirs = registerRuntimeDirectory(directory, runtimeDirectory);
  const rawLimits = readJSON(join(directory, "limits.json")) || {};
  const normalizedLimits = normalizeLimits(rawLimits, programs);
  const codexFallback = readCodexFallback(directory);
  const snapshot = limitsOnly ? null : readJSON(join(directory, "buckets.json"));
  const failures = limitsOnly ? { paused: false, failing: false } : refreshFailures(directory);
  const due = hasDueLimits({
    limits: normalizedLimits,
    accountsByProgram: programs,
    claudeLimits,
    codexLimits,
    agyLimits,
    vercelLimits,
    forceRefresh,
    now,
    snapshot,
  });

  let limitsRefreshing = false;
  let refreshingProviders = [];
  const activeLimits = activeLimitsLock(directory, now);
  if (activeLimits) {
    limitsRefreshing = true;
    refreshingProviders = Array.isArray(activeLimits.providers) ? activeLimits.providers : [];
  } else if (due.anyDue && limitsWorker && !failures.paused) {
    try {
      const writeSnapshotState = (isRefreshing, providers) => {
        const persisted = buildLimitsSnapshot({
          limits: normalizedLimits,
          accountsByProgram: programs,
          codexFallback,
          prefs,
          now,
          vercelLimits,
          refreshingProviders: providers,
          limitsRefreshing: isRefreshing,
        });
        writeLimitsSnapshotFiles({ directory, runtimeDirectories: knownRuntimeDirs, snapshot: persisted });
      };
      const launched = startLimitsWorker(runtime, directory, {
        claudeLimits,
        codexLimits,
        agyLimits,
        forceRefresh,
        dueProviders: due.dueProviders,
        onReserved: () => writeSnapshotState(true, due.dueProviders),
        onLaunchFailed: () => writeSnapshotState(false, []),
      }, limitsWorker);
      limitsRefreshing = launched.started;
      refreshingProviders = launched.providers;
    } catch {
      limitsRefreshing = false;
      refreshingProviders = [];
    }
  }

  if (limitsOnly) {
    const response = buildLimitsSnapshot({
      limits: normalizedLimits,
      accountsByProgram: programs,
      codexFallback,
      prefs,
      now,
      claudeLimits,
      codexLimits,
      agyLimits,
      vercelLimits,
      refreshingProviders,
      limitsRefreshing,
    });
    if (!limitsRefreshing && !existsSync(join(runtimeDirectory, LIMITS_SNAPSHOT))) {
      const persisted = buildLimitsSnapshot({
        limits: normalizedLimits,
        accountsByProgram: programs,
        codexFallback,
        prefs,
        now,
        vercelLimits,
        refreshingProviders: [],
        limitsRefreshing: false,
      });
      writeLimitsSnapshotFiles({ directory, runtimeDirectories: knownRuntimeDirs, snapshot: persisted });
    }
    return response;
  }

  const countedOf = program => programs[program].filter(account => account.state === "ok").map(account => account.id);
  const counted = countedOf("claude");
  const codexCounted = countedOf("codex");
  const agyCounted = countedOf("agy");
  const accountsChanged = !sameAccounts(snapshot?.countedAccounts, counted)
    || !sameAccounts(snapshot?.countedCodexAccounts ?? ["default"], codexCounted)
    || !sameAccounts(snapshot?.countedAgyAccounts ?? ["default"], agyCounted);
  const stale = !snapshot?.complete || !checkpointCurrent(snapshot?.checkpoint) || accountsChanged
    || snapshot?.breakdownsVersion !== 1 || !(now - Date.parse(snapshot.generatedAt) <= 60_000);
  let transcriptRefreshing = false;
  let startFailed = false;
  try {
    transcriptRefreshing = Boolean(activeLock(directory, now));
    if (!transcriptRefreshing && !failures.paused && (stale || snapshot?.limitsVersion !== 1)) {
      transcriptRefreshing = startWorker(runtime, directory, claudeLimits, codexLimits, agyLimits, worker);
    }
  } catch {
    transcriptRefreshing = false;
    startFailed = true;
  }
  const refreshing = transcriptRefreshing || limitsRefreshing;
  const failed = failures.failing ? "The background refresh failed repeatedly."
    : startFailed && stale ? "The background refresh could not start." : null;
  const overlay = overlayUsageLimits(snapshot, normalizedLimits, codexFallback, programs);
  const withLimits = snapshot
    ? { ...snapshot, usageLimits: overlay.usageLimits }
    : failed ? {} : { usageLimits: overlay.usageLimits };
  const served = failed ? {
    ...withLimits,
    errors: {
      ...Object.fromEntries(TOKEN_USAGE_PROGRAMS.map(program => [program, failed])),
      ...Object.fromEntries(counted.map(id => [`claude:${id}`, failed])),
      ...Object.fromEntries(codexCounted.map(id => [`codex:${id}`, failed])),
      ...Object.fromEntries(agyCounted.map(id => [`agy:${id}`, failed])),
      ...snapshot?.errors,
    },
  } : withLimits;
  const suggestions = Object.fromEntries(ACCOUNT_PROGRAMS.map(program => {
    const candidates = snapshot?.[`${program}Candidates`];
    return [program, accountSuggestions({
      agents: agentDirectories(runtime.stateDir, now, program),
      accounts: programs[program],
      ignored: files[program].ignored,
      candidates: Array.isArray(candidates) ? candidates : [],
    })];
  }));
  const report = reportFromSnapshot(served, timeZone, refreshing, now, claudeLimits, {
    accounts: programs.claude,
    suggestions: suggestions.claude,
    codexLimits,
    agyLimits,
    programs: {
      codex: { accounts: programs.codex, suggestions: suggestions.codex },
      agy: { accounts: programs.agy, suggestions: suggestions.agy },
    },
  });
  const vercelReport = normalizedLimits.vercel?.report;
  if (vercelLimits && vercelReport !== null && typeof vercelReport === "object" && !Array.isArray(vercelReport)) {
    report.programs.push({
      program: VERCEL_PROGRAM,
      displayName: VERCEL_PROGRAM,
      capabilities: { tokenUsage: false, accounts: false, usageLimits: true },
      tokenUsage: { state: "noData" },
      usageLimits: expireLimitWindows(vercelReport, now),
    });
  }
  return refreshing ? { ...report, limitsRefreshing, refreshingProviders } : report;
}
