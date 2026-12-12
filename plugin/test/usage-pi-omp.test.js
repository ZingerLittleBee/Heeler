import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { appendFileSync, chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, renameSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

import { cacheDirectory } from "../src/usage/cache.js";
import { matchFiles } from "../src/usage/checkpoint.js";
import { consumePiOmpLine } from "../src/usage/pi-omp-scanner.js";
import { priceContribution } from "../src/usage/pricing.js";

const plugin = fileURLToPath(new URL("..", import.meta.url));
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const linesText = lines => lines.map(line => JSON.stringify(line)).join("\n") + "\n";

function fixture(t, extraEnv = {}) {
  const root = mkdtempSync(join(tmpdir(), "heeler-pi-omp-"));
  const env = {
    PATH: "/usr/bin:/bin",
    HOME: join(root, "home"),
    CLAUDE_CONFIG_DIR: join(root, "claude"),
    CODEX_HOME: join(root, "codex"),
    HERDR_PLUGIN_CONFIG_DIR: join(root, "config"),
    HERDR_PLUGIN_STATE_DIR: join(root, "state"),
    HERDR_BIN_PATH: "/missing",
    ...extraEnv,
  };
  const trace = join(root, "reads.jsonl");
  const preload = join(root, "trace.mjs");
  writeFileSync(preload, `
import fs from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
const original = fs.createReadStream;
fs.createReadStream = function(path, options) {
  if (String(path).endsWith('.jsonl')) {
    fs.appendFileSync(${JSON.stringify(trace)}, JSON.stringify({ path: String(path), start: options?.start || 0 }) + '\\n');
  }
  return original.call(this, path, options);
};
syncBuiltinESMExports();
`);
  const node = join(root, "recorded-node");
  const quote = value => "'" + value.replaceAll("'", "'\\''") + "'";
  writeFileSync(node, `#!/bin/sh\nexec ${quote(process.execPath)} --import ${quote(preload)} "$@"\n`);
  chmodSync(node, 0o700);
  const run = (name, args = []) => spawnSync(node, [join(plugin, "src", name), ...args], { env, encoding: "utf8", timeout: 15_000 });
  assert.equal(run("sidebar-hook.js").status, 0);
  const runtimePath = join(env.HERDR_PLUGIN_CONFIG_DIR, "runtime.json");
  const runtime = JSON.parse(readFileSync(runtimePath, "utf8"));
  runtime.node = node;
  writeFileSync(runtimePath, JSON.stringify(runtime));
  writeFileSync(join(env.HERDR_PLUGIN_CONFIG_DIR, "runtime-node"), `${node}\n`);
  const cache = () => cacheDirectory(JSON.parse(readFileSync(join(env.HERDR_PLUGIN_CONFIG_DIR, "runtime.json"), "utf8")));
  const query = () => {
    const result = run("usage-query.js", ["--tz", "UTC"]);
    assert.equal(result.status, 0, result.stderr);
    return JSON.parse(result.stdout);
  };
  const finish = async () => {
    for (let i = 0; i < 400; i++) {
      const report = query();
      if (!report.refreshing) return report;
      await sleep(15);
    }
    assert.fail("worker did not finish");
  };
  const stale = () => {
    const path = join(cache(), "buckets.json");
    const snapshot = JSON.parse(readFileSync(path, "utf8"));
    snapshot.generatedAt = new Date(Date.now() - 120_000).toISOString();
    writeFileSync(path, JSON.stringify(snapshot));
  };
  const reads = () => {
    if (!existsSync(trace)) return [];
    return readFileSync(trace, "utf8").trim().split("\n").filter(Boolean).map(line => JSON.parse(line));
  };
  const clearReads = () => rmSync(trace, { force: true });
  t.after(() => {
    try {
      for (const key of readdirSync(join(env.HERDR_PLUGIN_STATE_DIR, "usage"))) {
        const lock = JSON.parse(readFileSync(join(env.HERDR_PLUGIN_STATE_DIR, "usage", key, "worker.lock")));
        if (lock.pid !== process.pid) process.kill(lock.pid, "SIGKILL");
      }
    } catch {}
    rmSync(root, { recursive: true, force: true });
  });
  return { root, env, query, finish, stale, reads, clearReads };
}

test("OMP counts assistant, model_usage, and nested subagent sessions without double counting task rollups or forked history", async t => {
  const f = fixture(t);
  const now = new Date().toISOString();
  const baseDir = join(f.env.HOME, ".omp", "agent", "sessions", "-work-app");
  const subDir = join(baseDir, "subagents");
  mkdirSync(subDir, { recursive: true });

  const sharedTurn = {
    type: "message",
    id: "turn-shared-1",
    parentId: null,
    timestamp: now,
    message: {
      role: "assistant",
      provider: "anthropic",
      model: "claude-opus-4-5",
      usage: { input: 1000, cacheRead: 2000, cacheWrite: 100, output: 300, totalTokens: 3400 },
      stopReason: "toolUse",
    },
  };
  const taskRollup = {
    type: "message",
    id: "task-result-1",
    parentId: "turn-shared-1",
    timestamp: now,
    message: {
      role: "toolResult",
      toolName: "task",
      details: {
        usage: { input: 5000, output: 500, totalTokens: 5500, cost: { total: 9.99 } },
      },
    },
  };
  const modelUsage = {
    type: "model_usage",
    id: "mu-1",
    parentId: "task-result-1",
    timestamp: now,
    model: "custom-provider/unlisted-fast-model",
    usage: { input: 200, output: 50, cacheRead: 0, cacheWrite: 0, totalTokens: 250, cost: { total: 0.042 } },
  };
  const zeroAborted = {
    type: "message",
    id: "aborted-1",
    parentId: "mu-1",
    timestamp: now,
    message: {
      role: "assistant",
      model: "claude-opus-4-5",
      usage: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0, cost: { total: 0 } },
      stopReason: "aborted",
    },
  };

  writeFileSync(join(baseDir, "2026-10-23_main.jsonl"), linesText([
    { type: "title", v: 1, title: "Main session", pad: "            " },
    { type: "session", version: 3, id: "main-session", timestamp: now, cwd: "/work/app" },
    sharedTurn,
    taskRollup,
    modelUsage,
    zeroAborted,
  ]));

  writeFileSync(join(baseDir, "2026-10-23_fork.jsonl"), linesText([
    { type: "session", version: 3, id: "fork-session", timestamp: now, cwd: "/work/app" },
    sharedTurn,
    {
      type: "message",
      id: "turn-fork-2",
      parentId: "turn-shared-1",
      timestamp: now,
      message: {
        role: "assistant",
        provider: "local",
        model: "local-unpriced-model",
        usage: { input: 400, output: 100, cacheRead: 0, cacheWrite: 0, totalTokens: 500, cost: { total: 0 } },
        stopReason: "stop",
      },
    },
  ]));

  writeFileSync(join(subDir, "2026-10-23_subagent.jsonl"), linesText([
    { type: "session", version: 3, id: "sub-session", timestamp: now, cwd: "/work/app" },
    {
      type: "message",
      id: "sub-turn-1",
      parentId: null,
      timestamp: now,
      message: {
        role: "assistant",
        provider: "openai-codex",
        model: "gpt-5.3-codex",
        usage: { input: 600, cacheRead: 100, cacheWrite: 0, output: 150, reasoningTokens: 40, totalTokens: 850 },
        stopReason: "stop",
      },
    },
  ]));

  const report = await f.finish();
  const omp = report.programs.find(p => p.program === "omp");
  assert.equal(omp.displayName, "Oh My Pi");
  assert.deepEqual(omp.capabilities, { tokenUsage: true, accounts: false, usageLimits: false });
  assert.deepEqual(omp.usageLimits, { state: "disabled" });
  assert.equal(omp.accounts, undefined);
  assert.equal(omp.tokenUsage.state, "ok");

  assert.deepEqual(omp.tokenUsage.totals.today.tokens, {
    input: 2200,
    cacheRead: 2100,
    cacheWrite: 100,
    output: 600,
    reasoning: 40,
    total: 5000,
  });
  assert.equal(omp.tokenUsage.totals.today.unpricedTokens, 500);

  const recordedModel = omp.tokenUsage.models.find(m => m.model === "custom-provider/unlisted-fast-model");
  assert.equal(recordedModel.priced, true);
  assert.equal(recordedModel.costSource, "recorded");
  assert.ok(Math.abs(recordedModel.estimatedCostUSD - 0.042) < 1e-12);

  const unpricedModel = omp.tokenUsage.models.find(m => m.model === "local-unpriced-model");
  assert.equal(unpricedModel.priced, false);
  assert.equal(unpricedModel.estimatedCostUSD, null);
  assert.equal(unpricedModel.unpricedTokens, 500);

  const claudeModel = omp.tokenUsage.models.find(m => m.model === "claude-opus-4-5");
  assert.equal(claudeModel.priced, true);
  assert.equal(claudeModel.costSource, undefined);
  assert.equal(claudeModel.tokens.total, 3400);
});

