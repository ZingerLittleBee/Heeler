import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { rmSync, watch } from "node:fs";
import { join } from "node:path";
import { readJSON, writeJSON } from "./cache.js";
import { failed, READING, readingFileFor, REQUEST, requestFileFor, strings } from "./claude-limits.js";

function waitForReading(directory, readingPath, token, { timeoutMs = 20_000, onHeartbeat = () => {} } = {}) {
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

export async function readClaudeLimitsInServer(runtime, directory, version, {
  account, socketPath, uniqueFile = false, onHeartbeat = () => {},
}) {
  if (typeof runtime.herdr !== "string" || !runtime.herdr.startsWith("/")) return null;
  const token = randomUUID();
  const requestPath = join(directory, uniqueFile ? requestFileFor(token) : REQUEST);
  const readingPath = join(directory, uniqueFile ? readingFileFor(token) : READING);
  writeJSON(requestPath, {
    token,
    version: Array.isArray(version) ? version : null,
    directory: account.isDefault ? null : account.directory,
  });
  const invoked = await new Promise(resolve => execFile(runtime.herdr,
    ["plugin", "action", "invoke", "usage-claude-limits", "--plugin", "heeler"], {
      cwd: directory, env: { ...strings(runtime.env), ...(typeof socketPath === "string" ? { HERDR_SOCKET_PATH: socketPath } : {}) },
      timeout: 5_000, killSignal: "SIGKILL", maxBuffer: 64 * 1024,
    }, error => resolve(!error)));
  if (!invoked) { rmSync(requestPath, { force: true }); return null; }
  try {
    return await waitForReading(directory, readingPath, token, { onHeartbeat });
  } finally {
    rmSync(requestPath, { force: true });
    if (uniqueFile) rmSync(readingPath, { force: true });
  }
}
