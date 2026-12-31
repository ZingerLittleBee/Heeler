import { statSync } from "node:fs";
import { join, resolve } from "node:path";
import { usageRoots } from "./cache.js";

const isDirectory = path => { try { return statSync(path).isDirectory(); } catch { return false; } };
const isFile = path => { try { return statSync(path).isFile(); } catch { return false; } };

export const USAGE_PROGRAMS = {
  claude: {
    program: "claude",
    displayName: "Claude Code",
    executable: "claude",
    variable: "CLAUDE_CONFIG_DIR",
    capabilities: { tokenUsage: true, accounts: true, usageLimits: true },
    rewritable: false,
    readError: "Could not read the Claude Code Transcripts.",
    defaultRoots: runtime => usageRoots(runtime).claude,
    homeListings: env => [[env.HOME, ".claude"], [resolve(env.HOME, env.XDG_CONFIG_HOME || join(env.HOME, ".config")), "claude"]],
    looksLikeHome: path => isFile(join(path, ".claude.json")) || isDirectory(join(path, "projects")),
  },
  codex: {
    program: "codex",
    displayName: "Codex",
    executable: "codex",
    variable: "CODEX_HOME",
    capabilities: { tokenUsage: true, accounts: true, usageLimits: true },
    rewritable: false,
    readError: "Could not read the Codex Transcripts.",
    defaultRoots: runtime => usageRoots(runtime).codex,
    homeListings: env => [[env.HOME, ".codex"]],
    looksLikeHome: path => isFile(join(path, "auth.json")) || isDirectory(join(path, "sessions")),
  },
  agy: {
    program: "agy",
    displayName: "Antigravity",
    executable: "agy",
    variable: null,
    capabilities: { tokenUsage: true, accounts: true, usageLimits: true },
    rewritable: false,
    readError: "Could not read the Antigravity Transcripts.",
    defaultRoots: runtime => usageRoots(runtime).agy,
    homeListings: env => [[join(env.HOME, ".gemini"), "antigravity-cli"], [env.HOME, ".antigravity-cli"]],
    looksLikeHome: path => isDirectory(join(path, "brain")),
  },
  omp: {
    program: "omp",
    displayName: "Oh My Pi",
    executable: "omp",
    variable: null,
    capabilities: { tokenUsage: true, accounts: false, usageLimits: false },
    rewritable: true,
    readError: "Could not read the Oh My Pi Transcripts.",
    defaultRoots: runtime => usageRoots(runtime).omp,
    homeListings: () => [],
    looksLikeHome: path => isDirectory(join(path, "sessions")),
  },
  pi: {
    program: "pi",
    displayName: "Pi",
    executable: "pi",
    variable: "PI_CODING_AGENT_DIR",
    capabilities: { tokenUsage: true, accounts: false, usageLimits: false },
    rewritable: true,
    readError: "Could not read the Pi Transcripts.",
    defaultRoots: runtime => usageRoots(runtime).pi,
    homeListings: () => [],
    looksLikeHome: path => isDirectory(join(path, "sessions")),
  },
  dsh: {
    program: "dsh",
    displayName: "DeepSeek Harness",
    executable: "dsh",
    variable: "DSH_HOME",
    capabilities: { tokenUsage: true, accounts: false, usageLimits: false },
    rewritable: true,
    readError: "Could not read the DeepSeek Harness Transcripts.",
    defaultRoots: runtime => usageRoots(runtime).dsh,
    homeListings: () => [],
    looksLikeHome: path => isDirectory(join(path, "sessions")),
  },
};

export const TOKEN_USAGE_PROGRAMS = Object.keys(USAGE_PROGRAMS);
export const ACCOUNT_PROGRAMS = TOKEN_USAGE_PROGRAMS.filter(program => USAGE_PROGRAMS[program].capabilities.accounts);
export const LIMITS_PROGRAMS = TOKEN_USAGE_PROGRAMS.filter(program => USAGE_PROGRAMS[program].capabilities.usageLimits);
