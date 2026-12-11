import { readdir, realpath, stat } from "node:fs/promises";
import { basename, join, resolve } from "node:path";

const LIST_CONCURRENCY = 64;
const B_SESSION = Buffer.from('"session"');
const B_USAGE = Buffer.from('"usage"');
const B_MODEL_USAGE = Buffer.from('"model_usage"');
const B_MODEL_CHANGE = Buffer.from('"model_change"');
const B_ASSISTANT = Buffer.from('"assistant"');

const count = value => Number.isFinite(value) && value >= 0 ? value : 0;
const expandHome = (value, home) => value === "~" ? home : value.startsWith("~/") ? join(home, value.slice(2)) : value;

async function runBounded(items, limit, fn) {
  if (items.length === 0) return;
  let index = 0;
  const countWorkers = Math.min(limit, items.length);
  await Promise.all(Array.from({ length: countWorkers }, async () => {
    while (index < items.length) {
      const current = index++;
      await fn(items[current]);
    }
  }));
}

async function sessionRoots(roots, { program, env } = {}) {
  const dirs = [];
  for (const root of roots) {
    dirs.push({ path: join(root, "sessions"), required: true });
    if (program === "omp" && basename(root) === "agent") {
      const profilesDir = resolve(root, "..", "profiles");
      try {
        const entries = await readdir(profilesDir, { withFileTypes: true });
        for (const entry of entries) {
          if (entry.isDirectory() || entry.isSymbolicLink()) {
            dirs.push({ path: join(profilesDir, entry.name, "agent", "sessions"), required: false });
          }
        }
      } catch {}
    }
  }
  if (program === "pi" && typeof env?.PI_CODING_AGENT_SESSION_DIR === "string" && env.PI_CODING_AGENT_SESSION_DIR && typeof env?.HOME === "string") {
    dirs.push({ path: resolve(env.HOME, expandHome(env.PI_CODING_AGENT_SESSION_DIR, env.HOME)), required: true });
  }
  return dirs;
}

export async function piOmpFiles(roots, cutoff, options = {}) {
  const files = [];
  const unreadable = [];
  const failedRoots = [];
  let listedRoot = false;
  let older = false;
  const seenDirectories = new Set();
  const seenFiles = new Set();
  const skip = (path, root) => (root ? failedRoots : unreadable).push(path);

  async function visit(path, root, resolved = false) {
    let actual = path;
    let entries;
    try {
      if (!resolved) actual = await realpath(path);
      if (seenDirectories.has(actual)) return;
      seenDirectories.add(actual);
      entries = await readdir(actual, { withFileTypes: true });
    } catch (error) {
      if (error.code !== "ENOENT") skip(actual || path, root);
      return;
    }
    if (root) listedRoot = true;
    const subdirs = [];
    const jsonlFiles = [];
    for (let i = 0; i < entries.length; i++) {
      const entry = entries[i];
      if (entry.isDirectory() || entry.isSymbolicLink()) subdirs.push({ path: join(actual, entry.name), resolved: entry.isDirectory() });
      else if (entry.isFile() && entry.name.endsWith(".jsonl")) jsonlFiles.push(join(actual, entry.name));
    }
    await runBounded(jsonlFiles, LIST_CONCURRENCY, async child => {
      let metadata;
      let actualFile = child;
      try {
        metadata = await stat(child);
        if (!metadata.isFile()) return;
        if (metadata.mtimeMs < cutoff) {
          older = true;
          return;
        }
        actualFile = await realpath(child);
      } catch (error) {
        if (error.code !== "ENOENT" && error.code !== "ENOTDIR") skip(child, false);
        return;
      }
      if (seenFiles.has(actualFile)) return;
      seenFiles.add(actualFile);
      files.push({ path: actualFile, dev: metadata.dev, ino: metadata.ino, size: metadata.size, mtimeMs: metadata.mtimeMs });
    });
    await runBounded(subdirs, LIST_CONCURRENCY, child => visit(child.path, false, child.resolved));
  }

  const dirs = await sessionRoots(roots, options);
  await Promise.all(dirs.map(({ path, required }) => visit(path, required, false)));
  const rootFailed = failedRoots.length > 0 && !listedRoot;
  if (!rootFailed) unreadable.push(...failedRoots);
  return { files: files.sort((a, b) => b.mtimeMs - a.mtimeMs || a.path.localeCompare(b.path)), unreadable, rootFailed, older };
}

