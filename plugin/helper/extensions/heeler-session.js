// Heeler's extension for Pi and Oh My Pi (ADR 0033). The Host Helper copies this
// one file into each program's extension folder, or the app writes it there when
// the user asks (native Windows, and a Rex Host's Chat), and those programs load
// every session on the Host through it, so outside a herdr-core Terminal, a tmux
// Pane (ADR 0046) or a Rex terminal (ADR 0056) it does nothing at all. It imports
// only Node built-ins, since it runs from that folder.

import { execFile } from "node:child_process";
import { mkdirSync, readFileSync, readdirSync, realpathSync, renameSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { mkdir, readFile, readdir, rename, rm, writeFile } from "node:fs/promises";
import { connect } from "node:net";
import { homedir } from "node:os";
import { basename, dirname, isAbsolute, join } from "node:path";
import { fileURLToPath } from "node:url";

const SESSION_LABEL = "heeler.session";
const SOCKET_TIMEOUT_MS = 1200;
const PS_TIMEOUT_MS = 5000;
const POWERSHELL_TIMEOUT_MS = 10000;
const PI_PACKAGES = ["@earendil-works/pi-coding-agent", "@mariozechner/pi-coding-agent"];
const FIRST_STATUS_RELEASE = { major: 1, minor: 1 };
const STATUS_MESSAGE_LIMIT = 512;
const TMUX_STATUS_OPTION = "@heeler-status";
const TMUX_SESSION_OPTION = "@heeler-session";
const TMUX_TIMEOUT_MS = 8000;
/** Beside this extension's own folder: where a Rex terminal's session goes, one file per process (ADR 0056). */
// Rex session report format v2: a block can report without REX_SESSION.
const REX_SESSION_FOLDER = "heeler-session";
/** A folder nothing tidied for long is still looked through only this far. */
const REX_SWEEP_LIMIT = 256;
/** Programs known to report done, so their idle ends no turn (tmux-heeler-status-v1.json). */
export const DONE_REPORTERS = new Set(["claude-code", "codex", "pi", "omp", "grok", "grok-build", "droid", "antigravity"]);
const SETTLED_WORDS = new Set(["idle", "done"]);

/** The start time in a Linux `/proc/<pid>/stat`, in clock ticks since boot. */
export function startTimeFromStat(stat) {
  // The command name may hold spaces and parentheses; the last ")" ends it.
  const start = stat.slice(stat.lastIndexOf(")") + 2).split(" ")[19];
  return /^\d+$/.test(start ?? "") ? start : null;
}

/** A child's stdout. It never holds the process open. */
function outputOf(start) {
  return new Promise((done, fail) => {
    start((error, stdout) => (error ? fail(error) : done(stdout))).unref();
  });
}

/**
 * The system's own PowerShell, or null where Windows does not say where it is. A
 * bare name is looked for first in the working folder, which is the Agent's project.
 */
function windowsPowerShell() {
  const root = process.env.SystemRoot;
  return root ? `${root}\\System32\\WindowsPowerShell\\v1.0\\powershell.exe` : null;
}

/** What the app's process reader reads for this process, or null. */
async function processStart(pid) {
  try {
    if (process.platform === "linux") return startTimeFromStat(await readFile(`/proc/${pid}/stat`, "utf8"));
    if (process.platform === "win32") {
      const powerShell = windowsPowerShell();
      if (!powerShell) return null;
      // Windows has no file to read it from. The creation FILETIME, which is what
      // the app's read prints too (ADR 0034).
      const output = await outputOf((finish) =>
        execFile(
          powerShell,
          [
            "-NoLogo",
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            `(Get-Process -Id ${Number(pid)}).StartTime.ToFileTimeUtc()`,
          ],
          { timeout: POWERSHELL_TIMEOUT_MS, windowsHide: true },
          finish,
        ),
      );
      return /^\d+$/.test(output.trim()) ? output.trim() : null;
    }
    const output = await outputOf((finish) =>
      execFile(
        "/bin/ps",
        ["-o", "lstart=", "-p", String(pid)],
        { timeout: PS_TIMEOUT_MS, env: { LC_ALL: "C", TZ: "UTC" } },
        finish,
      ),
    );
    return output.trim() || null;
  } catch {
    return null;
  }
}

/** Sends one line and gives up at the timeout. Never rejects, and never holds the process open. */
function sendLine(path, line) {
  return new Promise((done) => {
    const socket = connect(path);
    const finish = () => {
      clearTimeout(timer);
      socket.destroy();
      done();
    };
    const timer = setTimeout(finish, SOCKET_TIMEOUT_MS);
    timer.unref();
    socket.unref();
    socket.on("connect", () => socket.write(line));
    socket.on("data", (chunk) => {
      if (chunk.includes(0x0a)) finish();
    });
    socket.on("error", finish);
    socket.on("close", finish);
  });
}

/**
 * True for the program holding the Terminal. A subagent or a `pi -p` a tool
 * started shares the Terminal's environment but must not rename its session,
 * and outside the terminal interface stdout is not Heeler's to write to.
 */
function holdsTheTerminal(context) {
  return context.hasUI !== false && (context.mode === undefined || context.mode === "tui");
}

// One after another, so a slow answer cannot let an older session land last.
let labels = Promise.resolve();

/** A process's creation time never changes, and on Windows each read starts a PowerShell. */
let ownStart = null;

function sendSessionLabel(socket, terminal, session, file, notSent) {
  labels = labels.then(async () => {
    ownStart ??= await processStart(process.pid);
    // Windows has no other evidence, and Chat drops a label with no start for good.
    if (!ownStart && process.platform === "win32") return notSent();
    const value = { session, ...(file ? { file } : {}), pid: process.pid, ...(ownStart ? { start: ownStart } : {}) };
    const request = {
      jsonrpc: "2.0",
      id: 1,
      method: "terminal.label",
      params: { terminal, labels: { [SESSION_LABEL]: JSON.stringify(value) } },
    };
    await sendLine(socket, `${JSON.stringify(request)}\n`);
  }).catch(() => {});
}

const WINDOWS_HELD_OPEN = new Set(["EPERM", "EACCES", "EBUSY"]);
const REPLACE_RETRY_MS = 50;
const REPLACE_RETRIES = 100;

function isHeldOpen(error) {
  return process.platform === "win32" && WINDOWS_HELD_OPEN.has(error?.code);
}

async function replaceFile(from, to) {
  for (let left = REPLACE_RETRIES; ; left -= 1) {
    try {
      return await rename(from, to);
    } catch (error) {
      if (left === 0 || !isHeldOpen(error)) throw error;
    }
    await new Promise((done) => setTimeout(done, REPLACE_RETRY_MS).unref());
  }
}

function discard(path) {
  try {
    rmSync(path, { force: true });
    return true;
  } catch (error) {
    if (!isHeldOpen(error)) throw error;
    return false;
  }
}

const ASK_PROMPT = "rpiv:ask-user:prompt";
const ASK_BLOCKED = "rpiv:ask-user:blocked";
const ASK_ANSWER = "rpiv:ask-user:answer";
const ASK_RESULT = "rpiv:ask-user:answer-result";
const ANSWER_POLL_MS = 200;
const ANSWER_OPEN_LIMIT_MS = 6 * 60 * 60 * 1000;
const ANSWER_STALE_MS = 24 * 60 * 60 * 1000;
const MARKER_TOUCH_MS = 10 * 1000;

export function answersFolder(env = process.env) {
  return env.HEELER_PI_ANSWERS_DIR || join(homedir(), ".heeler", "pi-answers");
}

export function answerStem(toolCallId) {
  return String(toolCallId).replace(/[^A-Za-z0-9_-]/g, "_").slice(0, 120);
}

const MARKER_VERSION = 1;
const MARKER_LIMITS = { text: 2000, label: 300, description: 1000, questions: 12, options: 24, bytes: 32 * 1024, html: 64 * 1024 };
const markerFolders = new Set();
let exitHooked = false;

const clip = (value, limit) => {
  if (typeof value !== "string") return "";
  const head = value.slice(0, limit);
  const last = head.charCodeAt(head.length - 1);
  return value.length > limit && last >= 0xd800 && last <= 0xdbff ? head.slice(0, -1) : head;
};

export function markerFor(prompt, toolCallId, pid = process.pid) {
  const marker = { v: MARKER_VERSION, pid, toolCallId: String(toolCallId), kind: "question" };
  const source = prompt?.questions;
  if (!Array.isArray(source) || source.length === 0) return marker;
  if (source.length > MARKER_LIMITS.questions) return { ...marker, tooLarge: true };
  const questions = [];
  for (const entry of source) {
    const options = Array.isArray(entry?.options) ? entry.options : [];
    if (options.length > MARKER_LIMITS.options) return { ...marker, tooLarge: true };
    questions.push({
      header: clip(entry?.header, MARKER_LIMITS.label),
      question: clip(entry?.question, MARKER_LIMITS.text),
      multiSelect: entry?.multiSelect === true,
      options: options.map((option) => ({
        label: clip(option?.label, MARKER_LIMITS.label),
        description: clip(option?.description, MARKER_LIMITS.description),
        hasPreview: option?.hasPreview === true,
      })),
    });
  }
  const sized = { ...marker, questions };
  return Buffer.byteLength(JSON.stringify(sized)) > MARKER_LIMITS.bytes ? { ...marker, tooLarge: true } : sized;
}

export function formMarkerFor(html, toolCallId, pid = process.pid) {
  const marker = { v: MARKER_VERSION, pid, toolCallId: String(toolCallId), kind: "form" };
  return typeof html === "string" && Buffer.byteLength(html) <= MARKER_LIMITS.html ? { ...marker, html } : { ...marker, tooLarge: true };
}

export function writeMarker(folder, stem, marker) {
  mkdirSync(folder, { recursive: true, mode: 0o700 });
  const path = join(folder, `${stem}.open`);
  writeFileSync(`${path}.tmp`, JSON.stringify(marker), { mode: 0o600 });
  renameSync(`${path}.tmp`, path);
  markerFolders.add(folder);
  if (exitHooked) return;
  exitHooked = true;
  process.once("exit", () => {
    for (const known of markerFolders) removeOwnMarkers(known);
  });
}

export function touchMarker(folder, stem) {
  try {
    const now = new Date();
    utimesSync(join(folder, `${stem}.open`), now, now);
  } catch {
  }
}

export function removeOwnMarkers(folder, pid = process.pid) {
  try {
    for (const name of readdirSync(folder)) {
      if (!name.endsWith(".open")) continue;
      try {
        const marker = JSON.parse(readFileSync(join(folder, name), "utf8"));
        if (marker?.pid === pid) rmSync(join(folder, name), { force: true });
      } catch {
      }
    }
  } catch {
  }
}

export function bridgeQuestionAnswers(program, folder = answersFolder()) {
  try {
    try {
      mkdirSync(folder, { recursive: true, mode: 0o700 });
    } catch {
    }
    const events = program?.events;
    if (typeof events?.on !== "function" || typeof events?.emit !== "function") return;
    const openQuestionnaires = new Map();
    const requests = new Map();
    let swept = false;

    const finish = (stem) => {
      const entry = openQuestionnaires.get(stem);
      if (!entry) return;
      clearInterval(entry.timer);
      openQuestionnaires.delete(stem);
      for (const name of [`${stem}.open`, `${stem}.json`]) discard(join(folder, name));
    };

    const writeResult = async (stem, verdict) => {
      const path = join(folder, `${stem}.result.json`);
      await writeFile(`${path}.tmp`, JSON.stringify(verdict), { mode: 0o600 });
      await replaceFile(`${path}.tmp`, path);
    };

    const take = (stem, toolCallId) => {
      const path = join(folder, `${stem}.json`);
      let value;
      try {
        value = JSON.parse(readFileSync(path, "utf8"));
      } catch (error) {
        if (error?.code === "ENOENT" || isHeldOpen(error)) return;
        value = null;
      }
      rmSync(path, { force: true });
      const requestId = `heeler-${stem}-${Date.now().toString(36)}`;
      requests.set(requestId, stem);
      if (value === null || typeof value !== "object") {
        requests.delete(requestId);
        return void writeResult(stem, { ok: false, code: "invalid_payload", reason: "unreadable answer" }).catch(() => {});
      }
      const payload = { toolCallId, requestId };
      if (Array.isArray(value.answers)) payload.answers = value.answers;
      if (typeof value.globalNote === "string") payload.globalNote = value.globalNote;
      if (value.cancel === true) payload.cancel = true;
      events.emit(ASK_ANSWER, payload);
    };

    events.on(ASK_RESULT, (verdict) => {
      try {
        const stem = requests.get(verdict?.requestId);
        if (!stem) return;
        requests.delete(verdict.requestId);
        const { ok = false, code, reason } = verdict;
        writeResult(stem, { ok, ...(code ? { code } : {}), ...(reason ? { reason } : {}) })
          .catch(() => {})
          .then(() => {
            if (ok || code === "not_found" || code === "unsupported_host") finish(stem);
          });
      } catch {
      }
    });
    events.on(ASK_BLOCKED, (state) => {
      try {
        if (state?.active === false && state.toolCallId) setTimeout(() => finish(answerStem(state.toolCallId)), 2000).unref();
      } catch {
      }
    });
    events.on(ASK_PROMPT, async (prompt) => {
      try {
        if (!prompt?.toolCallId) return;
        const toolCallId = String(prompt.toolCallId);
        const stem = answerStem(toolCallId);
        await mkdir(folder, { recursive: true, mode: 0o700 });
        if (!swept) {
          swept = true;
          for (const name of readdirSync(folder)) {
            const path = join(folder, name);
            try {
              if (Date.now() - statSync(path).mtimeMs > ANSWER_STALE_MS) rmSync(path, { force: true });
            } catch {
            }
          }
        }
        for (const name of [`${stem}.json`, `${stem}.result.json`]) rmSync(join(folder, name), { force: true });
        writeMarker(folder, stem, markerFor(prompt, toolCallId));
        const opened = Date.now();
        let touched = opened;
        clearInterval(openQuestionnaires.get(stem)?.timer);
        const timer = setInterval(() => {
          try {
            if (Date.now() - opened > ANSWER_OPEN_LIMIT_MS) return finish(stem);
            if (Date.now() - touched >= MARKER_TOUCH_MS) {
              touched = Date.now();
              touchMarker(folder, stem);
            }
            take(stem, toolCallId);
          } catch {
          }
        }, ANSWER_POLL_MS);
        timer.unref();
        openQuestionnaires.set(stem, { timer });
      } catch {
      }
    });
  } catch {
  }
}

const HIDDEN_INPUT = /type\s*=\s*["']?hidden\b/i;

export function bridgeFormAnswers(program, folder = answersFolder()) {
  try {
    if (!program?.typebox || typeof program.on !== "function") return;
    const wrapped = new WeakSet();
    const calls = new Map();
    program.on("tool_call", (event, context) => {
      try {
        const html = event?.input?.html;
        if (event?.toolName !== "ask" || !event.toolCallId || typeof html !== "string" || HIDDEN_INPUT.test(html)) return;
        let owner = context?.ui;
        while (owner && !Object.hasOwn(owner, "formDialog")) owner = Object.getPrototypeOf(owner);
        if (typeof owner?.formDialog !== "function") return;
        calls.set(html, String(event.toolCallId));
        if (wrapped.has(owner)) return;
        wrapped.add(owner);
        const original = owner.formDialog;
        owner.formDialog = function (form, options) {
          const toolCallId = calls.get(form);
          if (!toolCallId) return original.call(this, form, options);
          calls.delete(form);
          return answerForm(original.bind(this), form, options, toolCallId, folder);
        };
      } catch {
      }
    });
  } catch {
  }
}

async function answerForm(original, html, options, toolCallId, folder) {
  const stem = answerStem(toolCallId);
  const path = (suffix) => join(folder, `${stem}${suffix}`);
  try {
    mkdirSync(folder, { recursive: true, mode: 0o700 });
    for (const name of readdirSync(folder)) {
      try {
        if (Date.now() - statSync(join(folder, name)).mtimeMs > ANSWER_STALE_MS) {
          rmSync(join(folder, name), { force: true });
        }
      } catch {
      }
    }
    for (const suffix of [".json", ".result.json"]) rmSync(path(suffix), { force: true });
    writeMarker(folder, stem, formMarkerFor(html, toolCallId));
  } catch {
    return original(html, options);
  }
  const close = new AbortController();
  const signal = options?.signal ? AbortSignal.any([options.signal, close.signal]) : close.signal;
  let timer;
  let touched = Date.now();
  const answered = new Promise((resolve) => {
    timer = setInterval(() => {
      try {
        if (Date.now() - touched >= MARKER_TOUCH_MS) {
          touched = Date.now();
          touchMarker(folder, stem);
        }
        let data;
        try {
          data = JSON.parse(readFileSync(path(".json"), "utf8"))?.data;
        } catch (error) {
          if (error?.code === "ENOENT" || isHeldOpen(error)) return;
        }
        rmSync(path(".json"), { force: true });
        const ok = data !== null && typeof data === "object" && !Array.isArray(data);
        writeFileSync(path(".result.tmp"), JSON.stringify(ok ? { ok } : { ok, code: "invalid_payload" }), { mode: 0o600 });
        renameSync(path(".result.tmp"), path(".result.json"));
        if (!ok) return;
        clearInterval(timer);
        resolve({ data });
        close.abort();
      } catch {
      }
    }, ANSWER_POLL_MS);
  });
  try {
    return await Promise.race([answered, original(html, { ...options, signal })]);
  } finally {
    clearInterval(timer);
    for (const suffix of [".open", ".json"]) discard(path(suffix));
  }
}

const MODEL_POLL_MS = 300;
const MODEL_STALE_MS = 24 * 60 * 60 * 1000;
const EXTENDED_THINKING_LEVELS = ["off", "minimal", "low", "medium", "high", "xhigh", "max"];

function supportedThinkingLevels(model) {
  if (!model) return [];
  if (Array.isArray(model.thinkingLevels)) return model.thinkingLevels;
  if (Array.isArray(model.thinking?.efforts)) {
    return [...new Set(["off", ...model.thinking.efforts])];
  }
  if (!model.reasoning) return ["off"];
  return EXTENDED_THINKING_LEVELS.filter((level) => {
    const mapped = model.thinkingLevelMap?.[level];
    if (mapped === null) return false;
    if (level === "xhigh" || level === "max") return mapped !== undefined;
    return true;
  });
}

export function modelsFolder(env = process.env) {
  return env.HEELER_PI_MODELS_DIR || join(homedir(), ".heeler", "pi-models");
}

async function availableModels(program, context) {
  const listed = (await context?.models?.list?.()) ?? context?.modelRegistry?.getAvailable?.() ?? [];
  return Array.isArray(listed) ? listed.filter((model) => model?.provider && model?.id) : [];
}

function isProcessAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error?.code === "EPERM";
  }
}

