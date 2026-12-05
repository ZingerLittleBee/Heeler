import { expireLimitWindows } from "./codex-limits.js";
import { pricingVersion } from "./pricing.js";

export const zeroTokens = () => ({ input: 0, cacheRead: 0, cacheWrite: 0, output: 0, reasoning: 0, total: 0 });

export function addTokens(target, tokens, multiplier = 1) {
  target.input += (tokens.input || 0) * multiplier;
  target.cacheRead += (tokens.cacheRead || 0) * multiplier;
  target.cacheWrite += (tokens.cacheWrite || 0) * multiplier;
  target.output += (tokens.output || 0) * multiplier;
  target.reasoning += (tokens.reasoning || 0) * multiplier;
  target.total += (tokens.total || 0) * multiplier;
}

export function contributionBucket(record) {
  return `${record.bucket}\0${record.program}\0${record.account ?? ""}\0m\0${record.model}`;
}

export function bucketKey(bucket) {
  const prefix = `${bucket.timestamp}\0${bucket.program}\0${bucket.account ?? ""}`;
  return "directory" in bucket ? `${prefix}\0d\0${bucket.directory}` : `${prefix}\0m\0${bucket.model}`;
}

export function changeBucket(buckets, record, multiplier) {
  const prefix = `${record.bucket}\0${record.program}\0${record.account ?? ""}`;
  const modelKey = `${prefix}\0m\0${record.model}`;
  let modelBucket = buckets.get(modelKey);
  if (!modelBucket) {
    modelBucket = { timestamp: record.bucket, program: record.program, ...(record.account === undefined ? {} : { account: record.account }),
      model: record.model, tokens: zeroTokens(), estimatedCostUSD: 0, unpricedTokens: 0 };
    buckets.set(modelKey, modelBucket);
  }
  addTokens(modelBucket.tokens, record.tokens, multiplier);
  modelBucket.estimatedCostUSD += (record.estimatedCostUSD || 0) * multiplier;
  modelBucket.unpricedTokens += (record.unpricedTokens || 0) * multiplier;
  if (modelBucket.tokens.total === 0) buckets.delete(modelKey);

  const directory = record.directory || "unknown";
  const dirKey = `${prefix}\0d\0${directory}`;
  let dirBucket = buckets.get(dirKey);
  if (!dirBucket) {
    dirBucket = { timestamp: record.bucket, program: record.program, ...(record.account === undefined ? {} : { account: record.account }),
      directory, tokens: zeroTokens(), estimatedCostUSD: 0, unpricedTokens: 0 };
    buckets.set(dirKey, dirBucket);
  }
  addTokens(dirBucket.tokens, record.tokens, multiplier);
  dirBucket.estimatedCostUSD += (record.estimatedCostUSD || 0) * multiplier;
  dirBucket.unpricedTokens += (record.unpricedTokens || 0) * multiplier;
  if (dirBucket.tokens.total === 0) buckets.delete(dirKey);
}

