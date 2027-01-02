import { sep } from "node:path";
import { agyDirectories, agyFiles, agyLineFilter, consumeAgyLine } from "./agy-scanner.js";
import { claudeContribution, claudeFiles, claudeLineFilter } from "./claude-scanner.js";
import { codexFiles, codexLineFilter } from "./codex-files.js";
import { createCodexState } from "./codex-scanner.js";
import { consumeDshLine, dshFiles, dshLineFilter } from "./dsh-scanner.js";
import { consumePiOmpLine, piOmpFiles, piOmpLineFilter } from "./pi-omp-scanner.js";

function piOmpAdapter(program) {
  return {
    program,
    kind: "jsonl",
    dedupMode: "key",
    listFiles: (roots, cutoff, runtime) => piOmpFiles(roots, cutoff, { program, env: runtime.env }),
    createCarry: () => ({}),
    lineFilter: state => piOmpLineFilter(state),
    consumeLine: (state, line, file, cutoff) => consumePiOmpLine(state.carry, line, program, file.path, cutoff),
  };
}

export const USAGE_ADAPTERS = {
  claude: {
    program: "claude",
    kind: "jsonl",
    dedupMode: "claude",
    listFiles: (roots, cutoff) => claudeFiles(roots, cutoff),
    createCarry: () => ({}),
    lineFilter: state => claudeLineFilter(state),
    consumeLine: (state, line, file, cutoff) => {
      if (typeof line?.cwd === "string") state.carry.directory = line.cwd;
      return claudeContribution(line, file.path, file.account, cutoff, state.carry.directory);
    },
  },
  codex: {
    program: "codex",
    kind: "codex",
    dedupMode: "key",
    listFiles: (roots, cutoff) => codexFiles(roots, cutoff),
    createCarry: logicalPath => createCodexState(logicalPath),
    lineFilter: state => codexLineFilter(state),
  },
  agy: {
    program: "agy",
    kind: "jsonl",
    dedupMode: "key",
    listFiles: (roots, cutoff) => agyFiles(roots, cutoff),
    createCarry: () => ({}),
    lineFilter: state => agyLineFilter(state),
    directoriesFor: (roots, env) => agyDirectories(roots, env),
    consumeLine: (state, line, file, cutoff, context) => {
      const conversationId = file.conversationId || file.path.split(sep).at(-4)?.toLowerCase() || file.path;
      const directories = context?.agyDirectoriesFor ? context.agyDirectoriesFor(file.account) : null;
      return consumeAgyLine(state.carry, line, conversationId, file.account, cutoff, directories);
    },
  },
  omp: piOmpAdapter("omp"),
  pi: piOmpAdapter("pi"),
  dsh: {
    program: "dsh",
    kind: "jsonl",
    dedupMode: "key",
    listFiles: (roots, cutoff) => dshFiles(roots, cutoff),
    createCarry: () => ({}),
    lineFilter: state => dshLineFilter(state),
    consumeLine: (state, line, file, cutoff) => consumeDshLine(state.carry, line, "dsh", file.path, cutoff),
  },
};

export function adapterFor(program) {
  return USAGE_ADAPTERS[program] ?? null;
}
