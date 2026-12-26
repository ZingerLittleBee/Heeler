import { createHash, randomUUID } from "node:crypto";
import { closeSync, fstatSync, fsyncSync, openSync, readFileSync, readSync, readdirSync, renameSync, rmSync, statSync, truncateSync, writeFileSync, writeSync } from "node:fs";
import { basename, join } from "node:path";
import { writeJSON, DAY } from "./cache.js";
import { bucketKey, changeBucket } from "./buckets.js";
import { pricingFingerprint } from "./pricing.js";
import { USAGE_PROGRAMS } from "./programs.js";
import { stillAsRead } from "./read-checksum.js";

export const CHECKPOINT_VERSION = 3;
export const SCANNER_VERSION = 7;
const CHUNK = 1 << 20;

const digest = text => createHash("sha256").update(text).digest("hex");

export function checkpointCurrent(checkpoint) {
  return checkpoint?.version === CHECKPOINT_VERSION && checkpoint.scannerVersion === SCANNER_VERSION
    && checkpoint.pricingFingerprint === pricingFingerprint;
}

export function removeAbandonedTemporaries(directory) {
  for (const name of readdirSync(directory)) {
    if (/^(?:keys\.log|files\.json|buckets\.json)\..+\.tmp$/.test(name)) rmSync(join(directory, name), { force: true });
  }
}

function readFirstLine(path) {
  const fd = openSync(path, "r");
  try {
    const buffer = Buffer.allocUnsafe(4096);
    const read = readSync(fd, buffer, 0, buffer.length, 0);
    if (read <= 0) return null;
    const newline = buffer.indexOf(10, 0);
    if (newline < 0 || newline >= read) return null;
    return JSON.parse(buffer.toString("utf8", 0, newline));
  } catch {
    return null;
  } finally {
    closeSync(fd);
  }
}

export function loadCheckpointMeta(directory, snapshot) {
  const checkpoint = snapshot?.checkpoint;
  if (!checkpointCurrent(checkpoint)) return null;
  try {
    const filesText = readFileSync(join(directory, "files.json"), "utf8");
    const filesHash = digest(filesText);
    const logPath = join(directory, "keys.log");
    if (filesHash !== checkpoint.filesHash || !Number.isSafeInteger(checkpoint.keyBytes)) return null;
    const logStat = statSync(logPath);
    if (!logStat.isFile() || logStat.size < checkpoint.keyBytes) return null;
    const header = readFirstLine(logPath);
    if (!header?.generation || header.generation !== checkpoint.generation) return null;
    const earliestLogAt = checkpoint.earliestLogAt === null || Number.isFinite(checkpoint.earliestLogAt)
      ? checkpoint.earliestLogAt : undefined;
    return {
      files: JSON.parse(filesText),
      filesHash,
      generation: checkpoint.generation,
      keyBytes: checkpoint.keyBytes,
      logSize: logStat.size,
      earliestLogAt,
    };
  } catch {
    return null;
  }
}

export function truncateCheckpointLog(directory, keyBytes, logSize) {
  if (logSize > keyBytes) truncateSync(join(directory, "keys.log"), keyBytes);
}

export const wholeExpiredDays = cutoff => Math.floor(cutoff / DAY) * DAY;

export function hydrateBucketsFromSnapshot(snapshot) {
  const buckets = new Map();
  for (let i = 0; i < snapshot.buckets.length; i++) {
    const bucket = snapshot.buckets[i];
    buckets.set(bucketKey(bucket), { ...bucket, tokens: { ...bucket.tokens } });
  }
  return buckets;
}