function calendarDays(timeZone) {
  const formatter = new Intl.DateTimeFormat("en", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" });
  const dates = new Map();
  return timestamp => {
    let cached = dates.get(timestamp);
    if (cached === undefined) {
      let year = "";
      let month = "";
      let day = "";
      for (const part of formatter.formatToParts(new Date(timestamp))) {
        if (part.type === "year") year = part.value;
        else if (part.type === "month") month = part.value;
        else if (part.type === "day") day = part.value;
      }
      cached = `${year}-${month}-${day}`;
      dates.set(timestamp, cached);
    }
    return cached;
  };
}

const MEMBER_LIMIT = 20;

function addPart(parts, key, name, totalTokens, estimatedCostUSD, unpricedTokens, member = null) {
  let entry = parts.get(name);
  if (entry === undefined) {
    entry = { [key]: name, totalTokens: 0, estimatedCostUSD: 0, unpricedTokens: 0 };
    parts.set(name, entry);
  }
  entry.totalTokens += totalTokens;
  entry.estimatedCostUSD += estimatedCostUSD;
  entry.unpricedTokens += unpricedTokens;
  if (member !== null) {
    entry.members ??= new Map();
    addPart(entry.members, key, member, totalTokens, estimatedCostUSD, unpricedTokens);
  }
}

function mergePart(parts, key, entry) {
  addPart(parts, key, entry[key], entry.totalTokens, entry.estimatedCostUSD, entry.unpricedTokens);
  if (entry.members === undefined) return;
  const target = parts.get(entry[key]);
  target.members ??= new Map();
  for (const member of entry.members.values()) mergePart(target.members, key, member);
}

function finalizeParts(values, key, limit) {
  values.sort((a, b) => b.totalTokens - a.totalTokens || a[key].localeCompare(b[key]));
  const sliced = limit < values.length ? values.slice(0, limit) : values;
  return sliced.map(({ members, ...entry }) => {
    const part = {
      ...entry,
      estimatedCostUSD: entry.totalTokens > 0 && entry.unpricedTokens === entry.totalTokens ? null : Math.max(0, entry.estimatedCostUSD),
    };
    if (members !== undefined && (members.size > 1 || !members.has(entry[key]))) {
      part.paths = finalizeParts([...members.values()], key, MEMBER_LIMIT);
    }
    return part;
  });
}

function periodParts(days, key, limit = Infinity) {
  if (days.length === 1) {
    const single = days[0];
    if (single.size === 0) return [];
    return finalizeParts([...single.values()], key, limit);
  }
  const merged = new Map();
  for (const parts of days) {
    for (const entry of parts.values()) mergePart(merged, key, entry);
  }
  return finalizeParts([...merged.values()], key, limit);
}

function stripBreakdowns(usage) {
  if (usage.state !== "ok") return usage;
  const { totals, daily, ...rest } = usage;
  const strip = ({ models, directories, ...summary }) => summary;
  return {
    ...rest,
    totals: { today: strip(totals.today), last7Days: strip(totals.last7Days), last30Days: strip(totals.last30Days) },
    daily: daily.map(strip),
  };
}

function tokenUsage(buckets, dates, dayInZone, breakdowns, repositories) {
  const daily = dates.map(date => ({ date, tokens: zeroTokens(), estimatedCostUSD: 0, unpricedTokens: 0 }));
  const byDay = new Map(daily.map(day => [day.date, day]));
  const dayParts = breakdowns ? new Map(dates.map(date => [date, { models: new Map(), directories: new Map() }])) : null;
  const models = new Map();
  const directories = new Map();
  let hasData = false;
  for (let i = 0; i < buckets.length; i++) {
    const bucket = buckets[i];
    const day = byDay.get(dayInZone(bucket.timestamp));
    if (day === undefined) continue;
    const unpricedTokens = bucket.unpricedTokens ?? (typeof bucket.estimatedCostUSD === "number" ? 0 : bucket.tokens.total);
    const isDirectory = "directory" in bucket;
    const groups = isDirectory ? directories : models;
    const repository = isDirectory ? repositories?.[bucket.directory] : undefined;
    const name = isDirectory ? typeof repository === "string" ? repository : bucket.directory : bucket.model;
    let group = groups.get(name);
    if (group === undefined) {
      group = isDirectory
        ? { path: name, tokens: zeroTokens(), estimatedCostUSD: 0, unpricedTokens: 0 }
        : { model: name, tokens: zeroTokens(), estimatedCostUSD: 0, unpricedTokens: 0 };
      groups.set(name, group);
    }
    addTokens(group.tokens, bucket.tokens);
    group.estimatedCostUSD += bucket.estimatedCostUSD || 0;
    group.unpricedTokens += unpricedTokens;
    if (dayParts !== null) {
      const parts = dayParts.get(day.date);
      addPart(isDirectory ? parts.directories : parts.models, isDirectory ? "path" : "model", name,
        bucket.tokens.total || 0, bucket.estimatedCostUSD || 0, unpricedTokens, isDirectory ? bucket.directory : null);
    }
    if (!isDirectory) {
      addTokens(day.tokens, bucket.tokens);
      day.estimatedCostUSD += bucket.estimatedCostUSD || 0;
      day.unpricedTokens += unpricedTokens;
      hasData = true;
    }
  }
  if (!hasData) return { state: "noData" };
  const sum = entries => {
    const total = { tokens: zeroTokens(), estimatedCostUSD: 0, unpricedTokens: 0 };
    for (let i = 0; i < entries.length; i++) {
      const entry = entries[i];
      addTokens(total.tokens, entry.tokens);
      total.estimatedCostUSD += entry.estimatedCostUSD || 0;
      total.unpricedTokens += entry.unpricedTokens || 0;
    }
    return pricedSummary(total);
  };
  const breakdown = days => ({
    models: periodParts(days.map(day => dayParts.get(day.date).models), "model"),
    directories: periodParts(days.map(day => dayParts.get(day.date).directories), "path", 10),
  });
  const period = days => breakdowns ? { ...sum(days), ...breakdown(days) } : sum(days);
  return {
    state: "ok", totals: { today: period(daily.slice(-1)), last7Days: period(daily.slice(-7)), last30Days: period(daily) },
    daily: daily.map(day => breakdowns ? { ...pricedSummary(day), ...breakdown([day]) } : pricedSummary(day)),
    models: [...models.values()].sort((a, b) => b.tokens.total - a.tokens.total || a.model.localeCompare(b.model)).map(model => ({ ...pricedSummary(model), priced: model.unpricedTokens === 0 })),
    directories: [...directories.values()].sort((a, b) => b.tokens.total - a.tokens.total || a.path.localeCompare(b.path)).slice(0, 10).map(pricedSummary),
  };
}

export function reportFromSnapshot(snapshot, timeZone, refreshing, now = Date.now(), claudeLimits = false,
  { accounts, suggestions = [], programs: others = {}, codexLimits = true, agyLimits = true }) {
  const dayInZone = calendarDays(timeZone);
  const today = dayInZone(now);
  const dates = Array.from({ length: 30 }, (_, index) => new Date(Date.parse(today + "T12:00:00Z") - (29 - index) * 86_400_000).toISOString().slice(0, 10));
  const errors = snapshot?.errors || {};
  const repositories = snapshot?.repositories && typeof snapshot.repositories === "object" ? snapshot.repositories : null;
  const usage = (buckets, error, breakdowns = false) => error ? { state: "error", reason: error }
    : tokenUsage(buckets, dates, dayInZone, breakdowns, repositories);
  const limits = reading => expireLimitWindows(reading
    || (refreshing ? { state: "unavailable", reason: "notReadYet" } : { state: "error", reason: "requestFailed" }), now);
  const claudeLimitsOf = reading => claudeLimits ? limits(reading) : { state: "disabled" };
  const codexLimitsOf = reading => codexLimits ? limits(reading) : { state: "disabled" };
  const agyLimitsOf = (reading, isDefault = true) => !agyLimits ? { state: "disabled" }
    : isDefault ? limits(reading) : { state: "unavailable", reason: "singleSignIn" };
  const counted = new Map(accounts.filter(account => account.state === "ok").map(account => [account.id, []]));
  const codexAccounts = others.codex?.accounts ?? [{ id: "default", isDefault: true, state: "ok" }];
  const codexCounted = new Map(codexAccounts.filter(account => account.state === "ok").map(account => [account.id, []]));
  const agyAccounts = others.agy?.accounts ?? [{ id: "default", isDefault: true, state: "ok" }];
  const agyCounted = new Map(agyAccounts.filter(account => account.state === "ok").map(account => [account.id, []]));
  const snapshotBuckets = snapshot?.buckets || [];
  for (let i = 0; i < snapshotBuckets.length; i++) {
    const bucket = snapshotBuckets[i];
    const program = bucket.program;
    if (program === "claude") counted.get(bucket.account ?? "default")?.push(bucket);
    else if (program === "codex") codexCounted.get(bucket.account ?? "default")?.push(bucket);
    else if (program === "agy") agyCounted.get(bucket.account ?? "default")?.push(bucket);
  }

  const allBucketsOf = map => {
    if (map.size === 1) return map.values().next().value;
    const out = [];
    for (const list of map.values()) for (let i = 0; i < list.length; i++) out.push(list[i]);
    return out;
  };
  const accountTokenUsage = (programUsage, programError, map, id, accountError) => {
    if (map.size === 1 && accountError === programError) return stripBreakdowns(programUsage);
    return usage(map.get(id), accountError);
  };

  const countedBefore = Array.isArray(snapshot?.countedAccounts) ? snapshot.countedAccounts : ["default"];
  const claudeTokenUsage = usage(allBucketsOf(counted), errors.claude, true);
  const claude = { program: "claude", tokenUsage: claudeTokenUsage,
    usageLimits: claudeLimitsOf(snapshot?.usageLimits?.claude),
    accounts: accounts.map(({ id, isDefault, name, directory, state }) => {
      if (state !== "ok") return { id, isDefault, name, directory, state };
      const accountError = errors[`claude:${id}`] ?? (countedBefore.includes(id) ? errors.claude : undefined);
      return {
        id, isDefault, name, directory, state,
        tokenUsage: accountTokenUsage(claudeTokenUsage, errors.claude, counted, id, accountError),
        usageLimits: claudeLimitsOf(snapshot?.usageLimits?.claudeAccounts?.[id] ?? (isDefault ? snapshot?.usageLimits?.claude : undefined)),
      };
    }),
    accountSuggestions: suggestions };

  const codexBefore = Array.isArray(snapshot?.countedCodexAccounts) ? snapshot.countedCodexAccounts : ["default"];
  const codexReading = snapshot?.usageLimits?.codex;
  const codexTokenUsage = usage(allBucketsOf(codexCounted), errors.codex, true);
  const codex = { program: "codex", tokenUsage: codexTokenUsage, usageLimits: codexLimitsOf(codexReading),
    ...(others.codex ? {
      accounts: codexAccounts.map(({ id, isDefault, name, directory, state }) => {
        if (state !== "ok") return { id, isDefault, name, directory, state };
        const accountError = errors[`codex:${id}`] ?? (codexBefore.includes(id) ? errors.codex : undefined);
        return {
          id, isDefault, name, directory, state,
          tokenUsage: accountTokenUsage(codexTokenUsage, errors.codex, codexCounted, id, accountError),
          usageLimits: codexLimitsOf(isDefault ? codexReading : snapshot?.usageLimits?.codexAccounts?.[id]),
        };
      }),
      accountSuggestions: others.codex.suggestions ?? [],
    } : {}) };

  const agyBefore = Array.isArray(snapshot?.countedAgyAccounts) ? snapshot.countedAgyAccounts : ["default"];
  const agyReading = snapshot?.usageLimits?.agy;
  const agyTokenUsage = usage(allBucketsOf(agyCounted), errors.agy, true);
  const agy = { program: "agy", tokenUsage: agyTokenUsage, usageLimits: agyLimitsOf(agyReading),
    ...(others.agy ? {
      accounts: agyAccounts.map(({ id, isDefault, name, directory, state }) => {
        if (state !== "ok") return { id, isDefault, name, directory, state };
        const accountError = errors[`agy:${id}`] ?? (agyBefore.includes(id) ? errors.agy : undefined);
        return {
          id, isDefault, name, directory, state,
          tokenUsage: accountTokenUsage(agyTokenUsage, errors.agy, agyCounted, id, accountError),
          usageLimits: agyLimitsOf(agyReading, isDefault),
        };
      }),
      accountSuggestions: others.agy.suggestions ?? [],
    } : {}) };

  const programs = [claude, codex, agy];
  const since = Number.isFinite(snapshot?.coveredSince) ? dayInZone(snapshot.coveredSince) : null;
  const covered = since === null ? null : since < dates[0] ? dates[0] : since > today ? today : since;
  return { version: 1, pricingVersion: snapshot?.pricingVersion || pricingVersion, generatedAt: new Date(now).toISOString(), timeZone, runtime: "recorded", refreshing,
    scan: { state: snapshot?.complete ? "complete" : "partial", coveredFrom: covered, coveredThrough: snapshot?.coveredThrough || null, skippedArchives: snapshot?.skippedArchives || 0,
      unreadableFiles: snapshot?.unreadableFiles || 0 }, programs };
}

function pricedSummary(summary) {
  return { ...summary, estimatedCostUSD: summary.tokens.total > 0 && summary.unpricedTokens === summary.tokens.total ? null : Math.max(0, summary.estimatedCostUSD) };
}
