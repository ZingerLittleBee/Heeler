import { readdir, realpath, stat } from "node:fs/promises";
import { join } from "node:path";

const LIST_CONCURRENCY = 64;
const SESSION_FILE = /^session(?:\.v(\d+))?\.jsonl(\.zstd)?$/;
const B_SESSION = Buffer.from('"session"');
const B_ASSISTANT_MESSAGE = Buffer.from('"assistant/message"');
const B_COMPACTION_SUMMARY = Buffer.from('"compaction/summary"');

const count = value => Number.isSafeInteger(value) && value >= 0 ? value : 0;

async function runBounded(items, limit, fn) {
  if (items.length === 0) return;
  let index = 0;
  const workers = Math.min(limit, items.length);
  await Promise.all(Array.from({ length: workers }, async () => {
    while (index < items.length) {
      const current = index++;
      await fn(items[current]);
    }
  }));
}

export async function dshFiles(roots, cutoff) {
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
    const versions = new Map();
    for (let i = 0; i < entries.length; i++) {
      const entry = entries[i];
      if (entry.isDirectory() || entry.isSymbolicLink()) {
        subdirs.push({ path: join(actual, entry.name), resolved: entry.isDirectory() });
      } else if (entry.isFile()) {
        const match = SESSION_FILE.exec(entry.name);
        if (!match) continue;
        const version = match[1] === undefined ? 0 : Number(match[1]);
        const candidate = { path: join(actual, entry.name), compressed: Boolean(match[2]) };
        const list = versions.get(version);
        if (list) list.push(candidate);
        else versions.set(version, [candidate]);
      }
    }
    if (versions.size > 0) {
      const selectedVersion = Math.max(...versions.keys());
      const candidates = versions.get(selectedVersion);
      let plain = null;
      let compressed = null;
      await runBounded(candidates, LIST_CONCURRENCY, async candidate => {
        let metadata;
        let actualFile;
        try {
          metadata = await stat(candidate.path);
          if (!metadata.isFile()) return;
          actualFile = await realpath(candidate.path);
        } catch (error) {
          if (error.code !== "ENOENT" && error.code !== "ENOTDIR") skip(candidate.path, false);
          return;
        }
        const selected = { ...candidate, actualFile, metadata };
        if (candidate.compressed) compressed = selected;
        else plain = selected;
      });
      const selected = plain && compressed
        ? (plain.metadata.mtimeMs > compressed.metadata.mtimeMs ? plain : compressed)
        : (plain || compressed);
      if (selected) {
        if (selected.metadata.mtimeMs < cutoff) {
          older = true;
        } else if (!seenFiles.has(selected.actualFile)) {
          seenFiles.add(selected.actualFile);
          files.push({
            path: selected.actualFile,
            dev: selected.metadata.dev,
            ino: selected.metadata.ino,
            size: selected.metadata.size,
            mtimeMs: selected.metadata.mtimeMs,
            compressed: selected.compressed,
          });
        }
      }
    }
    await runBounded(subdirs, LIST_CONCURRENCY, child => visit(child.path, false, child.resolved));
  }

  const dirs = roots.map(root => ({ path: join(root, "sessions"), required: true }));
  await Promise.all(dirs.map(({ path, required }) => visit(path, required, false)));
  const rootFailed = failedRoots.length > 0 && !listedRoot;
  if (!rootFailed) unreadable.push(...failedRoots);
  return { files: files.sort((a, b) => b.mtimeMs - a.mtimeMs || a.path.localeCompare(b.path)), unreadable, rootFailed, older };
}

export function dshLineFilter(state) {
  return slice => {
    if (!Number.isFinite(state.firstAt)) return true;
    return slice.indexOf(B_SESSION) >= 0
      || slice.indexOf(B_ASSISTANT_MESSAGE) >= 0
      || slice.indexOf(B_COMPACTION_SUMMARY) >= 0;
  };
}

export function consumeDshLine(carry, line, program, _filePath, cutoff) {
  if (!line || typeof line !== "object") return null;
  if (line.type === "session") {
    if (typeof line.cwd === "string" && line.cwd) carry.directory = line.cwd;
    return null;
  }
  let usage;
  let rawModel;
  let rawId;
  if (line.type === "assistant/message") {
    usage = line.data?.usage;
    rawModel = line.data?.message?.source?.model;
    rawId = line.data?.message?.id;
  } else if (line.type === "compaction/summary") {
    usage = line.data?.usage;
    rawModel = line.data?.model;
    rawId = line.data?.compactionId;
  } else {
    return null;
  }
  if (!usage || typeof usage !== "object") return null;
  const timestamp = line.time;
  if (typeof timestamp !== "number" || !Number.isFinite(timestamp) || Math.abs(timestamp) > 8.64e15 || timestamp < cutoff) return null;
  const input = count(usage.inputTokens);
  const cacheRead = count(usage.cacheReadTokens);
  const cacheWrite = count(usage.cacheWriteTokens);
  const output = count(usage.outputTokens);
  const total = input + cacheRead + cacheWrite + output;
  if (!total) return null;
  const model = typeof rawModel === "string" && rawModel ? rawModel : "unknown";
  const id = typeof rawId === "string" && rawId ? rawId : null;
  return {
    key: JSON.stringify([program, timestamp, model, input, cacheRead, cacheWrite, output, id]),
    program,
    model,
    directory: carry.directory || "unknown",
    timestamp,
    bucket: Math.floor(timestamp / 900_000) * 900_000,
    tokens: { input, cacheRead, cacheWrite, output, reasoning: 0, total },
  };
}