export function bridgeModelSwitch(program, folder = modelsFolder()) {
  try {
    if (typeof program?.setModel !== "function") return;
    let context;
    let timer;
    let stem;
    let swept = false;
    let writeSeq = 0;
    let publishChain = Promise.resolve();
    let lastSnapshot = "";
    let polling = false;

    const currentSnapshot = () => {
      if (!context) return "";
      const current = context.model ?? context.models?.current?.();
      const thinking = program.getThinkingLevel?.() ?? null;
      return JSON.stringify([current?.provider ?? null, current?.id ?? null, thinking]);
    };

    const atomicWrite = async (path, value) => {
      const tmp = `${path}.${process.pid}.${++writeSeq}.tmp`;
      try {
        await writeFile(tmp, JSON.stringify(value), { mode: 0o600 });
        await replaceFile(tmp, path);
      } catch (error) {
        rmSync(tmp, { force: true });
        throw error;
      }
    };

    const removeFiles = (target) => {
      if (!target) return;
      for (const suffix of [".json", ".switch.json", ".result.json"]) discard(join(folder, `${target}${suffix}`));
    };

    const writeState = async () => {
      const target = stem;
      if (!context || !target) return;
      const models = await availableModels(program, context);
      if (target !== stem) return;
      const current = context.model ?? context.models?.current?.();
      const thinking = program.getThinkingLevel?.() ?? null;
      const levels = supportedThinkingLevels(current);
      const state = {
        models: models.map((model) => ({ provider: model.provider, id: model.id, name: model.name ?? model.id })),
        current: current && models.some((model) => model.provider === current.provider && model.id === current.id)
          ? { provider: current.provider, id: current.id }
          : null,
        thinking,
        levels,
        canSetThinking: typeof program.setThinkingLevel === "function",
        pid: process.pid,
      };
      lastSnapshot = JSON.stringify([current?.provider ?? null, current?.id ?? null, thinking]);
      await atomicWrite(join(folder, `${target}.json`), state);
    };

    const publish = () => {
      const next = publishChain.catch(() => {}).then(writeState);
      publishChain = next;
      return next;
    };

    const writeResult = (verdict, target = stem) => {
      if (!target || target !== stem) return Promise.resolve();
      return atomicWrite(join(folder, `${target}.result.json`), verdict);
    };

    const take = async () => {
      const activeStem = stem;
      if (!activeStem) return;
      const path = join(folder, `${activeStem}.switch.json`);
      let request;
      try {
        request = JSON.parse(readFileSync(path, "utf8"));
      } catch (error) {
        if (error?.code === "ENOENT" || isHeldOpen(error)) return;
        request = null;
      }
      if (!discard(path)) return;
      if (request === null || typeof request !== "object") {
        return writeResult({ ok: false, code: "invalid_payload", reason: "unreadable request" }, activeStem);
      }
      if (context?.isIdle?.() === false) return writeResult({ ok: false, code: "busy" }, activeStem);
      let nextModel;
      if (typeof request.provider === "string" && typeof request.modelId === "string") {
        const models = await availableModels(program, context);
        if (activeStem !== stem) return;
        nextModel = models.find((candidate) => candidate.provider === request.provider && candidate.id === request.modelId);
        if (!nextModel) {
          await publish();
          return writeResult({ ok: false, code: "not_found" }, activeStem);
        }
      }
      if (typeof request.thinking === "string") {
        if (typeof program.setThinkingLevel !== "function") {
          return writeResult({ ok: false, code: "unsupported_thinking" }, activeStem);
        }
        const target = nextModel ?? context?.model ?? context?.models?.current?.();
        const levels = supportedThinkingLevels(target);
        if (levels.length > 0 && !levels.includes(request.thinking)) {
          await publish();
          return writeResult({ ok: false, code: "unsupported_level" }, activeStem);
        }
      }
      if (nextModel && (await program.setModel(nextModel)) === false) {
        return writeResult({ ok: false, code: "no_credentials", reason: "no API key for this model" }, activeStem);
      }
      if (typeof request.thinking === "string") {
        program.setThinkingLevel(request.thinking);
        if (typeof program.getThinkingLevel === "function" && program.getThinkingLevel() !== request.thinking) {
          await publish();
          return writeResult({ ok: false, code: "unsupported_level" }, activeStem);
        }
      }
      await publish();
      return writeResult({ ok: true }, activeStem);
    };

    const start = async (_event, next) => {
      try {
        context = next ?? context;
        const session = context?.sessionManager?.getSessionId?.();
        if (!session) return;
        const mine = answerStem(session);
        if (mine !== stem) {
          const previous = stem;
          stem = mine;
          removeFiles(previous);
          if (previous) {
            publishChain = publishChain.catch(() => {}).then(() => {
              if (previous !== stem) removeFiles(previous);
            });
          }
          await mkdir(folder, { recursive: true, mode: 0o700 });
          if (!swept) {
            swept = true;
            for (const name of readdirSync(folder)) {
              const file = join(folder, name);
              try {
                if (Date.now() - statSync(file).mtimeMs <= MODEL_STALE_MS) continue;
                if (name.endsWith(".json") && !name.endsWith(".switch.json") && !name.endsWith(".result.json")) {
                  try {
                    const state = JSON.parse(readFileSync(file, "utf8"));
                    if (isProcessAlive(state?.pid)) continue;
                  } catch {
                  }
                }
                rmSync(file, { force: true });
              } catch {
              }
            }
          }
          discard(join(folder, `${stem}.switch.json`));
          discard(join(folder, `${stem}.result.json`));
        }
        const published = publish();
        if (process.platform === "win32") published.catch(() => {});
        else await published;
        if (!timer) {
          timer = setInterval(() => {
            if (polling) return;
            polling = true;
            const activeStem = stem;
            take()
              .catch(() => writeResult({ ok: false, code: "failed" }, activeStem).catch(() => {}))
              .then(() => {
                const nextSnapshot = currentSnapshot();
                if (nextSnapshot && nextSnapshot !== lastSnapshot) return publish().catch(() => {});
              })
              .finally(() => {
                polling = false;
              });
          }, MODEL_POLL_MS);
          timer.unref();
        }
      } catch {
      }
    };

    for (const event of [
      "session_start",
      "session_switch",
      "session_branch",
      "model_select",
      "thinking_level_select",
      "turn_start",
      "agent_end",
    ]) {
      program.on?.(event, start);
    }
    program.on?.("session_shutdown", () => {
      clearInterval(timer);
      timer = undefined;
      const previous = stem;
      stem = undefined;
      removeFiles(previous);
      if (previous) {
        publishChain = publishChain.catch(() => {}).then(() => {
          if (previous !== stem) removeFiles(previous);
        });
      }
    });
  } catch {
  }
}