test("OMP in-place title rewrite and atomic file rewrite rescan only OMP without triggering a global rebuild", async t => {
  const f = fixture(t);
  const now = new Date().toISOString();

  const claudeDir = join(f.env.CLAUDE_CONFIG_DIR, "projects", "-work-claude");
  mkdirSync(claudeDir, { recursive: true });
  const claudePath = join(claudeDir, "session.jsonl");
  writeFileSync(claudePath, linesText([
    {
      type: "assistant",
      sessionId: "c1",
      requestId: "req-1",
      timestamp: now,
      cwd: "/work/claude",
      message: { id: "m1", model: "claude-opus-4-5", usage: { input_tokens: 100, output_tokens: 50 } },
    },
  ]));

  const ompDir = join(f.env.HOME, ".omp", "agent", "sessions", "-work-omp");
  mkdirSync(ompDir, { recursive: true });
  const ompPath = join(ompDir, "2026-10-23_omp.jsonl");
  const titleA = JSON.stringify({ type: "title", v: 1, title: "Title A", pad: "          " });
  const titleB = JSON.stringify({ type: "title", v: 1, title: "Title B", pad: "          " });
  assert.equal(Buffer.byteLength(titleA), Buffer.byteLength(titleB));
  const sessionLine = JSON.stringify({ type: "session", version: 3, id: "omp-1", timestamp: now, cwd: "/work/omp" });
  const turn1 = JSON.stringify({
    type: "message",
    id: "omp-1-t1",
    parentId: null,
    timestamp: now,
    message: {
      role: "assistant",
      model: "claude-opus-4-5",
      usage: { input: 300, cacheRead: 0, cacheWrite: 0, output: 100, totalTokens: 400 },
      stopReason: "stop",
    },
  });
  writeFileSync(ompPath, `${titleA}\n${sessionLine}\n${turn1}\n`);

  let report = await f.finish();
  assert.equal(report.programs.find(p => p.program === "claude").tokenUsage.totals.today.tokens.total, 150);
  assert.equal(report.programs.find(p => p.program === "omp").tokenUsage.totals.today.tokens.total, 400);

  f.clearReads();
  writeFileSync(ompPath, `${titleB}\n${sessionLine}\n${turn1}\n`);
  const future = new Date(Date.now() + 5_000);
  utimesSync(ompPath, future, future);
  f.stale();

  report = await f.finish();
  assert.equal(report.programs.find(p => p.program === "claude").tokenUsage.totals.today.tokens.total, 150);
  assert.equal(report.programs.find(p => p.program === "omp").tokenUsage.totals.today.tokens.total, 400);
  const readsAfterTitle = f.reads();
  assert.equal(readsAfterTitle.some(r => r.path.endsWith("session.jsonl")), false);
  assert.equal(readsAfterTitle.some(r => r.path.endsWith("2026-10-23_omp.jsonl") && r.start === 0), true);

  f.clearReads();
  const turn2 = JSON.stringify({
    type: "message",
    id: "omp-1-t2",
    parentId: "omp-1-t1",
    timestamp: now,
    message: {
      role: "assistant",
      model: "claude-opus-4-5",
      usage: { input: 200, cacheRead: 0, cacheWrite: 0, output: 50, totalTokens: 250 },
      stopReason: "stop",
    },
  });
  const tmpPath = `${ompPath}.atomic.tmp`;
  writeFileSync(tmpPath, `${titleB}\n${sessionLine}\n${turn1}\n${turn2}\n`);
  renameSync(tmpPath, ompPath);
  f.stale();

  report = await f.finish();
  assert.equal(report.programs.find(p => p.program === "claude").tokenUsage.totals.today.tokens.total, 150);
  assert.equal(report.programs.find(p => p.program === "omp").tokenUsage.totals.today.tokens.total, 650);
  const readsAfterAtomic = f.reads();
  assert.equal(readsAfterAtomic.some(r => r.path.endsWith("session.jsonl")), false);
  assert.equal(readsAfterAtomic.some(r => r.path.endsWith("2026-10-23_omp.jsonl") && r.start === 0), true);

  f.clearReads();
  const turn3 = JSON.stringify({
    type: "message",
    id: "omp-1-t3",
    parentId: "omp-1-t2",
    timestamp: now,
    message: {
      role: "assistant",
      model: "claude-opus-4-5",
      usage: { input: 100, cacheRead: 0, cacheWrite: 0, output: 50, totalTokens: 150 },
      stopReason: "stop",
    },
  });
  const offsetBeforeAppend = statSync(ompPath).size;
  appendFileSync(ompPath, `${turn3}\n`);
  f.stale();

  report = await f.finish();
  assert.equal(report.programs.find(p => p.program === "omp").tokenUsage.totals.today.tokens.total, 800);
  const readsAfterAppend = f.reads();
  assert.equal(readsAfterAppend.some(r => r.path.endsWith("session.jsonl")), false);
  assert.equal(readsAfterAppend.some(r => r.path.endsWith("2026-10-23_omp.jsonl") && r.start === offsetBeforeAppend), true);
});

