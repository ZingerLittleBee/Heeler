import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { existsSync, readFileSync, rmSync, watch, writeFileSync } from "node:fs";
import { basename, isAbsolute, join } from "node:path";
import { fileURLToPath } from "node:url";

import { AGY_READING, AGY_REQUEST, agyAtOrBefore, keychainUsable } from "../shared/usage/agy-limits.js";
import { readJSON, writeJSON } from "../shared/usage/cache.js";
import { failed, READING, REQUEST } from "../shared/usage/claude-limits.js";
import { agyExecutable } from "../shared/usage/runtime-record.js";

const READER = fileURLToPath(new URL("../usage-limits-reader.js", import.meta.url));
export const BATCH_REQUEST = "desktop-batch-request.json";
export const batchReadingFile = token => `desktop-batch-reading.${token}.jsonl`;

const xml = value => value.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;");
const absolute = value => typeof value === "string" && isAbsolute(value);

function jobPlist(label, programArguments) {
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${xml(label)}</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
  <key>ProgramArguments</key>
  <array>${programArguments.map(value => `<string>${xml(value)}</string>`).join("")}</array>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>/dev/null</string>
  <key>StandardErrorPath</key><string>/dev/null</string>
</dict>
</plist>
`;
}

function launchctl(args) {
  return new Promise(resolve => execFile("/bin/launchctl", args, {
    timeout: 5_000, killSignal: "SIGKILL", maxBuffer: 64 * 1024,
  }, error => resolve(!error)));
}

function launchctlOutput(args) {
  return new Promise(resolve => execFile("/bin/launchctl", args, {
    timeout: 3_000, killSignal: "SIGKILL", maxBuffer: 64 * 1024, encoding: "utf8",
  }, (error, stdout) => resolve(error ? null : stdout)));
}

function serviceExited(printText) {
  if (printText === null) return true;
  if (/state\s*=\s*running/i.test(printText)) return false;
  if (/state\s*=\s*not running/i.test(printText) && /last exit code\s*=/i.test(printText)) return true;
  return false;
}

function waitForSingleReading(directory, readingPath, token, service, { timeoutMs = 20_000, onHeartbeat = () => {} } = {}) {
  return new Promise(resolve => {
    let settled = false;
    let watcher = null;
    let poll = null;
    let exitCheck = null;
    let deadline = null;
    const finish = value => {
      if (settled) return;
      settled = true;
      clearInterval(poll);
      clearInterval(exitCheck);
      clearTimeout(deadline);
      try { watcher?.close(); } catch {}
      resolve(value);
    };
    const check = () => {
      onHeartbeat();
      const answer = readJSON(readingPath);
      if (answer?.token === token && typeof answer.reading?.state === "string") finish(answer.reading);
    };
    try {
      watcher = watch(directory, () => check());
      watcher.on("error", () => {});
    } catch {}
    poll = setInterval(check, 50);
    exitCheck = setInterval(async () => {
      if (settled) return;
      const printed = await launchctlOutput(["print", service]);
      check();
      if (!settled && serviceExited(printed)) finish(failed("requestFailed"));
    }, 350);
    deadline = setTimeout(() => finish(failed("timeout")), timeoutMs);
    check();
  });
}

async function readInDesktop(runtime, directory, { program, request, requestFile, readingFile, readerArguments, onHeartbeat }) {
  const uid = process.getuid?.();
  if (!Number.isInteger(uid) || await keychainUsable(runtime, directory)) return null;
  const domain = `gui/${uid}`;
  const label = `dev.bybee.heeler.usage-${program}.${basename(directory)}`;
  const service = `${domain}/${label}`;
  const plist = join(directory, `${program}-reader.plist`);
  const requestPath = join(directory, requestFile);
  const readingPath = join(directory, readingFile);
  const token = randomUUID();
  writeJSON(requestPath, { token, ...request });
  writeFileSync(plist, jobPlist(label, [runtime.node, READER, "--program", program, ...readerArguments]), { mode: 0o600 });
  try {
    await launchctl(["bootout", service]);
    if (!await launchctl(["bootstrap", domain, plist])) return null;
    return await waitForSingleReading(directory, readingPath, token, service, { onHeartbeat });
  } finally {
    await launchctl(["bootout", service]);
    rmSync(plist, { force: true });
    rmSync(requestPath, { force: true });
  }
}

export async function readLimitsBatchInDesktop(runtime, directory, {
  configDirectory,
  accountsDirectory,
  claude,
  agy,
  runtimes = {},
  onResult = () => {},
  onHeartbeat = () => {},
}) {
  const uid = process.getuid?.();
  if (!Number.isInteger(uid) || !absolute(configDirectory) || !absolute(runtime.node)) return null;
  const claudeRuntime = runtimes.claude ?? runtime;
  const agyRuntime = runtimes.agy ?? runtime;
  const usable = await keychainUsable(runtime, directory);
  if (usable) return { keychainOk: true };

  const claudePayload = claude && absolute(accountsDirectory) && absolute(claudeRuntime.claude) && Array.isArray(claude.accounts) && claude.accounts.length > 0
    ? {
      version: Array.isArray(claude.version) ? claude.version : null,
      accounts: claude.accounts.map(account => ({
        id: account.id,
        directory: account.isDefault ? null : account.directory,
      })),
    }
    : null;
  const agyPayload = agy && agyExecutable(agyRuntime) && Array.isArray(agy.version) && !agyAtOrBefore(agy.version)
    ? { version: agy.version }
    : null;

  if (!claudePayload && !agyPayload) return { keychainOk: false };

  const domain = `gui/${uid}`;
  const label = `dev.bybee.heeler.usage-limits.${basename(directory)}`;
  const service = `${domain}/${label}`;
  const plist = join(directory, "limits-batch-reader.plist");
  const requestPath = join(directory, BATCH_REQUEST);
  const token = randomUUID();
  const readingPath = join(directory, batchReadingFile(token));

  writeJSON(requestPath, { token, claude: claudePayload, agy: agyPayload });
  const readerArgs = ["--batch", "--config", configDirectory, "--token", token];
  if (absolute(accountsDirectory)) readerArgs.push("--accounts", accountsDirectory);
  writeFileSync(plist, jobPlist(label, [runtime.node, READER, ...readerArgs]), { mode: 0o600 });

  const expectedCount = (claudePayload ? claudePayload.accounts.length : 0) + (agyPayload ? 1 : 0);

  try {
    await launchctl(["bootout", service]);
    if (!await launchctl(["bootstrap", domain, plist])) {
      return { bootstrapFailed: true, keychainOk: false };
    }
    await new Promise(resolve => {
      let settled = false;
      let watcher = null;
      let poll = null;
      let exitCheck = null;
      let deadline = null;
      let consumedLines = 0;
      let receivedCount = 0;

      const finish = () => {
        if (settled) return;
        settled = true;
        clearInterval(poll);
        clearInterval(exitCheck);
        clearTimeout(deadline);
        try { watcher?.close(); } catch {}
        resolve();
      };

      const drain = () => {
        onHeartbeat();
        if (!existsSync(readingPath)) return;
        let text;
        try { text = readFileSync(readingPath, "utf8"); } catch { return; }
        const lines = text.split("\n");
        const completeLines = lines.length - 1;
        while (consumedLines < completeLines) {
          const raw = lines[consumedLines++];
          if (!raw) continue;
          let item;
          try { item = JSON.parse(raw); } catch { continue; }
          if (item?.token !== token) continue;
          if (item.kind === "done") {
            finish();
            return;
          }
          if ((item.kind === "agy" || item.kind === "claude") && typeof item.reading?.state === "string") {
            receivedCount += 1;
            onResult(item);
            if (receivedCount >= expectedCount) {
              finish();
              return;
            }
          }
        }
      };

      try {
        watcher = watch(directory, () => drain());
        watcher.on("error", () => {});
      } catch {}
      poll = setInterval(drain, 50);
      exitCheck = setInterval(async () => {
        if (settled) return;
        const printed = await launchctlOutput(["print", service]);
        drain();
        if (!settled && serviceExited(printed)) finish();
      }, 350);
      deadline = setTimeout(() => finish(), 20_000);
      drain();
    });
    return { keychainOk: false };
  } finally {
    await launchctl(["bootout", service]);
    rmSync(plist, { force: true });
    rmSync(requestPath, { force: true });
    rmSync(readingPath, { force: true });
  }
}

export async function readAgyLimitsInDesktop(runtime, directory, version, { configDirectory, onHeartbeat }) {
  if (!absolute(configDirectory) || !absolute(runtime.node)
      || !agyExecutable(runtime) || !Array.isArray(version) || agyAtOrBefore(version)) return null;
  return readInDesktop(runtime, directory, {
    program: "agy",
    request: { version },
    requestFile: AGY_REQUEST,
    readingFile: AGY_READING,
    readerArguments: ["--config", configDirectory],
    onHeartbeat,
  });
}

export async function readClaudeLimitsInDesktop(runtime, directory, version, {
  account, configDirectory, accountsDirectory, onHeartbeat,
}) {
  if (!absolute(configDirectory) || !absolute(accountsDirectory) || !absolute(runtime.node) || !absolute(runtime.claude)) return null;
  return readInDesktop(runtime, directory, {
    program: "claude",
    request: { version: Array.isArray(version) ? version : null, directory: account.isDefault ? null : account.directory },
    requestFile: REQUEST,
    readingFile: READING,
    readerArguments: ["--config", configDirectory, "--accounts", accountsDirectory],
    onHeartbeat,
  });
}