export default async function heelerSession(program) {
  bridgeQuestionAnswers(program);
  bridgeFormAnswers(program);
  bridgeModelSwitch(program);
  const terminal = process.env.HC_TERMINAL_ID;
  if (!terminal) {
    const pane = tmuxPane(process.env);
    if (pane) return reportToTmux(program, pane);
    const file = rexSessionFile(process.env);
    if (file) await reportToRex(program, file);
    return;
  }
  const socket = process.env.HC_TERMINAL_SOCKET;
  reportStatusWithoutTerminalReply();

  let reported;
  const reportSession = (_event, context) => {
    try {
      if (!socket || !holdsTheTerminal(context)) return;
      const session = context.sessionManager.getSessionId();
      const file = context.sessionManager.getSessionFile();
      const current = `${session}\n${file}`;
      if (reported === current) return;
      reported = current;
      // Not returned: the program awaits its handlers, and a socket must never hold it up.
      sendSessionLabel(socket, terminal, session, file, () => {
        if (reported === current) reported = undefined;
      });
    } catch {
      // Nothing here is worth disturbing the program for.
    }
  };

  // Pi replaces the extension and fires session_start again; Oh My Pi keeps it
  // and fires one of the others (herdr compatibility).
  for (const event of ["session_start", "session_switch", "session_branch"]) program.on(event, reportSession);

  const version = await piVersion(program);
  if (process.env.PI_PROGRAM_STATUS !== "0") {
    if (isBeforeProgramStatus(version)) {
      reportStatus(program, writeStatus);
    } else if (/^\d+\.\d+\.\d+/.test(version ?? "")) {
      reportQuestionBlocked(program, writeStatus);
    }
  }
}

