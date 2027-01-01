import { existsSync, mkdirSync } from "node:fs";
import { isAbsolute, join } from "node:path";
import { cacheDirectory, readJSON, writeJSON } from "./cache.js";
import { claudeLimitsEntries, nextClaudeRead } from "./claude-limits.js";
import { codexLimitsEntries, codexLimitsWithFallback, expireLimitWindows, nextCodexRead } from "./codex-limits.js";
import { nextAgyRead } from "./agy-limits.js";
import { agyExecutable, executableOnPath, readUsageRuntime } from "./runtime-record.js";
import { VERCEL_PROGRAM } from "./vercel-limits.js";

export const LIMITS_SNAPSHOT = "limits-snapshot.json";
export const LIMITS_PREFS = "limits-prefs.json";
export const CODEX_FALLBACK = "codex-fallback.json";
export const RUNTIME_DIRS = "runtime-dirs.json";

const DEFAULT_PREFS = { claude: false, codex: true, agy: true };
const MAX_RUNTIME_DIRS = 16;

const object = value => value !== null && typeof value === "object" && !Array.isArray(value);

export function readLimitsPrefs(directory) {
  const saved = readJSON(join(directory, LIMITS_PREFS));
  if (!object(saved)) return { ...DEFAULT_PREFS, updatedAt: 0 };
  return {
    claude: typeof saved.claude === "boolean" ? saved.claude : DEFAULT_PREFS.claude,
    codex: typeof saved.codex === "boolean" ? saved.codex : DEFAULT_PREFS.codex,
    agy: typeof saved.agy === "boolean" ? saved.agy : DEFAULT_PREFS.agy,
    updatedAt: Number.isFinite(saved.updatedAt) ? saved.updatedAt : 0,
  };
}

export function writeLimitsPrefs(directory, prefs, now = Date.now()) {
  const next = {
    claude: Boolean(prefs.claude),
    codex: Boolean(prefs.codex),
    agy: Boolean(prefs.agy),
  };
  const previous = readLimitsPrefs(directory);
  const changed = previous.claude !== next.claude || previous.codex !== next.codex || previous.agy !== next.agy;
  if (!changed && now - previous.updatedAt < 60_000) return { ...next, updatedAt: previous.updatedAt };
  try {
    mkdirSync(directory, { recursive: true, mode: 0o700 });
    writeJSON(join(directory, LIMITS_PREFS), { version: 1, ...next, updatedAt: now });
  } catch {}
  return { ...next, updatedAt: now };
}

export function readCodexFallback(directory) {
  const saved = readJSON(join(directory, CODEX_FALLBACK));
  if (!object(saved)) return { default: null, accounts: {} };
  return {
    default: object(saved.default) ? saved.default : null,
    accounts: object(saved.accounts) ? saved.accounts : {},
  };
}

export function writeCodexFallback(directory, fallback) {
  const normalized = {
    default: object(fallback?.default) ? fallback.default : null,
    accounts: object(fallback?.accounts) ? fallback.accounts : {},
  };
  const previous = readJSON(join(directory, CODEX_FALLBACK));
  if (JSON.stringify(previous) === JSON.stringify(normalized)) return;
  try {
    mkdirSync(directory, { recursive: true, mode: 0o700 });
    writeJSON(join(directory, CODEX_FALLBACK), normalized);
  } catch {}
}

export function codexFallbackFromFileStates(fileStates, addedCodexAccounts) {
  const latestFor = accountID => Object.values(fileStates)
    .filter(file => file.program === "codex" && file.account === accountID)
    .map(file => file.carry?.latestLimits)
    .filter(reading => reading?.windows?.length)
    .sort((a, b) => b.observedAt.localeCompare(a.observedAt))[0] ?? null;
  const accounts = {};
  for (const { id } of addedCodexAccounts) {
    const reading = latestFor(id);
    if (reading) accounts[id] = reading;
  }
  return { default: latestFor(undefined), accounts };
}

