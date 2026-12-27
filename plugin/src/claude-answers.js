import { copyFileSync, mkdirSync, readFileSync, renameSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const SOURCE = fileURLToPath(new URL("./claude-answer-hook.sh", import.meta.url));

function contents(path) {
  try {
    return readFileSync(path, "utf8");
  } catch {
    return null;
  }
}

export function installClaudeAnswerHook({ home = process.env.HOME, source = SOURCE } = {}) {
  if (!home) return;
  const folder = join(home, ".heeler", "claude-answers");
  const target = join(folder, "hook.sh");
  if (contents(target) === readFileSync(source, "utf8")) return;
  try {
    mkdirSync(folder, { recursive: true, mode: 0o700 });
    const staged = `${target}.${process.pid}.tmp`;
    copyFileSync(source, staged);
    renameSync(staged, target);
  } catch (error) {
    console.error(`claude-answers: ${error.code ?? error.message}`);
  }
}
