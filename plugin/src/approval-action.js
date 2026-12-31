#!/usr/bin/env node
import { spawn } from "node:child_process";
import { mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";

import { approvalsFolder, labelFor, markSignals, openRequests } from "./approvals.js";
import { collapseKeyFor, sendAlertPush } from "./delivery/push.js";
import { pruneAlertTokens, readAlertDevices } from "./delivery/registrations.js";
import { readNotificationConfig } from "./notification-config.js";
import { encryptNotificationEnvelope } from "./notification-envelope.js";
import { activeWithin } from "./presence.js";
import { hookSession } from "./session.js";

const LABEL = "heeler_approval";
const SOURCE = "plugin:heeler";
const HERDR_TIMEOUT_MS = 5000;
const ACTIVE_SECONDS = 30;
const CLAIM_LIFETIME_MS = 60 * 60 * 1000;
const FLOOD_WINDOW_MS = 10 * 60 * 1000;
const FLOOD_LIMIT = 20;

function herdr(args, env = process.env) {
  return new Promise((resolve) => {
    const child = spawn(process.env.HERDR_BIN_PATH, args, {
      env, stdio: ["ignore", "pipe", "ignore"], timeout: HERDR_TIMEOUT_MS,
    });
    let stdout = "";
    child.stdout.on("data", (chunk) => (stdout += chunk));
    child.on("error", () => resolve(null));
    child.on("close", (code) => {
      try {
        resolve(code === 0 ? JSON.parse(stdout || "{}") : null);
      } catch {
        resolve(null);
      }
    });
  });
}

async function runningSessions() {
  const listed = (await herdr(["session", "list", "--json"]))?.sessions;
  const running = Array.isArray(listed)
    ? listed.filter((session) => session?.running === true && typeof session.socket_path === "string")
    : [];
  return running.length > 0
    ? running.map((session) => session.socket_path)
    : [process.env.HERDR_SOCKET_PATH].filter(Boolean);
}

async function label(socket, requests) {
  const env = { ...process.env, HERDR_SOCKET_PATH: socket };
  delete env.HERDR_SESSION;
  const workspace = (await herdr(["workspace", "list"], env))?.result?.workspaces?.[0]?.workspace_id;
  if (typeof workspace !== "string") return;
  const until = Math.max(0, ...requests.map((request) => request.until));
  const change = requests.length === 0
    ? ["--clear-token", LABEL]
    : ["--token", `${LABEL}=${labelFor(requests)}`, "--ttl-ms", String(Math.max(1, until * 1000 - Date.now()))];
  await herdr(["workspace", "report-metadata", workspace, "--source", SOURCE, ...change], env);
}

function claim(directory, id) {
  mkdirSync(directory, { recursive: true });
  let recent = 0;
  for (const name of readdirSync(directory)) {
    try {
      const age = Date.now() - statSync(join(directory, name)).mtimeMs;
      if (age > CLAIM_LIFETIME_MS) rmSync(join(directory, name), { force: true });
      else if (age < FLOOD_WINDOW_MS) recent += 1;
    } catch {
    }
  }
  if (recent >= FLOOD_LIMIT) return false;
  try {
    writeFileSync(join(directory, id), "", { flag: "wx" });
    return true;
  } catch {
    return false;
  }
}

function alertDevices(configDir, session) {
  let sessions = [session];
  try {
    const file = JSON.parse(readFileSync(join(configDir, "notifications.json"), "utf8"));
    sessions = [session, ...(file.devices ?? []).map((entry) => entry?.session)];
  } catch {
  }
  const devices = new Map();
  for (const name of new Set(sessions.filter((value) => typeof value === "string" || value === null))) {
    for (const device of readAlertDevices(configDir, "blocked", name)) {
      if (device.approvals) devices.set(device.token, device);
    }
  }
  return [...devices.values()];
}

async function announce(folder, requests) {
  const configDir = process.env.HERDR_PLUGIN_CONFIG_DIR;
  const claims = join(process.env.HERDR_PLUGIN_STATE_DIR, "approvals");
  if (alertDevices(configDir, hookSession()).length === 0) return;
  const claimed = requests.filter((request) => claim(claims, request.id));
  if (claimed.length === 0) return;

  const config = readNotificationConfig(configDir);
  if (await activeWithin(ACTIVE_SECONDS)) await sleep(config.approvalWaitMs);
  const open = new Set(openRequests(folder).map((request) => request.id));
  if (!claimed.some((request) => open.has(request.id))) return;

  const payload = {
    paneId: "approval", agentKind: "Approval", status: "blocked", approval: true,
    timestamp: Math.floor(Date.now() / 1000),
  };
  const pruned = new Set();
  const failures = [];
  await Promise.all(alertDevices(configDir, hookSession()).map(async (device) => {
    try {
      const outcome = await sendAlertPush(
        config.relayUrl, device, encryptNotificationEnvelope(payload, device.key),
        collapseKeyFor(device.key, "approval"), config.retryDelayMs);
      if (outcome !== "ok") pruned.add(device.token);
    } catch (error) {
      failures.push(error.message);
    }
  }));
  if (pruned.size > 0) pruneAlertTokens(configDir, pruned);
  if (failures.length > 0) throw new Error(failures.join("; "));
}

async function main() {
  for (const name of ["HERDR_BIN_PATH", "HERDR_PLUGIN_CONFIG_DIR", "HERDR_PLUGIN_STATE_DIR"]) {
    if (!process.env[name]) throw new Error(`${name} is not set; this script must run as a herdr action`);
  }
  const folder = approvalsFolder();
  if (folder === null) return;
  markSignals(folder);
  const sessions = await runningSessions();
  let requests = openRequests(folder);
  for (let round = 0; round < 3; round += 1) {
    await Promise.all(sessions.map((socket) => label(socket, requests)));
    const now = openRequests(folder);
    if (labelFor(now) === labelFor(requests)) break;
    requests = now;
  }
  if (requests.length > 0) await announce(folder, requests);
}

main().catch((error) => {
  console.error(`approval-action: ${error.message}`);
  process.exit(1);
});
