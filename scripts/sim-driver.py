#!/usr/bin/env python3
from __future__ import annotations

import argparse
import hashlib
import os
import platform
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SPEC = Path(__file__).resolve().parent / "sim-driver" / "project.yml"
CACHE = Path.home() / "Library" / "Caches" / "HeelerBuild" / "sim-driver"
INSTALLED = ("dev.bybee.simdriver.Driver.xctrunner", "dev.bybee.simdriver.Stub")
COMMANDS = """commands for send (points; SpringBoard-rooted unless noted):
  tap X Y                     tap, logged to DIR/taps.log
  atap X Y | wtap X Y         tap rooted at the app | at its window, logged
  press X Y SECONDS           long press, logged
  drag X1 Y1 X2 Y2 HOLD VELOCITY [THEN_HOLD]   wdrag for window-rooted points
  type TEXT | typefile PATH   type into the focused field
  tapb LABEL | tapt LABEL     tap a button | any element by label or identifier, logged at its center
  waittap LABEL X Y           tap X Y once button LABEL exists and is enabled (15 s cap)
  wait SECONDS LABEL          go on as soon as any element has this label or identifier, fail after SECONDS
  gone SECONDS LABEL          go on as soon as no element has it, fail after SECONDS
  dump                        write the app's accessibility tree to DIR/dump.txt
  home | lock | activate | land | port | sleep SECONDS   lock presses the side button: locks, or wakes the Lock Screen

taps.log lines read `kind x y start end` (points, epoch seconds), the input of
`whats-new-media.py clip`."""


def alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    return True


def driver_pid(directory: Path) -> int | None:
    file = directory / "driver.pid"
    return int(file.read_text()) if file.exists() else None


def build_key() -> str:
    xcode = subprocess.run(["xcodebuild", "-version"], capture_output=True, check=True).stdout
    digest = hashlib.sha256(xcode + platform.machine().encode())
    for file in sorted(path for path in SPEC.parent.rglob("*") if path.is_file()):
        content = file.read_bytes()
        digest.update(f"{file.relative_to(SPEC.parent)} {len(content)}\n".encode() + content)
    return digest.hexdigest()[:16]


def test_run(products: Path) -> Path | None:
    return next(iter(sorted(products.glob("*.xctestrun"))), None)


def built_driver(directory: Path) -> Path:
    products = CACHE / build_key()
    cached = test_run(products)
    if cached:
        return cached
    CACHE.mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix="staging-", dir=CACHE))
    try:
        subprocess.run(["xcodegen", "generate", "--quiet", "--spec", str(SPEC), "--project", str(staging)], check=True)
        with open(directory / "build.log", "w") as log:
            built = subprocess.run(
                ["xcodebuild", "build-for-testing", "-project", str(staging / "SimDriver.xcodeproj"),
                 "-scheme", "Driver", "-destination", "generic/platform=iOS Simulator",
                 "-derivedDataPath", str(staging / "dd"), f"ARCHS={platform.machine()}"],
                stdout=log, stderr=subprocess.STDOUT)
        if built.returncode:
            raise SystemExit(f"The driver did not build; see {directory / 'build.log'}")
        try:
            (staging / "dd" / "Build" / "Products").rename(products)
        except OSError:
            if test_run(products) is None:
                raise
    finally:
        shutil.rmtree(staging, ignore_errors=True)
    built_run = test_run(products)
    if built_run is None:
        raise SystemExit(f"The driver build left no test run in {products}")
    return built_run


