#!/usr/bin/env python3

from __future__ import annotations

import json
import os
import shutil
import stat
import subprocess
import sys
from pathlib import Path

CACHE = Path(".ci/source-packages")
ANCHORS = ("/.ci/source-packages/", "/SourcePackages/")
LOCAL_PACKAGES = "/Packages/"


def main_checkout(repo: Path) -> Path | None:
    result = subprocess.run(
        ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
        cwd=repo,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        return None
    return Path(result.stdout.strip()).parent


def real_cache(directory: Path) -> Path | None:
    if directory.is_dir() and not directory.is_symlink() and (directory / "workspace-state.json").is_file():
        return directory
    return None


def clone(source: Path, destination: Path) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    staging = destination.with_name(f"{destination.name}.staging-{os.getpid()}")
    shutil.rmtree(staging, ignore_errors=True)
    subprocess.run(["cp", "-cR", str(source), str(staging)], check=True)
    if destination.is_symlink() or destination.is_file():
        destination.unlink()
    elif destination.exists():
        shutil.rmtree(staging)
        return
    staging.rename(destination)


def rebase(value: str, repo: Path, cache: Path) -> str:
    if not value.startswith("/"):
        return value
    for anchor in ANCHORS:
        index = value.rfind(anchor)
        if index >= 0:
            return str(cache / value[index + len(anchor):])
    index = value.find(LOCAL_PACKAGES)
    if index >= 0:
        return str(repo / "Packages" / value[index + len(LOCAL_PACKAGES):])
    return value


def rebased(node: object, repo: Path, cache: Path) -> object:
    if isinstance(node, dict):
        return {key: rebased(value, repo, cache) for key, value in node.items()}
    if isinstance(node, list):
        return [rebased(value, repo, cache) for value in node]
    if isinstance(node, str):
        return rebase(node, repo, cache)
    return node


def rewrite_state(repo: Path, cache: Path) -> bool:
    state_path = cache / "workspace-state.json"
    if not state_path.is_file():
        return False
    state = json.loads(state_path.read_text())
    updated = rebased(state, repo, cache)
    if updated == state:
        return False
    state_path.write_text(json.dumps(updated, indent=2) + "\n")
    return True


def rewrite_alternates(cache: Path) -> int:
    changed = 0
    for alternates in (cache / "checkouts").glob("*/.git/objects/info/alternates"):
        lines = alternates.read_text().splitlines()
        updated = [rebase(line, cache, cache) for line in lines]
        if updated != lines:
            mode = alternates.stat().st_mode
            alternates.chmod(mode | stat.S_IWUSR)
            alternates.write_text("\n".join(updated) + "\n")
            alternates.chmod(mode)
            changed += 1
    return changed


def main() -> int:
    repo = Path.cwd().resolve()
    cache = repo / CACHE
    if cache.is_symlink() or not cache.exists():
        source = real_cache(cache.resolve()) if cache.is_symlink() else None
        checkout = main_checkout(repo)
        if source is None and checkout is not None and checkout != repo:
            source = real_cache(checkout / CACHE)
        if source is None:
            if cache.is_symlink():
                cache.unlink()
            print("source-packages: no local copy to clone; xcodebuild will resolve packages", file=sys.stderr)
            return 0
        clone(source, cache)
        print(f"source-packages: cloned {source} into {CACHE}", file=sys.stderr)
    elif real_cache(cache) is None:
        return 0
    if rewrite_state(repo, cache):
        print(f"source-packages: pointed {CACHE}/workspace-state.json at this checkout", file=sys.stderr)
    alternates = rewrite_alternates(cache)
    if alternates:
        print(f"source-packages: pointed {alternates} checkout(s) at this checkout's repositories", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