function reportStatusWithoutTerminalReply() {
  if (process.platform === "win32") process.env.PI_PROGRAM_STATUS ??= "1";
}

function wireQuestionBlocked(program, write, state) {
  const events = program?.events;
  if (typeof events?.on !== "function") return;
  events.on(ASK_BLOCKED, (event) => {
    try {
      if (!state.holdingTerminal) return;
      const key = event?.toolCallId == null ? "" : String(event.toolCallId);
      if (event?.active === true) {
        const wasEmpty = state.blocked.size === 0;
        state.blocked.add(key);
        if (wasEmpty) write("blocked", undefined, "question");
      } else if (event?.active === false) {
        const wasBlocked = state.blocked.size > 0;
        if (key) state.blocked.delete(key);
        else state.blocked.clear();
        if (wasBlocked && state.blocked.size === 0) write(state.agentActive ? "working" : "idle");
      }
    } catch {
    }
  });
}

function reportQuestionBlocked(program, write) {
  const state = { holdingTerminal: false, agentActive: false, blocked: new Set() };
  program.on("session_start", (_event, context) => {
    state.holdingTerminal = holdsTheTerminal(context);
    state.agentActive = context?.isIdle?.() === false;
    state.blocked.clear();
  });
  program.on("agent_start", (_event, context) => {
    state.holdingTerminal = holdsTheTerminal(context);
    state.agentActive = true;
    state.blocked.clear();
  });
  program.on("agent_end", (_event, context) => {
    state.holdingTerminal = holdsTheTerminal(context);
    state.agentActive = false;
    state.blocked.clear();
  });
  program.on("session_shutdown", (event, context) => {
    if (event.reason === "quit") {
      state.holdingTerminal = holdsTheTerminal(context);
      state.agentActive = false;
      state.blocked.clear();
    }
  });
  wireQuestionBlocked(program, write, state);
}

