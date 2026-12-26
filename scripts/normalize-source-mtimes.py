#!/usr/bin/env python3
import os
import subprocess
import sys

EPOCH = 1_000_000_000


def stamp(blob: str) -> int:
    return EPOCH + int(blob[:7], 16)


def normalize(paths: list[str]) -> int:
    listing = subprocess.check_output(["git", "ls-files", "--stage", "-z", "--", *paths])
    count = 0
    for entry in listing.decode("utf-8", "surrogateescape").split("\0"):
        if not entry:
            continue
        metadata, path = entry.split("\t", 1)
        if not os.path.lexists(path):
            continue
        seconds = stamp(metadata.split()[1])
        os.utime(path, (seconds, seconds), follow_symlinks=False)
        count += 1
    return count


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("usage: normalize-source-mtimes.py PATH...")
    print(f"Set {normalize(sys.argv[1:])} modification times from file contents")
