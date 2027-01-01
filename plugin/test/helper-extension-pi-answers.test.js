import { after, beforeEach, mock, suite, test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const EXTENSION = fileURLToPath(new URL("../helper/extensions/heeler-session.js", import.meta.url));
const { default: heelerSession, answerStem, answersFolder, bridgeQuestionAnswers, removeOwnMarkers } = await import(pathToFileURL(EXTENSION).href);

const root = mkdtempSync(join(tmpdir(), "heeler-pi-answers-"));
after(() => rmSync(root, { recursive: true, force: true }));

let count = 0;
let folder;
beforeEach(() => {
  folder = join(root, `inbox-${count++}`);
});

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
  for (let i = 0; i < 600; i++) {
    if (check()) return;
    await sleep(50);
  }
  assert.fail(`timed out: ${what}`);
}
const send = (stem, value) => writeFileSync(join(folder, `${stem}.json`), JSON.stringify(value));
const result = (stem) => JSON.parse(readFileSync(join(folder, `${stem}.result.json`), "utf8"));

suite("answers for Pi's question add-on", () => {
  test("the stem keeps safe characters and replaces the rest", () => {
    assert.equal(answerStem("toolu_01AB-c"), "toolu_01AB-c");
    assert.equal(answerStem("call|x/../y"), "call_x____y");
  });

  test("the folder follows HEELER_PI_ANSWERS_DIR", () => {
    assert.equal(answersFolder({ HEELER_PI_ANSWERS_DIR: "/x" }), "/x");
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

  test("every session listens for questions, whatever terminal it runs in, and makes the folder", async () => {
    const saved = { ...process.env };
    for (const name of ["HC_TERMINAL_ID", "TMUX", "TMUX_PANE", "REX_SESSION"]) delete process.env[name];
    process.env.HEELER_PI_ANSWERS_DIR = folder;
    const names = [];
    try {
      await heelerSession({ events: { on: (name) => names.push(name), emit() {} }, on() {} });
    } finally {
      for (const name of Object.keys(process.env)) if (!(name in saved)) delete process.env[name];
      Object.assign(process.env, saved);
    }
    assert.equal(names.includes("rpiv:ask-user:prompt"), true);
    assert.equal(existsSync(folder), true);
  });

  test("the marker carries the version, the process id first, the call id and the questions as given", async () => {
    const { program, events } = fakePi();
    bridgeQuestionAnswers(program, folder);
    const questions = [
      { header: "Pick", question: "Which?", multiSelect: false, options: [{ label: "A", description: "first", hasPreview: false }, { label: "B", description: "", hasPreview: false }] },
      { header: "Many", question: "Which ones?", multiSelect: true, options: [{ label: "X", description: "", hasPreview: false }] },
    ];
    events.emit("rpiv:ask-user:prompt", { toolCallId: "call-9", questions });
    await until(() => existsSync(join(folder, "call-9.open")), "open marker");
    const text = readFileSync(join(folder, "call-9.open"), "utf8");
    assert.equal(text.startsWith(`{"v":1,"pid":${process.pid},`), true);
    assert.deepEqual(JSON.parse(text), { v: 1, pid: process.pid, toolCallId: "call-9", kind: "question", questions });
    assert.equal(existsSync(join(folder, "call-9.open.tmp")), false);
  });

  test("an option with a preview keeps the flag and never the preview text", async () => {
    const { program, events } = fakePi();
    bridgeQuestionAnswers(program, folder);
    const options = [{ label: "A", description: "", hasPreview: true, preview: "PREVIEW-BODY", markdown: "MD-BODY" }];
    events.emit("rpiv:ask-user:prompt", { toolCallId: "call-10", questions: [{ header: "", question: "Q", multiSelect: false, options }] });
    await until(() => existsSync(join(folder, "call-10.open")), "open marker");
    const text = readFileSync(join(folder, "call-10.open"), "utf8");
    assert.equal(JSON.parse(text).questions[0].options[0].hasPreview, true);
    assert.equal(text.includes("PREVIEW-BODY") || text.includes("MD-BODY"), false);
  });

  test("long text is clipped and a payload past the limits is marked too large with no questions", async () => {
    const { program, events } = fakePi();
    bridgeQuestionAnswers(program, folder);
    const one = (question, options = [{ label: "A", description: "d", hasPreview: false }]) => ({ header: "H", question, multiSelect: false, options });
    events.emit("rpiv:ask-user:prompt", { toolCallId: "long", questions: [one("q".repeat(5000), [{ label: "l".repeat(900), description: "d".repeat(3000), hasPreview: false }])] });
    events.emit("rpiv:ask-user:prompt", { toolCallId: "many-questions", questions: Array.from({ length: 13 }, () => one("Q")) });
    events.emit("rpiv:ask-user:prompt", { toolCallId: "many-options", questions: [one("Q", Array.from({ length: 25 }, () => ({ label: "o", description: "", hasPreview: false })))] });
    const wide = Array.from({ length: 24 }, () => ({ label: "o".repeat(300), description: "d".repeat(1000), hasPreview: false }));
    events.emit("rpiv:ask-user:prompt", { toolCallId: "wide", questions: Array.from({ length: 12 }, () => one("Q".repeat(2000), wide)) });
    for (const id of ["long", "many-questions", "many-options", "wide"]) await until(() => existsSync(join(folder, `${id}.open`)), id);
    const read = (id) => JSON.parse(readFileSync(join(folder, `${id}.open`), "utf8"));
    const clipped = read("long").questions[0];
    assert.equal(clipped.question.length, 2000);
    assert.equal(clipped.options[0].label.length, 300);
    assert.equal(clipped.options[0].description.length, 1000);
    for (const id of ["many-questions", "many-options", "wide"]) {
      assert.deepEqual(read(id), { v: 1, pid: process.pid, toolCallId: id, kind: "question", tooLarge: true });
    }
  });

  test("clipping never leaves half of a surrogate pair", async () => {
    const { program, events } = fakePi();
    bridgeQuestionAnswers(program, folder);
    const question = `${"q".repeat(1999)}😀tail`;
    events.emit("rpiv:ask-user:prompt", { toolCallId: "pair", questions: [{ header: "", question, multiSelect: false, options: [{ label: "A", description: "", hasPreview: false }] }] });
    await until(() => existsSync(join(folder, "pair.open")), "pair");
    const clipped = JSON.parse(readFileSync(join(folder, "pair.open"), "utf8")).questions[0].question;
    assert.equal(clipped, "q".repeat(1999));
  });

  test("a prompt with no questions still writes a versioned marker, as an older add-on sends it", async () => {
    const { program, events } = fakePi();
    bridgeQuestionAnswers(program, folder);
    events.emit("rpiv:ask-user:prompt", { toolCallId: "old-1", questions: [] });
    events.emit("rpiv:ask-user:prompt", { toolCallId: "old-2" });
    for (const id of ["old-1", "old-2"]) {
      await until(() => existsSync(join(folder, `${id}.open`)), id);
      assert.deepEqual(JSON.parse(readFileSync(join(folder, `${id}.open`), "utf8")), { v: 1, pid: process.pid, toolCallId: id, kind: "question" });
    }
  });

  test("an open question keeps touching its marker, and a closed one stops", async () => {
    mock.timers.enable({ apis: ["setInterval", "Date"], now: Date.now() });
    try {
      const { program, events } = fakePi();
      bridgeQuestionAnswers(program, folder);
      prompt(events, "call-touch");
      const marker = join(folder, "call-touch.open");
      for (let i = 0; i < 100 && !existsSync(marker); i++) await sleep(10);
      assert.equal(existsSync(marker), true);
      const ageSeconds = () => (Date.now() - statSync(marker).mtimeMs) / 1000;
      const hourAgo = new Date(Date.now() - 3600 * 1000);
      utimesSync(marker, hourAgo, hourAgo);

      mock.timers.tick(9000);
      assert.ok(ageSeconds() > 3000, "no touch before ten seconds");
      mock.timers.tick(2000);
      assert.ok(ageSeconds() < 20, "touched within ten seconds");

      utimesSync(marker, hourAgo, hourAgo);
      mock.timers.tick(11000);
      assert.ok(ageSeconds() < 20, "touched again");

      events.emit("rpiv:ask-user:blocked", { active: false, toolCallId: "call-touch" });
      for (let i = 0; i < 300 && existsSync(marker); i++) await sleep(10);
      assert.equal(existsSync(marker), false);
      mock.timers.tick(30000);
      assert.equal(existsSync(marker), false, "a closed question is not recreated by a touch");
    } finally {
      mock.timers.reset();
    }
  });

  test("a process that exits normally takes its markers with it", () => {
    const script = `
      import { bridgeQuestionAnswers } from ${JSON.stringify(pathToFileURL(EXTENSION).href)};
      const handlers = new Map();
      const events = { on: (name, handler) => handlers.set(name, handler), emit() {} };
      bridgeQuestionAnswers({ events }, ${JSON.stringify(folder)});
      await handlers.get("rpiv:ask-user:prompt")({ toolCallId: "exit-1", questions: [] });
      console.log(process.pid);
    `;
    const run = spawnSync(process.execPath, ["--input-type=module", "-e", script], { encoding: "utf8" });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(existsSync(folder), true);
    assert.equal(existsSync(join(folder, "exit-1.open")), false);
  });

  test("removeOwnMarkers removes this process's markers and leaves another process's", () => {
    mkdirSync(folder, { recursive: true });
    writeFileSync(join(folder, "mine.open"), JSON.stringify({ v: 1, pid: process.pid, toolCallId: "mine" }));
    writeFileSync(join(folder, "old-style.open"), JSON.stringify({ toolCallId: "old-style", pid: process.pid }));
    writeFileSync(join(folder, "theirs.open"), JSON.stringify({ v: 1, pid: process.pid + 1, toolCallId: "theirs" }));
    writeFileSync(join(folder, "mine.json"), "{}");
    removeOwnMarkers(folder);
    assert.equal(existsSync(join(folder, "mine.open")), false);
    assert.equal(existsSync(join(folder, "old-style.open")), false);
    assert.equal(existsSync(join(folder, "theirs.open")), true);
    assert.equal(existsSync(join(folder, "mine.json")), true);
  });
});