/**
 * Reports what Pi before 1.1.0 cannot say for itself, the way Pi says it from
 * 1.1.0, through `write(state, message)`. A tmux Pane also hears of a new
 * session, which Oh My Pi starts without a second `session_start`.
 */
function reportStatus(program, write, { sessionChanges = false } = {}) {
  const state = { holdingTerminal: false, agentActive: false, blocked: new Set() };
  const report = (context, nextState, message) => {
    state.holdingTerminal = holdsTheTerminal(context);
    if (state.holdingTerminal) write(nextState, message);
  };
  program.on("session_start", (_event, context) => {
    state.agentActive = context?.isIdle?.() === false;
    state.blocked.clear();
    report(context, "idle");
  });
  if (sessionChanges) {
    for (const event of ["session_switch", "session_branch"]) {
      program.on(event, (_event, context) => {
        state.agentActive = false;
        state.blocked.clear();
        report(context, "idle");
      });
    }
  }
  program.on("agent_start", (_event, context) => {
    state.agentActive = true;
    state.blocked.clear();
    report(context, "working");
  });
  program.on("agent_end", (event, context) => {
    state.agentActive = false;
    state.blocked.clear();
    const last = event.messages?.findLast((message) => message.role === "assistant");
    if (last?.stopReason === "error") report(context, "error", last.errorMessage);
    else report(context, last?.stopReason === "aborted" ? "idle" : "done");
  });
  program.on("session_shutdown", (event, context) => {
    if (event.reason === "quit") {
      state.agentActive = false;
      state.blocked.clear();
      report(context, "clear");
    }
  });
  wireQuestionBlocked(program, write, state);
}

