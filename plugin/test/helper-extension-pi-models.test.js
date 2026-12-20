import { after, beforeEach, suite, test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const EXTENSION = fileURLToPath(new URL("../helper/extensions/heeler-session.js", import.meta.url));
const { bridgeModelSwitch, modelsFolder } = await import(pathToFileURL(EXTENSION).href);

const root = mkdtempSync(join(tmpdir(), "heeler-pi-models-"));
after(() => rmSync(root, { recursive: true, force: true }));

let count = 0;
let folder;
beforeEach(() => {
  folder = join(root, `models-${count++}`);
});

const MODELS = [
  { provider: "anthropic", id: "sonnet", name: "Sonnet", reasoning: true },
  { provider: "openai", id: "gpt", name: "GPT", reasoning: false },
];

function fakePi({ idle = true, credentials = true, listing = "models", thinking = true } = {}) {
  const handlers = new Map();
  const state = { model: MODELS[0], level: "medium", calls: [] };
  const context = {
    sessionManager: { getSessionId: () => "sess-1" },
    isIdle: () => idle,
    get model() {
      return state.model;
    },
  };
  if (listing === "models") context.models = { list: async () => MODELS };
  else context.modelRegistry = { getAvailable: () => MODELS };
  const program = {
    on(name, handler) {
      handlers.set(name, [...(handlers.get(name) ?? []), handler]);
    },
    async setModel(model) {
      state.calls.push(["setModel", model.id]);
      if (!credentials) return false;
      state.model = model;
      return true;
    },
    getThinkingLevel: () => state.level,
  };
  const fire = (name) => Promise.all((handlers.get(name) ?? []).map((handler) => handler({}, context)));
  if (thinking) {
    program.setThinkingLevel = (level) => {
      state.calls.push(["setThinkingLevel", level]);
      state.level = level;
      void fire("thinking_level_select");
    };
  }
  return { program, fire, state, context, setIdle: (value) => (idle = value) };
}

const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
async function until(check, what) {
  for (let i = 0; i < 100; i++) {
    if (check()) return;
    await sleep(50);
  }
  assert.fail(`timed out: ${what}`);
}
const read = (name) => JSON.parse(readFileSync(join(folder, name), "utf8"));
const request = (value) => writeFileSync(join(folder, "sess-1.switch.json"), JSON.stringify(value));

suite("model switching for Pi and Oh My Pi", () => {
  test("the folder honours the environment override", () => {
    assert.equal(modelsFolder({ HEELER_PI_MODELS_DIR: "/x" }), "/x");
  });

  test("a session publishes its models, the active one and the thinking level", async () => {
    const pi = fakePi();
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    const state = read("sess-1.json");
    assert.deepEqual(state.models.map((model) => model.id), ["sonnet", "gpt"]);
    assert.deepEqual(state.current, { provider: "anthropic", id: "sonnet" });
    assert.equal(state.thinking, "medium");
    assert.ok(state.levels.includes("high"));
    assert.equal(state.canSetThinking, true);
  });

  test("Pi's registry lists the models when there is no models API", async () => {
    const pi = fakePi({ listing: "registry" });
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    assert.equal(read("sess-1.json").models.length, 2);
  });

  test("a current model outside the list is not reported as active", async () => {
    const pi = fakePi();
    pi.state.model = { provider: "unknown", id: "unknown" };
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    assert.equal(read("sess-1.json").current, null);
  });

  test("a switch request sets the model and reports it", async () => {
    const pi = fakePi();
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    request({ provider: "openai", modelId: "gpt" });
    await until(() => existsSync(join(folder, "sess-1.result.json")), "result");
    assert.deepEqual(read("sess-1.result.json"), { ok: true });
    assert.deepEqual(pi.state.calls, [["setModel", "gpt"]]);
    assert.deepEqual(read("sess-1.json").current, { provider: "openai", id: "gpt" });
    assert.equal(existsSync(join(folder, "sess-1.switch.json")), false);
  });

  test("the thinking level rides along or goes alone", async () => {
    const pi = fakePi();
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    request({ thinking: "high" });
    await until(() => existsSync(join(folder, "sess-1.result.json")), "result");
    assert.deepEqual(pi.state.calls, [["setThinkingLevel", "high"]]);
    assert.equal(read("sess-1.json").thinking, "high");
  });

  test("a busy Agent refuses and changes nothing", async () => {
    const pi = fakePi({ idle: false });
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    request({ provider: "openai", modelId: "gpt" });
    await until(() => existsSync(join(folder, "sess-1.result.json")), "result");
    assert.deepEqual(read("sess-1.result.json"), { ok: false, code: "busy" });
    assert.deepEqual(pi.state.calls, []);
  });

  test("an unknown model and a missing key are reported", async () => {
    const pi = fakePi({ credentials: false });
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    request({ provider: "nobody", modelId: "none" });
    await until(() => existsSync(join(folder, "sess-1.result.json")), "not found");
    assert.equal(read("sess-1.result.json").code, "not_found");
    rmSync(join(folder, "sess-1.result.json"));
    request({ provider: "openai", modelId: "gpt" });
    await until(() => existsSync(join(folder, "sess-1.result.json")), "no key");
    assert.equal(read("sess-1.result.json").code, "no_credentials");
  });

  test("an unreadable request is refused", async () => {
    const pi = fakePi();
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    writeFileSync(join(folder, "sess-1.switch.json"), "{nope");
    await until(() => existsSync(join(folder, "sess-1.result.json")), "result");
    assert.equal(read("sess-1.result.json").code, "invalid_payload");
  });

  test("a program with no setModel gets no bridge", async () => {
    const pi = fakePi();
    delete pi.program.setModel;
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    assert.equal(existsSync(folder), false);
  });

  test("the stale sweep keeps a live session's state file and removes a dead one", async () => {
    mkdirSync(folder, { recursive: true });
    const liveFile = join(folder, "live-session.json");
    const deadFile = join(folder, "dead-session.json");
    writeFileSync(liveFile, JSON.stringify({ models: [], current: null, pid: process.pid }));
    writeFileSync(deadFile, JSON.stringify({ models: [], current: null, pid: 99999999 }));
    const old = new Date(Date.now() - 48 * 60 * 60 * 1000);
    utimesSync(liveFile, old, old);
    utimesSync(deadFile, old, old);

    const pi = fakePi();
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");

    assert.equal(existsSync(liveFile), true);
    assert.equal(existsSync(deadFile), false);
  });

  test("a thinking level change in the TUI republishes the state file", async () => {
    const pi = fakePi();
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    assert.equal(read("sess-1.json").thinking, "medium");

    pi.state.level = "xhigh";
    await pi.fire("thinking_level_select");
    assert.equal(read("sess-1.json").thinking, "xhigh");
  });

  test("repeated thinking switches do not collide with async thinking_level_select", async () => {
    const pi = fakePi();
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    const levels = ["off", "minimal", "low", "medium", "high"];
    for (let i = 0; i < 20; i++) {
      const target = levels[i % levels.length];
      rmSync(join(folder, "sess-1.result.json"), { force: true });
      request({ thinking: target });
      await until(() => existsSync(join(folder, "sess-1.result.json")), `result ${i}`);
      assert.deepEqual(read("sess-1.result.json"), { ok: true });
      assert.equal(read("sess-1.json").thinking, target);
    }
  });

  test("published thinking levels match Pi's thinkingLevelMap rules", async () => {
    const pi = fakePi();
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    assert.deepEqual(read("sess-1.json").levels, ["off", "minimal", "low", "medium", "high"]);

    pi.state.model = MODELS[1];
    await pi.fire("model_select");
    assert.deepEqual(read("sess-1.json").levels, ["off"]);

    pi.state.model = {
      provider: "anthropic",
      id: "sonnet",
      name: "Sonnet",
      reasoning: true,
      thinkingLevelMap: { minimal: null, xhigh: "xhigh", max: "max" },
    };
    await pi.fire("model_select");
    assert.deepEqual(read("sess-1.json").levels, ["off", "low", "medium", "high", "xhigh", "max"]);
  });

  test("an unsupported thinking level is refused without calling setThinkingLevel", async () => {
    const pi = fakePi();
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    request({ thinking: "xhigh" });
    await until(() => existsSync(join(folder, "sess-1.result.json")), "unsupported result");
    assert.deepEqual(read("sess-1.result.json"), { ok: false, code: "unsupported_level" });
    assert.deepEqual(pi.state.calls, []);
    assert.equal(read("sess-1.json").thinking, "medium");
  });

  test("a clamped thinking level is refused instead of reporting ok", async () => {
    const pi = fakePi();
    pi.program.setThinkingLevel = () => {
      pi.state.level = "low";
      void pi.fire("thinking_level_select");
    };
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    request({ thinking: "high" });
    await until(() => existsSync(join(folder, "sess-1.result.json")), "clamped result");
    assert.deepEqual(read("sess-1.result.json"), { ok: false, code: "unsupported_level" });
    assert.equal(read("sess-1.json").thinking, "low");
  });

  test("a combined model and thinking request refuses without changing the model when thinking is unsupported", async () => {
    const pi = fakePi();
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    request({ provider: "openai", modelId: "gpt", thinking: "high" });
    await until(() => existsSync(join(folder, "sess-1.result.json")), "combined unsupported result");
    assert.deepEqual(read("sess-1.result.json"), { ok: false, code: "unsupported_level" });
    assert.deepEqual(pi.state.calls, []);
    assert.deepEqual(pi.state.model, MODELS[0]);
    assert.equal(pi.state.level, "medium");
    assert.deepEqual(read("sess-1.json").current, { provider: "anthropic", id: "sonnet" });
  });

  test("published thinking levels follow Oh My Pi thinking.efforts", async () => {
    const pi = fakePi();
    const ompModels = [
      {
        provider: "openai-codex",
        id: "gpt-6-luna",
        name: "GPT 6 Luna",
        reasoning: true,
        thinking: { mode: "effort", efforts: ["low", "medium", "high", "xhigh", "max"] },
      },
      {
        provider: "devin",
        id: "swe-2-flash",
        name: "SWE 2 Flash",
        reasoning: true,
        thinking: { mode: "effort", efforts: ["medium"], unverified: true },
      },
    ];
    pi.context.models = { list: async () => ompModels };
    pi.state.model = ompModels[0];
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    assert.deepEqual(read("sess-1.json").levels, ["off", "low", "medium", "high", "xhigh", "max"]);

    pi.state.model = ompModels[1];
    await pi.fire("turn_start");
    assert.deepEqual(read("sess-1.json").levels, ["off", "medium"]);
  });

  test("model and thinking changes without select events republish on poll", async () => {
    const pi = fakePi();
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    assert.deepEqual(read("sess-1.json").current, { provider: "anthropic", id: "sonnet" });
    assert.equal(read("sess-1.json").thinking, "medium");

    pi.state.model = MODELS[1];
    pi.state.level = "off";
    await until(
      () => read("sess-1.json").current?.id === "gpt" && read("sess-1.json").thinking === "off",
      "poll republished state",
    );
    assert.deepEqual(read("sess-1.json").levels, ["off"]);
  });

  test("session switch and shutdown remove stale session files", async () => {
    const pi = fakePi();
    let sessionId = "sess-1";
    pi.context.sessionManager.getSessionId = () => sessionId;
    bridgeModelSwitch(pi.program, folder);
    await pi.fire("session_start");
    assert.equal(existsSync(join(folder, "sess-1.json")), true);
    writeFileSync(join(folder, "sess-1.switch.json"), "{}");
    writeFileSync(join(folder, "sess-1.result.json"), "{}");

    sessionId = "sess-2";
    await pi.fire("session_switch");
    assert.equal(existsSync(join(folder, "sess-1.json")), false);
    assert.equal(existsSync(join(folder, "sess-1.switch.json")), false);
    assert.equal(existsSync(join(folder, "sess-1.result.json")), false);
    assert.equal(existsSync(join(folder, "sess-2.json")), true);

    await pi.fire("session_shutdown");
    assert.equal(existsSync(join(folder, "sess-2.json")), false);
    assert.equal(existsSync(join(folder, "sess-2.switch.json")), false);
    assert.equal(existsSync(join(folder, "sess-2.result.json")), false);
  });
});
