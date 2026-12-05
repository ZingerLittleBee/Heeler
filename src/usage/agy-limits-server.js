import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { rmSync, watch } from "node:fs";
import { join } from "node:path";
import { readJSON, writeJSON } from "./cache.js";
import { failed, strings } from "./claude-limits.js";
import { AGY_READING, AGY_REQUEST, agyAtOrBefore } from "./agy-limits.js";
import { agyExecutable } from "./runtime-record.js";

function waitForAgyReading(directory, readingPath, token, { timeoutMs = 20_000, onHeartbeat = () => {} } = {}) {
  return new Promise(resolve => {
    let settled = false;
    let watcher = null;
    let poll = null;
    let deadline = null;
    const finish = value => {
      if (settled) return;
      settled = true;
      clearInterval(poll);
      clearTimeout(deadline);
      try { watcher?.close(); } catch {}
      resolve(value);
    };
    const check = () => {
      onHeartbeat();
      const answer = readJSON(readingPath);
      if (answer?.token === token && typeof answer.reading?.state === "string") {
        finish(answer.reading);
      }
    };
    try {
      watcher = watch(directory, () => check());
      watcher.on("error", () => {});
    } catch {}
    poll = setInterval(check, 50);
    deadline = setTimeout(() => finish(failed("timeout")), timeoutMs);
    check();
  });
}

export async function readAgyLimitsInServer(runtime, directory, version, { socketPath, onHeartbeat = () => {} }) {
  if (typeof runtime.herdr !== "string" || !runtime.herdr.startsWith("/")
      || !agyExecutable(runtime) || !Array.isArray(version) || agyAtOrBefore(version)) return null;
  const token = randomUUID();
  const requestPath = join(directory, AGY_REQUEST);
  const readingPath = join(directory, AGY_READING);
  writeJSON(requestPath, { token, version: Array.isArray(version) ? version : null });
  const invoked = await new Promise(resolve => execFile(runtime.herdr,
    ["plugin", "action", "invoke", "usage-agy-limits", "--plugin", "heeler"], {
      cwd: directory, env: { ...strings(runtime.env), ...(typeof socketPath === "string" ? { HERDR_SOCKET_PATH: socketPath } : {}) },
      timeout: 5_000, killSignal: "SIGKILL", maxBuffer: 64 * 1024,
    }, error => resolve(!error)));
  if (!invoked) { rmSync(requestPath, { force: true }); return null; }
  try {
    return await waitForAgyReading(directory, readingPath, token, { onHeartbeat });
  } finally {
    rmSync(requestPath, { force: true });
  }
}
