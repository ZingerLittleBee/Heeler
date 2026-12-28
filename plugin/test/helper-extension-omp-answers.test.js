import { mock, test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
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
  for (let i = 0; i < 1500 && !check(); i += 1) await sleep(20);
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

test("the marker carries the version, the process id first, the call id and the form", async (t) => {
  const { folder, base, terminal } = setUp(t);
  const result = base.formDialog(html, {});
  await until(() => existsSync(join(folder, "call_1.open")));
  const text = readFileSync(join(folder, "call_1.open"), "utf8");

  assert.equal(text.startsWith(`{"v":1,"pid":${process.pid},`), true);
  assert.deepEqual(JSON.parse(text), { v: 1, pid: process.pid, toolCallId: "call|1", kind: "form", html });
  assert.equal(existsSync(join(folder, "call_1.open.tmp")), false);
  terminal.answer({ data: {} });
  await result;
});

test("a form too large for a marker is marked so and carries no html", async (t) => {
  const large = `<form>${"<input type=\"text\" name=\"a\">".repeat(3000)}</form>`;
  const { folder, base, terminal } = setUp(t, large);
  const result = base.formDialog(large, {});
  await until(() => existsSync(join(folder, "call_1.open")));

  assert.deepEqual(JSON.parse(readFileSync(join(folder, "call_1.open"), "utf8")), {
    v: 1,
    pid: process.pid,
    toolCallId: "call|1",
    kind: "form",
    tooLarge: true,
  });
  terminal.answer({ data: {} });
  await result;
});

test("a form is sized in bytes, so a multibyte one past the limit is marked too large", async (t) => {
  const wide = `<form><label>${"表".repeat(30000)}<input type="text" name="a"></label></form>`;
  assert.equal(wide.length < 64 * 1024, true);
  const { folder, base, terminal } = setUp(t, wide);
  const result = base.formDialog(wide, {});
  await until(() => existsSync(join(folder, "call_1.open")));

  assert.equal(JSON.parse(readFileSync(join(folder, "call_1.open"), "utf8")).tooLarge, true);
  terminal.answer({ data: {} });
  await result;
});

test("a form with a hidden input is left to the terminal and leaves no marker", async (t) => {
  const hidden = '<form><input type="hidden" name="id" value="1"><input type="radio" name="size" value="s"></form>';
  const { folder, base, terminal } = setUp(t, hidden);
  const result = base.formDialog(hidden, { signal: new AbortController().signal });
  await until(() => terminal.answer);

  assert.equal(existsSync(join(folder, "call_1.open")), false);
  terminal.answer({ data: {} });
  await result;
});

test("an open form keeps touching its marker", async (t) => {
  const { folder, base, terminal } = setUp(t);
  mock.timers.enable({ apis: ["setInterval", "Date"], now: Date.now() });
  t.after(() => mock.timers.reset());
  const result = base.formDialog(html, {});
  const marker = join(folder, "call_1.open");
  await until(() => existsSync(marker));
  const ageSeconds = () => (Date.now() - statSync(marker).mtimeMs) / 1000;
  const hourAgo = new Date(Date.now() - 3600 * 1000);
  utimesSync(marker, hourAgo, hourAgo);

  mock.timers.tick(9000);
  assert.ok(ageSeconds() > 3000, "no touch before ten seconds");
  mock.timers.tick(2000);
  assert.ok(ageSeconds() < 20, "touched within ten seconds");

  mock.timers.reset();
  terminal.answer({ data: {} });
  await result;
});
