import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { cacheDirectory } from "../src/usage/cache.js";
import { CHECKPOINT_VERSION, SCANNER_VERSION } from "../src/usage/checkpoint.js";
import { hasDueLimits, normalizeLimits } from "../src/usage/limits-snapshot.js";
import { pricingFingerprint } from "../src/usage/pricing.js";
import { readUsageRuntime, writeUsageRuntime } from "../src/usage/runtime-record.js";
import { usageReport } from "../src/usage/query.js";
import { refreshLimits } from "../src/usage/limits-worker.js";
import { VERCEL_PROGRAM } from "../src/usage/vercel-limits.js";

const plugin = fileURLToPath(new URL("..", import.meta.url));
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const deadline = async (promise, ms = 10_000) => {
  let timer;
  try {
    return await Promise.race([promise, new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error("deadline exceeded")), ms);
    })]);
  } finally {
    clearTimeout(timer);
  }
};

function fixture(t, { enabled = false, limits = null, fx = false } = {}) {
  const root = mkdtempSync(join(tmpdir(), "heeler-vercel-integration-"));
  const bin = join(root, "bin");
  const configDir = join(root, "config");
  const stateDir = join(root, "state");
  const home = join(root, "home");
  const claude = join(root, "claude");
  const codex = join(root, "codex");
  const xdg = join(root, "xdg");
  for (const path of [bin, configDir, stateDir, home, claude, codex, xdg]) mkdirSync(path, { recursive: true });
  const fxPlan = JSON.stringify({
    kind: "usage", schema_version: 2, source: "ai_gateway", status: "ready", reason: null,
    token_pass: {
      granted: "5.00", remaining: "1.25", resets_at: "2099-01-15T00:00:00Z",
      window: { limit: "2.00", used: "0.50", started_at: "2099-01-01T00:00:00Z", resets_at: "2099-01-01T05:00:00Z" },
    },
  }) + "\n";
  if (fx) writeFileSync(join(bin, "fx"), `#!${process.execPath}\nprocess.stdout.write(${JSON.stringify(fxPlan)});\n`, { mode: 0o755 });
  const env = {
    PATH: bin,
    HOME: home,
    USER: "herdr-test",
    CLAUDE_CONFIG_DIR: claude,
    CODEX_HOME: codex,
    XDG_CONFIG_HOME: xdg,
    HERDR_PLUGIN_CONFIG_DIR: configDir,
    HERDR_PLUGIN_STATE_DIR: stateDir,
    HERDR_BIN_PATH: "/missing-herdr",
  };
  writeUsageRuntime(env, { configDir, stateDir, node: process.execPath, herdr: null });
  if (enabled) writeFileSync(join(configDir, "vercel-limits.json"), JSON.stringify({ enabled: true }));
  const runtime = readUsageRuntime(configDir);
  const cacheDir = cacheDirectory(runtime);
  mkdirSync(cacheDir, { recursive: true, mode: 0o700 });
  if (limits !== null) writeFileSync(join(cacheDir, "limits.json"), JSON.stringify(limits));
  const readLimits = () => JSON.parse(readFileSync(join(cacheDir, "limits.json"), "utf8"));
  const readSnapshot = () => JSON.parse(readFileSync(join(cacheDir, "limits-snapshot.json"), "utf8"));
  const writeFreshBuckets = () => writeFileSync(join(cacheDir, "buckets.json"), JSON.stringify({
    complete: true,
    generatedAt: new Date().toISOString(),
    breakdownsVersion: 1,
    limitsVersion: 1,
    checkpoint: { version: CHECKPOINT_VERSION, scannerVersion: SCANNER_VERSION, pricingFingerprint },
    countedAccounts: ["default"],
    countedCodexAccounts: ["default"],
    countedAgyAccounts: ["default"],
    buckets: [],
  }));
  const runQuery = args => spawnSync(process.execPath, [join(plugin, "src", "usage-query.js"), "--tz", "UTC", ...args], {
    env: { PATH: bin, HERDR_PLUGIN_CONFIG_DIR: configDir, HERDR_PLUGIN_STATE_DIR: stateDir },
    encoding: "utf8",
    timeout: 10_000,
  });
  const refresh = options => refreshLimits({
    runtime,
    directory: cacheDir,
    configDirectory: configDir,
    accountDirectory: configDir,
    runtimeDirectories: [configDir],
    claudeLimits: false,
    codexLimits: false,
    agyLimits: false,
    ...options,
  });
  const report = options => usageReport({
    timeZone: "UTC",
    claudeLimits: false,
    codexLimits: false,
    agyLimits: false,
    runtimeDirectory: configDir,
    accountDirectory: configDir,
    ...options,
  });
  t.after(() => rmSync(root, { recursive: true, force: true }));
  return { root, bin, configDir, stateDir, cacheDir, runtime, env, readLimits, readSnapshot, writeFreshBuckets, runQuery, refresh, report };
}

