import { parseArgs } from "node:util";
import { lstatSync, mkdirSync, readdirSync, realpathSync, rmSync, statSync } from "node:fs";
import { join, sep } from "node:path";
import { setPriority } from "node:os";
import { readUsageRuntime } from "./runtime-record.js";
import { cacheDirectory, readJSON, writeJSON, releaseWorker, activeLock, activeLimitsLock, recordFailure, clearFailures, RETENTION } from "./cache.js";
import { claudeFiles, claudeContribution, claudeLineFilter, forEachTranscriptEntry } from "./claude-scanner.js";
import { loadCheckpointMeta, loadCheckpointLog, loadSelectiveCheckpointLog, hydrateBucketsFromSnapshot, truncateCheckpointLog, startLog, openLog, saveCheckpoint, matchFiles, fileStatesEqual, removeAbandonedTemporaries } from "./checkpoint.js";
import { changeBucket } from "./buckets.js";
import { priceContribution, pricingVersion } from "./pricing.js";
import { codexFiles, codexLineFilter, codexTokenCountFilter, forEachCodexLine, readCodexFirstLine, ArchiveUnavailableError } from "./codex-files.js";
import { createCodexState, consumeCodexLine, finishCodexRead, codexTotalSignature } from "./codex-scanner.js";
import { codexRolloutLimits } from "./codex-limits.js";
import { agyFiles, agyDirectories, agyLineFilter, consumeAgyLine } from "./agy-scanner.js";
import { programAccounts, readAccountFiles } from "./accounts.js";
import { homeCandidates } from "./account-suggestions.js";
import { ACCOUNT_PROGRAMS } from "./programs.js";
import { scanFilesInPool } from "./scan-worker.js";
import { bucketDirectories, directoryRepositories } from "./repositories.js";
import {
  buildLimitsSnapshot,
  codexFallbackFromFileStates,
  normalizeLimits,
  overlayUsageLimits,
  readLimitsPrefs,
  readRuntimeDirectories,
  writeCodexFallback,
  writeLimitsSnapshotFiles,
} from "./limits-snapshot.js";

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const POOL_BYTE_THRESHOLD = 2 * 1024 * 1024;
const POOL_FILE_THRESHOLD = 4;
const SELECTIVE_LOG_MIN_BYTES = 512 * 1024;
const SELECTIVE_MAX_FILES = 16;
const SELECTIVE_MAX_CONTRIBS = 64;

class LockLostError extends Error {}
class CacheWriteError extends Error {}

const cacheWrite = write => {
  try { return write(); } catch (error) { throw new CacheWriteError("Could not write the usage cache.", { cause: error }); }
};

function noteFirstRecord(state, line) {
  if (Number.isFinite(state.firstAt)) return;
  const raw = typeof line?.timestamp === "string" ? line.timestamp : typeof line?.created_at === "string" ? line.created_at : null;
  if (!raw) return;
  const timestamp = Date.parse(raw);
  if (Number.isFinite(timestamp)) state.firstAt = timestamp;
}

const runFailure = error => error instanceof LockLostError || error instanceof CacheWriteError;

function lastWritten(directory) {
  try { return statSync(join(directory, "buckets.json")).mtimeMs; }
  catch (error) { if (error.code !== "ENOENT") throw error; }
  let newest = lstatSync(directory).mtimeMs;
  for (const name of readdirSync(directory)) newest = Math.max(newest, lstatSync(join(directory, name)).mtimeMs);
  return newest;
}

function collisionFields({ estimatedCostUSD, unpricedTokens, ...record }) {
  return JSON.stringify(record);
}

function preferredClaude(a, b) {
  return Number(!a.sidechain) - Number(!b.sidechain)
    || a.tokens.total - b.tokens.total
    || collisionFields(a).localeCompare(collisionFields(b));
}

