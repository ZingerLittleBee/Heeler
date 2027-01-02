import { createHash, randomUUID } from "node:crypto";
import { spawnSync } from "node:child_process";
import { closeSync, existsSync, mkdirSync, openSync, readFileSync, writeFileSync, renameSync, rmSync, statSync } from "node:fs";
import { join, resolve } from "node:path";

export const DAY = 86_400_000;
export const RETENTION = 31 * DAY;

const expandHome = (value, home) => value === "~" ? home : value.startsWith("~/") ? join(home, value.slice(2)) : value;
const validProfile = value => typeof value === "string" && value !== "" && value !== "default" && /^[A-Za-z0-9._-]+$/.test(value);

export function usageRoots(runtime) {
  const env = runtime.env;
  const home = env.HOME;
  const absolute = value => resolve(home, expandHome(value, home));
  const ompBase = typeof env.PI_CONFIG_DIR === "string" && env.PI_CONFIG_DIR ? absolute(env.PI_CONFIG_DIR) : join(home, ".omp");
  const ompDefault = join(ompBase, "agent");
  const ompRoots = validProfile(env.OMP_PROFILE)
    ? [...new Set([join(ompBase, "profiles", env.OMP_PROFILE, "agent"), ompDefault])]
    : [ompDefault];
  const piRoot = typeof env.PI_CODING_AGENT_DIR === "string" && env.PI_CODING_AGENT_DIR
    ? absolute(env.PI_CODING_AGENT_DIR)
    : join(home, ".pi", "agent");
  const dshRoot = absolute(env.DSH_HOME || join(home, ".dsh"));
  return {
    claude: [...new Set([env.CLAUDE_CONFIG_DIR || join(home, ".claude"), join(env.XDG_CONFIG_HOME || join(home, ".config"), "claude")].map(absolute))],
    codex: [absolute(env.CODEX_HOME || join(home, ".codex"))],
    agy: [absolute(join(home, ".gemini", "antigravity-cli"))],
    omp: ompRoots,
    pi: [piRoot],
    dsh: [dshRoot],
  };
}

export function cacheDirectory(runtime) {
  const roots = usageRoots(runtime);
  const key = createHash("sha256").update(JSON.stringify({ claude: [...roots.claude].sort(), codex: roots.codex })).digest("hex").slice(0, 20);
  return join(runtime.stateDir, "usage", key);
}

export function readJSON(path) {
  try { return JSON.parse(readFileSync(path, "utf8")); } catch { return null; }
}

export function writeJSON(path, value) {
  const temporary = `${path}.${randomUUID()}.tmp`;
  try {
    writeFileSync(temporary, JSON.stringify(value) + "\n", { mode: 0o600, flag: "wx" });
    renameSync(temporary, path);
  } finally { rmSync(temporary, { force: true }); }
}

export function startTimeFromStat(text) {
  const end = text.lastIndexOf(")");
  if (end < 0) return null;
  const start = text.slice(end + 1).trim().split(/\s+/)[22 - 3];
  return /^\d+$/.test(start ?? "") ? start : null;
}

export function processStart(pid) {
  if (!Number.isSafeInteger(pid) || pid < 1) return null;
  if (process.platform === "linux") {
    try { return startTimeFromStat(readFileSync(`/proc/${pid}/stat`, "utf8")); } catch { return null; }
  }
  const result = spawnSync("/bin/ps", ["-p", String(pid), "-o", "lstart="], { encoding: "utf8", timeout: 3000 });
  return result.status === 0 ? result.stdout.trim() || null : null;
}

function pidExists(pid) {
  if (!Number.isSafeInteger(pid) || pid < 1) return false;
  try { process.kill(pid, 0); return true; } catch (error) { return error.code === "EPERM"; }
}

function ownerRunning(record) {
  if (!pidExists(record.pid)) return false;
  if (!record.processStart) return true;
  const current = processStart(record.pid);
  if (current !== null) return current === record.processStart;
  return true;
}

export function activeLock(directory, now = Date.now(), lockName = "worker.lock") {
  const lock = readJSON(join(directory, lockName));
  if (!lock || !Number.isFinite(lock.heartbeat) || now - lock.heartbeat > 10 * 60_000) return null;
  return ownerRunning(lock) ? lock : null;
}

export function activeLimitsLock(directory, now = Date.now()) {
  return activeLock(directory, now, "limits.lock");
}

function createExclusive(path, contents) {
  const descriptor = openSync(path, "wx", 0o600);
  let written = false;
  try {
    writeFileSync(descriptor, contents);
    written = true;
  } finally {
    try { closeSync(descriptor); } finally { if (!written) rmSync(path, { force: true }); }
  }
}

const pause = milliseconds => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, milliseconds);

export function reserveWorker(directory, lockName = "worker.lock", admissionName = "worker-start.lock", trackFailures = true) {
  mkdirSync(directory, { recursive: true, mode: 0o700 });
  const path = join(directory, lockName);
  const admissionPath = join(directory, admissionName);
  const admission = { pid: process.pid, processStart: null, token: randomUUID(), heartbeat: Date.now() };
  for (let attempt = 0; ; attempt++) {
    try {
      createExclusive(admissionPath, JSON.stringify(admission));
      break;
    } catch (error) {
      if (error.code !== "EEXIST") throw error;
    }
    if (attempt >= 50) return null;
    const previous = readJSON(admissionPath);
    let age;
    try { age = Date.now() - statSync(admissionPath).mtimeMs; } catch { continue; }
    if (age > 10_000 || (previous && !ownerRunning(previous))) {
      if (!previous || readJSON(admissionPath)?.token === previous.token) rmSync(admissionPath, { force: true });
      continue;
    }
    pause(10);
  }
  try {
    if (activeLock(directory, Date.now(), lockName)) return null;
    if (trackFailures && existsSync(path)) {
      try { recordFailure(directory); } catch {}
    }
    rmSync(path, { force: true });
    createExclusive(path, JSON.stringify(admission));
    return admission;
  } finally {
    if (readJSON(admissionPath)?.token === admission.token) rmSync(admissionPath, { force: true });
  }
}

export function reserveLimitsWorker(directory) {
  return reserveWorker(directory, "limits.lock", "limits-start.lock", false);
}

const FAILURE_LIMIT = 3;
const FAILURE_BACKOFF = 10 * 60_000;

export function recordFailure(directory, now = Date.now()) {
  const path = join(directory, "failure.json");
  const failures = readJSON(path)?.failures;
  writeJSON(path, { failures: (Number.isSafeInteger(failures) && failures > 0 ? failures : 0) + 1, at: now });
}

export function clearFailures(directory) {
  rmSync(join(directory, "failure.json"), { force: true });
}

export function refreshFailures(directory, now = Date.now()) {
  const record = readJSON(join(directory, "failure.json"));
  const failing = Number.isSafeInteger(record?.failures) && record.failures >= FAILURE_LIMIT;
  const age = now - record?.at;
  return { failing, paused: failing && age >= 0 && age < FAILURE_BACKOFF };
}

export function releaseWorker(directory, token, lockName = "worker.lock") {
  const path = join(directory, lockName);
  if (readJSON(path)?.token === token) rmSync(path, { force: true });
}

export function releaseLimitsWorker(directory, token) {
  releaseWorker(directory, token, "limits.lock");
}
