import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { VERCEL_PROGRAM, vercelLimitsEnabled, readVercelLimits } from "../src/usage/vercel-limits.js";

const RESET = "2026-01-15T00:00:00Z";
const WINDOW_RESET = "2026-01-01T05:00:00Z";
const MARKER = "fx-unknown-marker-7f3a";

const usage = (fields = {}) => JSON.stringify({
  kind: "usage", schema_version: 2, source: "ai_gateway", status: "ready", reason: null, token_pass: null, ...fields,
}) + "\n";

function fixture(t, { present = true, output = "", code = 0 } = {}) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "heeler-vercel-limits-")));
  const bin = join(root, "bin");
  const work = join(root, "work");
  const logFile = join(root, "fx-log.json");
  mkdirSync(bin, { recursive: true });
  mkdirSync(work, { recursive: true });
  if (present) {
    writeFileSync(join(bin, "fx"), `#!${process.execPath}
const fs = require('node:fs');
const assert = require('node:assert/strict');
assert.deepEqual(process.argv.slice(2), ['usage', '--json']);
fs.writeFileSync(${JSON.stringify(logFile)}, JSON.stringify({
  argv: process.argv.slice(2), cwd: process.cwd(), test: process.env.FX_TEST,
  dropped: process.env.DROPPED ?? null, number: process.env.NUMBER ?? null }));
process.stdout.write(${JSON.stringify(output)});
process.exitCode = ${code};
`, { mode: 0o755 });
  }
  const env = { PATH: `${bin}:/usr/bin:/bin`, HOME: root, FX_TEST: "present", DROPPED: null, NUMBER: 7 };
  const runtime = { env };
  const read = async () => {
    const report = await readVercelLimits(runtime, work);
    assert.equal(String(JSON.stringify(report)).includes(MARKER), false);
    return report;
  };
  const readLog = () => JSON.parse(readFileSync(logFile, "utf8"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  return { root, work, runtime, read, readLog };
}

async function readOutput(t, fields, options = {}) {
  const f = fixture(t, { output: typeof fields === "string" ? fields : usage(fields), ...options });
  return { f, report: await f.read() };
}

test("$5 plan reports both windows exactly with the expected request", async t => {
  assert.equal(VERCEL_PROGRAM, "Vercel Token Pass");
  const { f, report } = await readOutput(t, {
    extra: MARKER,
    token_pass: {
      granted: "5.00", remaining: "1.25", resets_at: RESET, extra: MARKER,
      window: { limit: "2.00", used: "0.50", started_at: "2026-01-01T00:00:00Z", resets_at: WINDOW_RESET, extra: MARKER },
    },
  });
  assert.equal(report.state, "ok");
  assert.equal(report.source, "service");
  assert.equal(Number.isFinite(Date.parse(report.observedAt)), true);
  assert.deepEqual(report.windows, [
    { id: "monthly", label: "Monthly", durationMinutes: null, usedPercent: 75, resetsAt: "2026-01-15T00:00:00.000Z", expired: false },
    { id: "fiveHour", label: "5-hour", durationMinutes: 300, usedPercent: 25, resetsAt: "2026-01-01T05:00:00.000Z", expired: false },
  ]);
  const log = f.readLog();
  assert.deepEqual(log.argv, ["usage", "--json"]);
  assert.equal(log.cwd, f.work);
  assert.equal(log.test, "present");
  assert.equal(log.dropped, null);
  assert.equal(log.number, null);
});

test("Plus plan with null window reports only the monthly window", async t => {
  const { report } = await readOutput(t, {
    token_pass: { granted: "20.00", remaining: "18.00", resets_at: RESET, window: null },
  });
  assert.equal(report.windows.length, 1);
  assert.deepEqual(report.windows.map(window => window.usedPercent), [10]);
  assert.equal(report.windows[0].resetsAt, "2026-01-15T00:00:00.000Z");
});

test("missing granted uses five times the window limit", async t => {
  const { report } = await readOutput(t, {
    token_pass: {
      remaining: "1.00", resets_at: RESET,
      window: { limit: "2.00", used: "1.00", resets_at: WINDOW_RESET },
    },
  });
  assert.equal(report.windows[0].usedPercent, 90);
  assert.equal(report.windows[1].usedPercent, 50);
});

test("missing granted and window reports one window with null percent", async t => {
  const { report } = await readOutput(t, {
    token_pass: { remaining: "1.00", resets_at: RESET },
  });
  assert.deepEqual(report.windows, [{
    id: "monthly", label: "Monthly", durationMinutes: null, usedPercent: null,
    resetsAt: "2026-01-15T00:00:00.000Z", expired: false,
  }]);
});

test("exhausted quota clamps to 100", async t => {
  for (const [tokenPass, expected] of [
    [{ granted: "5", remaining: "0", window: null, resets_at: RESET }, [100]],
    [{ granted: "5", remaining: "-0.5", window: null, resets_at: RESET }, [100]],
    [{ granted: "5", remaining: "5", window: { limit: "2", used: "3", resets_at: RESET } }, [0, 100]],
  ]) {
    const { report } = await readOutput(t, { token_pass: tokenPass });
    assert.deepEqual(report.windows.map(window => window.usedPercent), expected);
  }
});

test("null or invalid amounts give null percentages", async t => {
  for (const [tokenPass, expected] of [
    [{ granted: "5", remaining: null, window: null }, [null]],
    [{ granted: "5", remaining: "", window: null }, [null]],
    [{ granted: "5", remaining: 5, window: null }, [null]],
    [{ granted: 5, remaining: "1", window: { limit: "2", used: "1" } }, [null, 50]],
    [{ granted: "5", remaining: "1", window: { limit: "2", used: null } }, [80, null]],
    [{ granted: "5", remaining: "1", window: { limit: null, used: "1" } }, [80, null]],
  ]) {
    const { report } = await readOutput(t, { token_pass: tokenPass });
    assert.deepEqual(report.windows.map(window => window.usedPercent), expected);
  }
});

test("invalid reset times become null", async t => {
  const { report } = await readOutput(t, {
    token_pass: {
      granted: "5", remaining: "1", resets_at: "not-a-date",
      window: { limit: "2", used: "1", resets_at: 123 },
    },
  });
  assert.equal(report.windows[0].resetsAt, null);
  assert.equal(report.windows[1].resetsAt, null);
});

test("missing fx returns null", async t => {
  const f = fixture(t, { present: false });
  assert.equal(await f.read(), null);
});

test("not signed in returns null", async t => {
  const output = "{\"kind\":\"usage\",\"schema_version\":2,\"source\":\"ai_gateway\",\"period\":\"month\",\"status\":\"unavailable\",\"reason\":\"no_gateway_sign_in\",\"fetched_at_ms\":null,\"budget\":null,\"totals\":{},\"models\":[],\"codex\":null,\"grok\":null,\"google\":null,\"token_pass\":null}\n";
  const f = fixture(t, { output, code: 1 });
  assert.equal(await f.read(), null);
  assert.deepEqual(f.readLog().argv, ["usage", "--json"]);
});

test("refresh_needed without a pass is requestFailed", async t => {
  const { report } = await readOutput(t, { status: "unavailable", reason: "refresh_needed", token_pass: null });
  assert.deepEqual(report, { state: "error", reason: "requestFailed" });
});

test("ready without a token pass returns null", async t => {
  const { report } = await readOutput(t, { status: "ready", token_pass: null });
  assert.equal(report, null);
  const raw = JSON.stringify({ kind: "usage", schema_version: 2, source: "ai_gateway", status: "ready", reason: null }) + "\n";
  const missing = await readOutput(t, raw);
  assert.equal(missing.report, null);
});

test("source other than ai_gateway without a pass returns null", async t => {
  const { report } = await readOutput(t, {
    source: "chatgpt", status: "failed", reason: "boom", token_pass: null,
  });
  assert.equal(report, null);
});

test("failed or fetching status without a pass is requestFailed", async t => {
  for (const fields of [
    { status: "failed", reason: "boom", token_pass: null },
    { status: "fetching", reason: null, token_pass: null },
  ]) {
    const { report } = await readOutput(t, fields);
    assert.deepEqual(report, { state: "error", reason: "requestFailed" });
  }
});

test("failed status or exit 1 with a token pass still reports the card", async t => {
  const tokenPass = { granted: "5", remaining: "1", resets_at: RESET, window: null };
  const failedStatus = await readOutput(t, { status: "failed", reason: "boom", token_pass: tokenPass });
  assert.equal(failedStatus.report.state, "ok");
  assert.equal(failedStatus.report.windows[0].usedPercent, 80);
  const exitOne = await readOutput(t, { token_pass: tokenPass }, { code: 1 });
  assert.equal(exitOne.report.state, "ok");
  assert.equal(exitOne.report.windows[0].usedPercent, 80);
});

test("output that is not JSON is invalidResponse", async t => {
  const { report } = await readOutput(t, "not json\n");
  assert.deepEqual(report, { state: "error", reason: "invalidResponse" });
});

test("wrong kind is invalidResponse", async t => {
  const { report } = await readOutput(t, { kind: "credits" });
  assert.deepEqual(report, { state: "error", reason: "invalidResponse" });
});

test("invalid token pass or window shape is invalidResponse", async t => {
  const pass = await readOutput(t, { token_pass: "bad" });
  assert.deepEqual(pass.report, { state: "error", reason: "invalidResponse" });
  const window = await readOutput(t, { token_pass: { remaining: "1", window: "bad" } });
  assert.deepEqual(window.report, { state: "error", reason: "invalidResponse" });
});

test("exit 1 with no output is requestFailed", async t => {
  const f = fixture(t, { code: 1 });
  assert.deepEqual(await f.read(), { state: "error", reason: "requestFailed" });
});

test("vercelLimitsEnabled accepts only an object with enabled strictly true", t => {
  const root = mkdtempSync(join(tmpdir(), "heeler-vercel-enabled-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const path = join(root, "vercel-limits.json");
  for (const [contents, expected] of [
    [null, false],
    ["{bad", false],
    ["null", false],
    ["[]", false],
    ["true", false],
    [JSON.stringify({ enabled: false }), false],
    [JSON.stringify({ enabled: "true" }), false],
    [JSON.stringify({ enabled: 1 }), false],
    [JSON.stringify({ enabled: true }), true],
    [JSON.stringify({ enabled: true, extra: 1 }), true],
  ]) {
    if (contents === null) rmSync(path, { force: true });
    else writeFileSync(path, contents);
    assert.equal(vercelLimitsEnabled(root), expected, String(contents));
  }
  assert.equal(vercelLimitsEnabled(null), false);
  assert.equal(vercelLimitsEnabled(undefined), false);
  assert.equal(vercelLimitsEnabled(42), false);
  assert.equal(vercelLimitsEnabled({}), false);
});