export function readRuntimeDirectories(directory) {
  const saved = readJSON(join(directory, RUNTIME_DIRS));
  if (!Array.isArray(saved)) return [];
  return saved.filter(item => typeof item === "string" && isAbsolute(item));
}

export function registerRuntimeDirectory(directory, runtimeDirectory) {
  const existing = readRuntimeDirectories(directory);
  if (typeof runtimeDirectory !== "string" || !isAbsolute(runtimeDirectory)) return existing;
  if (existing.includes(runtimeDirectory)) return existing;
  const updated = [...existing.filter(item => existsSync(item)), runtimeDirectory].slice(-MAX_RUNTIME_DIRS);
  try {
    mkdirSync(directory, { recursive: true, mode: 0o700 });
    writeJSON(join(directory, RUNTIME_DIRS), updated);
  } catch {}
  return updated;
}

const hasProgram = {
  claude: runtime => typeof runtime.claude === "string" && isAbsolute(runtime.claude),
  codex: runtime => typeof runtime.codex === "string" && isAbsolute(runtime.codex),
  agy: runtime => Boolean(agyExecutable(runtime)),
  fx: runtime => Boolean(executableOnPath("fx", runtime.env?.PATH)),
};

export function limitsRuntimes(runtime, directory, runtimeDirectories = readRuntimeDirectories(directory)) {
  let siblings;
  const runtimeFor = program => {
    if (hasProgram[program](runtime)) return runtime;
    siblings ??= runtimeDirectories
      .map(readUsageRuntime)
      .filter(sibling => sibling && cacheDirectory(sibling) === directory)
      .sort((a, b) => String(b.recordedAt ?? "").localeCompare(String(a.recordedAt ?? "")));
    return siblings.find(hasProgram[program]) ?? runtime;
  };
  return { claude: runtimeFor("claude"), codex: runtimeFor("codex"), agy: runtimeFor("agy"), fx: runtimeFor("fx") };
}

export function effectiveCodexReport(entry, fallback) {
  if (entry?.service || entry?.report) {
    return codexLimitsWithFallback(entry.service || entry.report, fallback || undefined);
  }
  return fallback || undefined;
}

export function normalizeLimits(raw, accountsByProgram) {
  const limits = object(raw) ? { ...raw } : {};
  const claudeOk = accountsByProgram.claude.filter(account => account.state === "ok");
  const codexAddedOk = accountsByProgram.codex.filter(account => account.state === "ok" && !account.isDefault);
  limits.claude = claudeLimitsEntries(limits.claude, claudeOk);
  limits.codexAccounts = codexLimitsEntries(limits.codexAccounts, codexAddedOk);
  if (!object(limits.codex)) limits.codex = undefined;
  if (!object(limits.agy)) limits.agy = undefined;
  if (Object.hasOwn(limits, "vercel") && !object(limits.vercel)) limits.vercel = undefined;
  return limits;
}