test("Pi and OMP discover custom agent, session, and profile directories", async t => {
  const customPiDir = mkdtempSync(join(tmpdir(), "heeler-pi-dir-"));
  const customPiSessions = mkdtempSync(join(tmpdir(), "heeler-pi-flat-"));
  t.after(() => {
    rmSync(customPiDir, { recursive: true, force: true });
    rmSync(customPiSessions, { recursive: true, force: true });
  });
  const f = fixture(t, {
    PI_CODING_AGENT_DIR: customPiDir,
    PI_CODING_AGENT_SESSION_DIR: customPiSessions,
    OMP_PROFILE: "work",
  });
  const now = new Date().toISOString();

  mkdirSync(join(customPiDir, "sessions", "--proj-a--"), { recursive: true });
  writeFileSync(join(customPiDir, "sessions", "--proj-a--", "a.jsonl"), linesText([
    { type: "session", version: 3, id: "pi-a", timestamp: now, cwd: "/proj/a" },
    { type: "model_change", id: "mc-1", parentId: null, timestamp: now, provider: "anthropic", modelId: "claude-opus-4-5" },
    { type: "message", id: "pi-a-1", parentId: "mc-1", timestamp: now, message: {
      role: "assistant", usage: { input: 100, output: 25, cacheRead: 0, cacheWrite: 0, totalTokens: 125 }, stopReason: "stop",
    } },
  ]));
  writeFileSync(join(customPiSessions, "flat.jsonl"), linesText([
    { type: "session", version: 3, id: "pi-b", timestamp: now, cwd: "/proj/b" },
    { type: "message", id: "pi-b-1", parentId: null, timestamp: now, message: {
      role: "assistant", model: "anthropic/claude-opus-4-5",
      usage: { input: 200, output: 75, cacheRead: 0, cacheWrite: 0, totalTokens: 275 }, stopReason: "stop",
    } },
  ]));

  const profileDir = join(f.env.HOME, ".omp", "profiles", "work", "agent", "sessions", "-proj-work");
  mkdirSync(profileDir, { recursive: true });
  writeFileSync(join(profileDir, "work.jsonl"), linesText([
    { type: "session", version: 3, id: "omp-work", timestamp: now, cwd: "/proj/work" },
    { type: "message", id: "omp-w-1", parentId: null, timestamp: now, message: {
      role: "assistant", model: "claude-opus-4-5",
      usage: { input: 500, output: 100, cacheRead: 0, cacheWrite: 0, totalTokens: 600 }, stopReason: "stop",
    } },
  ]));

  const report = await f.finish();
  const pi = report.programs.find(p => p.program === "pi");
  assert.equal(pi.tokenUsage.state, "ok");
  assert.equal(pi.tokenUsage.totals.today.tokens.total, 400);
  assert.equal(pi.tokenUsage.totals.today.unpricedTokens, 0);

  const omp = report.programs.find(p => p.program === "omp");
  assert.equal(omp.tokenUsage.state, "ok");
  assert.equal(omp.tokenUsage.totals.today.tokens.total, 600);
});

