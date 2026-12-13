// Heeler's extension hands answers Chat left in a folder to Pi's question add-on
// (@juicesharp/rpiv-ask-user-question) through its `rpiv:ask-user:*` events.

import { after, beforeEach, suite, test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const EXTENSION = fileURLToPath(new URL("../helper/extensions/heeler-session.js", import.meta.url));
const { default: heelerSession, answerStem, answersFolder, bridgeQuestionAnswers } = await import(pathToFileURL(EXTENSION).href);

const root = mkdtempSync(join(tmpdir(), "heeler-pi-answers-"));
after(() => rmSync(root, { recursive: true, force: true }));

let count = 0;
let folder;
beforeEach(() => {
  folder = join(root, `inbox-${count++}`);
});

/** Pi's event bus, and an add-on that judges answers the way the real one does (strict, all or nothing). */
function fakePi({ questions = 2, closed = [] } = {}) {
  const handlers = new Map();
  const emitted = [];
  const events = {
    on(name, handler) {
      handlers.set(name, [...(handlers.get(name) ?? []), handler]);
    },
    emit(name, payload) {
      emitted.push([name, payload]);
      for (const handler of handlers.get(name) ?? []) handler(payload);
    },
  };
  events.on("rpiv:ask-user:answer", (payload) => {
    const verdict = (ok, code) => events.emit("rpiv:ask-user:answer-result", { toolCallId: payload.toolCallId, requestId: payload.requestId, ok, ...(code ? { code } : {}) });
    if (closed.includes(payload.toolCallId)) return verdict(false, "not_found");
    if (payload.cancel) return verdict(true);
    const done = new Set((payload.answers ?? []).map((a) => a.questionIndex));
    verdict(done.size === questions, done.size === questions ? undefined : "invalid_answer");
  });
  return { program: { events }, events, emitted };
}

const prompt = (events, toolCallId) => events.emit("rpiv:ask-user:prompt", { toolCallId, questions: [] });
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
async function until(check, what) {
  for (let i = 0; i < 100; i++) {
    if (check()) return;
    await sleep(50);
  }
  assert.fail(`timed out: ${what}`);
}
const send = (stem, value) => {
  writeFileSync(join(folder, `${stem}.json.tmp`), JSON.stringify(value));
  writeFileSync(join(folder, `${stem}.json`), readFileSync(join(folder, `${stem}.json.tmp`)));
};
const result = (stem) => JSON.parse(readFileSync(join(folder, `${stem}.result.json`), "utf8"));

suite("answers for Pi's question add-on", () => {
  test("the stem keeps safe characters and replaces the rest", () => {
    assert.equal(answerStem("toolu_01AB-c"), "toolu_01AB-c");
    assert.equal(answerStem("call|x/../y"), "call_x____y");
  });

  test("the folder follows HEELER_PI_ANSWERS_DIR", () => {
    assert.equal(answersFolder({ HEELER_PI_ANSWERS_DIR: "/x" }), "/x");
  });

  test("a program with no event bus is left alone", () => {
    assert.doesNotThrow(() => bridgeQuestionAnswers({}, folder));
    assert.doesNotThrow(() => bridgeQuestionAnswers(undefined, folder));
  });

  test("an open questionnaire is marked, and an answer reaches the add-on once", async () => {
    const { program, events, emitted } = fakePi();
    bridgeQuestionAnswers(program, folder);
    prompt(events, "call-1");
    await until(() => existsSync(join(folder, "call-1.open")), "open marker");
    send("call-1", { answers: [{ questionIndex: 0, optionIndexes: [1] }, { questionIndex: 1, text: "mine", notes: "n" }], globalNote: "g" });
    await until(() => existsSync(join(folder, "call-1.result.json")), "verdict");
    assert.deepEqual(result("call-1"), { ok: true });
    const answers = emitted.filter(([name]) => name === "rpiv:ask-user:answer");
    assert.equal(answers.length, 1);
    assert.equal(answers[0][1].toolCallId, "call-1");
    assert.equal(answers[0][1].globalNote, "g");
    assert.deepEqual(answers[0][1].answers[1], { questionIndex: 1, text: "mine", notes: "n" });
    await until(() => !existsSync(join(folder, "call-1.open")), "marker removed");
    assert.equal(existsSync(join(folder, "call-1.json")), false);
  });

  test("a refused answer is reported and the questionnaire stays open for a corrected one", async () => {
    const { program, events } = fakePi();
    bridgeQuestionAnswers(program, folder);
    prompt(events, "call-2");
    await until(() => existsSync(join(folder, "call-2.open")), "open marker");
    send("call-2", { answers: [{ questionIndex: 0, optionIndexes: [0] }] });
    await until(() => existsSync(join(folder, "call-2.result.json")), "verdict");
    assert.deepEqual(result("call-2"), { ok: false, code: "invalid_answer" });
    assert.equal(existsSync(join(folder, "call-2.open")), true);
    rmSync(join(folder, "call-2.result.json"));
    send("call-2", { answers: [{ questionIndex: 0, optionIndexes: [0] }, { questionIndex: 1, optionIndexes: [0] }] });
    await until(() => existsSync(join(folder, "call-2.result.json")), "second verdict");
    assert.deepEqual(result("call-2"), { ok: true });
  });

  test("cancel is passed through", async () => {
    const { program, events, emitted } = fakePi();
    bridgeQuestionAnswers(program, folder);
    prompt(events, "call-3");
    await until(() => existsSync(join(folder, "call-3.open")), "open marker");
    send("call-3", { cancel: true });
    await until(() => existsSync(join(folder, "call-3.result.json")), "verdict");
    assert.equal(emitted.find(([name]) => name === "rpiv:ask-user:answer")[1].cancel, true);
  });

  test("an unreadable answer is refused as invalid_payload and never reaches the add-on", async () => {
    const { program, events, emitted } = fakePi();
    bridgeQuestionAnswers(program, folder);
    prompt(events, "call-4");
    await until(() => existsSync(join(folder, "call-4.open")), "open marker");
    writeFileSync(join(folder, "call-4.json"), "{not json");
    await until(() => existsSync(join(folder, "call-4.result.json")), "verdict");
    assert.equal(result("call-4").code, "invalid_payload");
    assert.equal(emitted.some(([name]) => name === "rpiv:ask-user:answer"), false);
  });

  test("not_found closes the marker", async () => {
    const { program, events } = fakePi({ closed: ["call-5"] });
    bridgeQuestionAnswers(program, folder);
    prompt(events, "call-5");
    await until(() => existsSync(join(folder, "call-5.open")), "open marker");
    send("call-5", { answers: [] });
    await until(() => existsSync(join(folder, "call-5.result.json")), "verdict");
    assert.equal(result("call-5").code, "not_found");
    await until(() => !existsSync(join(folder, "call-5.open")), "marker removed");
  });

  test("a questionnaire the terminal closed loses its marker", async () => {
    const { program, events } = fakePi();
    bridgeQuestionAnswers(program, folder);
    prompt(events, "call-6");
    await until(() => existsSync(join(folder, "call-6.open")), "open marker");
    events.emit("rpiv:ask-user:blocked", { active: false, toolCallId: "call-6" });
    await until(() => !existsSync(join(folder, "call-6.open")), "marker removed");
  });

  test("an answer left from an earlier questionnaire under the same id is not used", async () => {
    mkdirSync(folder, { recursive: true });
    writeFileSync(join(folder, "call-7.json"), JSON.stringify({ cancel: true }));
    const { program, events, emitted } = fakePi();
    bridgeQuestionAnswers(program, folder);
    prompt(events, "call-7");
    await until(() => existsSync(join(folder, "call-7.open")), "open marker");
    await sleep(500);
    assert.equal(emitted.some(([name]) => name === "rpiv:ask-user:answer"), false);
  });

  test("files a day old are swept", async () => {
    mkdirSync(folder, { recursive: true });
    const old = join(folder, "old.open");
    writeFileSync(old, "{}");
    const longAgo = new Date(Date.now() - 2 * 24 * 60 * 60 * 1000);
    utimesSync(old, longAgo, longAgo);
    const { program, events } = fakePi();
    bridgeQuestionAnswers(program, folder);
    prompt(events, "call-8");
    await until(() => existsSync(join(folder, "call-8.open")), "open marker");
    assert.equal(existsSync(old), false);
  });

  test("the extension listens for questions in a plain herdr pane, and nowhere else", async () => {
    const listening = async (env) => {
      const saved = { ...process.env };
      for (const name of ["HC_TERMINAL_ID", "HERDR_ENV", "HERDR_PANE_ID", "TMUX", "TMUX_PANE", "REX_SESSION"]) delete process.env[name];
      Object.assign(process.env, env);
      const names = [];
      try {
        await heelerSession({ events: { on: (name) => names.push(name), emit() {} }, on() {} });
      } finally {
        for (const name of Object.keys(process.env)) if (!(name in saved)) delete process.env[name];
        Object.assign(process.env, saved);
      }
      return names.includes("rpiv:ask-user:prompt");
    };
    assert.equal(await listening({ HERDR_ENV: "1" }), true);
    assert.equal(await listening({}), false);
  });
});
