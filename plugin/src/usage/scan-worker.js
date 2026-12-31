import { closeSync, openSync, readSync } from "node:fs";
import { availableParallelism } from "node:os";
import { Worker, isMainThread, parentPort, workerData } from "node:worker_threads";
import { adapterFor } from "./adapters.js";
import { ArchiveUnavailableError, codexLineFilter, forEachCodexLine } from "./codex-files.js";
import { consumeCodexLine, finishCodexRead } from "./codex-scanner.js";
import { codexRolloutLimits } from "./codex-limits.js";
import { priceContribution } from "./pricing.js";
import { checksumming } from "./read-checksum.js";

const SYNC_CHUNK = 2 << 20;

function noteFirstRecord(state, line) {
  if (Number.isFinite(state.firstAt)) return;
  const raw = typeof line?.timestamp === "string" ? line.timestamp : typeof line?.created_at === "string" ? line.created_at : null;
  if (raw !== null) {
    const timestamp = Date.parse(raw);
    if (Number.isFinite(timestamp)) state.firstAt = timestamp;
    return;
  }
  const numeric = typeof line?.createdAt === "number" ? line.createdAt : typeof line?.time === "number" ? line.time : null;
  if (Number.isFinite(numeric) && numeric > 0 && numeric <= 8.64e15) state.firstAt = numeric;
}

function collisionFields({ estimatedCostUSD, unpricedTokens, ...record }) {
  return JSON.stringify(record);
}

function preferredClaude(a, b) {
  return Number(!a.sidechain) - Number(!b.sidechain)
    || a.tokens.total - b.tokens.total
    || collisionFields(a).localeCompare(collisionFields(b));
}

function forEachPlainFileLineSync(path, state, buffer, shouldParse, onLine, onSkipped) {
  const fd = openSync(path, "r");
  try {
    const onChunk = checksumming(state);
    let position = state.offset;
    let offset = state.offset;
    let carry = null;
    while (true) {
      const read = readSync(fd, buffer, 0, buffer.length, position);
      if (read <= 0) break;
      position += read;
      const chunk = carry !== null ? Buffer.concat([carry, buffer.subarray(0, read)]) : buffer.subarray(0, read);
      let from = 0;
      let newline;
      while ((newline = chunk.indexOf(10, from)) >= 0) {
        const slice = chunk.subarray(from, newline);
        offset += slice.length + 1;
        if (shouldParse !== null && !shouldParse(slice)) {
          if (onSkipped !== null) onSkipped(offset);
        } else {
          let line = null;
          try { line = JSON.parse(slice.toString("utf8")); } catch {}
          if (onLine(line, offset) === false) return;
        }
        from = newline + 1;
      }
      onChunk(chunk.subarray(0, from));
      carry = from < chunk.length ? Buffer.from(chunk.subarray(from)) : null;
    }
  } finally {
    closeSync(fd);
  }
}

async function scanSingleTask(task, cutoff, runtime, agyDirsByAccount, readBuffer) {
  const { index, file, state } = task;
  const adapter = adapterFor(file.program);
  if (!adapter) {
    state.finished = true;
    state.unreadable = false;
    return { index, state, contributions: [] };
  }

  if (adapter.kind === "codex") {
    const carry = state.carry;
    const account = state.account;
    const initialState = structuredClone(state);
    if (carry.inheritance === "fork" && !carry.inheritedEnded) {
      return { index, needsParent: true };
    }
    const contributions = [];
    const seenKeys = new Set();
    let abortedForParent = false;
    const collect = items => {
      for (let i = 0; i < items.length; i++) {
        const contribution = items[i];
        const priced = priceContribution(account === undefined ? contribution
          : { ...contribution, account, key: JSON.stringify([account, contribution.key]) });
        if (seenKeys.has(priced.key)) continue;
        seenKeys.add(priced.key);
        contributions.push(priced);
      }
    };
    const handleCodexLine = (line, offset) => {
      if (abortedForParent) return false;
      state.offset = offset;
      noteFirstRecord(state, line);
      const reading = codexRolloutLimits(line);
      if (reading && (!carry.latestLimits || reading.observedAt >= carry.latestLimits.observedAt)) carry.latestLimits = reading;
      collect(consumeCodexLine(carry, line, state.offset, cutoff, null));
      if (carry.inheritance === "fork" && !carry.inheritedEnded) {
        abortedForParent = true;
        return false;
      }
      return true;
    };
    try {
      if (!state.finished) {
        if (file.compressed) {
          await forEachCodexLine(file, runtime, {
            start: state.offset,
            shouldParse: codexLineFilter(state),
            onSkipped: offset => { state.offset = offset; },
            onLine: (line, offset) => { handleCodexLine(line, offset); },
          });
        } else {
          forEachPlainFileLineSync(
            file.path,
            state,
            readBuffer,
            codexLineFilter(state),
            handleCodexLine,
            offset => { state.offset = offset; },
          );
        }
      }
      if (abortedForParent) {
        return { index, state: initialState, needsParent: true };
      }
      collect(finishCodexRead(carry, Date.now(), null));
      state.finished = true;
      state.skipped = false;
      state.unreadable = false;
    } catch (error) {
      state.skipped = error instanceof ArchiveUnavailableError;
      state.unreadable = !state.skipped;
    }
    return { index, state, contributions };
  }

  const scanContext = {
    agyDirectoriesFor: account => agyDirsByAccount.get(account ?? "default") || null,
  };

  if (adapter.dedupMode === "claude") {
    const byKey = new Map();
    const order = [];
    try {
      if (!state.finished) {
        forEachPlainFileLineSync(
          file.path,
          state,
          readBuffer,
          adapter.lineFilter(state),
          (line, offset) => {
            state.offset = offset;
            noteFirstRecord(state, line);
            const contribution = adapter.consumeLine(state, line, file, cutoff, scanContext);
            if (!contribution) return;
            const candidate = priceContribution(contribution);
            const existing = byKey.get(candidate.key);
            if (existing === undefined) {
              byKey.set(candidate.key, candidate);
              order.push(candidate.key);
            } else if (existing.group === candidate.group && existing.sidechain === candidate.sidechain) {
              if (preferredClaude(candidate, existing) >= 0) byKey.set(candidate.key, candidate);
            } else {
              order.push(candidate);
            }
          },
          offset => { state.offset = offset; },
        );
      }
      state.finished = true;
      state.unreadable = false;
    } catch {
      state.unreadable = true;
    }
    const contributions = [];
    for (let i = 0; i < order.length; i++) {
      const item = order[i];
      if (typeof item === "string") contributions.push(byKey.get(item));
      else contributions.push(item);
    }
    return { index, state, contributions };
  }

  const seenKeys = new Set();
  const contributions = [];
  try {
    if (!state.finished) {
      const onLine = (line, offset) => {
        state.offset = offset;
        noteFirstRecord(state, line);
        const contribution = adapter.consumeLine(state, line, file, cutoff, scanContext);
        if (!contribution) return;
        if (seenKeys.has(contribution.key)) return;
        seenKeys.add(contribution.key);
        contributions.push(priceContribution(contribution));
      };
      const onSkipped = offset => { state.offset = offset; };
      if (file.compressed) {
        await forEachCodexLine(file, runtime, {
          start: state.offset,
          shouldParse: adapter.lineFilter(state),
          onSkipped,
          onLine,
        });
      } else {
        forEachPlainFileLineSync(
          file.path,
          state,
          readBuffer,
          adapter.lineFilter(state),
          onLine,
          onSkipped,
        );
      }
    }
    state.finished = true;
    state.unreadable = false;
    if (file.compressed) state.skipped = false;
  } catch (error) {
    if (file.compressed) {
      state.skipped = error instanceof ArchiveUnavailableError;
      state.unreadable = !state.skipped;
    } else {
      state.unreadable = true;
    }
  }
  return { index, state, contributions };
}

