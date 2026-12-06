// Whether the user is at this machine right now (macOS only).
//
// Reads keyboard and mouse idle time and the console lock through `ioreg`,
// which ships with macOS and answers in milliseconds. Anything it cannot read
// (no ioreg, as on Linux, or output it does not recognise) counts as away, so
// a broken probe never swallows a notification.

import { execFile } from "node:child_process";

function ioreg(args) {
  return new Promise((resolve) => {
    execFile("ioreg", args, { timeout: 2000 }, (error, stdout) => resolve(error ? null : stdout));
  });
}

/** True when there was input within `seconds` and the console is unlocked. */
export async function activeWithin(seconds) {
  const [hid, root] = await Promise.all([
    ioreg(["-c", "IOHIDSystem", "-d", "4"]),
    ioreg(["-n", "Root", "-d", "1"]),
  ]);
  const idle = hid?.match(/"HIDIdleTime"\s*=\s*(\d+)/);
  if (!idle || root === null) return false;
  if (/"(IOConsoleLocked|CGSSessionScreenIsLocked)"\s*=\s*Yes/.test(root)) return false;
  return Number(idle[1]) / 1e9 < seconds;
}
