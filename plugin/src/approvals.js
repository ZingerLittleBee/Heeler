import { createHash } from "node:crypto";
import { closeSync, constants, fstatSync, lstatSync, openSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const REQUEST_NAME = /^([0-9a-f]{64})\.request$/;
const LONGEST_FILE = 32_768;
const LONGEST_WAIT_SECONDS = 11 * 60;
const MOST_REQUESTS = 8;
const SIGNALS_FILE = "signals";

export function approvalsFolder(home = homedir()) {
  const folder = join(home, ".heeler", "approvals");
  try {
    const stat = lstatSync(folder);
    const isOwn = stat.isDirectory() && stat.uid === process.getuid() && (stat.mode & 0o022) === 0;
    return isOwn ? folder : null;
  } catch {
    return null;
  }
}

export function markSignals(folder) {
  try {
    writeFileSync(join(folder, SIGNALS_FILE), "", { flag: "wx", mode: 0o600 });
  } catch {
  }
}

function readRequest(folder, id, now) {
  let file;
  try {
    file = openSync(join(folder, `${id}.request`), constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    const stat = fstatSync(file);
    if (!stat.isFile() || stat.size > LONGEST_FILE) return null;
    const body = JSON.parse(JSON.parse(readFileSync(file, "utf8")).body);
    const isOpen = body.id === id && Number.isInteger(body.until) && body.until > now
      && body.until <= now + LONGEST_WAIT_SECONDS;
    return isOpen ? { id, until: body.until } : null;
  } catch {
    return null;
  } finally {
    if (file !== undefined) closeSync(file);
  }
}

export function openRequests(folder, now = Math.floor(Date.now() / 1000)) {
  let names;
  try {
    names = readdirSync(folder);
  } catch {
    return [];
  }
  const requests = [];
  for (const name of names.sort()) {
    const id = REQUEST_NAME.exec(name)?.[1];
    const request = id === undefined ? null : readRequest(folder, id, now);
    if (request !== null) requests.push(request);
    if (requests.length === MOST_REQUESTS) break;
  }
  return requests;
}

export function labelFor(requests) {
  return createHash("sha256").update(requests.map((request) => request.id).join(" ")).digest("hex").slice(0, 16);
}
