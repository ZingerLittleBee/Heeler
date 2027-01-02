import { test } from "node:test";
import assert from "node:assert/strict";
import { reportFromSnapshot } from "../src/usage/buckets.js";

const claude = { accounts: [{ id: "default", isDefault: true, name: null, directory: "/home/u/.claude", state: "ok" }] };
const accountUsage = usage => {
  if (usage.state !== "ok") return usage;
  const { totals, daily, ...rest } = usage;
  return { ...rest, totals: Object.fromEntries(Object.entries(totals).map(([range, { models, directories, ...summary }]) => [range, summary])),
    daily: daily.map(({ models, directories, ...day }) => day) };
};

function snapshotFor(timestamps) {
  return { complete: true, coveredSince: Date.parse(timestamps[0]), buckets: timestamps.flatMap(timestamp =>
    ["claude", "codex", "agy", "omp", "pi", "dsh"].flatMap(program =>
      [{ model: "model" }, { directory: "/project" }].map(dimension => ({
        timestamp, program, ...dimension,
        tokens: { input: 1, cacheRead: 0, cacheWrite: 0, output: 0, reasoning: 0, total: 1 },
        estimatedCostUSD: 0.25, unpricedTokens: 0,
      })))) };
}

test("calendar conversion work scales with timestamps, not bucket dimensions", (t) => {
  const OriginalFormatter = Intl.DateTimeFormat;
  let formatters = 0;
  let conversions = 0;
  t.mock.method(Intl, "DateTimeFormat", class extends OriginalFormatter {
    constructor(...args) { super(...args); formatters++; }
    formatToParts(...args) { conversions++; return super.formatToParts(...args); }
  });
  const timestamps = ["2026-03-08T09:30:00Z", "2026-03-08T10:30:00Z"];
  const snapshot = snapshotFor(timestamps);
  // Multiple models/directories and both programs share each hourly timestamp;
  // only coverage and now add a conversion of their own.
  const report = reportFromSnapshot(snapshot, "America/Los_Angeles", false, Date.parse("2026-03-08T12:00:00Z"), false, claude);
  assert.equal(report.programs[0].tokenUsage.totals.today.tokens.total, 2);
  assert.equal(report.scan.coveredFrom, "2026-03-08");
  assert.equal(formatters, 1);
  assert.ok(conversions <= timestamps.length + 2, `${conversions} calendar conversions for two bucket timestamps, coverage and now`);
});

test("the program's error covers the Accounts its snapshot counted, and the Default one before Accounts", () => {
  const added = { id: "added-id", isDefault: false, name: "added", directory: "/home/u/.claude-2", state: "ok" };
  const states = snapshot => reportFromSnapshot({ complete: true, buckets: [], ...snapshot }, "UTC", true, Date.now(), false,
    { accounts: [...claude.accounts, added] }).programs[0].accounts.map(account => account.tokenUsage.state);
  const errors = { claude: "Could not read the Claude Code Transcripts." };
  assert.deepEqual(states({ errors }), ["error", "noData"]);
  assert.deepEqual(states({ errors, countedAccounts: ["default", "added-id"] }), ["error", "error"]);
  assert.deepEqual(states({ errors: { ...errors, "claude:default": errors.claude }, countedAccounts: ["default"] }), ["error", "noData"]);
});

test("coverage is the first recorded day clamped to the calendar, with or without usage", () => {
  const now = Date.parse("2026-03-09T00:30:00Z");
  const report = coveredSince => reportFromSnapshot({ complete: true, buckets: [], coveredSince }, "UTC", false, now, false, claude);
  assert.equal(report(Date.parse("2026-03-01T23:00:00Z")).scan.coveredFrom, "2026-03-01");
  assert.equal(report(Date.parse("2026-03-01T23:00:00Z")).programs[0].tokenUsage.state, "noData");
  assert.equal(report(Date.parse("2025-12-01T00:00:00Z")).scan.coveredFrom, "2026-02-08");
  assert.equal(report(Date.parse("2026-03-10T00:00:00Z")).scan.coveredFrom, "2026-03-09");
  assert.equal(report(undefined).scan.coveredFrom, null);
});

