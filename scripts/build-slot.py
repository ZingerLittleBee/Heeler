#!/usr/bin/env python3

from __future__ import annotations

import fcntl
import os
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import TextIO

POLL_SECONDS = 2.0
HEARTBEAT_SECONDS = 60.0
TASKPOLICY_PATH = "/usr/sbin/taskpolicy"
ALLOWED_QOS = {"utility", "maintenance", "background"}


def slot_count() -> int:
    raw = os.environ.get("HEELER_BUILD_SLOTS", "1")
    try:
        return int(raw)
    except ValueError:
        sys.exit(f"build-slot: HEELER_BUILD_SLOTS must be an integer, got {raw!r}")


def heartbeat_interval() -> float:
    raw = os.environ.get("HEELER_BUILD_SLOT_HEARTBEAT_SECONDS", str(HEARTBEAT_SECONDS))
    try:
        return float(raw)
    except ValueError:
        sys.exit(
            f"build-slot: HEELER_BUILD_SLOT_HEARTBEAT_SECONDS must be a number, got {raw!r}"
        )


def slot_directory() -> Path:
    override = os.environ.get("HEELER_BUILD_SLOT_DIR")
    if override:
        return Path(override)
    return Path.home() / "Library" / "Caches" / "HeelerBuild" / "build-slots"


def try_slot(path: Path) -> TextIO | None:
    handle = path.open("a+")
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        handle.close()
        return None
    handle.seek(0)
    handle.truncate()
    handle.write(f"pid {os.getpid()} in {os.getcwd()}\n")
    handle.flush()
    return handle


def holders(paths: list[Path]) -> str:
    entries = []
    for path in paths:
        try:
            text = path.read_text().strip()
        except OSError:
            continue
        if text:
            entries.append(text)
    return "; ".join(entries) or "another build"


def acquire(count: int) -> TextIO:
    directory = slot_directory()
    directory.mkdir(parents=True, exist_ok=True)
    paths = [directory / f"slot-{index}.lock" for index in range(count)]
    started = time.monotonic()
    announced = False
    interval = heartbeat_interval()
    next_heartbeat = started + interval if interval > 0 else None
    poll = min(POLL_SECONDS, interval) if interval > 0 else POLL_SECONDS
    while True:
        for path in paths:
            handle = try_slot(path)
            if handle is not None:
                if announced:
                    waited = time.monotonic() - started
                    print(f"build-slot: got a slot after {waited:.0f}s", file=sys.stderr, flush=True)
                return handle
        now = time.monotonic()
        if not announced:
            print(
                f"build-slot: all {count} build slot(s) busy ({holders(paths)}); waiting. "
                "Set HEELER_BUILD_SLOTS to allow more concurrent builds, or 0 to skip the queue.",
                file=sys.stderr,
                flush=True,
            )
            announced = True
            if interval > 0:
                next_heartbeat = now + interval
        elif next_heartbeat is not None and now >= next_heartbeat:
            elapsed = now - started
            print(
                f"build-slot: still waiting for slot ({elapsed:.0f}s elapsed; {holders(paths)})...",
                file=sys.stderr,
                flush=True,
            )
            next_heartbeat = now + interval
        time.sleep(poll)


def wrap_with_qos(command: list[str]) -> list[str]:
    qos = os.environ.get("HEELER_BUILD_QOS", "utility").strip().lower()
    if not qos or qos == "default":
        return command
    if qos not in ALLOWED_QOS:
        sys.exit(
            f"build-slot: HEELER_BUILD_QOS must be default, utility, maintenance, or background, got {qos!r}"
        )
    if sys.platform != "darwin" or not os.path.exists(TASKPOLICY_PATH):
        return command
    return [TASKPOLICY_PATH, "-c", qos, *command]


def run(command: list[str]) -> int:
    niceness = int(os.environ.get("HEELER_BUILD_NICE", "10"))
    wrapped = wrap_with_qos(command)
    child = subprocess.Popen(wrapped, preexec_fn=lambda: os.nice(niceness))

    def forward(signum: int, _frame: object) -> None:
        child.send_signal(signum)

    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGTERM, forward)
    signal.signal(signal.SIGHUP, forward)
    returncode = child.wait()
    return 128 - returncode if returncode < 0 else returncode


def main() -> int:
    command = sys.argv[1:]
    if not command:
        print("usage: build-slot.py <command> [arguments...]", file=sys.stderr)
        return 2
    count = slot_count()
    if count <= 0:
        os.execvp(command[0], command)
    slot = acquire(count)
    try:
        return run(command)
    finally:
        slot.close()


if __name__ == "__main__":
    sys.exit(main())