export function piOmpLineFilter(state) {
  return slice => {
    if (!Number.isFinite(state.firstAt)) return true;
    if (slice.indexOf(B_SESSION) >= 0) return true;
    if (slice.indexOf(B_MODEL_CHANGE) >= 0) return true;
    if (slice.indexOf(B_MODEL_USAGE) >= 0) return true;
    if (slice.indexOf(B_USAGE) >= 0 && slice.indexOf(B_ASSISTANT) >= 0) return true;
    return false;
  };
}

function parseTimestamp(...candidates) {
  for (let i = 0; i < candidates.length; i++) {
    const value = candidates[i];
    if (typeof value === "number" && Number.isFinite(value) && value > 0) return value;
    if (typeof value === "string" && value) {
      const parsed = Date.parse(value);
      if (Number.isFinite(parsed)) return parsed;
    }
  }
  return NaN;
}

function normalizeModelChange(line) {
  if (typeof line.modelId === "string" && line.modelId) return line.modelId;
  if (typeof line.model === "string" && line.model) {
    const slash = line.model.indexOf("/");
    return slash >= 0 ? line.model.slice(slash + 1) : line.model;
  }
  return null;
}

function normalizeTier(raw) {
  if (raw == null || raw === "default" || raw === "standard") return "standard";
  if (raw === "priority" || raw === "fast") return "fast";
  if (raw === "flex") return "flex";
  return `unknown:${typeof raw === "string" ? raw : ""}`;
}

export function consumePiOmpLine(carry, line, program, filePath, cutoff) {
  if (!line || typeof line !== "object") return null;
  if (line.type === "session") {
    if (typeof line.id === "string" && line.id) carry.sessionId = line.id;
    if (typeof line.cwd === "string" && line.cwd) carry.directory = line.cwd;
    return null;
  }
  if (line.type === "model_change") {
    const changed = normalizeModelChange(line);
    if (changed) carry.model = changed;
    return null;
  }

  let usage = null;
  let rawModel = null;
  let rawTier = null;
  let timestamp = NaN;
  let entryType = null;

  if (line.type === "message" && line.message?.role === "assistant" && line.message.usage && typeof line.message.usage === "object") {
    usage = line.message.usage;
    rawModel = typeof line.message.model === "string" && line.message.model ? line.message.model : carry.model;
    if (rawModel) carry.model = rawModel;
    rawTier = line.message.serviceTier;
    timestamp = parseTimestamp(line.timestamp, line.message.completedAt, line.message.timestamp);
    entryType = "assistant";
  } else if (line.type === "model_usage" && line.usage && typeof line.usage === "object") {
    usage = line.usage;
    rawModel = (typeof line.model === "string" && line.model)
      || (typeof line.modelId === "string" && line.modelId)
      || carry.model;
    rawTier = line.serviceTier;
    timestamp = parseTimestamp(line.timestamp, line.completedAt);
    entryType = "model_usage";
  } else {
    return null;
  }

  if (!Number.isFinite(timestamp) || timestamp < cutoff) return null;
  const input = count(usage.input);
  const cacheRead = count(usage.cacheRead);
  const cacheWrite = count(usage.cacheWrite);
  const output = count(usage.output);
  const reasoning = count(usage.reasoningTokens ?? usage.reasoning);
  const partsTotal = input + cacheRead + cacheWrite + output;
  const total = partsTotal > 0 ? partsTotal : count(usage.totalTokens);
  if (!total) return null;

  const model = typeof rawModel === "string" && rawModel ? rawModel : "unknown";
  const tier = normalizeTier(rawTier);
  const rawCost = usage.cost?.total;
  const recordedCostUSD = typeof rawCost === "number" && Number.isFinite(rawCost) && rawCost > 0 ? rawCost : undefined;
  const entryId = typeof line.id === "string" && line.id ? line.id : null;
  const key = entryId !== null
    ? JSON.stringify([program, entryId, timestamp])
    : JSON.stringify([program, carry.sessionId || filePath, entryType, timestamp, model, input, cacheRead, cacheWrite, output, reasoning, total]);

  return {
    key,
    program,
    model,
    directory: carry.directory || "unknown",
    timestamp,
    bucket: Math.floor(timestamp / 900_000) * 900_000,
    tokens: { input, cacheRead, cacheWrite, output, reasoning, total },
    ...(tier !== "standard" ? { tier } : {}),
    ...(recordedCostUSD !== undefined ? { recordedCostUSD } : {}),
  };
}
