import { join } from "node:path";
import { readJSON } from "./cache.js";
import { runLimitsRequest } from "./limits-process.js";
import { executableOnPath } from "./runtime-record.js";

export const VERCEL_PROGRAM = "Vercel Token Pass";

const object = value => value !== null && typeof value === "object" && !Array.isArray(value);
const failed = reason => ({ state: "error", reason });

export function vercelLimitsEnabled(accountDirectory) {
  if (typeof accountDirectory !== "string") return false;
  const config = readJSON(join(accountDirectory, "vercel-limits.json"));
  return object(config) && config.enabled === true;
}

function parseAmount(value) {
  if (typeof value !== "string" || !/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$/.test(value)) return null;
  const number = Number(value);
  return Number.isFinite(number) ? number : null;
}

function percent(used, divisor) {
  if (!Number.isFinite(used) || !Number.isFinite(divisor) || divisor <= 0) return null;
  return Math.min(100, Math.max(0, used / divisor * 100));
}

function isoString(value) {
  if (typeof value !== "string") return null;
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? null : date.toISOString();
}

export async function readVercelLimits(runtime, directory) {
  try {
    const executable = executableOnPath("fx", runtime?.env?.PATH);
    if (!executable) return null;
    const response = await runLimitsRequest({
      executable, args: ["usage", "--json"], env: runtime.env, directory,
    }, ({ finish }) => finish);
    if (response?.state === "unavailable" && response.reason === "programMissing") return null;
    if (response?.state === "error" && !Object.hasOwn(response, "kind")) return response;
    if (!object(response) || response.kind !== "usage") return failed("invalidResponse");
    const tokenPass = response.token_pass;
    if (tokenPass === undefined || tokenPass === null) {
      if (response.source !== "ai_gateway") return null;
      if (response.status === "ready") return null;
      if (response.status === "unavailable" && response.reason !== "refresh_needed") return null;
      return failed("requestFailed");
    }
    if (!object(tokenPass)) return failed("invalidResponse");
    const window = tokenPass.window;
    if (window != null && !object(window)) return failed("invalidResponse");
    const windowObject = object(window) ? window : null;
    const rawGranted = tokenPass.granted;
    let granted;
    if (rawGranted === undefined || rawGranted === null) {
      const limit = windowObject ? parseAmount(windowObject.limit) : null;
      granted = limit === null ? null : limit * 5;
    } else granted = parseAmount(rawGranted);
    const remaining = parseAmount(tokenPass.remaining);
    const windows = [{
      id: "monthly", label: "Monthly", durationMinutes: null,
      usedPercent: percent(granted === null || remaining === null ? null : granted - remaining, granted),
      resetsAt: isoString(tokenPass.resets_at), expired: false,
    }];
    if (windowObject) {
      windows.push({
        id: "fiveHour", label: "5-hour", durationMinutes: 300,
        usedPercent: percent(parseAmount(windowObject.used), parseAmount(windowObject.limit)),
        resetsAt: isoString(windowObject.resets_at), expired: false,
      });
    }
    return { state: "ok", source: "service", observedAt: new Date().toISOString(), windows };
  } catch {
    return failed("requestFailed");
  }
}
