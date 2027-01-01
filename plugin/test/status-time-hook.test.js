import { test, suite, beforeEach, afterEach } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { parse } from "smol-toml";

const SCRIPT = fileURLToPath(new URL("../src/status-time-hook.js", import.meta.url));
const PANE_ID = "w1:p2";

suite("status time hook", () => {
  let home;
  let callsPath;

  beforeEach(() => {
    home = mkdtempSync(join(tmpdir(), "status-time-hook-"));
    callsPath = join(home, "calls.jsonl");
  });

  afterEach(() => rmSync(home, { recursive: true, force: true }));

  function stub(response, exitCode = 0) {
    const path = join(home, "herdr");
    writeFileSync(
      path,
      `#!${process.execPath}
const { appendFileSync } = require("node:fs");
const args = process.argv.slice(2);
appendFileSync(${JSON.stringify(callsPath)}, JSON.stringify(args) + "\\n");
if (args[0] === "agent") {
  process.stdout.write(${JSON.stringify(JSON.stringify(response))});
  process.exit(${exitCode});
}
`,
      { mode: 0o755 },
    );
    return path;
  }

  function run(agent, options = {}) {
    const response = options.response ?? { result: { agent } };
    const startedAt = Date.now();
    const result = spawnSync(process.execPath, [SCRIPT], {
      env: {
        PATH: process.env.PATH,
        HERDR_BIN_PATH: stub(response, options.exitCode),
        HERDR_PLUGIN_EVENT_JSON: JSON.stringify({ data: { pane_id: PANE_ID, agent_status: "done" } }),
      },
      encoding: "utf8",
      timeout: 10_000,
    });
    const calls = existsSync(callsPath)
      ? readFileSync(callsPath, "utf8").trim().split("\n").map((line) => JSON.parse(line))
      : [];
    return { result, startedAt, reports: calls.filter((args) => args[0] === "pane") };
  }

  function stampedAt(report, sequence) {
    const token = report[report.indexOf("--token") + 1];
    const match = /^heeler_status=(\d+):(\d+)$/.exec(token);
    assert.equal(Number(match[1]), sequence);
    return Number(match[2]);
  }

  test("the manifest runs it on every status change", () => {
    const manifest = parse(readFileSync(new URL("../herdr-plugin.toml", import.meta.url), "utf8"));
    assert.ok(manifest.events.some((hook) =>
      hook.on === "pane.agent_status_changed" && hook.command[1] === "src/status-time-hook.js"));
  });

  for (const status of ["working", "blocked", "done"]) {
    test(`stamps a ${status} agent with its sequence and the hook's start time`, () => {
      const { result, startedAt, reports } = run({ agent_status: status, state_change_seq: 7 });
      assert.equal(result.status, 0, result.stderr);
      assert.equal(reports.length, 1);
      assert.deepEqual(reports[0].slice(0, 5), ["pane", "report-metadata", PANE_ID, "--source", "heeler"]);
      assert.equal(reports[0][reports[0].indexOf("--seq") + 1], "7");
      const at = stampedAt(reports[0], 7);
      assert.ok(at >= startedAt && at <= Date.now());
    });
  }

  test("restamps when the sequence moved on", () => {
    const { reports } = run({ agent_status: "done", state_change_seq: 9, tokens: { heeler_status: "8:1000" } });
    assert.equal(reports.length, 1);
    stampedAt(reports[0], 9);
  });

  test("keeps the first time while the sequence is unchanged", () => {
    const { result, reports } = run({ agent_status: "done", state_change_seq: 9, tokens: { heeler_status: "9:1000" } });
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(reports, []);
  });

  test("stamps an idle agent whose completion was seen at once", () => {
    const { reports } = run({ agent_status: "idle", state_change_seq: 4, completion_seq: 4 });
    assert.equal(reports.length, 1);
  });

  for (const [name, agent] of [
    ["an idle agent that did no work", { agent_status: "idle", state_change_seq: 4 }],
    ["an agent that never changed state", { agent_status: "working", state_change_seq: 0 }],
    ["an unknown status", { agent_status: "unknown", state_change_seq: 4 }],
  ]) {
    test(`does not stamp ${name}`, () => {
      const { result, reports } = run(agent);
      assert.equal(result.status, 0, result.stderr);
      assert.deepEqual(reports, []);
    });
  }

  test("exits quietly when the agent is gone", () => {
    const { result, reports } = run(null, { response: { error: { code: "agent_not_found" } }, exitCode: 1 });
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(reports, []);
  });

  test("fails on any other herdr error", () => {
    const { result, reports } = run(null, { response: { error: { code: "server_unavailable" } }, exitCode: 1 });
    assert.equal(result.status, 1);
    assert.deepEqual(reports, []);
  });
});