export async function runUsageWorker() {
  const { values } = parseArgs({
    options: {
      config: { type: "string" },
      accounts: { type: "string" },
      "lock-token": { type: "string" },
      "claude-limits": { type: "boolean", default: false },
      "no-codex-limits": { type: "boolean", default: false },
      "no-agy-limits": { type: "boolean", default: false },
    },
  });
  try { setPriority(10); } catch {}
  const runtime = readUsageRuntime(values.config);
  if (!runtime) return;
  const directory = cacheDirectory(runtime);
  const lockPath = join(directory, "worker.lock");
  let lock;
  for (let i = 0; i < 500; i++) {
    lock = readJSON(lockPath);
    if (lock?.token !== values["lock-token"]) return;
    if (lock.pid === process.pid) break;
    await sleep(2);
  }
  if (lock?.pid !== process.pid) return;
  const heartbeat = () => {
    if (readJSON(lockPath)?.token !== lock.token) throw new LockLostError("worker lock lost");
    lock.heartbeat = Date.now();
    cacheWrite(() => writeJSON(lockPath, lock));
  };
  try {
    const now = Date.now();
    const cutoff = now - RETENTION;
    for (const entry of readdirSync(join(runtime.stateDir, "usage"), { withFileTypes: true })) {
      const sibling = join(runtime.stateDir, "usage", entry.name);
      if (sibling === directory || !entry.isDirectory()) continue;
      try { if (lastWritten(sibling) < cutoff && !activeLock(sibling)) rmSync(sibling, { recursive: true, force: true }); }
      catch {}
    }
    mkdirSync(directory, { recursive: true, mode: 0o700 });
    cacheWrite(() => removeAbandonedTemporaries(directory));
    const previousSnapshot = readJSON(join(directory, "buckets.json"));
    const maintainHeartbeat = () => { if (Date.now() - lock.heartbeat >= 1000) heartbeat(); };
    const meta = loadCheckpointMeta(directory, previousSnapshot);
    const accountDir = values.accounts ?? values.config;
    const accountFiles = readAccountFiles(accountDir, ACCOUNT_PROGRAMS);
    const accountsByProgram = Object.fromEntries(
      ACCOUNT_PROGRAMS.map(program => [program, programAccounts(runtime, accountFiles[program], program)]),
    );
    const accounts = accountsByProgram.claude.filter(account => account.state === "ok");
    const counted = new Set(accounts.map(account => account.id));
    const codexAccounts = accountsByProgram.codex.filter(account => account.state === "ok");
    const codexCounted = new Set(codexAccounts.map(account => account.id));
    const addedCodexAccounts = codexAccounts.filter(account => !account.isDefault);
    const agyAccounts = accountsByProgram.agy.filter(account => account.state === "ok");
    const agyCounted = new Set(agyAccounts.map(account => account.id));
    const claudeCandidates = homeCandidates(runtime);
    const codexCandidates = homeCandidates(runtime, "codex");
    const agyCandidates = homeCandidates(runtime, "agy");

    const leaving = record => record.program === "claude" ? !counted.has(record.account)
      : record.program === "codex" ? (record.account !== undefined && !codexCounted.has(record.account))
      : record.program === "agy" && record.account !== undefined && !agyCounted.has(record.account);

    const claudeReason = "Could not read the Claude Code Transcripts.";
    const codexReason = "Could not read the Codex Transcripts.";
    const agyReason = "Could not read the Antigravity Transcripts.";
    const sourceSpecs = [
      ...accounts.map(({ id, roots: accountRoots }) => ({ source: `claude:${id}`, program: "claude", account: id,
        list: () => claudeFiles(accountRoots, cutoff), reason: claudeReason })),
      ...codexAccounts.map(({ id, isDefault, roots: accountRoots }) => ({ source: `codex:${id}`, program: "codex",
        account: isDefault ? undefined : id, list: () => codexFiles(accountRoots, cutoff), reason: codexReason })),
      ...agyAccounts.map(({ id, isDefault, roots: accountRoots }) => ({ source: `agy:${id}`, program: "agy",
        account: isDefault ? undefined : id, list: () => agyFiles(accountRoots, cutoff), reason: agyReason })),
    ];
    const listings = await Promise.all(sourceSpecs.map(async spec => {
      try { return await spec.list(); } catch { return { files: [], unreadable: [], rootFailed: true, older: false }; }
    }));

    const errors = {};
    const found = [];
    const listed = new Set();
    const unlistedPaths = [];
    const failedSources = new Set();
    let olderTranscripts = false;
    for (let i = 0; i < sourceSpecs.length; i++) {
      const { source, program, account, reason } = sourceSpecs[i];
      const listing = listings[i];
      olderTranscripts ||= listing.older;
      for (const file of listing.files) {
        if (account && listed.has(file.path)) continue;
        listed.add(file.path);
        found.push({ ...file, program, ...(account ? { account } : {}) });
      }
      for (const path of listing.unreadable) if (!unlistedPaths.includes(path)) unlistedPaths.push(path);
      if (listing.rootFailed) { failedSources.add(source); errors[source] = reason; }
    }
    if (accounts.every(({ id }) => failedSources.has(`claude:${id}`))) errors.claude = claudeReason;
    if (codexAccounts.every(({ id }) => failedSources.has(`codex:${id}`))) errors.codex = codexReason;
    if (agyAccounts.every(({ id }) => failedSources.has(`agy:${id}`))) errors.agy = agyReason;
    const unlisted = (path, state) => failedSources.has(`${state.program}:${state.account ?? "default"}`)
      || unlistedPaths.some(item => path === item || path.startsWith(item + sep));

    const previousFilesAll = meta?.files || {};
    let hasLeavingFiles = false;
    const previousFiles = {};
    for (const [path, state] of Object.entries(previousFilesAll)) {
      if (leaving(state)) hasLeavingFiles = true;
      else previousFiles[path] = state;
    }
    const previousCountedLeft = (Array.isArray(previousSnapshot?.countedAccounts) && previousSnapshot.countedAccounts.some(id => !counted.has(id)))
      || (Array.isArray(previousSnapshot?.countedCodexAccounts) && previousSnapshot.countedCodexAccounts.some(id => !codexCounted.has(id)))
      || (Array.isArray(previousSnapshot?.countedAgyAccounts) && previousSnapshot.countedAgyAccounts.some(id => !agyCounted.has(id)));

    const files = found.filter(file => {
      const state = previousFiles[file.path];
      return state === undefined || state.account === file.account || !unlisted(file.path, state);
    });
    files.sort((a, b) => b.mtimeMs - a.mtimeMs || a.path.localeCompare(b.path));
    const match = matchFiles(files, previousFiles, now, unlisted);
    const needsRebuild = !meta || match.rebuild || previousSnapshot?.limitsVersion !== 1;
    const unfinishedFiles = [];
    let unfinishedBytes = 0;
    for (let i = 0; i < files.length; i++) {
      const file = files[i];
      const logicalPath = file.logicalPath || file.path;
      const state = match.states[logicalPath];
      if (!state || !state.finished || state.carry.pending?.length) {
        unfinishedFiles.push(file);
        unfinishedBytes += Math.max(0, file.size - (file.compressed ? 0 : (state?.offset || 0)));
      }
    }
    const hasUnfinishedFiles = unfinishedFiles.length > 0;
    const needsBreakdownsMigration = previousSnapshot?.breakdownsVersion !== 1;
    const hasExpiredLogs = meta?.earliestLogAt === undefined
      || (meta.earliestLogAt !== null && meta.earliestLogAt < cutoff);
    const canAvoidFullLog = !needsRebuild && !hasLeavingFiles && !previousCountedLeft
      && !needsBreakdownsMigration && !hasExpiredLogs && !previousSnapshot?.rebuilding
      && Array.isArray(previousSnapshot?.buckets);

    const updateCodexFallback = fileStates => {
      const codexFallback = codexFallbackFromFileStates(fileStates, addedCodexAccounts);
      writeCodexFallback(directory, codexFallback);
      const rawLimits = readJSON(join(directory, "limits.json"));
      const normalizedLimits = normalizeLimits(rawLimits || {}, accountsByProgram);
      if (rawLimits && !activeLimitsLock(directory)) {
        const claudeChanged = Object.keys(rawLimits.claude || {}).length !== Object.keys(normalizedLimits.claude || {}).length;
        const codexChanged = Object.keys(rawLimits.codexAccounts || {}).length !== Object.keys(normalizedLimits.codexAccounts || {}).length;
        if (claudeChanged || codexChanged) {
          cacheWrite(() => writeJSON(join(directory, "limits.json"), normalizedLimits));
        }
      }
      if (!activeLimitsLock(directory)) {
        const snapshot = buildLimitsSnapshot({
          limits: normalizedLimits,
          accountsByProgram,
          codexFallback,
          prefs: readLimitsPrefs(directory),
          now: Date.now(),
          refreshingProviders: [],
          limitsRefreshing: false,
        });
        writeLimitsSnapshotFiles({
          directory,
          runtimeDirectories: readRuntimeDirectories(directory),
          snapshot,
        });
      }
      return codexFallback;
    };

    const agyDirectoriesByAccount = new Map();
    const agyDirectoriesFor = accountId => {
      const key = accountId ?? "default";
      if (!agyDirectoriesByAccount.has(key)) {
        const entry = agyAccounts.find(({ id }) => id === key);
        agyDirectoriesByAccount.set(key, entry ? agyDirectories(entry.roots, runtime.env) : new Map());
      }
      return agyDirectoriesByAccount.get(key);
    };

    const agyWorktrees = agyAccounts.flatMap(({ id, roots }) => roots.flatMap(root => {
      let real = root;
      try { real = realpathSync.native(root); } catch {}
      return [...new Set([root, real])].map(base => ({ id, prefix: join(base, "worktrees") + sep }));
    }));
    const agyWorkspaceOf = path => {
      const owner = agyWorktrees.find(({ prefix }) => path.startsWith(prefix));
      if (!owner) return null;
      const conversation = path.slice(owner.prefix.length).split(sep)[0].toLowerCase();
      return conversation ? agyDirectoriesFor(owner.id).get(conversation) ?? null : null;
    };
    const repositoriesOf = bucketList => {
      try {
        return directoryRepositories(bucketDirectories(bucketList), {
          previous: previousSnapshot?.repositories, home: runtime.env.HOME, workspaceOf: agyWorkspaceOf,
        });
      } catch { return previousSnapshot?.repositories; }
    };

    const buildProgress = (complete, final, bucketList, fileStates, isRebuilding = needsRebuild, codexFallback = null) => {
      const latestLimits = readJSON(join(directory, "limits.json")) || {};
      const fallback = codexFallback ?? codexFallbackFromFileStates(fileStates, addedCodexAccounts);
      const overlay = overlayUsageLimits(previousSnapshot, latestLimits, fallback, accountsByProgram);
      const scan = final ? { complete, coveredThrough: new Date(now).toISOString(), generatedAt: new Date().toISOString(),
        countedAccounts: [...counted], countedCodexAccounts: [...codexCounted], countedAgyAccounts: [...agyCounted] }
        : { complete: !isRebuilding && previousSnapshot?.complete === true, coveredThrough: previousSnapshot?.coveredThrough ?? null,
          generatedAt: previousSnapshot?.generatedAt ?? new Date().toISOString(), countedAccounts: previousSnapshot?.countedAccounts,
          countedCodexAccounts: previousSnapshot?.countedCodexAccounts, countedAgyAccounts: previousSnapshot?.countedAgyAccounts };
      return {
        ...scan, pricingVersion, breakdownsVersion: 1, buckets: bucketList,
        repositories: final ? repositoriesOf(bucketList) : previousSnapshot?.repositories,
        errors, claudeCandidates, codexCandidates, agyCandidates,
        limitsVersion: 1, usageLimits: overlay.usageLimits,
        nextLimitsAt: overlay.nextLimitsAt, nextClaudeLimitsAt: overlay.nextClaudeLimitsAt,
        nextAgyLimitsAt: overlay.nextAgyLimitsAt,
        skippedArchives: Object.values(fileStates).filter(file => file.skipped).length,
        unreadableFiles: unlistedPaths.length + files.filter(file => fileStates[file.logicalPath || file.path]?.unreadable).length,
        coveredSince: Object.values(fileStates).reduce((earliest, file) => Number.isFinite(file.firstAt) && (earliest === null || file.firstAt < earliest)
          ? file.firstAt : earliest, olderTranscripts ? cutoff : null),
      };
    };

    if (canAvoidFullLog && !hasUnfinishedFiles) {
      cacheWrite(() => truncateCheckpointLog(directory, meta.keyBytes, meta.logSize));
      const fileStates = match.states;
      const codexFallback = updateCodexFallback(fileStates);
      heartbeat();
      const progress = buildProgress(true, true, previousSnapshot.buckets, fileStates, needsRebuild, codexFallback);
      cacheWrite(() => saveCheckpoint(directory, fileStates, null, { ...progress, rebuilding: false }, {
        keyBytes: meta.keyBytes,
        generation: meta.generation,
        reuseFilesHash: fileStatesEqual(previousFilesAll, fileStates) ? meta.filesHash : undefined,
        earliestLogAt: meta.earliestLogAt,
      }));
      clearFailures(directory);
      return;
    }

    if (canAvoidFullLog && hasUnfinishedFiles && meta.keyBytes >= SELECTIVE_LOG_MIN_BYTES
        && unfinishedFiles.length <= SELECTIVE_MAX_FILES && unfinishedBytes < POOL_BYTE_THRESHOLD) {
      const stagedStates = structuredClone(match.states);
      const stagedContributions = [];
      let pendingPrefix = false;
      let canUseSelective = true;
      for (let i = 0; i < unfinishedFiles.length; i++) {
        const file = unfinishedFiles[i];
        const logicalPath = file.logicalPath || file.path;
        const state = stagedStates[logicalPath] ||= { dev: file.dev, ino: file.ino, size: file.size, mtimeMs: file.mtimeMs,
          program: file.program, ...(file.account ? { account: file.account } : {}), compressed: Boolean(file.compressed), offset: 0, finished: false,
          carry: file.program === "codex" ? createCodexState(logicalPath) : {} };
        if (file.program === "codex") {
          const carry = state.carry;
          const account = state.account;
          if (carry.inheritance === "fork" && !carry.inheritedEnded) { canUseSelective = false; break; }
          const pushCodex = items => {
            for (let j = 0; j < items.length; j++) {
              const contribution = items[j];
              stagedContributions.push({ program: "codex", candidate: priceContribution(account === undefined ? contribution
                : { ...contribution, account, key: JSON.stringify([account, contribution.key]) }) });
            }
          };
          try {
            if (!state.finished) {
              await forEachCodexLine(file, runtime, {
                start: state.offset,
                onChunk: maintainHeartbeat,
                shouldParse: codexLineFilter(state),
                onSkipped: offset => { state.offset = offset; },
                onLine: (line, offset) => {
                  state.offset = offset;
                  noteFirstRecord(state, line);
                  const reading = codexRolloutLimits(line);
                  if (reading && (!carry.latestLimits || reading.observedAt >= carry.latestLimits.observedAt)) carry.latestLimits = reading;
                  pushCodex(consumeCodexLine(carry, line, state.offset, cutoff, null));
                  if (carry.inheritance === "fork" && !carry.inheritedEnded) canUseSelective = false;
                },
              });
            }
            if (!canUseSelective) break;
            pushCodex(finishCodexRead(carry, Date.now(), null));
            pendingPrefix ||= carry.pending.length > 0;
            state.finished = true;
            state.skipped = false;
            state.unreadable = false;
          } catch (error) {
            if (runFailure(error)) throw error;
            state.skipped = error instanceof ArchiveUnavailableError;
            state.unreadable = !state.skipped;
          }
        } else if (file.program === "agy") {
          const conversationId = file.conversationId || file.path.split(sep).at(-4)?.toLowerCase() || file.path;
          const directories = agyDirectoriesFor(file.account);
          try {
            if (!state.finished) {
              await forEachTranscriptEntry(file.path, {
                start: state.offset,
                onChunk: maintainHeartbeat,
                shouldParse: agyLineFilter(state),
                onSkipped: offset => { state.offset = offset; },
                onLine: (line, offset) => {
                  state.offset = offset;
                  noteFirstRecord(state, line);
                  const contribution = consumeAgyLine(state.carry, line, conversationId, file.account, cutoff, directories);
                  if (contribution) stagedContributions.push({ program: "agy", candidate: priceContribution(contribution) });
                },
              });
            }
            state.finished = true;
            state.unreadable = false;
          } catch (error) {
            if (runFailure(error)) throw error;
            state.unreadable = true;
          }
        } else {
          try {
            if (!state.finished) {
              await forEachTranscriptEntry(file.path, {
                start: state.offset,
                onChunk: maintainHeartbeat,
                shouldParse: claudeLineFilter(state),
                onSkipped: offset => { state.offset = offset; },
                onLine: (line, offset) => {
                  state.offset = offset;
                  noteFirstRecord(state, line);
                  if (typeof line?.cwd === "string") state.carry.directory = line.cwd;
                  const contribution = claudeContribution(line, file.path, file.account, cutoff, state.carry.directory);
                  if (contribution) stagedContributions.push({ program: "claude", candidate: priceContribution(contribution) });
                },
              });
            }
            state.finished = true;
            state.unreadable = false;
          } catch (error) {
            if (runFailure(error)) throw error;
            state.unreadable = true;
          }
        }
        if (stagedContributions.length > SELECTIVE_MAX_CONTRIBS) { canUseSelective = false; break; }
      }
      if (canUseSelective) {
        const targetKeys = [];
        const targetGroups = [];
        for (let i = 0; i < stagedContributions.length; i++) {
          const { program, candidate } = stagedContributions[i];
          targetKeys.push(candidate.key);
          if (program === "claude") targetGroups.push(candidate.group);
        }
        const selective = stagedContributions.length === 0
          ? { keys: new Map(), groups: new Map(), buckets: hydrateBucketsFromSnapshot(previousSnapshot), generation: meta.generation, earliestLogAt: meta.earliestLogAt }
          : loadSelectiveCheckpointLog(directory, meta, previousSnapshot, targetKeys, targetGroups, maintainHeartbeat);
        if (selective !== null) {
          if (stagedContributions.length === 0) cacheWrite(() => truncateCheckpointLog(directory, meta.keyBytes, meta.logSize));
          const log = stagedContributions.length > 0 ? cacheWrite(() => openLog(directory, meta.generation)) : null;
          let earliestLogAt = selective.earliestLogAt;
          const appendKey = record => {
            if (Number.isFinite(record.timestamp) && (earliestLogAt === null || record.timestamp < earliestLogAt)) earliestLogAt = record.timestamp;
            cacheWrite(() => log.append(record));
          };
          const { keys, groups, buckets } = selective;
          for (let i = 0; i < stagedContributions.length; i++) {
            const { program, candidate } = stagedContributions[i];
            if (program === "claude") {
              let peers = groups.get(candidate.group);
              if (peers === undefined && !keys.has(candidate.key)) {
                const set = new Set();
                set.add(candidate.key);
                groups.set(candidate.group, set);
                keys.set(candidate.key, candidate);
                changeBucket(buckets, candidate, 1);
                appendKey(candidate);
                continue;
              }
              if (peers === undefined) { peers = new Set(); groups.set(candidate.group, peers); }
              const existing = keys.get(candidate.key);
              const newAlias = !peers.has(candidate.key);
              peers.add(candidate.key);
              const remember = () => { if (newAlias) appendKey({ alias: { group: candidate.group, key: candidate.key } }); };
              let hasMainSibling = false;
              const collisions = [];
              if (existing) collisions.push(existing);
              for (const peerKey of peers) {
                const rec = keys.get(peerKey);
                if (!rec) continue;
                if (!rec.sidechain) hasMainSibling = true;
                else if (rec !== existing) collisions.push(rec);
              }
              if (candidate.sidechain && hasMainSibling) { remember(); continue; }
              let winner = candidate;
              for (let j = 0; j < collisions.length; j++) if (preferredClaude(collisions[j], winner) >= 0) winner = collisions[j];
              const removed = [];
              for (let j = 0; j < collisions.length; j++) {
                const rec = collisions[j];
                if (rec !== winner && (winner === candidate || !candidate.sidechain) && !removed.includes(rec.key)) removed.push(rec.key);
              }
              for (let j = 0; j < removed.length; j++) {
                const old = keys.get(removed[j]);
                if (old) { changeBucket(buckets, old, -1); keys.delete(removed[j]); }
              }
              if (winner !== candidate) {
                remember();
                if (removed.length) appendKey({ replaces: removed });
                continue;
              }
              keys.set(candidate.key, candidate);
              changeBucket(buckets, candidate, 1);
              appendKey(removed.length ? { ...candidate, replaces: removed } : candidate);
            } else {
              if (keys.has(candidate.key)) continue;
              keys.set(candidate.key, candidate);
              changeBucket(buckets, candidate, 1);
              appendKey(candidate);
            }
          }
          const codexFallback = updateCodexFallback(stagedStates);
          heartbeat();
          const finalProgress = buildProgress(!pendingPrefix, true, [...buckets.values()], stagedStates, needsRebuild, codexFallback);
          cacheWrite(() => saveCheckpoint(directory, stagedStates, log, { ...finalProgress, rebuilding: false }, {
            keyBytes: meta.keyBytes, generation: meta.generation, earliestLogAt,
          }));
          if (log) log.close();
          clearFailures(directory);
          return;
        }
      }
    }

    const previous = needsRebuild ? null : await loadCheckpointLog(directory, meta, previousSnapshot, maintainHeartbeat, now);
    const rebuilding = !previous || match.rebuild || previousSnapshot?.limitsVersion !== 1;
    let left = false;
    if (!rebuilding) {
      for (const [key, record] of previous.keys) {
        if (!leaving(record)) continue;
        changeBucket(previous.buckets, record, -1);
        previous.keys.delete(key);
        left = true;
      }
      for (const group of previous.groups.keys()) if (!counted.has(JSON.parse(group)[0])) previous.groups.delete(group);
    }

    const preserveSnapshot = previousSnapshot !== null && (rebuilding || previousSnapshot.rebuilding);
    const buckets = rebuilding ? new Map() : previous.buckets;
    const keys = rebuilding ? new Map() : previous.keys;
    const groups = rebuilding ? new Map() : previous.groups;
    const newGeneration = rebuilding || previous.prune || left;
    const log = cacheWrite(() => newGeneration ? startLog(directory, keys, groups) : openLog(directory, previous.generation));
    let earliestLogAt = null;
    if (!rebuilding) {
      if (newGeneration) {
        for (const value of keys.values()) {
          if (Number.isFinite(value.timestamp) && (earliestLogAt === null || value.timestamp < earliestLogAt)) earliestLogAt = value.timestamp;
        }
      } else {
        earliestLogAt = previous.earliestLogAt;
      }
    }
    const noteLogTimestamp = timestamp => {
      if (Number.isFinite(timestamp) && (earliestLogAt === null || timestamp < earliestLogAt)) earliestLogAt = timestamp;
    };
    const fileStates = rebuilding ? {} : match.states;
    let lastSnapshot = performance.now();
    const snapshot = (complete, final = false) => {
      heartbeat();
      const progress = buildProgress(complete, final, [...buckets.values()], fileStates, rebuilding);
      const scanComplete = progress.complete;
      cacheWrite(() => saveCheckpoint(directory, fileStates, log, preserveSnapshot && !scanComplete
        ? { ...previousSnapshot, complete: false, rebuilding: true, limitsVersion: 1, claudeCandidates, codexCandidates, agyCandidates,
          usageLimits: progress.usageLimits, nextLimitsAt: progress.nextLimitsAt, nextClaudeLimitsAt: progress.nextClaudeLimitsAt,
          nextAgyLimitsAt: progress.nextAgyLimitsAt }
        : { ...progress, rebuilding: false }, { earliestLogAt }));
      lastSnapshot = performance.now();
    };
    const snapshotDue = () => { if (performance.now() - lastSnapshot >= 1000) snapshot(false); };
    if (newGeneration) snapshot(false);
    const appendKey = record => {
      if (record.timestamp !== undefined) noteLogTimestamp(record.timestamp);
      cacheWrite(() => log.append(record));
    };

    const threads = new Map();
    const parentTotals = new Map();
    const threadKey = (account, id) => JSON.stringify([account ?? "default", id]);
    let threadsIndexed = false;
    let pendingPrefix = false;

    const ensureThreadsIndexed = async () => {
      if (threadsIndexed) return;
      threadsIndexed = true;
      const toRead = [];
      for (let i = 0; i < files.length; i++) {
        const file = files[i];
        if (file.program !== "codex") continue;
        const saved = fileStates[file.logicalPath];
        if (saved?.carry.threadId || saved?.finished) {
          const key = threadKey(file.account, saved.carry.threadId);
          if (saved.carry.threadId && !threads.has(key)) threads.set(key, file);
          continue;
        }
        toRead.push(file);
      }
      if (toRead.length > 0) {
        let idx = 0;
        const conc = Math.min(16, toRead.length);
        const firstLines = Array.from({ length: toRead.length });
        await Promise.all(Array.from({ length: conc }, async () => {
          while (idx < toRead.length) {
            const current = idx++;
            try { firstLines[current] = await readCodexFirstLine(toRead[current], runtime, maintainHeartbeat); }
            catch (error) { if (runFailure(error)) throw error; }
          }
        }));
        for (let i = 0; i < toRead.length; i++) {
          const line = firstLines[i];
          const file = toRead[i];
          if (line?.type === "session_meta" && typeof line.payload?.id === "string") {
            const key = threadKey(file.account, line.payload.id);
            if (!threads.has(key)) threads.set(key, file);
          }
        }
      }
    };

    const totalsForParent = async (account, id) => {
      if (!id) return null;
      await ensureThreadsIndexed();
      const key = threadKey(account, id);
      if (!threads.has(key)) return null;
      if (!parentTotals.has(key)) {
        const totals = [];
        try {
          await forEachCodexLine(threads.get(key), runtime, {
            start: 0,
            onChunk: maintainHeartbeat,
            shouldParse: codexTokenCountFilter(),
            onLine: line => {
              if (line?.type === "event_msg" && line.payload?.type === "token_count" && line.payload.info?.total_token_usage) {
                totals.push(codexTotalSignature(line.payload.info.total_token_usage));
              }
            },
          });
          parentTotals.set(key, totals);
        } catch (error) { if (runFailure(error)) throw error; parentTotals.set(key, null); }
      }
      return parentTotals.get(key);
    };

    const applyClaudeCandidate = candidate => {
      let peers = groups.get(candidate.group);
      if (peers === undefined && !keys.has(candidate.key)) {
        const set = new Set();
        set.add(candidate.key);
        groups.set(candidate.group, set);
        keys.set(candidate.key, candidate);
        changeBucket(buckets, candidate, 1);
        appendKey(candidate);
        return;
      }
      if (peers === undefined) {
        peers = new Set();
        groups.set(candidate.group, peers);
      }
      const existing = keys.get(candidate.key);
      const newAlias = !peers.has(candidate.key);
      peers.add(candidate.key);
      const remember = () => { if (newAlias) appendKey({ alias: { group: candidate.group, key: candidate.key } }); };
      let hasMainSibling = false;
      const collisions = [];
      if (existing) collisions.push(existing);
      for (const peerKey of peers) {
        const rec = keys.get(peerKey);
        if (!rec) continue;
        if (!rec.sidechain) hasMainSibling = true;
        else if (rec !== existing) collisions.push(rec);
      }
      if (candidate.sidechain && hasMainSibling) { remember(); return; }
      let winner = candidate;
      for (let i = 0; i < collisions.length; i++) {
        const rec = collisions[i];
        if (preferredClaude(rec, winner) >= 0) winner = rec;
      }
      const removed = [];
      for (let i = 0; i < collisions.length; i++) {
        const rec = collisions[i];
        if (rec !== winner && (winner === candidate || !candidate.sidechain)) {
          if (!removed.includes(rec.key)) removed.push(rec.key);
        }
      }
      for (let i = 0; i < removed.length; i++) {
        const old = keys.get(removed[i]);
        if (old) { changeBucket(buckets, old, -1); keys.delete(removed[i]); }
      }
      if (winner !== candidate) {
        remember();
        if (removed.length) appendKey({ replaces: removed });
        return;
      }
      keys.set(candidate.key, candidate);
      changeBucket(buckets, candidate, 1);
      appendKey(removed.length ? { ...candidate, replaces: removed } : candidate);
    };

    const scanCodexMainThread = async (file, state) => {
      const carry = state.carry;
      const account = state.account;
      const needsParent = () => carry.inheritance === "fork" && !carry.inheritedEnded;
      let parent = needsParent() ? await totalsForParent(account, carry.parentId) : null;
      const countContributions = contributions => {
        for (let i = 0; i < contributions.length; i++) {
          const contribution = contributions[i];
          const candidate = priceContribution(account === undefined ? contribution
            : { ...contribution, account, key: JSON.stringify([account, contribution.key]) });
          if (keys.has(candidate.key)) continue;
          keys.set(candidate.key, candidate);
          changeBucket(buckets, candidate, 1);
          appendKey(candidate);
        }
      };
      try {
        if (!state.finished) {
          await forEachCodexLine(file, runtime, {
            start: state.offset,
            onChunk: maintainHeartbeat,
            shouldParse: codexLineFilter(state),
            onSkipped: offset => { state.offset = offset; },
            onLine: async (line, offset) => {
              state.offset = offset;
              noteFirstRecord(state, line);
              const reading = codexRolloutLimits(line);
              if (reading && (!carry.latestLimits || reading.observedAt >= carry.latestLimits.observedAt)) carry.latestLimits = reading;
              countContributions(consumeCodexLine(carry, line, state.offset, cutoff, parent));
              snapshotDue();
              if (parent === null && needsParent()) parent = await totalsForParent(account, carry.parentId);
            },
          });
        }
        countContributions(finishCodexRead(carry, Date.now(), parent));
        pendingPrefix ||= carry.pending.length > 0;
        state.finished = true;
        state.skipped = false;
        state.unreadable = false;
      } catch (error) {
        if (runFailure(error)) throw error;
        state.skipped = error instanceof ArchiveUnavailableError;
        state.unreadable = !state.skipped;
      }
      snapshotDue();
    };

    const pendingTasks = [];
    let pendingBytes = 0;
    for (let i = 0; i < files.length; i++) {
      const file = files[i];
      const logicalPath = file.logicalPath || file.path;
      const state = fileStates[logicalPath] ||= { dev: file.dev, ino: file.ino, size: file.size, mtimeMs: file.mtimeMs,
        program: file.program, ...(file.account ? { account: file.account } : {}), compressed: Boolean(file.compressed), offset: 0, finished: false,
        carry: file.program === "codex" ? createCodexState(logicalPath) : {} };
      if (state.finished && !state.carry.pending?.length) continue;
      pendingBytes += Math.max(0, file.size - (file.compressed ? 0 : state.offset));
      pendingTasks.push({ index: pendingTasks.length, file, logicalPath, state });
    }

    if (pendingTasks.length >= POOL_FILE_THRESHOLD && pendingBytes >= POOL_BYTE_THRESHOLD) {
      for (let i = 0; i < pendingTasks.length; i++) {
        if (pendingTasks[i].file.program === "agy") agyDirectoriesFor(pendingTasks[i].file.account);
      }
      const deferredForks = [];
      await scanFilesInPool(
        pendingTasks.map(({ index, file, state }) => ({ index, file, state })),
        {
          cutoff,
          runtime,
          agyDirectories: agyDirectoriesByAccount,
          onProgress: maintainHeartbeat,
          onOrderedResult: result => {
            const task = pendingTasks[result.index];
            if (result.needsParent) {
              deferredForks.push(task);
              return;
            }
            fileStates[task.logicalPath] = result.state;
            if (task.file.program === "codex" && result.state.carry?.threadId) {
              const key = threadKey(task.file.account, result.state.carry.threadId);
              if (!threads.has(key)) threads.set(key, task.file);
            }
            const contributions = result.contributions;
            if (task.file.program === "claude") {
              for (let j = 0; j < contributions.length; j++) applyClaudeCandidate(contributions[j]);
            } else {
              for (let j = 0; j < contributions.length; j++) {
                const candidate = contributions[j];
                if (keys.has(candidate.key)) continue;
                keys.set(candidate.key, candidate);
                changeBucket(buckets, candidate, 1);
                appendKey(candidate);
              }
              if (task.file.program === "codex") pendingPrefix ||= result.state.carry.pending.length > 0;
            }
            snapshotDue();
          },
        },
      );
      for (let i = 0; i < deferredForks.length; i++) {
        await scanCodexMainThread(deferredForks[i].file, deferredForks[i].state);
      }
    } else {
      for (let i = 0; i < pendingTasks.length; i++) {
        const { file, state } = pendingTasks[i];
        if (file.program === "agy") {
          const conversationId = file.conversationId || file.path.split(sep).at(-4)?.toLowerCase() || file.path;
          const directories = agyDirectoriesFor(file.account);
          try {
            if (!state.finished) {
              await forEachTranscriptEntry(file.path, {
                start: state.offset,
                onChunk: maintainHeartbeat,
                shouldParse: agyLineFilter(state),
                onSkipped: offset => { state.offset = offset; },
                onLine: (line, offset) => {
                  snapshotDue();
                  state.offset = offset;
                  noteFirstRecord(state, line);
                  const contribution = consumeAgyLine(state.carry, line, conversationId, file.account, cutoff, directories);
                  if (!contribution) return;
                  const candidate = priceContribution(contribution);
                  if (keys.has(candidate.key)) return;
                  keys.set(candidate.key, candidate);
                  changeBucket(buckets, candidate, 1);
                  appendKey(candidate);
                },
              });
            }
            state.finished = true;
            state.unreadable = false;
          } catch (error) {
            if (runFailure(error)) throw error;
            state.unreadable = true;
          }
          snapshotDue();
          continue;
        }
        if (file.program === "codex") {
          await scanCodexMainThread(file, state);
          continue;
        }
        try {
          if (!state.finished) {
            await forEachTranscriptEntry(file.path, {
              start: state.offset,
              onChunk: maintainHeartbeat,
              shouldParse: claudeLineFilter(state),
              onSkipped: offset => { state.offset = offset; },
              onLine: (line, offset) => {
                snapshotDue();
                state.offset = offset;
                noteFirstRecord(state, line);
                if (typeof line?.cwd === "string") state.carry.directory = line.cwd;
                const contribution = claudeContribution(line, file.path, file.account, cutoff, state.carry.directory);
                if (!contribution) return;
                applyClaudeCandidate(priceContribution(contribution));
              },
            });
          }
          state.finished = true;
          state.unreadable = false;
        } catch (error) {
          if (runFailure(error)) throw error;
          state.unreadable = true;
        }
        snapshotDue();
      }
    }

    const codexFallback = updateCodexFallback(fileStates);
    heartbeat();
    const finalProgress = buildProgress(!pendingPrefix, true, [...buckets.values()], fileStates, rebuilding, codexFallback);
    cacheWrite(() => saveCheckpoint(directory, fileStates, log, preserveSnapshot && !finalProgress.complete
      ? { ...previousSnapshot, complete: false, rebuilding: true, limitsVersion: 1, claudeCandidates, codexCandidates, agyCandidates,
        usageLimits: finalProgress.usageLimits, nextLimitsAt: finalProgress.nextLimitsAt, nextClaudeLimitsAt: finalProgress.nextClaudeLimitsAt,
        nextAgyLimitsAt: finalProgress.nextAgyLimitsAt }
      : { ...finalProgress, rebuilding: false }, { earliestLogAt }));
    log.close();
    clearFailures(directory);
  } catch (error) {
    if (!(error instanceof LockLostError)) {
      try { recordFailure(directory); } catch {}
    }
    throw error;
  } finally { releaseWorker(directory, values["lock-token"]); }
}