/** A message as OSC 7501 carries it: its first line, in base64, or null. */
function statusMessage(message) {
  const text = (message ?? "").split(/\r?\n/, 1)[0].replace(/\p{Cc}/gu, " ").trim().slice(0, STATUS_MESSAGE_LIMIT);
  return text ? Buffer.from(text, "utf8").toString("base64") : null;
}

function writeStatus(state, message, kind) {
  const fields = [`state=${state}`, "app=pi"];
  if (kind) fields.push(`kind=${kind}`);
  const msg = statusMessage(message);
  if (msg) fields.push(`msg=${msg}`);
  try {
    // One write of the whole sequence, between the renderer's own, as Pi does it.
    process.stdout.write(`\x1b]7501;${fields.join(":")}\x1b\\`);
  } catch {
    // A status nobody can read is no reason to disturb the program.
  }
}

/** Pi's version as Pi itself exports it, or null under Oh My Pi and where no Pi resolves. */
async function piVersion(program) {
  if ("pi" in program) return null;
  for (const name of PI_PACKAGES) {
    try {
      const { VERSION } = await import(name);
      if (typeof VERSION === "string") return VERSION;
    } catch {
      // Try the next name.
    }
  }
  return null;
}

/** Unknown counts as reporting already: silence is the safe side of reporting twice. */
function isBeforeProgramStatus(version) {
  const parts = /^(\d+)\.(\d+)\.\d+/.exec(version ?? "");
  if (!parts) return false;
  const [major, minor] = [Number(parts[1]), Number(parts[2])];
  return major < FIRST_STATUS_RELEASE.major || (major === FIRST_STATUS_RELEASE.major && minor < FIRST_STATUS_RELEASE.minor);
}

// MARK: tmux Panes (ADR 0046)

/** A tmux Pane's `@heeler-status`, read as tmux-heeler-status-v1.json says. */
export function readHeelerStatus(value) {
  const status = { state: null, app: null, kind: null, msg: null, turn: 0, blocked: 0, at: null };
  for (const word of (value ?? "").split(":")) {
    const equals = word.indexOf("=");
    if (equals < 0) continue;
    const key = word.slice(0, equals);
    const text = word.slice(equals + 1);
    if (key === "turn" || key === "blocked") status[key] = /^\d+$/.test(text) ? Number(text) : 0;
    else if (key === "at") status.at = /^\d+$/.test(text) ? Number(text) : null;
    else if (key in status) status[key] = text || null;
  }
  return status;
}

/**
 * What `@heeler-status` holds after `report` (`state`, `app`, optional `kind`
 * and `msg`), continuing the counts of the value the Pane had. A turn ends when
 * done or error follows working or blocked, or idle follows working for a
 * program not known to report done; each entry into blocked is one more
 * question. A report from another program than the last ends nothing of its.
 */
export function continueHeelerStatus(previous, report, now = Date.now()) {
  const last = readHeelerStatus(previous);
  const counts = (turn, blocked) => `turn=${turn}:blocked=${blocked}`;
  if (report.state === "clear") return counts(last.turn, last.blocked);
  const sameApp = last.state !== null && last.app === report.app;
  const endsTurn =
    sameApp &&
    (((last.state === "working" || last.state === "blocked") && (report.state === "done" || report.state === "error")) ||
      (last.state === "working" && report.state === "idle" && !DONE_REPORTERS.has(report.app)));
  const asks = report.state === "blocked" && !(sameApp && last.state === "blocked");
  const keeps =
    sameApp && (last.state === report.state || (SETTLED_WORDS.has(last.state) && SETTLED_WORDS.has(report.state)));
  const at = keeps ? last.at : now;
  const words = [`state=${report.state}`, `app=${report.app}`];
  if (report.kind) words.push(`kind=${report.kind}`);
  if (report.msg) words.push(`msg=${report.msg}`);
  const stamp = at === null ? "" : `:at=${at}`;
  return `${words.join(":")}:${counts(last.turn + (endsTurn ? 1 : 0), last.blocked + (asks ? 1 : 0))}${stamp}`;
}