export function hasDueLimits({ limits, accountsByProgram, claudeLimits, codexLimits, agyLimits, vercelLimits = false, forceRefresh = false, now = Date.now(), snapshot = null }) {
  const claudeOk = accountsByProgram.claude.filter(account => account.state === "ok");
  const codexAddedOk = accountsByProgram.codex.filter(account => account.state === "ok" && !account.isDefault);
  const dueCodexDefault = Boolean(codexLimits)
    && (forceRefresh || (
      limits.codex
        ? !Number.isFinite(limits.codex.nextAllowedAt) || now >= limits.codex.nextAllowedAt
        : !(Number.isFinite(snapshot?.nextLimitsAt) && now < snapshot.nextLimitsAt)
    ));
  const dueCodexAdded = codexLimits ? codexAddedOk.filter(account => {
    const entry = limits.codexAccounts?.[account.id];
    return forceRefresh || !Number.isFinite(entry?.nextAllowedAt) || now >= entry.nextAllowedAt;
  }) : [];
  const dueClaudeAccounts = claudeLimits ? claudeOk.filter(account => {
    const entry = limits.claude?.[account.id];
    if (forceRefresh) return true;
    if (entry) return !Number.isFinite(entry.nextAllowedAt) || now >= entry.nextAllowedAt;
    return !(Number.isFinite(snapshot?.nextClaudeLimitsAt) && now < snapshot.nextClaudeLimitsAt);
  }) : [];
  const dueAgy = Boolean(agyLimits)
    && (forceRefresh || (
      limits.agy
        ? !Number.isFinite(limits.agy.nextAllowedAt) || now >= limits.agy.nextAllowedAt
        : !(Number.isFinite(snapshot?.nextAgyLimitsAt) && now < snapshot.nextAgyLimitsAt)
    ));
  const dueVercel = Boolean(vercelLimits)
    && (forceRefresh || !Number.isFinite(limits.vercel?.nextAllowedAt) || now >= limits.vercel.nextAllowedAt);
  const dueProviders = [];
  if (dueClaudeAccounts.length > 0) dueProviders.push("claude");
  if (dueCodexDefault || dueCodexAdded.length > 0) dueProviders.push("codex");
  if (dueAgy) dueProviders.push("agy");
  if (dueVercel) dueProviders.push(VERCEL_PROGRAM);
  return {
    dueCodexDefault,
    dueCodexAdded,
    dueClaudeAccounts,
    dueAgy,
    dueVercel,
    dueProviders,
    anyDue: dueProviders.length > 0,
  };
}

export function overlayUsageLimits(snapshot, rawLimits, codexFallback, accountsByProgram) {
  const limits = normalizeLimits(rawLimits, accountsByProgram);
  const claudeOk = accountsByProgram.claude.filter(account => account.state === "ok");
  const codexAddedOk = accountsByProgram.codex.filter(account => account.state === "ok" && !account.isDefault);
  const previous = snapshot?.usageLimits || {};
  const codexDefault = effectiveCodexReport(limits.codex, codexFallback?.default) ?? previous.codex;
  const claudeAccounts = Object.fromEntries(claudeOk.map(({ id }) => [
    id,
    limits.claude[id]?.report ?? previous.claudeAccounts?.[id] ?? (id === "default" ? previous.claude : undefined),
  ]));
  const codexAccounts = Object.fromEntries(codexAddedOk.map(({ id }) => [
    id,
    effectiveCodexReport(limits.codexAccounts[id], codexFallback?.accounts?.[id]) ?? previous.codexAccounts?.[id],
  ]));
  const agy = limits.agy?.report ?? previous.agy;
  const usageLimits = {
    codex: codexDefault,
    claude: claudeAccounts.default,
    agy,
    claudeAccounts,
    codexAccounts,
  };
  return {
    usageLimits,
    nextLimitsAt: nextCodexRead(limits, codexAddedOk),
    nextClaudeLimitsAt: nextClaudeRead(limits.claude, claudeOk),
    nextAgyLimitsAt: nextAgyRead(limits.agy),
  };
}