test("matchFiles resets rewritten rewritable files without setting global rebuild", () => {
  const now = Date.now();
  const prev = {
    "/a/claude.jsonl": { program: "claude", account: "default", dev: 1, ino: 10, size: 100, mtimeMs: now - 5000, compressed: false, offset: 100, finished: true, carry: {} },
    "/a/omp.jsonl": { program: "omp", dev: 1, ino: 20, size: 200, mtimeMs: now - 5000, compressed: false, offset: 200, finished: true, carry: { sessionId: "s1" }, firstAt: now - 6000 },
  };
  const files = [
    { path: "/a/claude.jsonl", program: "claude", account: "default", dev: 1, ino: 10, size: 100, mtimeMs: now - 5000 },
    { path: "/a/omp.jsonl", program: "omp", dev: 1, ino: 21, size: 180, mtimeMs: now - 1000 },
  ];
  const result = matchFiles(files, prev, now);
  assert.equal(result.rebuild, false);
  assert.equal(result.states["/a/claude.jsonl"].finished, true);
  assert.equal(result.states["/a/omp.jsonl"].finished, false);
  assert.equal(result.states["/a/omp.jsonl"].offset, 0);
  assert.deepEqual(result.states["/a/omp.jsonl"].carry, {});
  assert.equal(result.states["/a/omp.jsonl"].firstAt, undefined);
});