export function loadSelectiveCheckpointLog(directory, meta, snapshot, targetKeys, targetGroups, heartbeat, cutoff) {
  try {
    const logPath = join(directory, "keys.log");
    const watchedKeySet = new Set(targetKeys);
    const watchedGroupSet = new Set(targetGroups);
    const needles = new Set();
    const addNeedle = value => needles.add(Buffer.from(JSON.stringify(value)).toString("latin1"));
    for (const key of watchedKeySet) addNeedle(key);
    for (const group of watchedGroupSet) addNeedle(group);

    const keys = new Map();
    const groups = new Map();
    const alias = (group, key) => {
      let peers = groups.get(group);
      if (peers === undefined) {
        peers = new Set();
        groups.set(group, peers);
      }
      peers.add(key);
    };

    const mayMatch = (text, from, to) => {
      if (!text.startsWith('{"key":"[', from) || text.startsWith("]}", to - 2)) return true;
      const keyEnd = text.indexOf(']"', from) + 2;
      if (needles.has(text.slice(from + 7, keyEnd))) return true;
      return text.startsWith(',"group":"[', keyEnd) && needles.has(text.slice(keyEnd + 9, text.indexOf(']"', keyEnd) + 2));
    };

    if (needles.size > 0 && meta.keyBytes > 0) {
      const fd = openSync(logPath, "r");
      try {
        const buffer = Buffer.allocUnsafe(2 << 20);
        let carry = null;
        let position = 0;
        const length = meta.keyBytes;
        while (position < length) {
          heartbeat();
          const read = readSync(fd, buffer, 0, Math.min(buffer.length, length - position), position);
          if (read <= 0) return null;
          position += read;
          const data = carry !== null ? Buffer.concat([carry, buffer.subarray(0, read)]) : buffer.subarray(0, read);
          const text = data.toString("latin1");
          let from = 0;
          let newline;
          while ((newline = data.indexOf(10, from)) >= 0) {
            if (mayMatch(text, from, newline)) {
              let line;
              try { line = JSON.parse(data.toString("utf8", from, newline)); } catch { return null; }
              if (!line) return null;
              if (line.alias && watchedGroupSet.has(line.alias.group)) {
                if (!watchedKeySet.has(line.alias.key)) return null;
                alias(line.alias.group, line.alias.key);
              }
              if (line.replaces) {
                for (let i = 0; i < line.replaces.length; i++) keys.delete(line.replaces[i]);
              }
              if (line.key && (watchedKeySet.has(line.key) || (typeof line.group === "string" && watchedGroupSet.has(line.group)))) {
                if (line.replaces !== undefined) delete line.replaces;
                keys.set(line.key, line);
                if (!watchedKeySet.has(line.key)) {
                  watchedKeySet.add(line.key);
                  addNeedle(line.key);
                }
                if (typeof line.group === "string" && watchedGroupSet.has(line.group)) alias(line.group, line.key);
              }
            }
            from = newline + 1;
          }
          carry = from < data.length ? Buffer.from(data.subarray(from)) : null;
        }
        if (carry !== null) return null;
      } finally {
        closeSync(fd);
      }
    }
    truncateCheckpointLog(directory, meta.keyBytes, meta.logSize);
    for (const [key, value] of keys) if (value.timestamp < cutoff) keys.delete(key);
    for (const [group, peers] of groups) {
      for (const key of peers) if (!keys.has(key)) peers.delete(key);
      if (!peers.size) groups.delete(group);
    }
    return {
      files: meta.files,
      keys,
      groups,
      buckets: hydrateBucketsFromSnapshot(snapshot),
      generation: meta.generation,
      prune: false,
      earliestLogAt: meta.earliestLogAt,
    };
  } catch {
    return null;
  }
}