const report2026 = () => ({
  state: "ok",
  source: "service",
  observedAt: "2026-01-01T00:00:00.000Z",
  windows: [{
    id: "monthly",
    label: "Monthly",
    durationMinutes: null,
    usedPercent: 40,
    resetsAt: "2099-01-01T00:00:00.000Z",
    expired: false,
  }],
});

const staleLimits = () => ({
  vercel: { report: report2026(), nextAllowedAt: Date.now() - 1_000 },
});

test("opted out ignores a stale vercel entry everywhere", async t => {
  const f = fixture(t, { enabled: false, limits: staleLimits() });
  f.writeFreshBuckets();
  let calls = 0;
  await f.refresh({
    forceRefresh: true,
    readVercel: () => { calls += 1; throw new Error("must not read"); },
  });
  assert.equal(calls, 0);
  assert.equal(f.readSnapshot().programs.some(program => program.program === VERCEL_PROGRAM), false);
  const full = f.report();
  assert.equal(full.programs.some(program => program.program === VERCEL_PROGRAM), false);
  const limited = f.report({ limitsOnly: true });
  assert.equal(limited.programs.some(program => program.program === VERCEL_PROGRAM), false);
  const due = hasDueLimits({
    limits: normalizeLimits(staleLimits(), {
      claude: [{ id: "default", state: "ok" }],
      codex: [{ id: "default", state: "ok" }],
      agy: [{ id: "default", state: "ok" }],
    }),
    accountsByProgram: {
      claude: [{ id: "default", state: "ok" }],
      codex: [{ id: "default", state: "ok" }],
      agy: [{ id: "default", state: "ok" }],
    },
    claudeLimits: false,
    codexLimits: false,
    agyLimits: false,
    vercelLimits: false,
    forceRefresh: true,
  });
  assert.equal(due.dueVercel, false);
  assert.equal(due.dueProviders.includes(VERCEL_PROGRAM), false);
});

test("opted in refresh writes the card and throttles for a minute", async t => {
  const f = fixture(t, { enabled: true, fx: true });
  let calls = 0;
  const readVercel = async runtime => {
    assert.equal(runtime.env.PATH.includes(f.bin), true);
    calls += 1;
    return report2026();
  };
  await f.refresh({ readVercel });
  assert.equal(calls, 1);
  const limits = f.readLimits();
  assert.deepEqual(limits.vercel.report, report2026());
  assert.ok(limits.vercel.nextAllowedAt > Date.now());
  const snapshot = f.readSnapshot();
  assert.deepEqual(snapshot.programs.find(program => program.program === VERCEL_PROGRAM),
    { program: VERCEL_PROGRAM, usageLimits: report2026() });
  assert.deepEqual(JSON.parse(readFileSync(join(f.configDir, "limits-snapshot.json"), "utf8")), snapshot);
  await f.refresh({ readVercel });
  assert.equal(calls, 1);
  await f.refresh({ readVercel, forceRefresh: true });
  assert.equal(calls, 2);
});

test("opted in null reading has no card and is still throttled", async t => {
  const f = fixture(t, { enabled: true, fx: true });
  let calls = 0;
  const readVercel = async () => {
    calls += 1;
    return null;
  };
  await f.refresh({ readVercel });
  assert.equal(calls, 1);
  assert.equal(f.readLimits().vercel.report, null);
  assert.ok(Number.isFinite(f.readLimits().vercel.nextAllowedAt));
  assert.equal(f.readSnapshot().programs.some(program => program.program === VERCEL_PROGRAM), false);
  await f.refresh({ readVercel });
  assert.equal(calls, 1);
});