test("daily totals and coverage honor DST and remain isolated between query time zones", () => {
  const snapshot = snapshotFor([
    "2026-03-08T07:30:00Z", // Previous day in Los Angeles.
    "2026-03-08T09:30:00Z", // Before the spring-forward gap.
    "2026-03-08T10:30:00Z", // After the spring-forward gap.
    "2026-03-08T20:00:00Z", // Next day in Kolkata.
    "2026-03-09T00:15:00Z",
  ]);
  for (const [zone, expected] of [
    ["America/Los_Angeles", { "2026-03-07": 1, "2026-03-08": 4 }],
    ["UTC", { "2026-03-08": 4, "2026-03-09": 1 }],
    ["Asia/Kolkata", { "2026-03-08": 3, "2026-03-09": 2 }],
    ["America/Los_Angeles", { "2026-03-07": 1, "2026-03-08": 4 }],
  ]) {
    const report = reportFromSnapshot(snapshot, zone, false, Date.parse("2026-03-09T00:30:00Z"), false, claude);
    assert.equal(report.scan.coveredFrom, Object.keys(expected)[0]);
    for (const { tokenUsage } of report.programs) {
      assert.deepEqual(Object.fromEntries(tokenUsage.daily.filter(day => day.tokens.total)
        .map(day => [day.date, day.tokens.total])), expected);
      assert.equal(tokenUsage.totals.today.tokens.total, Object.values(expected).at(-1));
      assert.equal(tokenUsage.totals.last30Days.tokens.total, 5);
      assert.equal(tokenUsage.totals.last30Days.estimatedCostUSD, 1.25);
      assert.equal(tokenUsage.models[0].tokens.total, 5);
      assert.equal(tokenUsage.directories[0].tokens.total, 5);
    }
  }
});

test("Codex reports each Account's Token Usage and Usage Limits, its total the counted Accounts' sum", () => {
  const now = Date.parse("2026-03-09T12:00:00Z");
  const bucket = (tokens, account) => ({ timestamp: Date.parse("2026-03-09T10:00:00Z"), program: "codex", model: "gpt-test",
    ...(account === undefined ? {} : { account }), tokens: { input: tokens, cacheRead: 0, cacheWrite: 0, output: 0, reasoning: 0, total: tokens },
    estimatedCostUSD: 0, unpricedTokens: 0 });
  const reading = percent => ({ state: "ok", source: "service", observedAt: "2026-03-09T11:00:00Z",
    windows: [{ id: "primary", durationMinutes: 300, usedPercent: percent, resetsAt: null, expired: false }] });
  const codex = { accounts: [
    { id: "default", isDefault: true, name: null, directory: "/home/u/.codex", state: "ok" },
    { id: "work0001", isDefault: false, name: "work", directory: "/home/u/.codex-work", state: "ok" },
    { id: "gone0001", isDefault: false, name: "gone", directory: "/home/u/.codex-gone", state: "missing" },
  ], suggestions: [{ directory: "/home/u/.codex-2", name: "codex-2", source: "home" }] };
  // Buckets before Accounts carry no Account and are the Default Account's; one left behind by an Account that no longer counts adds nothing.
  const snapshot = { complete: true, buckets: [bucket(10), bucket(5, "work0001"), bucket(100, "gone0001")],
    countedCodexAccounts: ["default", "work0001"], errors: {},
    usageLimits: { codex: reading(20), codexAccounts: { work0001: reading(70) } } };

  const program = reportFromSnapshot(snapshot, "UTC", false, now, false, { ...claude, programs: { codex } }).programs[1];

  assert.equal(program.program, "codex");
  assert.equal(program.tokenUsage.totals.today.tokens.total, 15);
  assert.equal(program.usageLimits.windows[0].usedPercent, 20);
  assert.deepEqual(program.accounts.map(account => [account.id, account.state, account.tokenUsage?.totals.today.tokens.total,
    account.usageLimits?.windows[0].usedPercent]), [["default", "ok", 10, 20], ["work0001", "ok", 5, 70], ["gone0001", "missing", undefined, undefined]]);
  assert.deepEqual(program.accounts[2], { id: "gone0001", isDefault: false, name: "gone", directory: "/home/u/.codex-gone", state: "missing" });
  assert.deepEqual(program.accountSuggestions, codex.suggestions);

  // An Account's own read error is its own; the program's covers the Accounts the snapshot counted.
  const states = errors => reportFromSnapshot({ ...snapshot, errors }, "UTC", false, now, false, { ...claude, programs: { codex } })
    .programs[1].accounts.slice(0, 2).map(account => account.tokenUsage.state);
  assert.deepEqual(states({ "codex:work0001": "Could not read the Codex Transcripts." }), ["ok", "error"]);
  assert.deepEqual(states({ codex: "Could not read the Codex Transcripts." }), ["error", "error"]);
  // A Codex Account added since the last run is not read yet: it has no limits reading.
  const added = reportFromSnapshot({ ...snapshot, countedCodexAccounts: ["default"], usageLimits: { codex: reading(20) } }, "UTC", true, now, false,
    { ...claude, programs: { codex } }).programs[1].accounts[1];
  assert.deepEqual([added.tokenUsage.state, added.usageLimits], ["ok", { state: "unavailable", reason: "notReadYet" }]);

  // Turning off Codex limits reports disabled for Default and readable added Accounts while preserving Token Usage.
  const disabled = reportFromSnapshot(snapshot, "UTC", false, now, false, { ...claude, codexLimits: false, programs: { codex } }).programs[1];
  assert.equal(disabled.tokenUsage.totals.today.tokens.total, 15);
  assert.deepEqual(disabled.usageLimits, { state: "disabled" });
  assert.deepEqual(disabled.accounts.map(account => account.usageLimits), [{ state: "disabled" }, { state: "disabled" }, undefined]);
});