export async function loadCheckpointLog(directory, meta, snapshot, heartbeat, now = Date.now()) {
  try {
    const logPath = join(directory, "keys.log");
    const keys = new Map();
    const groups = new Map();
    const alias = (group, key) => {
      let peers = groups.get(group);
      if (peers === undefined) {
        peers = new Set();
        groups.set(group, peers);
      }
      peers.add(key);
    };
    let generation;
    let prune = false;
    let earliestLogAt = null;
    const cutoff = now - 31 * DAY;
    const expiredDays = wholeExpiredDays(cutoff);
    const fd = openSync(logPath, "r");
    try {
      const buffer = Buffer.allocUnsafe(CHUNK);
      let carry = null;
      let position = 0;
      const length = meta.keyBytes;
      while (position < length) {
        heartbeat();
        const read = readSync(fd, buffer, 0, Math.min(CHUNK, length - position), position);
        if (read <= 0) return null;
        position += read;
        const data = carry !== null ? Buffer.concat([carry, buffer.subarray(0, read)]) : buffer.subarray(0, read);
        let from = 0;
        let newline;
        while ((newline = data.indexOf(10, from)) >= 0) {
          let line;
          try { line = JSON.parse(data.toString("utf8", from, newline)); } catch { return null; }
          if (!line) return null;
          if (line.generation) {
            if (generation) return null;
            generation = line.generation;
          } else {
            if (line.alias) alias(line.alias.group, line.alias.key);
            if (line.replaces) {
              for (let i = 0; i < line.replaces.length; i++) keys.delete(line.replaces[i]);
            }
            if (line.key) {
              if (line.replaces !== undefined) delete line.replaces;
              keys.set(line.key, line);
              if (typeof line.group === "string") alias(line.group, line.key);
              if (Number.isFinite(line.timestamp)) {
                if (earliestLogAt === null || line.timestamp < earliestLogAt) earliestLogAt = line.timestamp;
                if (line.timestamp < expiredDays) prune = true;
              }
            }
          }
          from = newline + 1;
        }
        carry = from < data.length ? Buffer.from(data.subarray(from)) : null;
      }
      if (carry !== null) return null;
    } finally {
      closeSync(fd);
    }
    if (generation !== meta.generation) return null;
    truncateSync(logPath, meta.keyBytes);
    let expiredAny = false;
    let earliestLiveAt = null;
    for (const [key, value] of keys) {
      if (value.timestamp < cutoff) {
        keys.delete(key);
        expiredAny = true;
      } else if (Number.isFinite(value.timestamp) && (earliestLiveAt === null || value.timestamp < earliestLiveAt)) {
        earliestLiveAt = value.timestamp;
      }
    }
    let buckets;
    if (!expiredAny && !snapshot?.rebuilding && snapshot?.breakdownsVersion === 1 && Array.isArray(snapshot.buckets)) {
      buckets = new Map();
      for (let i = 0; i < snapshot.buckets.length; i++) {
        const bucket = snapshot.buckets[i];
        buckets.set(bucketKey(bucket), { ...bucket, tokens: { ...bucket.tokens } });
      }
    } else {
      buckets = new Map();
      for (const value of keys.values()) changeBucket(buckets, value, 1);
    }
    for (const [group, peers] of groups) {
      for (const key of peers) if (!keys.has(key)) peers.delete(key);
      if (!peers.size) groups.delete(group);
    }
    return { files: meta.files, keys, groups, buckets, generation, prune, earliestLogAt, earliestLiveAt };
  } catch {
    return null;
  }
}

export async function loadCheckpoint(directory, snapshot, heartbeat) {
  const meta = loadCheckpointMeta(directory, snapshot);
  if (!meta) return null;
  return loadCheckpointLog(directory, meta, snapshot, heartbeat);
}

function writeAll(fd, text) {
  const buffer = Buffer.from(text);
  for (let done = 0; done < buffer.length;) done += writeSync(fd, buffer, done, buffer.length - done);
}

class ContributionLog {
  constructor(fd, generation) { this.fd = fd; this.generation = generation; this.chunks = []; this.length = 0; }
  append(record) {
    const text = JSON.stringify(record) + "\n";
    this.chunks.push(text);
    this.length += text.length;
    if (this.length >= CHUNK) this.flush();
  }
  flush() {
    if (!this.chunks.length) return;
    const text = this.chunks.join("");
    this.chunks = [];
    this.length = 0;
    writeAll(this.fd, text);
  }
  bytes() { this.flush(); return fstatSync(this.fd).size; }
  close() { closeSync(this.fd); }
}

export function openLog(directory, generation) {
  return new ContributionLog(openSync(join(directory, "keys.log"), "a"), generation);
}

export function startLog(directory, keys = new Map(), groups = new Map()) {
  const path = join(directory, "keys.log");
  const generation = randomUUID();
  const temporary = `${path}.${generation}.tmp`;
  const log = new ContributionLog(openSync(temporary, "ax", 0o600), generation);
  try {
    log.append({ generation });
    for (const value of keys.values()) {
      if (value.replaces !== undefined) {
        const { replaces, ...record } = value;
        log.append(record);
      } else {
        log.append(value);
      }
    }
    for (const [group, peers] of groups) for (const key of peers) if (keys.get(key)?.group !== group) log.append({ alias: { group, key } });
    log.flush();
    fsyncSync(log.fd);
    renameSync(temporary, path);
    return log;
  } catch (error) {
    try { log.close(); } catch {}
    rmSync(temporary, { force: true });
    throw error;
  }
}

function writeTextAtomic(path, text) {
  const temporary = `${path}.${randomUUID()}.tmp`;
  try {
    writeFileSync(temporary, text, { mode: 0o600, flag: "wx" });
    renameSync(temporary, path);
  } finally { rmSync(temporary, { force: true }); }
}