test("opted in error reading becomes a card", async t => {
  const f = fixture(t, { enabled: true, fx: true });
  await f.refresh({ readVercel: async () => ({ state: "error", reason: "requestFailed" }) });
  assert.deepEqual(f.readSnapshot().programs.find(program => program.program === VERCEL_PROGRAM),
    { program: VERCEL_PROGRAM, usageLimits: { state: "error", reason: "requestFailed" } });
});

test("opted in usageReport serves full and limitsOnly entries with expired windows", t => {
  const future = new Date(Date.now() + 3_600_000).toISOString();
  const past = new Date(Date.now() - 1_000).toISOString();
  const reading = {
    state: "ok",
    source: "service",
    observedAt: "2026-01-01T00:00:00.000Z",
    windows: [
      { id: "monthly", label: "Monthly", durationMinutes: null, usedPercent: 40, resetsAt: future, expired: false },
      { id: "fiveHour", label: "5-hour", durationMinutes: 300, usedPercent: 20, resetsAt: past, expired: false },
    ],
  };
  const expected = {
    ...reading,
    windows: [
      { ...reading.windows[0] },
      { ...reading.windows[1], expired: true, usedPercent: null },
    ],
  };
  const f = fixture(t, {
    enabled: true,
    limits: { vercel: { report: reading, nextAllowedAt: Date.now() + 3_600_000 } },
  });
  f.writeFreshBuckets();
  const full = f.report();
  assert.deepEqual(full.programs.find(program => program.program === VERCEL_PROGRAM), {
    program: VERCEL_PROGRAM,
    displayName: VERCEL_PROGRAM,
    capabilities: { tokenUsage: false, accounts: false, usageLimits: true },
    tokenUsage: { state: "noData" },
    usageLimits: expected,
  });
  const limited = f.report({ limitsOnly: true });
  const entry = limited.programs.find(program => program.program === VERCEL_PROGRAM);
  assert.deepEqual(entry, { program: VERCEL_PROGRAM, usageLimits: expected });
  assert.equal(Object.hasOwn(entry, "accounts"), false);
});

test("opted in reports refreshing while reading with no card before the first reading", async t => {
  const f = fixture(t, { enabled: true, fx: true });
  let start;
  const started = new Promise(resolve => { start = resolve; });
  let finish;
  const profiles = [];
  const pending = f.refresh({
    readVercel: () => {
      start();
      return new Promise(resolve => { finish = resolve; });
    },
    onProvidersChanged: providers => profiles.push([...providers]),
  });
  await deadline(started);
  assert.equal(profiles.some(providers => providers.includes(VERCEL_PROGRAM)), true);
  const during = f.readLimits();
  assert.equal(Object.hasOwn(during.vercel, "report"), false);
  assert.ok(Number.isFinite(during.vercel.nextAllowedAt));
  assert.equal(f.readSnapshot().programs.some(program => program.program === VERCEL_PROGRAM), false);
  finish(report2026());
  await deadline(pending);
  assert.deepEqual(f.readSnapshot().programs.find(program => program.program === VERCEL_PROGRAM),
    { program: VERCEL_PROGRAM, usageLimits: report2026() });
});

