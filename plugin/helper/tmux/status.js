// A tmux Pane's `@heeler-status` option (ADR 0046), shared with
// `plugin/test-vectors/tmux-heeler-status-v1.json`.

import { REPORTED_APPS, normalizedProgramState } from "../core/agent-rule.js";

function decodeMessage(encoded) {
  if (typeof encoded !== "string" || encoded === "") return null;
  const normalized = encoded.replaceAll("-", "+").replaceAll("_", "/");
  const remainder = normalized.length % 4;
  const padded = remainder === 0 ? normalized : normalized + "=".repeat(4 - remainder);
  if (!/^[A-Za-z0-9+/]+=*$/.test(padded)) return null;
  return Buffer.from(padded, "base64").toString("utf8");
}

/** Programs known to report done, so their idle ends no turn (tmux-heeler-status-v1.json). */
export const DONE_REPORTERS = new Set(["claude-code", "codex", "pi", "omp", "grok", "grok-build", "droid", "antigravity"]);
const SETTLED_WORDS = new Set(["idle", "done"]);

/**
 * The word `status` reports for a Pane whose known Agent is `kind`, or null
 * when `app` names another known program (`tmux-heeler-status-v1.json`).
 */
export function wordForTmuxAgent(status, kind) {
  if (!kind) return null;
  if (status.app !== null) {
    const reported = status.app.toLowerCase();
    if (Object.hasOwn(REPORTED_APPS, reported) && REPORTED_APPS[reported] !== kind) return null;
  }
  if (status.state === null) return null;
  return normalizedProgramState(status.state, status.app, status.kind ?? null, decodeMessage(status.msg));
}

/** Reads a tmux Pane's `@heeler-status` value into its fields and counts. */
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
 * Computes the next `@heeler-status` value for `report` (`state`, optional
 * `app`, `kind` and `msg`), continuing the `turn` and `blocked` counts of
 * `previous`.
 */
export function continueHeelerStatus(previous, report, now = Date.now()) {
  const last = readHeelerStatus(previous);
  const counts = (turn, blocked) => `turn=${turn}:blocked=${blocked}`;
  if (report.state === "clear") return counts(last.turn, last.blocked);
  const app = report.app || null;
  const state = normalizedProgramState(report.state, app, report.kind ?? null, decodeMessage(report.msg));
  const lastState =
    last.state === null ? null : normalizedProgramState(last.state, last.app, last.kind ?? null, decodeMessage(last.msg));
  const sameApp = lastState !== null && last.app === app;
  const endsTurn =
    sameApp &&
    (((lastState === "working" || lastState === "blocked") && (state === "done" || state === "error")) ||
      (lastState === "working" && state === "idle" && !DONE_REPORTERS.has(app)));
  const asks = state === "blocked" && !(sameApp && lastState === "blocked");
  const keeps = sameApp && (lastState === state || (SETTLED_WORDS.has(lastState) && SETTLED_WORDS.has(state)));
  const at = keeps ? last.at : now;
  const words = [`state=${state}`];
  if (app) words.push(`app=${app}`);
  if (report.kind) words.push(`kind=${report.kind}`);
  if (report.msg) words.push(`msg=${report.msg}`);
  const stamp = at === null ? "" : `:at=${at}`;
  return `${words.join(":")}:${counts(last.turn + (endsTurn ? 1 : 0), last.blocked + (asks ? 1 : 0))}${stamp}`;
}