export function saveCheckpoint(directory, files, log, snapshot, options = {}) {
  const keyBytes = log ? log.bytes() : options.keyBytes;
  const generation = log ? log.generation : options.generation;
  let filesHash;
  if (typeof options.reuseFilesHash === "string") {
    filesHash = options.reuseFilesHash;
  } else {
    const filesText = JSON.stringify(files) + "\n";
    writeTextAtomic(join(directory, "files.json"), filesText);
    filesHash = digest(filesText);
  }
  const checkpoint = {
    version: CHECKPOINT_VERSION,
    scannerVersion: SCANNER_VERSION,
    pricingFingerprint,
    generation,
    filesHash,
    keyBytes,
    ...(options.earliestLogAt !== undefined ? { earliestLogAt: options.earliestLogAt } : {}),
  };
  writeJSON(join(directory, "buckets.json"), { ...snapshot, checkpoint });
}

export function matchFiles(files, previous, now, unlisted = () => false, sameDirectory = () => true) {
  const states = {};
  const claimed = new Set();
  const currentPaths = new Set(files.map(file => file.logicalPath || file.path)
    .filter((path, index) => Object.hasOwn(previous, path) && previous[path].account === files[index].account));
  const byIdentity = new Map();
  const identity = (file, path) => JSON.stringify([file.program, file.account ?? null, file.dev, file.ino, basename(path)]);
  for (const [path, state] of Object.entries(previous)) {
    if (currentPaths.has(path)) continue;
    const key = identity(state, path);
    const candidates = byIdentity.get(key) || [];
    candidates.push(path);
    byIdentity.set(key, candidates);
  }
  const touched = new Set();
  let rebuild = false;
  for (let i = 0; i < files.length; i++) {
    const file = files[i];
    const path = file.logicalPath || file.path;
    const oldPath = currentPaths.has(path) ? path
      : byIdentity.get(identity(file, path))?.find(candidate => !claimed.has(candidate));
    if (!oldPath) continue;
    claimed.add(oldPath);
    const old = previous[oldPath];
    const sameIdentity = old.dev === file.dev && old.ino === file.ino;
    const representationChanged = file.program === "codex" && old.compressed !== file.compressed;
    const rewritable = Boolean(USAGE_PROGRAMS[file.program]?.rewritable);
    const rewritten = !representationChanged && (
      !sameIdentity || file.size < old.size || file.mtimeMs < old.mtimeMs
      || (file.mtimeMs !== old.mtimeMs && file.size === old.size)
      || (file.compressed && file.size !== old.size)
    );
    if (representationChanged) {
      if (!file.compressed && file.size < old.offset) rebuild = true;
    } else if (rewritten && !rewritable) {
      if (sameIdentity && !file.compressed && file.size === old.size && old.offset === old.size) touched.add(path);
      else rebuild = true;
    }
    const nextCompressed = Boolean(file.compressed);
    if (rewritten && rewritable) {
      const { firstAt: _firstAt, ...rest } = old;
      states[path] = {
        ...rest,
        dev: file.dev,
        ino: file.ino,
        size: file.size,
        mtimeMs: file.mtimeMs,
        compressed: nextCompressed,
        offset: 0,
        finished: false,
        rewritten: true,
        carry: {},
      };
      continue;
    }
    const finished = old.finished && (representationChanged
      ? file.compressed && Math.abs(file.mtimeMs - old.mtimeMs) < 1 : file.size === old.size);
    states[path] = { ...old, dev: file.dev, ino: file.ino, size: file.size, mtimeMs: file.mtimeMs, compressed: nextCompressed, finished };
  }
  for (const [path, state] of Object.entries(previous)) {
    if (claimed.has(path)) continue;
    if (unlisted(path, state)) states[path] = state;
    else if (state.mtimeMs >= now - 30 * DAY) rebuild = true;
  }
  if (touched.size > 0 && !rebuild) {
    rebuild = !files.every(file => {
      const path = file.logicalPath || file.path;
      const state = states[path];
      return !state || (stillAsRead(file.path, state, touched.has(path)) && sameDirectory(file, state));
    });
  }
  return { states, rebuild };
}

export function fileStatesEqual(previous, next) {
  const prevKeys = Object.keys(previous);
  const nextKeys = Object.keys(next);
  if (prevKeys.length !== nextKeys.length) return false;
  for (let i = 0; i < prevKeys.length; i++) {
    const key = prevKeys[i];
    if (!Object.hasOwn(next, key)) return false;
    const old = previous[key];
    const cur = next[key];
    if (old === cur) continue;
    if (old.program !== cur.program || old.account !== cur.account
        || old.dev !== cur.dev || old.ino !== cur.ino || old.size !== cur.size
        || old.mtimeMs !== cur.mtimeMs || old.compressed !== cur.compressed
        || old.finished !== cur.finished || old.offset !== cur.offset) {
      return false;
    }
  }
  return true;
}
