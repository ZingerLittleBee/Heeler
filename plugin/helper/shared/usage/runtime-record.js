// `runtime.json`: the environment that locates programs, Accounts and Transcripts.
// The caller names where the environment comes from: the plugin's hooks pass
// herdr's own, and the Host Helper passes what it read from the core process.

import { randomUUID } from "node:crypto";
import { accessSync, constants, mkdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { delimiter, isAbsolute, join, resolve } from "node:path";
import { isDeepStrictEqual } from "node:util";

// Claude Code uses USER to locate its macOS keychain account. Usage Limits
// requests need the proxy and CA settings on networks that require them;
// a proxy URL may embed credentials, so runtime.json stays private (0600).
const PROXY_NAMES = ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy", "NO_PROXY", "no_proxy",
  "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE", "SSL_CERT_DIR", "CODEX_CA_CERTIFICATE"];
export const ENVIRONMENT_NAMES = [
  "PATH",
  "HOME",
  "USER",
  "CLAUDE_CONFIG_DIR",
  "CODEX_HOME",
  "XDG_CONFIG_HOME",
  "PI_CODING_AGENT_DIR",
  "PI_CODING_AGENT_SESSION_DIR",
  "PI_CONFIG_DIR",
  "OMP_PROFILE",
  ...PROXY_NAMES,
];

export function executableOnPath(name, path) {
  if (typeof path !== "string") return null;
  for (const directory of path.split(delimiter)) {
    if (!directory) continue;
    const candidate = resolve(directory, name);
    try {
      if (!statSync(candidate).isFile()) continue;
      accessSync(candidate, constants.X_OK);
      return candidate;
    } catch {
      // Continue to the next PATH entry, as the shell does.
    }
  }
  return null;
}

/**
 * Claude Code's and Codex's installers link into `~/.local/bin`, which a login
 * shell's profile adds to `PATH` and a daemon or launchd service may not carry.
 */
function localBinSearchPath(env) {
  const fallback = typeof env?.HOME === "string" && isAbsolute(env.HOME) ? join(env.HOME, ".local", "bin") : null;
  const parts = [env?.PATH, fallback].filter(Boolean);
  return parts.length > 0 ? parts.join(delimiter) : null;
}

/**
 * Antigravity CLI's default installer writes `~/.antigravity/bin/agy`, which a
 * non-login daemon or launchd service may not carry on its `PATH`.
 */
export function agySearchPath(env) {
  const fallback = typeof env?.HOME === "string" && isAbsolute(env.HOME) ? join(env.HOME, ".antigravity", "bin") : null;
  const parts = [env?.PATH, fallback].filter(Boolean);
  return parts.length > 0 ? parts.join(delimiter) : null;
}

/**
 * The recorded `agy` executable, falling back to `runtime.env` for a
 * `runtime.json` written before 0.10.0 (`runtime.agy === undefined`).
 */
export function agyExecutable(runtime) {
  if (typeof runtime?.agy === "string" && isAbsolute(runtime.agy)) return runtime.agy;
  if (runtime?.agy === null) return null;
  return executableOnPath("agy", agySearchPath(runtime?.env));
}

function writeAtomic(path, contents) {
  const temporary = `${path}.${randomUUID()}.tmp`;
  try {
    writeFileSync(temporary, contents, { mode: 0o600, flag: "wx" });
    renameSync(temporary, path);
  } finally {
    rmSync(temporary, { force: true });
  }
}

/** Records `env`'s named variables and the programs on its PATH in `configDir`. */
export function writeUsageRuntime(env, { configDir, stateDir, node, herdr }) {
  const fields = {
    version: 1,
    node,
    codex: executableOnPath("codex", localBinSearchPath(env)),
    claude: executableOnPath("claude", localBinSearchPath(env)),
    agy: executableOnPath("agy", agySearchPath(env)),
    herdr,
    env: Object.fromEntries(ENVIRONMENT_NAMES.map((name) => [name, env[name] ?? null])),
    stateDir,
  };
  const runtimePath = join(configDir, "runtime.json");
  const nodePath = join(configDir, "runtime-node");
  let previous;
  try {
    const { recordedAt, ...recorded } = JSON.parse(readFileSync(runtimePath, "utf8"));
    previous = recorded;
  } catch {
    // A missing or interrupted previous write is repaired by this hook.
  }
  let previousNode;
  try { previousNode = readFileSync(nodePath, "utf8"); } catch { /* First hook. */ }
  mkdirSync(configDir, { recursive: true, mode: 0o700 });
  if (!isDeepStrictEqual(previous, fields)) {
    writeAtomic(runtimePath, JSON.stringify({ ...fields, recordedAt: new Date().toISOString() }) + "\n");
  }
  // Publish the bootstrap path only after its JSON record exists.
  if (previousNode !== fields.node + "\n") writeAtomic(nodePath, fields.node + "\n");
}

export function readUsageRuntime(configDir) {
  if (!configDir) return null;
  try {
    const runtime = JSON.parse(readFileSync(join(configDir, "runtime.json"), "utf8"));
    const node = readFileSync(join(configDir, "runtime-node"), "utf8");
    if (runtime?.version !== 1 || typeof runtime.node !== "string" || !isAbsolute(runtime.node)
        || node !== runtime.node + "\n" || typeof runtime.stateDir !== "string"
        || !isAbsolute(runtime.stateDir) || typeof runtime.env?.HOME !== "string"
        || !isAbsolute(runtime.env.HOME)) return null;
    return runtime;
  } catch {
    return null;
  }
}
