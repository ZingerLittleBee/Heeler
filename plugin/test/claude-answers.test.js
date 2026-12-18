import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";

import { installClaudeAnswerHook } from "../src/claude-answers.js";

const SCRIPT = fileURLToPath(new URL("../src/claude-answer-hook.sh", import.meta.url));

function hook(dir, event, extra = {}) {
  const child = spawn("/bin/sh", [SCRIPT], { env: { PATH: process.env.PATH, HEELER_CLAUDE_ANSWERS_DIR: dir } });
  const output = [];
  child.stdout.on("data", (chunk) => output.push(chunk));
  const done = new Promise((resolve) =>
    child.on("close", (code) => resolve({ code, stdout: Buffer.concat(output).toString() })),
  );
  child.stdin.end(JSON.stringify({ hook_event_name: event, tool_name: "Bash", ...extra }));
  return { child, done };
}

async function waitingName(dir) {
  for (let i = 0; i < 100; i += 1) {
    const open = existsSync(dir) ? readdirSync(dir).find((file) => file.endsWith(".open")) : undefined;
    if (open) return open.slice(0, -".open".length);
    await sleep(50);
  }
  throw new Error("no open request");
}

function folder(t) {
  const dir = mkdtempSync(join(tmpdir(), "heeler-claude-answers-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test("a written answer is printed as the decision", async (t) => {
  const dir = folder(t);
  const { done } = hook(dir, "PermissionRequest", { tool_input: { command: "ls" } });
  const name = await waitingName(dir);
  assert.equal(name.split(".")[0], String(process.pid));
  assert.match(readFileSync(join(dir, `${name}.open`), "utf8"), /"command":"ls"/);
  writeFileSync(join(dir, `${name}.json`), '{"decision":1}');
  assert.deepEqual(await done, { code: 0, stdout: '{"decision":1}' });
  assert.deepEqual(readdirSync(dir), [`${name}.sent`]);
});

test("an answer given in the terminal releases the wait", async (t) => {
  const dir = folder(t);
  const { done } = hook(dir, "PermissionRequest");
  await waitingName(dir);
  await hook(dir, "PostToolUse").done;
  assert.deepEqual(await done, { code: 0, stdout: "" });
  assert.deepEqual(readdirSync(dir), []);
});

test("SIGTERM clears the request", async (t) => {
  const dir = folder(t);
  const { child, done } = hook(dir, "PermissionRequest");
  await waitingName(dir);
  child.kill("SIGTERM");
  await done;
  assert.deepEqual(readdirSync(dir), []);
});

test("plan approvals are not held", async (t) => {
  const dir = folder(t);
  assert.deepEqual(await hook(dir, "PermissionRequest", { tool_name: "ExitPlanMode" }).done, { code: 0, stdout: "" });
});

test("the hook is installed under the home folder and refreshed", (t) => {
  const home = folder(t);
  const target = join(home, ".heeler", "claude-answers", "hook.sh");
  installClaudeAnswerHook({ home });
  writeFileSync(target, "old");
  installClaudeAnswerHook({ home });
  assert.equal(readFileSync(target, "utf8"), readFileSync(SCRIPT, "utf8"));
});