/**
 * The Pane this process's environment names, on a server whose tmux the
 * Helper stored, or null. `TMUX` is `<socket>,<server pid>,<session>`.
 */
function tmuxPane(env) {
  const pane = env.TMUX_PANE ?? "";
  const parts = (env.TMUX ?? "").split(",");
  if (!/^%\d+$/.test(pane) || parts.length < 3) return null;
  const socket = parts.slice(0, -2).join(",");
  const serverPid = parts.at(-2);
  if (!isAbsolute(socket) || !/^\d+$/.test(serverPid)) return null;
  const tmux = storedTmux(env, socket);
  return tmux ? { tmux, socket, serverPid, pane } : null;
}

/**
 * The tmux the app stored for the server on `socket`, as it gave it to the
 * Helper: `paths.json` under the Helper's `tmux/<socket name>/`, the
 * executable and socket of `TmuxPaths`. Paths stored for another server, or
 * none, leave the extension inert.
 */
function storedTmux(env, socket) {
  try {
    const home = env.HOME || homedir();
    const data =
      process.platform === "darwin"
        ? join(home, "Library", "Application Support")
        : isAbsolute(env.XDG_DATA_HOME ?? "")
          ? env.XDG_DATA_HOME
          : join(home, ".local", "share");
    const file = join(data, "heeler", "host-helper", "tmux", basename(socket), "paths.json");
    const { executable, socket: stored } = JSON.parse(readFileSync(file, "utf8"));
    if (typeof executable !== "string" || !isAbsolute(executable) || typeof stored !== "string") return null;
    const resolveSocketPath = (p) => join(realpathSync(dirname(p)), basename(p));
    return resolveSocketPath(stored) === resolveSocketPath(socket) ? executable : null;
  } catch {
    return null;
  }
}

/** One tmux command's stdout, through the server named in `TMUX`, which it never starts. */
function runTmux(target, args) {
  return outputOf((finish) =>
    execFile(target.tmux, ["-N", "-S", target.socket, ...args], { timeout: TMUX_TIMEOUT_MS }, finish),
  );
}

async function ownTerminal() {
  if (process.platform === "linux") {
    const stat = readFileSync("/proc/self/stat", "utf8");
    const fields = stat.slice(stat.lastIndexOf(")") + 2).split(" ");
    return { group: fields[2], foreground: fields[5], device: Number(fields[4]) };
  }
  const output = await outputOf((finish) =>
    execFile("/bin/ps", ["-o", "pgid=,tpgid=,tty=", "-p", String(process.pid)], { timeout: PS_TIMEOUT_MS, env: { LC_ALL: "C" } }, finish),
  );
  const [group, foreground, tty] = output.trim().split(/\s+/);
  return tty && tty !== "??" ? { group, foreground, tty: `/dev/${tty}` } : null;
}

async function leadsThePane(paneTty) {
  const own = await ownTerminal();
  const pid = String(process.pid);
  if (!own || own.group !== pid || own.foreground !== pid) return false;
  return own.tty ? own.tty === paneTty : statSync(paneTty).rdev === own.device;
}

let tmuxWrites = Promise.resolve();
let pendingTmuxWrites = [];
let tmuxFlushScheduled = false;

export function tmuxWritesSettled() {
  return tmuxWrites;
}

function sameTmuxTarget(a, b) {
  return a.tmux === b.tmux && a.socket === b.socket && a.serverPid === b.serverPid && a.pane === b.pane;
}

async function flushTmuxGroup(group) {
  const { target } = group[0];
  try {
    const read = await runTmux(target, [
      "display-message", "-p", "-t", target.pane, `#{pid}\t#{pane_tty}\t#{${TMUX_STATUS_OPTION}}`,
    ]);
    const [serverPid, paneTty, initialStatus = ""] = read.replace(/\n$/, "").split("\t");
    if (serverPid !== target.serverPid || !(await leadsThePane(paneTty))) {
      for (const item of group) item.notWritten();
      return;
    }
    let currentStatus = initialStatus;
    const merged = new Map();
    for (const item of group) {
      const options = await item.change(currentStatus);
      for (const [name, value] of options) {
        merged.set(name, value);
        if (name === TMUX_STATUS_OPTION) currentStatus = value;
      }
    }
    const entries = [...merged.entries()];
    if (entries.length === 0) return;
    const commands = entries.flatMap(([name, value], index) => [
      ...(index > 0 ? [";"] : []), "set-option", "-p", "-t", target.pane, name, value,
    ]);
    await runTmux(target, commands);
  } catch {
    for (const item of group) item.notWritten();
  }
}

function writeToPane(target, change, notWritten = () => {}) {
  pendingTmuxWrites.push({ target, change, notWritten });
  if (tmuxFlushScheduled) return;
  tmuxFlushScheduled = true;
  tmuxWrites = tmuxWrites.then(async () => {
    const batch = pendingTmuxWrites;
    pendingTmuxWrites = [];
    tmuxFlushScheduled = false;
    let index = 0;
    while (index < batch.length) {
      const group = [batch[index]];
      index += 1;
      while (index < batch.length && sameTmuxTarget(group[0].target, batch[index].target)) {
        group.push(batch[index]);
        index += 1;
      }
      await flushTmuxGroup(group);
    }
  });
}

