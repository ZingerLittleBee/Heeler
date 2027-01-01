#!/usr/bin/env node
import { execFile } from "node:child_process";
import { promisify } from "node:util";

const TOKEN_NAME = "heeler_status";
const HERDR_TIMEOUT_MS = 5000;
const observedAt = Date.now();
const run = promisify(execFile);

function requireEnv(name) {
  const value = process.env[name];
  if (!value) throw new Error(`${name} is not set`);
  return value;
}

async function currentAgent(binPath, paneId) {
  try {
    const { stdout } = await run(binPath, ["agent", "get", paneId], { timeout: HERDR_TIMEOUT_MS });
    return JSON.parse(stdout)?.result?.agent ?? null;
  } catch (error) {
    if (String(error.stdout).includes('"agent_not_found"')) return null;
    throw error;
  }
}

function marksActivity(agent) {
  if (["working", "blocked", "done"].includes(agent.agent_status)) return true;
  return agent.agent_status === "idle" && agent.completion_seq === agent.state_change_seq;
}

async function main() {
  const paneId = JSON.parse(requireEnv("HERDR_PLUGIN_EVENT_JSON"))?.data?.pane_id;
  if (typeof paneId !== "string" || paneId.length === 0) throw new Error("event data.pane_id missing");
  const binPath = requireEnv("HERDR_BIN_PATH");
  const agent = await currentAgent(binPath, paneId);
  const sequence = agent?.state_change_seq;
  if (!Number.isSafeInteger(sequence) || sequence <= 0) return;
  if (agent.tokens?.[TOKEN_NAME]?.startsWith(`${sequence}:`) || !marksActivity(agent)) return;
  await run(
    binPath,
    [
      "pane", "report-metadata", paneId,
      "--source", "heeler",
      "--token", `${TOKEN_NAME}=${sequence}:${observedAt}`,
      "--seq", String(sequence),
    ],
    { timeout: HERDR_TIMEOUT_MS },
  );
}

try {
  await main();
} catch (error) {
  console.error(`status-time-hook: ${error.code ?? error.message}`);
  process.exitCode = 1;
}