export function buildLimitsPrograms({
  limits,
  accountsByProgram,
  codexFallback,
  now = Date.now(),
  claudeLimits = false,
  codexLimits = true,
  agyLimits = true,
  vercelLimits = false,
  refreshingProviders = [],
  limitsRefreshing = false,
}) {
  const normalized = normalizeLimits(limits, accountsByProgram);
  const refreshingSet = new Set(refreshingProviders);
  const resolveReading = (program, reading) => {
    if (reading) return expireLimitWindows(reading, now);
    if (refreshingSet.has(program) || limitsRefreshing) return { state: "unavailable", reason: "notReadYet" };
    return { state: "error", reason: "requestFailed" };
  };
  const claudeOf = reading => claudeLimits ? resolveReading("claude", reading) : { state: "disabled" };
  const codexOf = reading => codexLimits ? resolveReading("codex", reading) : { state: "disabled" };
  const agyOf = (reading, isDefault = true) => !agyLimits
    ? { state: "disabled" }
    : isDefault ? resolveReading("agy", reading) : { state: "unavailable", reason: "singleSignIn" };

  const claudeDefault = normalized.claude.default?.report;
  const claude = {
    program: "claude",
    usageLimits: claudeOf(claudeDefault),
    accounts: accountsByProgram.claude.map(({ id, isDefault, name, directory, state }) => {
      if (state !== "ok") return { id, isDefault, name, directory, state };
      return {
        id, isDefault, name, directory, state,
        usageLimits: claudeOf(normalized.claude[id]?.report ?? (isDefault ? claudeDefault : undefined)),
      };
    }),
  };

  const codexDefault = effectiveCodexReport(normalized.codex, codexFallback?.default);
  const codex = {
    program: "codex",
    usageLimits: codexOf(codexDefault),
    accounts: accountsByProgram.codex.map(({ id, isDefault, name, directory, state }) => {
      if (state !== "ok") return { id, isDefault, name, directory, state };
      const reading = isDefault
        ? codexDefault
        : effectiveCodexReport(normalized.codexAccounts[id], codexFallback?.accounts?.[id]);
      return { id, isDefault, name, directory, state, usageLimits: codexOf(reading) };
    }),
  };

  const agyDefault = normalized.agy?.report;
  const agy = {
    program: "agy",
    usageLimits: agyOf(agyDefault, true),
    accounts: accountsByProgram.agy.map(({ id, isDefault, name, directory, state }) => {
      if (state !== "ok") return { id, isDefault, name, directory, state };
      return { id, isDefault, name, directory, state, usageLimits: agyOf(agyDefault, isDefault) };
    }),
  };

  const programs = [claude, codex, agy];
  const vercelReport = normalized.vercel?.report;
  if (vercelLimits && object(vercelReport)) {
    programs.push({ program: VERCEL_PROGRAM, usageLimits: expireLimitWindows(vercelReport, now) });
  }
  return programs;
}

export function buildLimitsSnapshot({
  limits,
  accountsByProgram,
  codexFallback,
  prefs,
  now = Date.now(),
  claudeLimits,
  codexLimits,
  agyLimits,
  vercelLimits = false,
  refreshingProviders = [],
  limitsRefreshing = false,
}) {
  const effectivePrefs = {
    claude: Boolean(prefs?.claude),
    codex: Boolean(prefs?.codex),
    agy: Boolean(prefs?.agy),
  };
  const showClaude = typeof claudeLimits === "boolean"
    ? claudeLimits
    : effectivePrefs.claude || Boolean(limits?.claude?.default?.report);
  const showCodex = typeof codexLimits === "boolean"
    ? codexLimits
    : effectivePrefs.codex || Boolean(limits?.codex?.report || limits?.codex?.service);
  const showAgy = typeof agyLimits === "boolean"
    ? agyLimits
    : effectivePrefs.agy || Boolean(limits?.agy?.report);
  const programs = buildLimitsPrograms({
    limits,
    accountsByProgram,
    codexFallback,
    now,
    claudeLimits: showClaude,
    codexLimits: showCodex,
    agyLimits: showAgy,
    vercelLimits,
    refreshingProviders,
    limitsRefreshing,
  });
  return {
    version: 1,
    runtime: "recorded",
    generatedAt: new Date(now).toISOString(),
    limitsRefreshing: Boolean(limitsRefreshing),
    refreshingProviders: [...refreshingProviders],
    prefs: effectivePrefs,
    programs,
  };
}

export function writeLimitsSnapshotFiles({ directory, runtimeDirectories = [], snapshot }) {
  const targets = new Set();
  if (typeof directory === "string" && isAbsolute(directory)) targets.add(directory);
  for (const dir of runtimeDirectories) {
    if (typeof dir === "string" && isAbsolute(dir)) targets.add(dir);
  }
  for (const target of targets) {
    try {
      if (existsSync(target)) writeJSON(join(target, LIMITS_SNAPSHOT), snapshot);
    } catch {}
  }
}
