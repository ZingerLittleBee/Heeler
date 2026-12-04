import { access, stat } from "node:fs/promises";
import { constants, createReadStream, readdirSync, realpathSync, statSync } from "node:fs";
import { spawn } from "node:child_process";
import { basename, delimiter, join, resolve } from "node:path";
import zlib from "node:zlib";
import { forEachJsonLine, jsonLines } from "./json-lines.js";

const READ_CHUNK = 1 << 20;
const B_TOK_CNT = Buffer.from('"token_count"');
const B_TOK_REC = Buffer.from('"token_usage_record"');
const B_TURN = Buffer.from('"turn_context"');
const B_SET = Buffer.from('"thread_settings_applied"');
const B_INTER = Buffer.from('"inter_agent_communication');

export class ArchiveUnavailableError extends Error {
  constructor() { super("No zstd decoder is available."); this.name = "ArchiveUnavailableError"; }
}

export async function codexFiles(roots, cutoff) {
  const selected = new Map();
  const seenRoots = new Set();
  const unreadable = [];
  let rootFailed = false;
  const skip = (path, root) => { if (root) rootFailed = true; else unreadable.push(path); };
  for (const root of roots) {
    let actual;
    try { actual = realpathSync(root); }
    catch (error) { if (error.code !== "ENOENT") rootFailed = true; continue; }
    if (seenRoots.has(actual)) continue;
    seenRoots.add(actual);
    function visit(directory, archived, rootFlag) {
      let entries;
      try { entries = readdirSync(directory, { withFileTypes: true }); }
      catch (error) { if (error.code !== "ENOENT") skip(directory, rootFlag); return; }
      for (let i = 0; i < entries.length; i++) {
        const entry = entries[i];
        const path = join(directory, entry.name);
        if (entry.isDirectory()) { visit(path, archived, false); continue; }
        if (!entry.isFile() || !/^rollout-.+\.jsonl(?:\.zst)?$/.test(entry.name)) continue;
        const compressed = path.endsWith(".zst");
        const logicalPath = compressed ? path.slice(0, -4) : path;
        let metadata;
        try { metadata = statSync(path); }
        catch (error) { if (error.code !== "ENOENT") skip(logicalPath, false); continue; }
        const key = `${actual}\0${basename(logicalPath)}`;
        const priority = Number(!archived) * 2 + Number(!compressed);
        const previous = selected.get(key);
        if (!previous || priority > previous.priority) {
          selected.set(key, { path, logicalPath, compressed, dev: metadata.dev, ino: metadata.ino,
            size: metadata.size, mtimeMs: metadata.mtimeMs, priority });
        }
      }
    }
    visit(join(actual, "sessions"), false, true);
    visit(join(actual, "archived_sessions"), true, true);
  }
  const files = [];
  let older = false;
  for (const entry of selected.values()) {
    if (entry.mtimeMs < cutoff) older = true;
    else {
      const { priority, ...file } = entry;
      files.push(file);
    }
  }
  files.sort((a, b) => b.mtimeMs - a.mtimeMs || a.path.localeCompare(b.path));
  return { files, unreadable, rootFailed, older };
}

export class ZstdFrames {
  #skip = 0;
  #want = 4;
  #bytes = [];
  #step = "magic";
  #checksum = false;
  #frames = 0;
  #invalid = false;

