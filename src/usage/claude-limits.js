import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { readdirSync, renameSync, rmSync, statSync } from "node:fs";
import { isAbsolute, join, resolve } from "node:path";
import { readJSON, writeJSON } from "./cache.js";
import { runLimitsRequest } from "./limits-process.js";

const unavailable = reason => ({ state: "unavailable", reason });
export const failed = reason => ({ state: "error", reason });
const object = value => value !== null && typeof value === "object" && !Array.isArray(value);
export const strings = env => Object.fromEntries(Object.entries(env).filter(([, value]) => typeof value === "string"));
const knownWindows = { five_hour: ["fiveHour", 300], seven_day: ["sevenDay", 10080],
  seven_day_opus: ["sevenDayOpus", 10080], seven_day_sonnet: ["sevenDaySonnet", 10080] };
const MAX_TIER = /^default_claude_max_(\d+)x$/;

function planName(plan, env) {
  if (plan !== "max") return plan;
  const configDir = typeof env?.CLAUDE_CONFIG_DIR === "string" ? env.CLAUDE_CONFIG_DIR.trim() : "";
  const root = configDir || env?.HOME;
  if (typeof root !== "string" || !isAbsolute(root)) return plan;
  const account = readJSON(join(root, ".claude.json"))?.oauthAccount;
  const tier = object(account)
    ? [account.userRateLimitTier, account.organizationRateLimitTier].find(value => typeof value === "string") : null;
  const multiple = tier ? MAX_TIER.exec(tier)?.[1] : null;
  return multiple ? `max ${multiple}x` : plan;
}

function readingFrom(body, env) {
  if (!object(body)) return failed("invalidResponse");
  if (body.rate_limits_available === false) return unavailable("noPlanLimits");
  if (body.rate_limits_available !== true || !object(body.rate_limits)) return failed("invalidResponse");
  const windows = [];
  const add = (id, durationMinutes, window, label) => {
    if (!object(window) || window.utilization == null) return;
    if (!Number.isFinite(window.utilization) || window.utilization < 0) throw new Error("invalid utilization");
    const reset = window.resets_at;
    const milliseconds = reset === null ? null : typeof reset === "string" ? Date.parse(reset)
      : Number.isFinite(reset) ? reset * 1000 : NaN;
    if (milliseconds !== null && !Number.isFinite(new Date(milliseconds).getTime())) throw new Error("invalid reset");
    windows.push({ id, durationMinutes, usedPercent: window.utilization,
      resetsAt: milliseconds === null ? null : new Date(milliseconds).toISOString(), expired: false, ...(label ? { label } : {}) });
  };
  try {
    for (const [key, window] of Object.entries(body.rate_limits)) {
      if (key === "model_scoped" || key === "extra_usage" || key === "spend") continue;
      if (!object(window) || !Object.hasOwn(window, "utilization") || !Object.hasOwn(window, "resets_at")) continue;
      // Claude Code shows a meter it has no name for only by the label the
      // service sends; an unlabelled code-named one stays hidden there too.
      const known = knownWindows[key];
      const label = typeof window.label === "string" && window.label ? window.label : null;
      if (known) add(known[0], known[1], window);
      else if (label) add(`claude:${key}`, null, window, label);
    }
    if (Array.isArray(body.rate_limits.model_scoped)) for (const window of body.rate_limits.model_scoped) {
      if (typeof window?.display_name === "string" && window.display_name) add(`claude:model:${window.display_name}`, null, window, window.display_name);
    }
  } catch { return failed("invalidResponse"); }
  return { state: "ok", source: "service", observedAt: new Date().toISOString(),
    ...(typeof body.subscription_type === "string" ? { plan: planName(body.subscription_type, env) } : {}), windows };
}

// Claude Code 2.1.12 and earlier leave an unknown control request unanswered,
// so get_usage would only time out. Later versions answer it with an error.
const LAST_SILENT_VERSION = [2, 1, 12];
const atOrBefore = (version, limit) => {
  for (let index = 0; index < limit.length; index++) if (version[index] !== limit[index]) return version[index] < limit[index];
  return true;
};