test("opted in transcript scan keeps the Vercel card in limits-snapshot.json", async t => {
  const f = fixture(t, {
    enabled: true,
    limits: { vercel: { report: report2026(), nextAllowedAt: Date.now() + 3_600_000 } },
  });
  const transcriptDir = join(f.env.CLAUDE_CONFIG_DIR, "projects", "-work-project");
  mkdirSync(transcriptDir, { recursive: true });
  writeFileSync(join(transcriptDir, "session.jsonl"), JSON.stringify({
    type: "assistant",
    sessionId: "session",
    timestamp: new Date().toISOString(),
    cwd: "/work/project",
    requestId: "request-1",
    message: { id: "message-1", model: "claude-test", usage: { input_tokens: 10, output_tokens: 2 } },
  }) + "\n");
  let result;
  const until = Date.now() + 10_000;
  while (Date.now() < until) {
    result = f.runQuery(["--no-codex-limits", "--no-agy-limits"]);
    assert.equal(result.status, 0, result.stderr);
    if (!JSON.parse(result.stdout).refreshing) break;
    await sleep(25);
  }
  assert.equal(JSON.parse(result.stdout).refreshing, false);
  assert.equal(existsSync(join(f.cacheDir, "buckets.json")), true);
  assert.deepEqual(f.readSnapshot().programs.find(program => program.program === VERCEL_PROGRAM),
    { program: VERCEL_PROGRAM, usageLimits: report2026() });
});

test("opted in query settles with a null report when PATH has no fx", async t => {
  const f = fixture(t, { enabled: true, fx: false });
  let last;
  let settled = false;
  const until = Date.now() + 10_000;
  while (Date.now() < until) {
    const result = f.runQuery(["--no-codex-limits", "--no-agy-limits"]);
    assert.equal(result.status, 0, result.stderr);
    last = JSON.parse(result.stdout);
    const limitsPath = join(f.cacheDir, "limits.json");
    const limits = existsSync(limitsPath) ? JSON.parse(readFileSync(limitsPath, "utf8")) : null;
    if (!last.refreshing && limits && limits.vercel && limits.vercel.report === null) {
      settled = true;
      break;
    }
    await sleep(25);
  }
  assert.equal(settled, true);
  assert.equal(last.programs.some(program => program.program === VERCEL_PROGRAM), false);
  assert.equal(f.readLimits().vercel.report, null);
  assert.equal(f.readSnapshot().programs.some(program => program.program === VERCEL_PROGRAM), false);
});

test("opted in query with fx reports the card in the full report and limits-snapshot.json", async t => {
  const f = fixture(t, { enabled: true, fx: true });
  const expectedWindows = [
    { id: "monthly", label: "Monthly", durationMinutes: null, usedPercent: 75, resetsAt: "2099-01-15T00:00:00.000Z", expired: false },
    { id: "fiveHour", label: "5-hour", durationMinutes: 300, usedPercent: 25, resetsAt: "2099-01-01T05:00:00.000Z", expired: false },
  ];
  let last;
  let settled = false;
  const until = Date.now() + 10_000;
  while (Date.now() < until) {
    const result = f.runQuery(["--no-codex-limits", "--no-agy-limits"]);
    assert.equal(result.status, 0, result.stderr);
    last = JSON.parse(result.stdout);
    const card = last.programs.find(program => program.program === VERCEL_PROGRAM);
    if (!last.refreshing && card?.usageLimits?.state === "ok") {
      settled = true;
      break;
    }
    await sleep(25);
  }
  assert.equal(settled, true);
  const card = last.programs.find(program => program.program === VERCEL_PROGRAM);
  assert.equal(card.usageLimits.source, "service");
  assert.deepEqual(card.usageLimits.windows, expectedWindows);
  const snapshot = f.readSnapshot();
  const snapshotCard = snapshot.programs.find(program => program.program === VERCEL_PROGRAM);
  assert.equal(snapshotCard.usageLimits.source, "service");
  assert.deepEqual(snapshotCard.usageLimits.windows, expectedWindows);
  assert.deepEqual(JSON.parse(readFileSync(join(f.configDir, "limits-snapshot.json"), "utf8")), snapshot);
});

test("normalizeLimits drops a non-object vercel entry and does not add one", () => {
  const accounts = {
    claude: [{ id: "default", state: "ok" }],
    codex: [{ id: "default", state: "ok" }],
    agy: [{ id: "default", state: "ok" }],
  };
  for (const value of ["x", null, [], 4]) {
    const normalized = normalizeLimits({ vercel: value }, accounts);
    assert.equal(Object.hasOwn(normalized, "vercel"), true);
    assert.equal(normalized.vercel, undefined);
  }
  assert.equal(Object.hasOwn(normalizeLimits({}, accounts), "vercel"), false);
});