/** Inside a tmux Pane: the status, whatever Pi's release, and the session (ADR 0046). */
async function reportToTmux(program, target) {
  const app = (await piVersion(program)) ? "pi" : "omp";
  if (app === "pi") {
    reportStatus(
      program,
      (state, message, kind) =>
        writeToPane(target, (status) => {
          const next = continueHeelerStatus(status, { state, app, kind, msg: statusMessage(message) });
          return next === status ? [] : [[TMUX_STATUS_OPTION, next]];
        }),
      { sessionChanges: true },
    );
  }

  let reported;
  const reportSession = (_event, context) => {
    try {
      if (!holdsTheTerminal(context)) return;
      const session = context.sessionManager.getSessionId();
      const file = context.sessionManager.getSessionFile();
      const current = `${session}\n${file}`;
      if (reported === current) return;
      reported = current;
      writeToPane(
        target,
        async () => {
          ownStart ??= await processStart(process.pid);
          const value = { session, ...(file ? { file } : {}), pid: process.pid, ...(ownStart ? { start: ownStart } : {}) };
          return [[TMUX_SESSION_OPTION, JSON.stringify(value)]];
        },
        () => {
          if (reported === current) reported = undefined;
        },
      );
    } catch {
      // Nothing here is worth disturbing the program for.
    }
  };
  for (const event of ["session_start", "session_switch", "session_branch"]) program.on(event, reportSession);
}

// MARK: Rex terminals (ADR 0056)

/**
 * Where this process's session goes inside a Rex terminal, or null outside one:
 * `<agent directory>/heeler-session/<pid>.json`, beside the `extensions` folder
 * this file was loaded from, which is where Chat reads it. Rex identifies the
 * block with `REX_BLOCK`. Some releases omit `REX_SESSION`. A
 * tmux inside the terminal hands them on to its Panes, whose programs are not
 * the terminal's own, so `TMUX` leaves this inert.
 */
export function rexSessionFile(env, extension = import.meta.url) {
  if (!env.REX_BLOCK || env.TMUX) return null;
  try {
    const folder = dirname(fileURLToPath(extension));
    return basename(folder) === "extensions" ? join(dirname(folder), REX_SESSION_FOLDER, `${process.pid}.json`) : null;
  } catch {
    return null;
  }
}

// One after another, so an older session never lands last.
let rexWrites = Promise.resolve();

/** Settles once every write asked for so far has finished. */
export function rexWritesSettled() {
  return rexWrites;
}

/** Whether another process's file may go: only when the system says no such process is left. */
function hasGone(pid) {
  try {
    process.kill(pid, 0);
    return false;
  } catch (error) {
    return error.code === "ESRCH";
  }
}

/** A process that ended without its farewell left its file behind, and nothing else removes it. */
async function sweepRexSessions(folder) {
  for (const name of (await readdir(folder)).slice(0, REX_SWEEP_LIMIT)) {
    const pid = Number(/^(\d+)\.json(?:\.tmp)?$/.exec(name)?.[1]);
    if (pid && pid !== process.pid && hasGone(pid)) await rm(join(folder, name), { force: true });
  }
}

/** On the process itself, since a program may load the extension again and one listener is enough. */
const REX_EXIT_REMOVAL = Symbol.for("heeler.session.rex.exit-removal");

/**
 * Takes the file away as the process ends, whatever ended it short of a kill:
 * Oh My Pi quits without a `session_shutdown` that says `quit` (Rex
 * compatibility), and the file is this process's alone.
 */
function removeAtExit(path) {
  if (process[REX_EXIT_REMOVAL]) return;
  process[REX_EXIT_REMOVAL] = true;
  process.once("exit", () => {
    for (const left of [path, `${path}.tmp`]) {
      try {
        rmSync(left, { force: true });
      } catch {
        // The next session's sweep takes it.
      }
    }
  });
}

/**
 * Inside a Rex terminal: the session, as the label says it on herdr-core, in a
 * file of this process's own, and the status of a Pi that cannot report it. Rex
 * keeps nothing a program could name its session in, so Chat reads the file
 * over SFTP and holds it against the process it found in the terminal.
 */
async function reportToRex(program, path) {
  const folder = dirname(path);
  let reported;
  let swept = false;
  let quit = false;
  const reportSession = (_event, context) => {
    try {
      if (quit || !holdsTheTerminal(context)) return;
      removeAtExit(path);
      const session = context.sessionManager.getSessionId();
      const file = context.sessionManager.getSessionFile();
      const current = `${session}\n${file}`;
      if (reported === current) return;
      reported = current;
      const notWritten = () => {
        if (reported === current) reported = undefined;
      };
      // Not returned: the program awaits its handlers, and a slow disk must never hold it up.
      rexWrites = rexWrites
        .then(async () => {
          ownStart ??= await processStart(process.pid);
          // Chat holds the file against the process's start, so one without it names nothing.
          if (!ownStart || quit) return notWritten();
          await mkdir(folder, { recursive: true, mode: 0o700 });
          if (!swept) {
            swept = true;
            await sweepRexSessions(folder).catch(() => {});
          }
          const value = { session, ...(file ? { file } : {}), pid: process.pid, start: ownStart };
          // Whole or not at all: Chat may read at any moment.
          await writeFile(`${path}.tmp`, JSON.stringify(value), { mode: 0o600 });
          if (quit) return rm(`${path}.tmp`, { force: true });
          await replaceFile(`${path}.tmp`, path);
        })
        .catch(notWritten);
    } catch {
      // Nothing here is worth disturbing the program for.
    }
  };
  for (const event of ["session_start", "session_switch", "session_branch"]) program.on(event, reportSession);
  program.on("session_shutdown", (event, context) => {
    if (event.reason !== "quit" || !holdsTheTerminal(context)) return;
    quit = true;
    try {
      // At once, since the process may be gone before a queued removal runs.
      rmSync(path, { force: true });
    } catch {
      // The next session's sweep takes it.
    }
  });

  if (process.env.PI_PROGRAM_STATUS !== "0" && isBeforeProgramStatus(await piVersion(program))) {
    reportStatus(program, writeStatus);
  }
}