test("pricing uses bundled table first, then recorded cost, then unpriced", () => {
  const now = Date.now();
  const carry = { sessionId: "s1", directory: "/proj" };
  const bundled = consumePiOmpLine(carry, {
    type: "message",
    id: "e1",
    timestamp: new Date(now).toISOString(),
    message: {
      role: "assistant",
      model: "anthropic/claude-opus-4-5",
      usage: { input: 1000, output: 100, cacheRead: 0, cacheWrite: 0, totalTokens: 1100, cost: { total: 99.0 } },
    },
  }, "omp", "/a.jsonl", now - 1000);
  const pricedBundled = priceContribution(bundled);
  assert.equal(pricedBundled.costSource, undefined);
  assert.equal(pricedBundled.unpricedTokens, 0);
  assert.ok(pricedBundled.estimatedCostUSD < 1);

  const recorded = consumePiOmpLine(carry, {
    type: "message",
    id: "e2",
    timestamp: new Date(now).toISOString(),
    message: {
      role: "assistant",
      model: "vendor/unknown-model-v9",
      usage: { input: 1000, output: 100, cacheRead: 0, cacheWrite: 0, totalTokens: 1100, cost: { total: 0.123 } },
    },
  }, "omp", "/a.jsonl", now - 1000);
  const pricedRecorded = priceContribution(recorded);
  assert.equal(pricedRecorded.costSource, "recorded");
  assert.equal(pricedRecorded.estimatedCostUSD, 0.123);
  assert.equal(pricedRecorded.unpricedTokens, 0);

  const unpriced = consumePiOmpLine(carry, {
    type: "message",
    id: "e3",
    timestamp: new Date(now).toISOString(),
    message: {
      role: "assistant",
      model: "vendor/unknown-model-v9",
      usage: { input: 1000, output: 100, cacheRead: 0, cacheWrite: 0, totalTokens: 1100, cost: { total: 0 } },
    },
  }, "omp", "/a.jsonl", now - 1000);
  const pricedUnpriced = priceContribution(unpriced);
  assert.equal(pricedUnpriced.costSource, undefined);
  assert.equal(pricedUnpriced.estimatedCostUSD, null);
  assert.equal(pricedUnpriced.unpricedTokens, 1100);
});