def start(args: argparse.Namespace) -> None:
    directory = Path(args.dir).resolve()
    directory.mkdir(parents=True, exist_ok=True)
    pid = driver_pid(directory)
    if pid and alive(pid):
        raise SystemExit(f"A driver already runs from {directory}; stop it first")
    for name in ("cmd", "ack", "ready", "dump.txt"):
        (directory / name).unlink(missing_ok=True)
    driver = built_driver(directory)
    env = {**os.environ, "TEST_RUNNER_DRIVER_DIR": str(directory), "TEST_RUNNER_DRIVER_APP": args.app,
           "TEST_RUNNER_DRIVER_ACTIVATE": "0" if args.no_activate else "1"}
    with open(directory / "driver.log", "w") as log:
        process = subprocess.Popen(
            ["xcodebuild", "test-without-building", "-xctestrun", str(driver),
             "-destination", f"platform=iOS Simulator,id={args.udid}", "-derivedDataPath", str(directory / "dd"),
             "-test-timeouts-enabled", "NO",
             "-collect-test-diagnostics", "never"],
            env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    (directory / "driver.pid").write_text(str(process.pid))
    (directory / "udid").write_text(args.udid)
    deadline = time.time() + 240
    while time.time() < deadline:
        if (directory / "ready").exists():
            print(f"Driver ready on {args.udid}. Send commands with: {Path(__file__).name} send {directory} ...")
            return
        if process.poll() is not None:
            raise SystemExit(f"The driver exited; see {directory / 'driver.log'}")
        time.sleep(0.5)
    raise SystemExit(f"The driver was not ready after 240 s; see {directory / 'driver.log'}")


def post(directory: Path, commands: list[str]) -> str:
    sequence = f"{time.time_ns()}-{os.getpid()}"
    temporary = directory / "cmd.tmp"
    temporary.write_text("\n".join([sequence, *commands]) + "\n")
    temporary.replace(directory / "cmd")
    return sequence


def send(args: argparse.Namespace) -> None:
    directory = Path(args.dir).resolve()
    pid = driver_pid(directory)
    if not pid or not alive(pid):
        raise SystemExit(f"No driver runs from {directory}; start one")
    sequence = post(directory, args.commands)
    deadline = time.time() + args.timeout
    while time.time() < deadline:
        ack = directory / "ack"
        lines = ack.read_text().splitlines() if ack.exists() else []
        if lines and lines[0] == sequence:
            failures = [line for line in lines[1:] if line != "quit"]
            for failure in failures:
                print(failure, file=sys.stderr)
            raise SystemExit(1 if failures else 0)
        if not alive(pid):
            raise SystemExit(f"The driver exited; see {directory / 'driver.log'}")
        time.sleep(0.05)
    raise SystemExit(f"The driver did not finish within {args.timeout} s")


def stop(args: argparse.Namespace) -> None:
    directory = Path(args.dir).resolve()
    pid = driver_pid(directory)
    if pid and alive(pid):
        post(directory, ["quit"])
        deadline = time.time() + 20
        while alive(pid) and time.time() < deadline:
            time.sleep(0.2)
        if alive(pid):
            os.killpg(pid, signal.SIGTERM)
    udid_file = directory / "udid"
    if udid_file.exists():
        for bundle in INSTALLED:
            subprocess.run(["xcrun", "simctl", "uninstall", udid_file.read_text(), bundle], capture_output=True)
    (directory / "driver.pid").unlink(missing_ok=True)
    print(f"Stopped the driver from {directory}.")


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Drive a booted simulator's app with XCUITest touches, typing and accessibility dumps. "
                    "Each driver keeps its commands, logs and build in its own folder, so two can run at once.",
        epilog=COMMANDS, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    starting = commands.add_parser("start", help="build the driver and run it against a simulator")
    starting.add_argument("udid")
    starting.add_argument("dir", help="a folder of this driver's own, such as build/whats-new-media/driver")
    starting.add_argument("--app", default="dev.bybee.heeler", help="bundle id to drive (default %(default)s)")
    starting.add_argument("--no-activate", action="store_true", help="leave the app as it is at start")
    sending = commands.add_parser("send", help="run commands in order and wait until they are done",
                                  epilog=COMMANDS, formatter_class=argparse.RawDescriptionHelpFormatter)
    sending.add_argument("dir")
    sending.add_argument("commands", nargs="+")
    sending.add_argument("--timeout", type=float, default=120)
    stopping = commands.add_parser("stop", help="end the driver and uninstall its runner")
    stopping.add_argument("dir")
    args = parser.parse_args()
    {"start": start, "send": send, "stop": stop}[args.command](args)


if __name__ == "__main__":
    main()