  update(chunk) {
    let index = 0;
    while (index < chunk.length && !this.#invalid) {
      if (this.#skip) {
        const skipped = Math.min(this.#skip, chunk.length - index);
        this.#skip -= skipped;
        index += skipped;
        continue;
      }
      const taken = Math.min(this.#want - this.#bytes.length, chunk.length - index);
      for (let i = 0; i < taken; i++) this.#bytes.push(chunk[index + i]);
      index += taken;
      if (this.#bytes.length === this.#want) {
        const header = Buffer.from(this.#bytes);
        this.#bytes = [];
        this.#header(header);
      }
    }
  }

  get complete() {
    return !this.#invalid && this.#frames > 0 && this.#step === "magic" && !this.#skip && !this.#bytes.length;
  }

  #header(header) {
    if (this.#step === "magic") {
      const magic = header.readUInt32LE(0);
      if (magic === 0xFD2FB528) { this.#step = "descriptor"; this.#want = 1; }
      else if ((magic & 0xFFFFFFF0) >>> 0 === 0x184D2A50) { this.#step = "skippable"; this.#want = 4; }
      else this.#invalid = true;
    } else if (this.#step === "skippable") {
      this.#skip = header.readUInt32LE(0);
      this.#step = "magic"; this.#want = 4;
    } else if (this.#step === "descriptor") {
      const descriptor = header[0];
      const single = (descriptor >> 5) & 1;
      if (descriptor & 0b1000) { this.#invalid = true; return; }
      this.#checksum = Boolean(descriptor & 0b100);
      this.#skip = (single ? 0 : 1) + [0, 1, 2, 4][descriptor & 3] + [single, 2, 4, 8][descriptor >> 6];
      this.#step = "block"; this.#want = 3;
    } else {
      const block = header[0] | (header[1] << 8) | (header[2] << 16);
      const type = (block >> 1) & 3;
      if (type === 3) { this.#invalid = true; return; }
      this.#skip = type === 1 ? 1 : block >>> 3;
      if (block & 1) {
        if (this.#checksum) this.#skip += 4;
        this.#frames++;
        this.#step = "magic"; this.#want = 4;
      }
    }
  }
}

export function codexLineFilter(state) {
  return slice => {
    if (!Number.isFinite(state.firstAt) || !state.carry.threadId || !state.carry.leadingClosed) return true;
    return slice.indexOf(B_TOK_CNT) >= 0
      || slice.indexOf(B_TOK_REC) >= 0
      || slice.indexOf(B_TURN) >= 0
      || slice.indexOf(B_SET) >= 0
      || slice.indexOf(B_INTER) >= 0;
  };
}

export function codexTokenCountFilter() {
  return slice => slice.indexOf(B_TOK_CNT) >= 0;
}

async function openCodexInput(file, runtime, start, highWaterMark) {
  let source;
  let input;
  let child;
  let childResult;
  let frames;
  if (file.compressed && typeof zlib.createZstdDecompress !== "function") {
    const executable = await externalZstd(runtime.env?.PATH);
    if (!executable) throw new ArchiveUnavailableError();
    const env = Object.fromEntries(Object.entries(runtime.env || {}).filter(([, value]) => typeof value === "string"));
    child = spawn(executable, ["-dc", "--", file.path], { env, stdio: ["ignore", "pipe", "ignore"] });
    childResult = new Promise(resolveResult => {
      child.once("error", error => resolveResult({ error }));
      child.once("close", (code, signal) => resolveResult({ code, signal }));
    });
    input = child.stdout;
  } else {
    source = createReadStream(file.path, { start: file.compressed ? 0 : start, highWaterMark });
    input = file.compressed ? source.pipe(zlib.createZstdDecompress()) : source;
    if (input !== source) {
      frames = new ZstdFrames();
      source.on("data", chunk => frames.update(chunk));
      source.on("error", error => input.destroy(error));
    }
  }
  return { source, input, child, childResult, frames };
}

async function closeCodexInput({ source, input, child, childResult }) {
  input.destroy();
  source?.destroy();
  if (child) {
    if (child.exitCode === null && child.signalCode === null) child.kill("SIGKILL");
    await childResult;
  }
}

export async function* codexLines(file, runtime, onChunk = () => {}, start = 0) {
  const handle = await openCodexInput(file, runtime, start, READ_CHUNK);
  try {
    yield* jsonLines(handle.input, start, file.compressed ? start : 0, onChunk);
    if (handle.childResult) {
      const result = await handle.childResult;
      if (result.error || result.code !== 0) throw new Error("Could not decompress the Codex archive.");
    }
    if (handle.frames && !handle.frames.complete) throw new Error("The Codex archive is truncated.");
  } finally {
    await closeCodexInput(handle);
  }
}

export async function forEachCodexLine(file, runtime, { start = 0, onChunk = () => {}, shouldParse = null, onLine, onSkipped = null }) {
  const handle = await openCodexInput(file, runtime, start, READ_CHUNK);
  try {
    await forEachJsonLine(handle.input, { start, skip: file.compressed ? start : 0, onChunk, shouldParse, onLine, onSkipped });
    if (handle.childResult) {
      const result = await handle.childResult;
      if (result.error || result.code !== 0) throw new Error("Could not decompress the Codex archive.");
    }
    if (handle.frames && !handle.frames.complete) throw new Error("The Codex archive is truncated.");
  } finally {
    await closeCodexInput(handle);
  }
}

export async function readCodexFirstLine(file, runtime, onChunk = () => {}) {
  const handle = await openCodexInput(file, runtime, 0, 16384);
  try {
    for await (const { line } of jsonLines(handle.input, 0, 0, onChunk)) {
      return line;
    }
    return null;
  } finally {
    await closeCodexInput(handle);
  }
}

async function externalZstd(path) {
  if (typeof path !== "string") return null;
  for (const directory of path.split(delimiter)) {
    const candidate = resolve(directory, "zstd");
    try {
      if (!(await stat(candidate)).isFile()) continue;
      await access(candidate, constants.X_OK);
      return candidate;
    } catch {}
  }
  return null;
}