/**
 * The version of the recorded `claude`. A version that supports `get_usage` is
 * remembered per installed executable, keyed by the file it resolves to. A
 * version too old or unknown is asked again at every allowed read: the
 * recorded file may be a shim or wrapper that an update leaves unchanged.
 */
export async function claudeVersion(runtime, directory, known) {
  if (typeof runtime.claude !== "string" || !runtime.claude.startsWith("/")) return null;
  let identity;
  try {
    const file = statSync(runtime.claude);
    identity = [file.dev, file.ino, file.size, file.mtimeMs].join(":");
  } catch { return null; }
  if (known?.identity === identity && Array.isArray(known.version) && !atOrBefore(known.version, LAST_SILENT_VERSION)) return known;
  const version = await new Promise(resolve => execFile(runtime.claude, ["--version"], {
    cwd: directory, env: strings(runtime.env),
    timeout: 5_000, killSignal: "SIGKILL", maxBuffer: 64 * 1024,
  }, (error, stdout) => {
    const match = error ? null : /^\s*(\d+)\.(\d+)\.(\d+)/.exec(stdout);
    resolve(match ? match.slice(1).map(Number) : null);
  }));
  return { identity, version };
}

/**
 * The runtime that reads one Account. Claude Code hashes any `CLAUDE_CONFIG_DIR`,
 * even `~/.claude`, into its macOS keychain service name, so each Account runs
 * as the `claude` that signs in to it: the Default Account with the recorded
 * environment unchanged, an added `~/.claude` without the variable, as a plain
 * `claude`, and any other added Account with its directory.
 */
export function accountRuntime(runtime, account) {
  if (account.isDefault) return runtime;
  const plain = resolve(account.directory) === resolve(runtime.env.HOME, ".claude");
  return { ...runtime, env: { ...runtime.env, CLAUDE_CONFIG_DIR: plain ? null : account.directory } };
}

/**
 * `limits.json`'s Claude entries by Account id, for the Accounts still counted:
 * an Account that left takes its throttle and readings with it. A 0.7.x file
 * kept one entry for the Host (its `nextAllowedAt` a number), which is dropped.
 */
export function claudeLimitsEntries(value, accounts) {
  if (!object(value) || typeof value.nextAllowedAt === "number") return {};
  return Object.fromEntries(accounts.filter(({ id }) => object(value[id])).map(({ id }) => [id, value[id]]));
}

/** The earliest next read over the Accounts, or undefined while one is due now. */
export function nextClaudeRead(entries, accounts) {
  const next = accounts.map(({ id }) => entries[id]?.nextAllowedAt);
  return next.every(Number.isFinite) ? Math.min(...next) : undefined;
}

export async function readClaudeLimits(runtime, directory, version = null, options = {}) {
  if (typeof runtime.claude !== "string" || !runtime.claude.startsWith("/")) return unavailable("programMissing");
  if (Array.isArray(version) && atOrBefore(version, LAST_SILENT_VERSION)) return unavailable("programTooOld");
  if (process.platform === "darwin" && options.keychainOk === false) return unavailable("keychainUnavailable");
  const reading = await requestClaudeLimits(runtime, directory);
  if (process.platform === "darwin" && reading.state === "unavailable" && reading.reason === "noPlanLimits") {
    const usable = typeof options.keychainOk === "boolean" ? options.keychainOk : await keychainUsable(runtime, directory);
    if (!usable) return unavailable("keychainUnavailable");
  }
  return reading;
}

/**
 * Whether this session can use the default keychain. An SSH session on macOS
 * cannot. Only the keychain's settings are asked for; no item is read.
 */
function keychainUsable(runtime, directory) {
  return new Promise(resolve => execFile("security", ["show-keychain-info"], {
    cwd: directory, env: strings(runtime.env), timeout: 5_000, killSignal: "SIGKILL", maxBuffer: 64 * 1024,
  }, error => resolve(!error)));
}

