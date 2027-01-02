import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";

const source = readFileSync(new URL("./pricing.json", import.meta.url), "utf8");
const table = JSON.parse(source);
export const pricingVersion = table.pricingVersion;
export const pricingFingerprint = createHash("sha256").update(source).digest("hex");

function lookupModel(record) {
  const name = record.model;
  if (typeof name !== "string" || !name) return null;
  let model = table.models[name];
  if (model) return model;
  if (record.program === "agy") {
    model = table.models[name.replace(/-(?:low|medium|high|xhigh|max|thinking)$/, "")];
    if (model) return model;
  }
  const slash = name.indexOf("/");
  const stripped = slash >= 0 ? name.slice(slash + 1) : name;
  if (stripped !== name && table.models[stripped]) return table.models[stripped];
  const colon = stripped.indexOf(":");
  if (colon > 0) {
    const base = stripped.slice(0, colon);
    if (table.models[base]) return table.models[base];
  }
  return null;
}

const hasRecordedCost = record =>
  typeof record.recordedCostUSD === "number" && Number.isFinite(record.recordedCostUSD) && record.recordedCostUSD > 0;

function unpricedOrRecorded(record) {
  if (hasRecordedCost(record)) {
    return { ...record, estimatedCostUSD: record.recordedCostUSD, unpricedTokens: 0, costSource: "recorded" };
  }
  return { ...record, estimatedCostUSD: null, unpricedTokens: record.tokens.total };
}

function inOffPeak(offPeak, timestamp) {
  if (!Number.isFinite(timestamp)) return false;
  const at = new Date(timestamp);
  const weekday = at.getUTCDay() || 7;
  const minute = at.getUTCHours() * 60 + at.getUTCMinutes();
  return offPeak.windows.some(window =>
    window.weekdays.includes(weekday) && window.hours.some(([start, end]) => minute >= start && minute < end));
}

export function priceContribution(record) {
  const model = lookupModel(record);
  if (!model) return unpricedOrRecorded(record);
  if (model.offPeak && hasRecordedCost(record)) return unpricedOrRecorded(record);
  const tokens = record.tokens;
  const context = tokens.input + tokens.cacheRead + tokens.cacheWrite;
  const tier = model.longContext && context > model.longContext.threshold ? model.longContext : model;
  const mode = record.speed === "fast" || ["priority", "fast"].includes(record.tier) ? "fast"
    : record.tier === "flex" ? "flex" : record.tier === undefined || record.tier === "standard" ? "base" : null;
  const rates = mode === "base" && model.offPeak && inOffPeak(model.offPeak, record.timestamp)
    ? model.offPeak.base
    : mode && tier[mode];
  if (!rates) return unpricedOrRecorded(record);
  const cacheRead = rates.cacheRead ?? rates.input;
  const cacheWrite = rates.cacheWrite ?? rates.input;
  const writes = record.program === "claude"
    ? record.write5m * cacheWrite + record.write1h * rates.input * 2
    : tokens.cacheWrite * cacheWrite;
  const estimatedCostUSD = tokens.input * rates.input + tokens.cacheRead * cacheRead + writes + tokens.output * rates.output;
  return { ...record, estimatedCostUSD, unpricedTokens: 0 };
}
