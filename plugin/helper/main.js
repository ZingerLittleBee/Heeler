// The Host Helper's entry point: Heeler's background service on a herdr-core
// or tmux Host (ADRs 0033 and 0046). The user service keeps this process running.

import { readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

import { combineListeners, followRegisteredSessions } from "./core/follower.js";
import { liveActivityListener, rexLiveActivityListener, tmuxLiveActivityListener } from "./notifications/activity.js";
import { notificationListener, rexNotificationListener, tmuxNotificationListener } from "./notifications/notifier.js";
import { combineRexListeners, followRexServer } from "./rex/follower.js";
import { combineTmuxListeners, followStoredTmuxServers } from "./tmux/follower.js";
import { tmuxPipeReaderListener } from "./tmux/pipe-reader.js";
import { tmuxTranscriptListener } from "./tmux/transcript-watcher.js";
import { usageSessions } from "./usage/layout.js";
import { rexUsageListener, tmuxUsageListener, usageListener } from "./usage/recorder.js";

const { version } = JSON.parse(readFileSync(new URL("./version.json", import.meta.url), "utf8"));

console.log(`Heeler Host Helper ${version} started`);

// This file is in the Helper directory's `app` folder, which an update replaces.
// The registrations sit beside that folder.
const directory = fileURLToPath(new URL("..", import.meta.url));
const log = (line) => console.log(line);
followRegisteredSessions({
  directory,
  log,
  alsoFollow: () => usageSessions(directory),
  listener: combineListeners(
    usageListener({ directory, log }),
    notificationListener({ directory, log }),
    liveActivityListener({ directory, log }),
  ),
});
followStoredTmuxServers({
  directory,
  log,
  listener: combineTmuxListeners(
    tmuxUsageListener({ directory, log }),
    tmuxPipeReaderListener({ log }),
    tmuxTranscriptListener(),
    tmuxNotificationListener({ directory, log }),
    tmuxLiveActivityListener({ directory, log }),
  ),
});
followRexServer({
  directory,
  log,
  listener: combineRexListeners(
    rexUsageListener({ directory, log }),
    rexNotificationListener({ directory, log }),
    rexLiveActivityListener({ directory, log }),
  ),
});

const readyPath = join(directory, "ready.json");

const writeReady = () => {
  const tempPath = join(directory, `ready.json.tmp-${process.pid}-${Date.now()}`);
  try {
    writeFileSync(
      tempPath,
      `${JSON.stringify({ pid: process.pid, version, startedAt: Date.now() })}\n`,
      { mode: 0o600 },
    );
    renameSync(tempPath, readyPath);
  } catch {
    try {
      unlinkSync(tempPath);
    } catch {}
  }
};

const clearReady = () => {
  try {
    const current = JSON.parse(readFileSync(readyPath, "utf8"));
    if (current?.pid === process.pid) unlinkSync(readyPath);
  } catch {}
};

const readyTimer = setImmediate(writeReady);

for (const signal of ["SIGTERM", "SIGINT"]) {
  process.on(signal, () => {
    clearImmediate(readyTimer);
    clearReady();
    process.exit(0);
  });
}
