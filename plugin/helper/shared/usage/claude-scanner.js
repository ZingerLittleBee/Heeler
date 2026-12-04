import { createReadStream } from "node:fs";
import { readdir, realpath, stat } from "node:fs/promises";
import { join, sep } from "node:path";
import { forEachJsonLine, jsonLines } from "./json-lines.js";

const READ_CHUNK = 1 << 20;
const LIST_CONCURRENCY = 64;
const B_USAGE = Buffer.from('"usage"');
const B_TYPE_ASST = Buffer.from('"type":"assistant"');
const B_ASST = Buffer.from('"assistant"');
const B_TYPE = Buffer.from('"type"');
const B_CWD = Buffer.from('"cwd"');

async function runBounded(items, limit, fn) {
  if (items.length === 0) return;
  let index = 0;
  const count = Math.min(limit, items.length);
  await Promise.all(Array.from({ length: count }, async () => {
    while (index < items.length) {
      const current = index++;
      await fn(items[current]);
    }
  }));
}

export async function claudeFiles(roots, cutoff) {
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
    } catch (error) { if (error.code !== "ENOENT") skip(actual || path, root); return; }
    if (root) listedRoot = true;
    const subdirs = [];
    const jsonlFiles = [];
    for (let i = 0; i < entries.length; i++) {
      const entry = entries[i];
      if (entry.isDirectory()) subdirs.push(join(actual, entry.name));
      else if (entry.isFile() && entry.name.endsWith(".jsonl")) jsonlFiles.push(join(actual, entry.name));
    }
    await runBounded(jsonlFiles, LIST_CONCURRENCY, async child => {
      let metadata;
      try { metadata = await stat(child); }
      catch (error) { if (error.code !== "ENOENT") skip(child, false); return; }
      if (metadata.mtimeMs < cutoff) { older = true; return; }
      if (seenFiles.has(child)) return;
      seenFiles.add(child);
      files.push({ path: child, dev: metadata.dev, ino: metadata.ino, size: metadata.size, mtimeMs: metadata.mtimeMs });
    });
    await runBounded(subdirs, LIST_CONCURRENCY, child => visit(child, false, true));
  }
  await Promise.all(roots.map(root => visit(join(root, "projects"), true, false)));
  const rootFailed = failedRoots.length > 0 && !listedRoot;
  if (!rootFailed) unreadable.push(...failedRoots);
  return { files: files.sort((a, b) => b.mtimeMs - a.mtimeMs || a.path.localeCompare(b.path)), unreadable, rootFailed, older };
}

export async function* transcriptEntries(path, onChunk = () => {}, start = 0) {
  yield* jsonLines(createReadStream(path, { start, highWaterMark: READ_CHUNK }), start, 0, onChunk);
}

export function claudeLineFilter(state) {
  return slice => {
    if (!Number.isFinite(state.firstAt)) return true;
    if (slice.indexOf(B_USAGE) >= 0 && (slice.indexOf(B_TYPE_ASST) >= 0 || (slice.indexOf(B_ASST) >= 0 && slice.indexOf(B_TYPE) >= 0))) return true;
    if (!state.carry.directory && slice.indexOf(B_CWD) >= 0) return true;
    if (slice.length <= 4096 && slice.indexOf(B_CWD) >= 0) return true;
    return false;
  };
}

export async function forEachTranscriptEntry(path, { start = 0, onChunk = () => {}, shouldParse = null, onLine, onSkipped = null }) {
  const stream = createReadStream(path, { start, highWaterMark: READ_CHUNK });
  try {
    await forEachJsonLine(stream, { start, skip: 0, onChunk, shouldParse, onLine, onSkipped });
  } finally {
    stream.destroy();
  }
}

const count = value => Number.isFinite(value) && value >= 0 ? value : 0;

export function claudeContribution(line, path, account, cutoff, sessionDirectory) {
  if (line?.type !== "assistant" || !line.message?.usage || line.message.model === "<synthetic>" || typeof line.message.id !== "string") return null;
  const timestamp = typeof line.timestamp === "string" ? Date.parse(line.timestamp) : NaN;
  if (!Number.isFinite(timestamp) || timestamp < cutoff) return null;
  const usage = line.message.usage;
  const split = usage.cache_creation;
  const hasSplit = Number.isFinite(split?.ephemeral_5m_input_tokens) || Number.isFinite(split?.ephemeral_1h_input_tokens);
  const write5m = hasSplit ? count(split.ephemeral_5m_input_tokens) : count(usage.cache_creation_input_tokens);
  const write1h = hasSplit ? count(split.ephemeral_1h_input_tokens) : 0;
  const tokens = { input: count(usage.input_tokens), cacheRead: count(usage.cache_read_input_tokens), cacheWrite: write5m + write1h, output: count(usage.output_tokens), reasoning: 0 };
  tokens.total = tokens.input + tokens.cacheRead + tokens.cacheWrite + tokens.output;
  const sessionId = typeof line.sessionId === "string" ? line.sessionId : "";
  const requestId = typeof line.requestId === "string" && line.requestId ? line.requestId : null;
  const components = path.split(sep);
  const project = components[components.lastIndexOf("projects") + 1] || "unknown";
  const directory = typeof line.cwd === "string" ? line.cwd : sessionDirectory || project.replaceAll("-", "/");
  return {
    key: JSON.stringify(requestId ? ["claude", account, line.message.id, requestId] : ["claude", account, line.message.id, sessionId, line.timestamp]),
    group: JSON.stringify([account, line.message.id, sessionId]), sessionId, sidechain: line.isSidechain === true,
    program: "claude", account, model: typeof line.message.model === "string" ? line.message.model : "unknown", directory,
    timestamp, bucket: Math.floor(timestamp / 900_000) * 900_000, tokens, write5m, write1h, speed: usage.speed === "fast" ? "fast" : "standard",
  };
}