if (!isMainThread && parentPort) {
  const { cutoff, runtime, agyDirectories } = workerData;
  const agyDirsByAccount = new Map(agyDirectories.map(([k, entries]) => [k, new Map(entries)]));
  const readBuffer = Buffer.allocUnsafe(SYNC_CHUNK);
  parentPort.on("message", async message => {
    if (message.type === "done") {
      parentPort.close();
      return;
    }
    try {
      const result = await scanSingleTask(message.task, cutoff, runtime, agyDirsByAccount, readBuffer);
      parentPort.postMessage({ type: "result", result });
    } catch (error) {
      parentPort.postMessage({ type: "error", index: message.task.index, message: error?.message || "scan failed" });
    }
  });
}

export async function scanFilesInPool(tasks, { cutoff, runtime, agyDirectories, onProgress = () => {}, onOrderedResult = null }) {
  const workerCount = Math.min(Math.max(2, availableParallelism()), 12, tasks.length);
  const agyEntries = [...agyDirectories.entries()].map(([k, map]) => [k, [...map.entries()]]);
  const results = Array.from({ length: tasks.length });
  let cursor = 0;
  let completed = 0;
  let nextOrdered = 0;
  const workers = [];
  const workerUrl = new URL(import.meta.url);

  try {
    await new Promise((resolve, reject) => {
      let failed = false;
      const fail = error => {
        if (failed) return;
        failed = true;
        reject(error);
      };
      const assign = worker => {
        if (failed) return;
        if (cursor >= tasks.length) {
          worker.postMessage({ type: "done" });
          return;
        }
        const taskIndex = cursor++;
        worker.postMessage({ type: "task", task: tasks[taskIndex] });
      };
      for (let i = 0; i < workerCount; i++) {
        const worker = new Worker(workerUrl, {
          workerData: { cutoff, runtime, agyDirectories: agyEntries },
        });
        workers.push(worker);
        worker.on("message", message => {
          if (failed) return;
          if (message.type === "error") {
            fail(new Error(message.message));
            return;
          }
          results[message.result.index] = message.result;
          completed++;
          onProgress();
          if (onOrderedResult !== null) {
            try {
              while (nextOrdered < tasks.length && results[nextOrdered] !== undefined) {
                const item = results[nextOrdered];
                results[nextOrdered] = null;
                nextOrdered++;
                onOrderedResult(item);
              }
            } catch (error) {
              fail(error);
              return;
            }
          }
          if (completed === tasks.length) {
            for (const w of workers) { try { w.postMessage({ type: "done" }); } catch {} }
            resolve();
          } else {
            assign(worker);
          }
        });
        worker.on("error", fail);
        worker.on("exit", code => {
          if (!failed && completed < tasks.length && code !== 0) {
            fail(new Error(`scan worker exited with code ${code}`));
          }
        });
        assign(worker);
      }
    });
  } finally {
    await Promise.all(workers.map(worker => worker.terminate().catch(() => {})));
  }
  return results;
}
