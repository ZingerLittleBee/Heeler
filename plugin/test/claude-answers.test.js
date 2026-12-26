import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { chmodSync, existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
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

test("PostToolUse for another call of the same tool leaves a waiting request open", async (t) => {
  const dir = folder(t);
  const { done } = hook(dir, "PermissionRequest", {
    tool_name: "Read",
    tool_input: { file_path: "/etc/hosts" },
  });
  const name = await waitingName(dir);
  await hook(dir, "PostToolUse", {
    tool_name: "Read",
    tool_input: { file_path: "/tmp/unrelated.txt" },
  }).done;
  assert.equal(existsSync(join(dir, `${name}.open`)), true);
  writeFileSync(join(dir, `${name}.json`), '{"decision":1}');
  assert.deepEqual(await done, { code: 0, stdout: '{"decision":1}' });
  assert.deepEqual(readdirSync(dir), [`${name}.sent`]);
});

test("PostToolUse clears only the matching call when tool_use_id or tool_input matches", async (t) => {
  const dir = folder(t);
  const kept = hook(dir, "PermissionRequest", {
    tool_name: "Read",
    tool_use_id: "toolu_keep",
    tool_input: { file_path: "/etc/hosts" },
  });
  const keptName = await waitingName(dir);
  await hook(dir, "PostToolUse", {
    tool_name: "Read",
    tool_use_id: "toolu_other",
    tool_input: { file_path: "/etc/hosts" },
  }).done;
  assert.equal(existsSync(join(dir, `${keptName}.open`)), true);
  await hook(dir, "PostToolUse", {
    tool_name: "Read",
    tool_use_id: "toolu_keep",
    tool_input: { file_path: "/etc/hosts" },
  }).done;
  assert.deepEqual(await kept.done, { code: 0, stdout: "" });
  assert.deepEqual(readdirSync(dir), []);
});

test("an answered question clears its request even though PostToolUse adds the answers to tool_input", async (t) => {
  const dir = folder(t);
  const questions = [
    {
      question: "Pick one",
      header: "Pick",
      options: [
        { label: "A", description: "first" },
        { label: "B", description: "second" },
      ],
      multiSelect: false,
    },
  ];
  const waiting = hook(dir, "PermissionRequest", { tool_name: "AskUserQuestion", tool_input: { questions } });
  const name = await waitingName(dir);

  await hook(dir, "PostToolUse", {
    tool_name: "AskUserQuestion",
    tool_use_id: "toolu_other_question",
    tool_input: { questions: [{ ...questions[0], question: "Pick another" }], answers: { "Pick another": "A" } },
  }).done;
  assert.equal(existsSync(join(dir, `${name}.open`)), true);

  await hook(dir, "PostToolUse", {
    tool_name: "AskUserQuestion",
    tool_use_id: "toolu_question",
    tool_input: { questions, answers: { "Pick one": "A" }, annotations: {} },
  }).done;
  assert.deepEqual(await waiting.done, { code: 0, stdout: "" });
  assert.deepEqual(readdirSync(dir), []);
});

test("Stop clears open requests without deleting sent acknowledgments", async (t) => {
  const dir = folder(t);
  const answered = hook(dir, "PermissionRequest", { tool_input: { command: "ls" } });
  const answeredName = await waitingName(dir);
  writeFileSync(join(dir, `${answeredName}.json`), '{"decision":1}');
  assert.deepEqual(await answered.done, { code: 0, stdout: '{"decision":1}' });

  const waiting = hook(dir, "PermissionRequest", { tool_input: { command: "pwd" } });
  await waitingName(dir);

  await hook(dir, "Stop").done;
  assert.deepEqual(await waiting.done, { code: 0, stdout: "" });
  assert.deepEqual(readdirSync(dir), [`${answeredName}.sent`]);
});

test("PostToolUse handles large payloads quickly with or without open requests", async (t) => {
  const budget = 15_000;
  const dir = folder(t);
  const big = 'a"b\\c{d}[e]"tool_use_id":"nested"'.repeat(12000);

  const t0 = performance.now();
  await hook(dir, "PostToolUse", {
    tool_name: "Edit",
    tool_input: { file_path: "/tmp/a.swift" },
    tool_response: { originalFile: big },
    tool_use_id: "toolu_big_no_open",
  }).done;
  const elapsedNoOpen = performance.now() - t0;
  assert.ok(elapsedNoOpen < budget, `expected fast exit without open requests, took ${elapsedNoOpen}ms`);

  const waiting = hook(dir, "PermissionRequest", {
    tool_name: "Edit",
    tool_use_id: "toolu_big_match",
    tool_input: { file_path: "/tmp/a.swift" },
  });
  await waitingName(dir);

  const t1 = performance.now();
  await hook(dir, "PostToolUse", {
    tool_name: "Edit",
    tool_input: { file_path: "/tmp/a.swift" },
    tool_response: { originalFile: big },
    tool_use_id: "toolu_big_match",
  }).done;
  const elapsedWithOpen = performance.now() - t1;
  assert.ok(elapsedWithOpen < budget, `expected linear parsing on large payload, took ${elapsedWithOpen}ms`);
  assert.deepEqual(await waiting.done, { code: 0, stdout: "" });
  assert.deepEqual(readdirSync(dir), []);

  const writeWaiting = hook(dir, "PermissionRequest", {
    tool_name: "Write",
    tool_input: { file_path: "/tmp/large.json", content: big },
  });
  const writeName = await waitingName(dir);

  const t2 = performance.now();
  await hook(dir, "PostToolUse", {
    tool_name: "Write",
    tool_input: { file_path: "/tmp/other.json", content: big },
  }).done;
  const elapsedWriteMismatch = performance.now() - t2;
  assert.ok(elapsedWriteMismatch < budget, `expected linear parsing on large mismatched tool_input, took ${elapsedWriteMismatch}ms`);
  assert.equal(existsSync(join(dir, `${writeName}.open`)), true);

  const t3 = performance.now();
  await hook(dir, "PostToolUse", {
    tool_name: "Write",
    tool_input: { file_path: "/tmp/large.json", content: big },
  }).done;
  const elapsedWriteMatch = performance.now() - t3;
  assert.ok(elapsedWriteMatch < budget, `expected linear parsing on large matching tool_input, took ${elapsedWriteMatch}ms`);
  assert.deepEqual(await writeWaiting.done, { code: 0, stdout: "" });
  assert.deepEqual(readdirSync(dir), []);
});

test("hook claims the answer atomically before reading it", async (t) => {
  const dir = folder(t);
  const shimDir = folder(t);
  const catShim = join(shimDir, "cat");
  writeFileSync(
    catShim,
    '#!/bin/sh\nif [ "$#" -gt 0 ]; then sleep 0.6; fi\nexec /bin/cat "$@"\n',
  );
  chmodSync(catShim, 0o755);

  const child = spawn("/bin/sh", [SCRIPT], {
    env: { PATH: `${shimDir}:${process.env.PATH}`, HEELER_CLAUDE_ANSWERS_DIR: dir },
  });
  const output = [];
  child.stdout.on("data", (chunk) => output.push(chunk));
  const done = new Promise((resolve) =>
    child.on("close", (code) => resolve({ code, stdout: Buffer.concat(output).toString() })),
  );
  child.stdin.end(
    JSON.stringify({ hook_event_name: "PermissionRequest", tool_name: "Bash", tool_input: { command: "ls" } }),
  );

  const name = await waitingName(dir);
  writeFileSync(join(dir, `${name}.json`), '{"decision":1}');

  let claimed = false;
  for (let i = 0; i < 40; i += 1) {
    if (existsSync(join(dir, `${name}.taken`))) {
      claimed = true;
      assert.equal(existsSync(join(dir, `${name}.json`)), false);
      break;
    }
    await sleep(50);
  }
  assert.equal(claimed, true);
  assert.deepEqual(await done, { code: 0, stdout: '{"decision":1}' });
  assert.deepEqual(readdirSync(dir), [`${name}.sent`]);
});

test("SIGTERM clears the request", async (t) => {
  const dir = folder(t);
  const { child, done } = hook(dir, "PermissionRequest");
  await waitingName(dir);
  child.kill("SIGTERM");
  await done;
  assert.deepEqual(readdirSync(dir), []);
});

test("the hook is installed under the home folder and refreshed", (t) => {
  const home = folder(t);
  const target = join(home, ".heeler", "claude-answers", "hook.sh");
  installClaudeAnswerHook({ home });
  writeFileSync(target, "old");
  installClaudeAnswerHook({ home });
  assert.equal(readFileSync(target, "utf8"), readFileSync(SCRIPT, "utf8"));
});

test("hook awk regexes use POSIX-portable bracket expressions and parse fields after nested arrays", async (t) => {
  const script = readFileSync(SCRIPT, "utf8");
  assert.doesNotMatch(script, /\/[^/\n]*\[[^/\n]*\\[[\]]/);

  const dir = folder(t);
  const kept = hook(dir, "PermissionRequest", {
    tool_name: "Bash",
    tool_input: { command: "ls", args: [1, { nested: [2, 3] }] },
    tool_use_id: "toolu_after_nested",
  });
  const keptName = await waitingName(dir);
  await hook(dir, "PostToolUse", {
    tool_name: "Bash",
    tool_input: { command: "pwd", args: [4, { nested: [5, 6] }] },
    tool_use_id: "toolu_other_after_nested",
  }).done;
  assert.equal(existsSync(join(dir, `${keptName}.open`)), true);
  await hook(dir, "PostToolUse", {
    tool_name: "Bash",
    tool_input: { command: "ls", args: [1, { nested: [2, 3] }] },
    tool_use_id: "toolu_after_nested",
  }).done;
  assert.deepEqual(await kept.done, { code: 0, stdout: "" });
  assert.deepEqual(readdirSync(dir), []);
});
