import { test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";

import { bridgeFormAnswers } from "../helper/extensions/heeler-session.js";

const html = '<form><input type="radio" name="size" value="small"></form>';

function setUp(t, form = html) {
  const folder = mkdtempSync(join(tmpdir(), "heeler-omp-"));
  t.after(() => rmSync(folder, { recursive: true, force: true }));
  const terminal = {};
  const base = {
    formDialog(_html, options) {
      return new Promise((resolve) => {
        terminal.answer = resolve;
        options.signal.addEventListener("abort", () => {
          terminal.closed = true;
          resolve(undefined);
        });
      });
    },
  };
  let onToolCall;
  bridgeFormAnswers({ typebox: {}, on: (name, handler) => name === "tool_call" && (onToolCall = handler) }, folder);
  onToolCall({ toolName: "ask", toolCallId: "call|1", input: { html: form } }, { ui: Object.create(base) });
  return { folder, base, terminal };
}

async function until(check) {
  for (let i = 0; i < 100 && !check(); i += 1) await sleep(20);
  assert.ok(check());
}

test("an answer file submits the form and closes the terminal's", async (t) => {
  const { folder, base, terminal } = setUp(t);
  const result = base.formDialog(html, {});
  await until(() => existsSync(join(folder, "call_1.open")));
  writeFileSync(join(folder, "call_1.json"), JSON.stringify({ data: { size: "small" } }));

  assert.deepEqual(await result, { data: { size: "small" } });
  assert.equal(terminal.closed, true);
  assert.equal(JSON.parse(readFileSync(join(folder, "call_1.result.json"), "utf8")).ok, true);
  assert.equal(existsSync(join(folder, "call_1.open")), false);
});

test("the terminal's answer comes back unchanged", async (t) => {
  const { folder, base, terminal } = setUp(t);
  const result = base.formDialog(html, {});
  await until(() => terminal.answer);
  terminal.answer({ data: { size: "large" } });

  assert.deepEqual(await result, { data: { size: "large" } });
  assert.equal(existsSync(join(folder, "call_1.open")), false);
});

test("an unreadable answer is refused and the form stays", async (t) => {
  const { folder, base, terminal } = setUp(t);
  const result = base.formDialog(html, {});
  await until(() => existsSync(join(folder, "call_1.open")));
  writeFileSync(join(folder, "call_1.json"), "nope");
  await until(() => existsSync(join(folder, "call_1.result.json")));

  assert.equal(JSON.parse(readFileSync(join(folder, "call_1.result.json"), "utf8")).ok, false);
  terminal.answer({ data: {} });
  await result;
});

test("a form with hidden inputs is left to the terminal", async (t) => {
  const hidden = '<form><input type="hidden" name="token" value="x"></form>';
  const { folder, base, terminal } = setUp(t, hidden);
  base.formDialog(hidden, { signal: new AbortController().signal });
  terminal.answer({ data: {} });
  await sleep(20);

  assert.equal(existsSync(join(folder, "call_1.open")), false);
});
