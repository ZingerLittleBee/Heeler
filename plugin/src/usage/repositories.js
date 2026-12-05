import { lstatSync, readFileSync, readdirSync, realpathSync, statSync } from "node:fs";
import { basename, dirname, isAbsolute, resolve, join, sep } from "node:path";

const SIBLING_LIMIT = 256;
const WORKSPACE_HOPS = 4;

export function bucketDirectories(buckets) {
  const directories = new Set();
  for (let i = 0; i < buckets.length; i++) {
    const directory = buckets[i].directory;
    if (typeof directory === "string") directories.add(directory);
  }
  return [...directories];
}

export function directoryRepositories(paths, { previous = null, home = null, workspaceOf = () => null } = {}) {
  const remembered = previous && typeof previous === "object" ? previous : {};
  const isDirectories = new Map();
  const markers = new Map();
  const containers = new Map();
  const owners = new Map();
  const known = new Set();

  const isDirectory = path => {
    let value = isDirectories.get(path);
    if (value === undefined) {
      try { value = statSync(path).isDirectory(); } catch { value = false; }
      isDirectories.set(path, value);
    }
    return value;
  };
  const canonical = path => { try { return realpathSync.native(path); } catch { return path; } };
  const isBoundary = path => dirname(path) === path || path === home;

  const marker = directory => {
    let value = markers.get(directory);
    if (value !== undefined) return value;
    value = null;
    const dotGit = join(directory, ".git");
    let stats = null;
    try { stats = lstatSync(dotGit); } catch {}
    if (stats?.isDirectory()) value = { main: canonical(directory), linked: false };
    else if (stats?.isFile()) {
      try {
        const pointer = /^gitdir:\s*(.+?)\s*$/m.exec(readFileSync(dotGit, "utf8"));
        if (pointer) {
          const gitDirectory = resolve(directory, pointer[1]);
          let common = null;
          try { common = resolve(gitDirectory, readFileSync(join(gitDirectory, "commondir"), "utf8").trim()); } catch {}
          if (common === null) value = { main: canonical(directory), linked: false };
          else {
            const main = basename(common).startsWith(".") ? dirname(common) : common;
            value = { main: isDirectory(main) ? canonical(main) : main, linked: true };
          }
        }
      } catch {}
    }
    if (value !== null) known.add(value.main);
    markers.set(directory, value);
    return value;
  };

  const containing = directory => {
    let value = containers.get(directory);
    if (value !== undefined) return value;
    const own = marker(directory);
    if (own !== null) value = own.main;
    else {
      const parent = dirname(directory);
      value = parent === directory || isBoundary(parent) ? null : containing(parent);
    }
    containers.set(directory, value);
    return value;
  };

  const siblingOwner = directory => {
    let value = owners.get(directory);
    if (value !== undefined) return value;
    value = null;
    let entries = [];
    try { entries = readdirSync(directory, { withFileTypes: true }).slice(0, SIBLING_LIMIT); } catch {}
    const mains = new Set();
    let folders = 0;
    let linked = 0;
    for (const entry of entries) {
      if ((!entry.isDirectory() && !entry.isSymbolicLink()) || entry.name.startsWith(".")) continue;
      folders++;
      const found = marker(join(directory, entry.name));
      if (found === null) continue;
      if (!found.linked) { mains.clear(); mains.add(null); break; }
      mains.add(found.main);
      linked++;
    }
    if (mains.size === 1 && !mains.has(null) && linked * 2 >= folders) value = mains.values().next().value;
    owners.set(directory, value);
    return value;
  };

  const existingAncestor = path => {
    let ancestor = dirname(path);
    while (!isDirectory(ancestor) && dirname(ancestor) !== ancestor) ancestor = dirname(ancestor);
    return ancestor;
  };

  const resolveGone = path => {
    const ancestor = existingAncestor(path);
    if (isBoundary(ancestor)) return { ancestor, repository: null };
    return { ancestor, repository: containing(ancestor) ?? siblingOwner(ancestor) };
  };

  const pending = [];
  const result = {};
  for (const path of paths) {
    if (typeof path !== "string" || !isAbsolute(path)) continue;
    let target = path;
    let repository = null;
    let ancestor = null;
    for (let hop = 0; hop <= WORKSPACE_HOPS; hop++) {
      if (isDirectory(target)) {
        const parent = dirname(target);
        repository = containing(target) ?? (isBoundary(parent) ? null : siblingOwner(parent)) ?? canonical(target);
        break;
      }
      if (typeof remembered[target] === "string" && isAbsolute(remembered[target])) {
        repository = remembered[target];
        known.add(repository);
        break;
      }
      const workspace = workspaceOf(target);
      if (typeof workspace === "string" && isAbsolute(workspace) && workspace !== target) {
        target = workspace;
        continue;
      }
      ({ ancestor, repository } = resolveGone(target));
      break;
    }
    if (repository !== null) {
      if (repository !== path) result[path] = repository;
    } else if (ancestor !== null) pending.push({ path, target, ancestor });
  }

  for (const { path, target, ancestor } of pending) {
    const names = new Set(target.slice(ancestor.length).split(sep).filter(Boolean));
    if (!isBoundary(ancestor)) names.add(basename(ancestor));
    const matches = [...known].filter(main => names.has(basename(main)) && !(target + sep).startsWith(main + sep));
    if (matches.length === 1) result[path] = matches[0];
  }
  return result;
}
