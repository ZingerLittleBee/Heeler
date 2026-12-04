import { spawn } from "node:child_process";
import { join } from "node:path";
import { cacheDirectory, readJSON, writeJSON, activeLock, reserveWorker, releaseWorker, processStart, refreshFailures } from "./cache.js";
import { reportFromSnapshot } from "./buckets.js";
import { checkpointCurrent } from "./checkpoint.js";
import { readUsageRuntime } from "./runtime-record.js";
import { programAccounts, readAccountFiles } from "./accounts.js";
import { accountSuggestions } from "./account-suggestions.js";
import { agentDirectories } from "./agent-directories.js";
import { ACCOUNT_PROGRAMS } from "./programs.js";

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

export function usageReport({ timeZone, claudeLimits, codexLimits = true, agyLimits = true, runtimeDirectory, accountDirectory, worker }) {
  if (!timeZone || !/^[A-Za-z_+-]+(?:\/[A-Za-z0-9_+-]+)*$/.test(timeZone)) {
    throw new Error("invalid time zone");
  }
  new Intl.DateTimeFormat("en", { timeZone }).format();
  const runtime = readUsageRuntime(runtimeDirectory);
  if (!runtime) return { version: 1, runtime: "missing" };
  const directory = cacheDirectory(runtime);
  const snapshot = readJSON(join(directory, "buckets.json"));
  const failures = refreshFailures(directory);
  const files = readAccountFiles(accountDirectory, ACCOUNT_PROGRAMS);
  const programs = Object.fromEntries(ACCOUNT_PROGRAMS.map(program => [program, programAccounts(runtime, files[program], program)]));
  const countedOf = program => programs[program].filter(account => account.state === "ok").map(account => account.id);
  const counted = countedOf("claude");
  const codexCounted = countedOf("codex");
  const agyCounted = countedOf("agy");
  const accountsChanged = !sameAccounts(snapshot?.countedAccounts, counted)
    || !sameAccounts(snapshot?.countedCodexAccounts ?? ["default"], codexCounted)
    || !sameAccounts(snapshot?.countedAgyAccounts ?? ["default"], agyCounted);
  const now = Date.now();
  const stale = !snapshot?.complete || !checkpointCurrent(snapshot?.checkpoint) || accountsChanged
    || snapshot?.breakdownsVersion !== 1 || !(now - Date.parse(snapshot.generatedAt) <= 60_000);
  let refreshing = false;
  let startFailed = false;
  try {
    refreshing = Boolean(activeLock(directory, now));
    if (!refreshing && !failures.paused && (stale
        || snapshot.limitsVersion !== 1
        || (codexLimits && (!snapshot.nextLimitsAt || now >= snapshot.nextLimitsAt))
        || (claudeLimits && (!snapshot.nextClaudeLimitsAt || now >= snapshot.nextClaudeLimitsAt))
        || (agyLimits && (!snapshot.nextAgyLimitsAt || now >= snapshot.nextAgyLimitsAt)))) {
      refreshing = startWorker(runtime, directory, claudeLimits, codexLimits, agyLimits, worker);
    }
  } catch {
    refreshing = false;
    startFailed = true;
  }
  const failed = failures.failing ? "The background refresh failed repeatedly."
    : startFailed && stale ? "The background refresh could not start." : null;
  const served = failed ? { ...snapshot, errors: { claude: failed, codex: failed, agy: failed,
    ...Object.fromEntries(counted.map(id => [`claude:${id}`, failed])),
    ...Object.fromEntries(codexCounted.map(id => [`codex:${id}`, failed])),
    ...Object.fromEntries(agyCounted.map(id => [`agy:${id}`, failed])), ...snapshot?.errors } } : snapshot;
  const suggestions = Object.fromEntries(ACCOUNT_PROGRAMS.map(program => {
    const candidates = snapshot?.[`${program}Candidates`];
    return [program, accountSuggestions({ agents: agentDirectories(runtime.stateDir, now, program), accounts: programs[program],
      ignored: files[program].ignored, candidates: Array.isArray(candidates) ? candidates : [] })];
  }));
  return reportFromSnapshot(served, timeZone, refreshing, now, claudeLimits, {
    accounts: programs.claude, suggestions: suggestions.claude, codexLimits, agyLimits,
    programs: {
      codex: { accounts: programs.codex, suggestions: suggestions.codex },
      agy: { accounts: programs.agy, suggestions: suggestions.agy },
    } });
}