test("without Codex Accounts, the Codex entry lists only its Default Account beside what it reported before", () => {
  const snapshot = snapshotFor(["2026-03-08T09:30:00Z"]);
  const before = reportFromSnapshot(snapshot, "UTC", false, Date.parse("2026-03-08T12:00:00Z"), false, claude).programs[1];
  const codex = { accounts: [{ id: "default", isDefault: true, name: null, directory: "/home/u/.codex", state: "ok" }], suggestions: [] };
  const { accounts, accountSuggestions, ...program } = reportFromSnapshot(snapshot, "UTC", false, Date.parse("2026-03-08T12:00:00Z"), false,
    { ...claude, programs: { codex } }).programs[1];
  assert.deepEqual(program, before);
  assert.deepEqual(accounts, [{ ...codex.accounts[0], tokenUsage: accountUsage(before.tokenUsage), usageLimits: before.usageLimits }]);
  assert.deepEqual(accountSuggestions, []);
});

test("Antigravity sums counted Accounts, marks added Accounts singleSignIn, and hides limits when disabled", () => {
  const now = Date.parse("2026-03-09T12:00:00Z");
  const bucket = (tokens, account) => ({ timestamp: Date.parse("2026-03-09T10:00:00Z"), program: "agy", model: "gemini-3.8-flash",
    ...(account === undefined ? {} : { account }), tokens: { input: tokens, cacheRead: 0, cacheWrite: 0, output: 0, reasoning: 0, total: tokens },
    estimatedCostUSD: 0, unpricedTokens: 0 });
  const reading = { state: "ok", source: "service", plan: "Google AI Pro", observedAt: "2026-03-09T11:00:00Z",
    windows: [{ id: "gemini:5h", label: "Gemini · 5-hour", durationMinutes: 300, usedPercent: 18, resetsAt: null, expired: false }] };
  const agy = { accounts: [
    { id: "default", isDefault: true, name: null, directory: "/home/u/.gemini/antigravity-cli", state: "ok" },
    { id: "alt00001", isDefault: false, name: "alt", directory: "/home/u/.gemini/antigravity-cli-alt", state: "ok" },
  ], suggestions: [{ directory: "/home/u/.gemini/antigravity-cli-2", name: "antigravity-cli-2", source: "home" }] };
  const snapshot = { complete: true, buckets: [bucket(12), bucket(8, "alt00001")],
    countedAgyAccounts: ["default", "alt00001"], errors: {}, usageLimits: { agy: reading } };

  const enabled = reportFromSnapshot(snapshot, "UTC", false, now, false, { ...claude, programs: { agy } }).programs[2];
  assert.equal(enabled.program, "agy");
  assert.equal(enabled.tokenUsage.totals.today.tokens.total, 20);
  assert.equal(enabled.usageLimits.windows[0].usedPercent, 18);
  assert.equal(enabled.accounts[0].usageLimits.windows[0].usedPercent, 18);
  assert.deepEqual(enabled.accounts[1].usageLimits, { state: "unavailable", reason: "singleSignIn" });
  assert.deepEqual(enabled.accountSuggestions, agy.suggestions);

  const disabled = reportFromSnapshot(snapshot, "UTC", false, now, false, { ...claude, programs: { agy }, agyLimits: false }).programs[2];
  assert.deepEqual(disabled.usageLimits, { state: "disabled" });
  assert.deepEqual(disabled.accounts.map(account => account.usageLimits), [{ state: "disabled" }, { state: "disabled" }]);
});