function requestClaudeLimits(runtime, directory) {
  return runLimitsRequest({ executable: runtime.claude,
    args: ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
      "--no-session-persistence", "--strict-mcp-config", "--settings", '{"disableAllHooks":true}'],
    env: runtime.env, directory }, ({ send: sendMessage, finish }) => {
    let stage = "init";
    const send = (request_id, request) => sendMessage({ type: "control_request", request_id, request });
    send(stage, { subtype: "initialize" });
    return message => {
      if (message?.type !== "control_response" || message.response?.request_id !== stage) return;
      const response = message.response;
      if (response.subtype === "error") {
        finish(typeof response.error === "string" && response.error.startsWith("Unsupported control request subtype")
          ? unavailable("programTooOld") : failed("requestFailed"));
      } else if (response.subtype !== "success") finish(failed("invalidResponse"));
      else if (stage === "init") { stage = "usage"; send(stage, { subtype: "get_usage", skip_behaviors: true }); }
      else finish(readingFrom(response.response, runtime.env));
    };
  });
}

export const REQUEST = "claude-request.json";
export const READING = "claude-reading.json";
export const requestFileFor = token => `claude-request.${token}.json`;
export const readingFileFor = token => `claude-reading.${token}.json`;

async function answerOneClaudeRequest(runtime, directory, accounts, requestPath, readingPath, keychainOk) {
  const claimedPath = `${requestPath}.claimed.${process.pid}.${randomUUID()}`;
  try {
    renameSync(requestPath, claimedPath);
  } catch {
    return;
  }
  const request = readJSON(claimedPath);
  rmSync(claimedPath, { force: true });
  if (typeof request?.token !== "string") return;
  try {
    const account = accounts.find(entry => entry.state === "ok"
      && (request.directory === null ? entry.isDefault : !entry.isDefault && entry.directory === request.directory));
    const reading = account
      ? await readClaudeLimits(accountRuntime(runtime, account), directory, request.version, { keychainOk })
      : failed("requestFailed");
    writeJSON(readingPath, { token: request.token, reading });
  } catch {
    writeJSON(readingPath, { token: request.token, reading: failed("requestFailed") });
  }
}

export async function answerClaudeLimitsRequest(runtime, directory, accounts) {
  const pending = [];
  const legacyPath = join(directory, REQUEST);
  if (readJSON(legacyPath)) {
    pending.push({ requestPath: legacyPath, readingPath: join(directory, READING) });
  }
  let entries = [];
  try { entries = readdirSync(directory); } catch {}
  for (const name of entries) {
    const match = /^claude-request\.([A-Za-z0-9-]+)\.json$/.exec(name);
    if (match) {
      pending.push({
        requestPath: join(directory, name),
        readingPath: join(directory, readingFileFor(match[1])),
      });
    }
  }
  if (!pending.length) return;
  const keychainOk = process.platform === "darwin" ? await keychainUsable(runtime, directory) : true;
  await Promise.all(pending.map(({ requestPath, readingPath }) =>
    answerOneClaudeRequest(runtime, directory, accounts, requestPath, readingPath, keychainOk),
  ));
}

/**
 * Failed requests retain the last good reading while the failure back-off runs.
 * Any other answer (signed out, no plan, too old) ends it: a later failure must
 * not resurface a reading that may belong to a previous sign-in.
 */
export function cacheClaudeLimits(previous, reading, now = Date.now()) {
  const nextAllowedAt = now + (reading.state === "error" ? 300_000 : 60_000);
  const lastGood = reading.state === "ok" ? reading : reading.state === "error" ? previous?.lastGood : undefined;
  const report = reading.state === "error" && lastGood
    ? { ...lastGood, state: "throttled", reason: reading.reason, retryAt: new Date(nextAllowedAt).toISOString() } : reading;
  return { report, nextAllowedAt, ...(lastGood ? { lastGood } : {}) };
}
