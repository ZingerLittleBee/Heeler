import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { appendFileSync, chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { randomBytes } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import zlib from "node:zlib";

import { cacheDirectory } from "../src/usage/cache.js";
import { consumeDshLine, dshFiles } from "../src/usage/dsh-scanner.js";

const plugin = fileURLToPath(new URL("..", import.meta.url));
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const linesText = lines => lines.map(line => JSON.stringify(line)).join("\n") + "\n";
const zstd = text => zlib.zstdCompressSync(Buffer.from(text));

const session = (id, createdAt, cwd = "/work/dsh") => ({ type: "session", version: 4, id, createdAt, cwd });
const assistant = (time, seq, model, usage, stream = false) => ({
  type: "assistant/message",
  seq,
  time,
  data: {
    message: { source: { provider: "deepseek", model } },
    usage: { inputTokens: usage.input, outputTokens: usage.output, cacheReadTokens: usage.cacheRead, cacheWriteTokens: usage.cacheWrite, totalTokens: usage.input + usage.output + usage.cacheRead + usage.cacheWrite },
    ...(stream ? { stream: [{ chunk: { usage: { inputTokens: 90000, outputTokens: 90000, cacheReadTokens: 90000, cacheWriteTokens: 90000, totalTokens: 360000 } } }] } : {}),
  },
});
const compaction = (time, seq, model, usage) => ({
  type: "compaction/summary",
  seq,
  time,
  data: {
    provider: "deepseek",
    model,
    usage: { inputTokens: usage.input, outputTokens: usage.output, cacheReadTokens: usage.cacheRead, cacheWriteTokens: usage.cacheWrite, totalTokens: usage.input + usage.output + usage.cacheRead + usage.cacheWrite },
  },
});
function fixture(t, extraEnv = {}) {
  const root = mkdtempSync(join(tmpdir(), "heeler-dsh-"));
  const env = {
    PATH: "/usr/bin:/bin",
    HOME: join(root, "home"),
    CLAUDE_CONFIG_DIR: join(root, "claude"),
    CODEX_HOME: join(root, "codex"),
    DSH_HOME: join(root, "dsh"),
    HERDR_PLUGIN_CONFIG_DIR: join(root, "config"),
    HERDR_PLUGIN_STATE_DIR: join(root, "state"),
    HERDR_BIN_PATH: "/missing",
    ...extraEnv,
  };
  const trace = join(root, "reads.jsonl");
  const preload = join(root, "trace.mjs");
  writeFileSync(preload, `
import fs from 'node:fs';
import zlib from 'node:zlib';
import { syncBuiltinESMExports } from 'node:module';
if (fs.existsSync(${JSON.stringify(join(root, "no-zstd"))})) Object.defineProperty(zlib, 'createZstdDecompress', { value: undefined });
const original = fs.createReadStream;
fs.createReadStream = function(path, options) {
  if (String(path).endsWith('.jsonl') || String(path).endsWith('.zstd')) {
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
  const run = (name, args = []) => spawnSync(node, [join(plugin, "src", name), ...args], { env, encoding: "utf8", timeout: 20_000 });
  assert.equal(run("sidebar-hook.js").status, 0);
  const runtimePath = join(env.HERDR_PLUGIN_CONFIG_DIR, "runtime.json");
  const runtime = JSON.parse(readFileSync(runtimePath, "utf8"));
  runtime.node = node;
  writeFileSync(runtimePath, JSON.stringify(runtime));
  writeFileSync(join(env.HERDR_PLUGIN_CONFIG_DIR, "runtime-node"), `${node}\n`);
  const cache = () => cacheDirectory(JSON.parse(readFileSync(runtimePath, "utf8")));
  const query = () => {
    const result = run("usage-query.js", ["--tz", "UTC"]);
    assert.equal(result.status, 0, result.stderr);
    return JSON.parse(result.stdout);
  };
  const finish = async () => {
    for (let i = 0; i < 600; i++) {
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
  const dshFile = (dir, name, contents) => {
    const path = join(env.DSH_HOME, "sessions", "-work-dsh", dir, name);
    mkdirSync(join(path, ".."), { recursive: true });
    writeFileSync(path, contents);
    return realpathSync(path);
  };
  const dshState = () => Object.values(JSON.parse(readFileSync(join(cache(), "files.json"), "utf8"))).find(state => state.program === "dsh");
  t.after(() => {
    try {
      for (const key of readdirSync(join(env.HERDR_PLUGIN_STATE_DIR, "usage"))) {
        const lock = JSON.parse(readFileSync(join(env.HERDR_PLUGIN_STATE_DIR, "usage", key, "worker.lock")));
        if (lock.pid !== process.pid) process.kill(lock.pid, "SIGKILL");
      }
    } catch {}
    rmSync(root, { recursive: true, force: true });
  });
  return { root, env, runtimePath, cache, query, finish, stale, reads, clearReads, dshFile, dshState };
}

test("DSH plain files count cache tokens, compaction, and ignore stream usage", async t => {
  const f = fixture(t);
  const now = Date.now();
  f.dshFile("plain", "session.jsonl", linesText([
    session("plain-1", now - 5000),
    assistant(now - 4000, 1, "deepseek-chat", { input: 100, output: 50, cacheRead: 200, cacheWrite: 30 }, true),
    compaction(now - 3000, 2, "deepseek-reasoner", { input: 40, output: 60, cacheRead: 10, cacheWrite: 5 }),
  ]));
  const report = await f.finish();
  const dsh = report.programs.find(p => p.program === "dsh");
  assert.equal(dsh.displayName, "DeepSeek Harness");
  assert.deepEqual(dsh.capabilities, { tokenUsage: true, accounts: false, usageLimits: false });
  assert.deepEqual(dsh.usageLimits, { state: "disabled" });
  assert.equal(dsh.accounts, undefined);
  assert.equal(dsh.tokenUsage.state, "ok");
  assert.deepEqual(dsh.tokenUsage.totals.today.tokens, {
    input: 140, cacheRead: 210, cacheWrite: 35, output: 110, reasoning: 0, total: 495,
  });
  assert.deepEqual(dsh.tokenUsage.models.map(model => [model.model, model.tokens.total]), [
    ["deepseek-chat", 380], ["deepseek-reasoner", 115],
  ]);
  assert.deepEqual(dsh.tokenUsage.directories.map(directory => [directory.path, directory.tokens.total]), [["/work/dsh", 495]]);
});

test("DSH zstd multi-frame files count every frame once", { skip: !zlib.zstdCompressSync }, async t => {
  const f = fixture(t);
  const now = Date.now();
  const archive = Buffer.concat([
    zstd(linesText([session("multi-1", now - 5000)])),
    zstd(linesText([assistant(now - 4000, 1, "deepseek-chat", { input: 10, output: 5, cacheRead: 20, cacheWrite: 1 })])),
    zstd(linesText([compaction(now - 3000, 2, "deepseek-chat", { input: 7, output: 3, cacheRead: 2, cacheWrite: 4 })])),
  ]);
  f.dshFile("multi", "session.jsonl.zstd", archive);
  const report = await f.finish();
  const dsh = report.programs.find(p => p.program === "dsh");
  assert.deepEqual(dsh.tokenUsage.totals.today.tokens, {
    input: 17, cacheRead: 22, cacheWrite: 5, output: 8, reasoning: 0, total: 52,
  });
});

test("DSH seeded copies in another session count once", async t => {
  const f = fixture(t);
  const now = Date.now();
  const copied = assistant(now - 4000, 1, "deepseek-chat", { input: 300, output: 80, cacheRead: 40, cacheWrite: 6 });
  copied.data.message.id = "seed-message";
  f.dshFile("seed-a", "session.jsonl", linesText([session("seed-a", now - 5000), copied]));
  f.dshFile("seed-b", "session.jsonl", linesText([session("seed-b", now - 5500, "/work/other"), { ...copied, seq: 9 }]));
  const report = await f.finish();
  const dsh = report.programs.find(p => p.program === "dsh");
  assert.equal(dsh.tokenUsage.totals.today.tokens.total, 426);
});

test("DSH counts different IDs separately and records without IDs once", async t => {
  const f = fixture(t);
  const now = Date.now();
  const first = assistant(now - 4000, 1, "deepseek-chat", { input: 100, output: 50 });
  first.data.message.id = "message-one";
  const second = assistant(now - 4000, 2, "deepseek-chat", { input: 100, output: 50 });
  second.data.message.id = "message-two";
  const noId = assistant(now - 3000, 3, "deepseek-chat", { input: 10, output: 5 });
  const compactionOne = compaction(now - 2000, 4, "deepseek-chat", { input: 20, output: 10 });
  compactionOne.data.compactionId = "compaction-one";
  const compactionTwo = compaction(now - 2000, 5, "deepseek-chat", { input: 20, output: 10 });
  compactionTwo.data.compactionId = "compaction-two";
  f.dshFile("ids-a", "session.jsonl", linesText([session("ids-a", now - 5000), first, second, noId, compactionOne, compactionTwo]));
  f.dshFile("ids-b", "session.jsonl", linesText([session("ids-b", now - 5500, "/work/other"), { ...noId, seq: 9 }]));
  const report = await f.finish();
  const dsh = report.programs.find(p => p.program === "dsh");
  assert.equal(dsh.tokenUsage.totals.today.tokens.total, 150 * 2 + 15 + 30 * 2);
});

test("DSH handles invalid times and fractional token counts without breaking the report", async t => {
  const f = fixture(t);
  const now = Date.now();
  f.dshFile("bad", "session.jsonl", linesText([
    session("bad-1", 1e17),
    assistant(1e17, 1, "deepseek-chat", { input: 999, output: 1 }),
    assistant(now - 4000, 2, "deepseek-chat", { input: 1.5, output: 10 }),
    assistant(now - 3000, 3, "deepseek-chat", { input: 100, output: 50 }),
  ]));
  const report = await f.finish();
  const dsh = report.programs.find(p => p.program === "dsh");
  assert.equal(dsh.tokenUsage.totals.today.tokens.total, 160);
});

test("DSH counts a line with a space after the type key", async t => {
  const f = fixture(t);
  const now = Date.now();
  const spaced = JSON.stringify(assistant(now - 4000, 1, "deepseek-chat", { input: 100, output: 50 })).replace('"type":', '"type": ');
  f.dshFile("space", "session.jsonl", linesText([session("space-1", now - 5000)]) + spaced + "\n");
  const report = await f.finish();
  assert.equal(report.programs.find(p => p.program === "dsh").tokenUsage.totals.today.tokens.total, 150);
});

test("DSH v3 and v4 in one directory read only v4", async t => {
  const f = fixture(t);
  const now = Date.now();
  f.dshFile("gen", "session.v3.jsonl", linesText([
    session("gen-3", now - 5000),
    assistant(now - 4000, 1, "v3-model", { input: 111, output: 1 }),
  ]));
  f.dshFile("gen", "session.v4.jsonl", linesText([
    session("gen-4", now - 3000),
    assistant(now - 2000, 1, "v4-model", { input: 222, output: 2 }),
  ]));
  f.dshFile("gen", "session.lock", "{}");
  const report = await f.finish();
  const dsh = report.programs.find(p => p.program === "dsh");
  assert.equal(dsh.tokenUsage.totals.today.tokens.total, 224);
  assert.deepEqual(dsh.tokenUsage.models.map(model => model.model), ["v4-model"]);
});

test("DSH prefers newer plain or zstd for the same generation and ignores other files", async t => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "heeler-dsh-list-")));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const dir = join(root, "sessions", "-work", "same");
  mkdirSync(dir, { recursive: true });
  const plain = join(dir, "session.jsonl");
  const compressed = join(dir, "session.jsonl.zstd");
  writeFileSync(plain, "{}\n");
  writeFileSync(compressed, "{}\n");
  writeFileSync(join(dir, "session.lock"), "{}");
  const past = new Date(Date.now() - 10_000);
  const future = new Date(Date.now() + 10_000);
  utimesSync(plain, past, past);
  utimesSync(compressed, future, future);
  let listing = await dshFiles([root], 0);
  assert.deepEqual(listing.files.map(file => [file.path, file.compressed]), [[compressed, true]]);
  utimesSync(plain, new Date(Date.now() + 20_000), new Date(Date.now() + 20_000));
  listing = await dshFiles([root], 0);
  assert.deepEqual(listing.files.map(file => [file.path, file.compressed]), [[plain, false]]);
  const missing = await dshFiles([join(root, "missing")], 0);
  assert.deepEqual({ files: missing.files, unreadable: missing.unreadable, rootFailed: missing.rootFailed, older: missing.older }, { files: [], unreadable: [], rootFailed: false, older: false });
});

test("DSH line consumer keys by time, model and tokens and treats invalid numbers as zero", () => {
  const now = Date.now();
  const carry = { directory: "/work/dsh" };
  const line = {
    type: "assistant/message", seq: 1, time: now,
    data: { message: { source: { provider: "deepseek", model: "deepseek-chat" } }, usage: { inputTokens: "bad", outputTokens: -3, cacheReadTokens: 10, cacheWriteTokens: 2, totalTokens: 999 } },
  };
  const first = consumeDshLine(carry, line, "dsh", "/a/session.jsonl", 0);
  assert.equal(first.model, "deepseek-chat");
  assert.deepEqual(first.tokens, { input: 0, cacheRead: 10, cacheWrite: 2, output: 0, reasoning: 0, total: 12 });
  const copy = consumeDshLine({ directory: "/other" }, { ...line, seq: 7 }, "dsh", "/b/session.jsonl", 0);
  assert.equal(copy.key, first.key);
  const unknown = consumeDshLine(carry, { ...line, time: now + 1, data: { ...line.data, message: { source: {} } } }, "dsh", "/a", 0);
  assert.equal(unknown.model, "unknown");
  assert.equal(consumeDshLine(carry, line, "dsh", "/a", now + 1), null);
});

test("DSH growth by an appended zstd frame adds only the new record without a full rebuild", { skip: !zlib.zstdCompressSync }, async t => {
  const f = fixture(t);
  const now = Date.now();
  const path = f.dshFile("grow", "session.jsonl.zstd", Buffer.concat([
    zstd(linesText([session("grow-1", now - 5000)])),
    zstd(linesText([assistant(now - 4000, 1, "deepseek-chat", { input: 100, output: 50 })])),
  ]));
  let report = await f.finish();
  assert.equal(report.programs.find(p => p.program === "dsh").tokenUsage.totals.today.tokens.total, 150);
  const logBefore = readFileSync(join(f.cache(), "keys.log"), "utf8");
  f.clearReads();
  appendFileSync(path, zstd(linesText([assistant(now - 2000, 2, "deepseek-chat", { input: 200, output: 60 })])));
  f.stale();
  report = await f.finish();
  assert.equal(report.programs.find(p => p.program === "dsh").tokenUsage.totals.today.tokens.total, 410);
  assert.equal(f.reads().some(entry => entry.path === path && entry.start === 0), true);
  assert.ok(readFileSync(join(f.cache(), "keys.log"), "utf8").startsWith(logBefore));
});

test("DSH truncated last frame keeps complete records unfinished and later counts the rest once", { skip: !zlib.zstdCompressSync }, async t => {
  const f = fixture(t);
  const now = Date.now();
  const first = zstd(linesText([session("trunc-1", now - 5000), assistant(now - 4000, 1, "deepseek-chat", { input: 120, output: 0 })]));
  const last = zstd(linesText([assistant(now - 2000, 2, "deepseek-chat", { input: 80, output: 0 })]));
  const split = Math.floor(last.length / 2);
  const path = f.dshFile("trunc", "session.jsonl.zstd", Buffer.concat([first, last.subarray(0, split)]));
  let report = await f.finish();
  assert.equal(report.programs.find(p => p.program === "dsh").tokenUsage.totals.today.tokens.total, 120);
  assert.equal(f.dshState().finished, false);
  appendFileSync(path, last.subarray(split));
  f.stale();
  report = await f.finish();
  assert.equal(report.programs.find(p => p.program === "dsh").tokenUsage.totals.today.tokens.total, 200);
  assert.equal(report.scan.unreadableFiles, 0);
  assert.equal(f.dshState().finished, true);
});

test("DSH pool path reads compressed files", { skip: !zlib.zstdCompressSync }, async t => {
  const f = fixture(t);
  const now = Date.now();
  const pad = randomBytes(480_000).toString("base64");
  let total = 0;
  for (let i = 0; i < 5; i++) {
    const usage = { input: (i + 1) * 100, output: 10 };
    total += usage.input + usage.output;
    f.dshFile(`pool-${i}`, "session.jsonl.zstd", zstd(linesText([
      session(`pool-${i}`, now - 10_000),
      { type: "noise", pad },
      assistant(now - 1000 * (i + 1), 1, "deepseek-chat", usage),
    ])));
  }
  const sessions = join(f.env.DSH_HOME, "sessions", "-work-dsh");
  const bytes = readdirSync(sessions).reduce((sum, dir) => sum + statSync(join(sessions, dir, "session.jsonl.zstd")).size, 0);
  assert.ok(bytes >= 2 * 1024 * 1024);
  const report = await f.finish();
  const dsh = report.programs.find(p => p.program === "dsh");
  assert.equal(dsh.tokenUsage.totals.today.tokens.total, total);
});

test("DSH_HOME locates Transcripts", async t => {
  const custom = mkdtempSync(join(tmpdir(), "heeler-dsh-custom-"));
  t.after(() => rmSync(custom, { recursive: true, force: true }));
  const f = fixture(t, { DSH_HOME: custom });
  const now = Date.now();
  const write = (root, token) => {
    const path = join(root, "sessions", "-work-dsh", "home", "session.jsonl");
    mkdirSync(join(path, ".."), { recursive: true });
    writeFileSync(path, linesText([session("home-1", now - 5000), assistant(now - 4000, 1, "deepseek-chat", { input: token, output: 0 })]));
  };
  write(custom, 77);
  write(join(f.env.HOME, ".dsh"), 999);
  const report = await f.finish();
  assert.equal(report.programs.find(p => p.program === "dsh").tokenUsage.totals.today.tokens.total, 77);
});

test("DSH without ~/.dsh reports noData without an error", async t => {
  const f = fixture(t, { DSH_HOME: undefined });
  const report = await f.finish();
  const dsh = report.programs.find(p => p.program === "dsh");
  assert.equal(dsh.tokenUsage.state, "noData");
  assert.deepEqual(dsh.usageLimits, { state: "disabled" });
  assert.equal(report.scan.unreadableFiles, 0);
  assert.equal(report.scan.skippedArchives, 0);
});

test("DSH without a zstd decoder counts a skipped archive", { skip: !zlib.zstdCompressSync }, async t => {
  const f = fixture(t);
  const now = Date.now();
  f.dshFile("npmissing", "session.jsonl.zstd", zstd(linesText([
    session("skip-1", now - 5000),
    assistant(now - 4000, 1, "deepseek-chat", { input: 123, output: 0 }),
  ])));
  mkdirSync(join(f.root, "empty-bin"));
  const runtime = JSON.parse(readFileSync(f.runtimePath, "utf8"));
  runtime.env.PATH = join(f.root, "empty-bin");
  writeFileSync(f.runtimePath, JSON.stringify(runtime));
  writeFileSync(join(f.root, "no-zstd"), "");
  const report = await f.finish();
  assert.equal(report.programs.find(p => p.program === "dsh").tokenUsage.state, "noData");
  assert.equal(report.scan.skippedArchives, 1);
  assert.equal(report.scan.unreadableFiles, 0);
  assert.equal(f.dshState().skipped, true);
  assert.equal(f.dshState().unreadable, false);
});
