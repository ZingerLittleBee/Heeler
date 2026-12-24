#!/usr/bin/env python3
"""Cut and reconcile immutable TestFlight candidates; never publish to the store."""

from __future__ import annotations

import argparse
import base64
import contextlib
from dataclasses import asdict, dataclass, field
from datetime import datetime, UTC
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile

from app_store_connect import AppStoreConnect, AppleError, GroupBuild, Inventory


ROOT = Path(__file__).resolve().parent.parent
VERSION_PATTERN = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"
TAG_PATTERN = re.compile(rf"builds/({VERSION_PATTERN})/([1-9][0-9]*)")
VERSION_FILES = ("project.yml", "Heeler.xcodeproj/project.pbxproj")
BUNDLE_ID = "dev.bybee.heeler"
CI_FULL_WORKFLOW = "ci-full.yml"
GITHUB = "github"
XCODE_CLOUD = "xcode-cloud"
CLOUD_WORKFLOW = "TestFlight"
CLOUD_XCCONFIG = "ci_scripts/testflight.xcconfig"
CLOUD_GENERATED_XCCONFIG = "ci_scripts/testflight.generated.xcconfig"
CLOUD_TAG_WAIT = 300
CLOUD_OBSERVATIONS = 20


class ReleaseError(Exception):
    pass


def run(*args: str, input: str | None = None) -> str:
    result = subprocess.run(args, input=input, text=True, capture_output=True)
    if result.returncode:
        raise ReleaseError(f"{' '.join(args[:2])} failed: {result.stderr.strip() or result.stdout.strip()}")
    return result.stdout.strip()


def file_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def macho_uuids(path: Path) -> list[str]:
    found = re.findall(r"UUID: ([0-9A-Fa-f-]{36}) \(([^)]+)\)", run("xcrun", "dwarfdump", "--uuid", str(path)))
    if not found:
        raise ReleaseError(f"No Mach-O UUIDs in {path.name}")
    return sorted(f"{uuid.upper()} ({arch})" for uuid, arch in found)


def package_symbols(archive: Path, ipa: Path, destination: Path) -> dict[str, list[str]]:
    root = archive / "dSYMs"
    bundles = sorted(root.glob("*.dSYM"))
    if not bundles:
        raise ReleaseError("Archive has no dSYM bundles")
    files = []
    identities = {}
    for bundle in bundles:
        if bundle.is_symlink() or not (bundle / "Contents/Info.plist").is_file():
            raise ReleaseError(f"Invalid dSYM bundle: {bundle.name}")
        for path in sorted(bundle.rglob("*")):
            if path.is_symlink():
                raise ReleaseError("Refusing symlinks in public dSYM assets")
            if not path.is_file():
                continue
            relative = path.relative_to(bundle).as_posix()
            dwarf = path.parent == bundle / "Contents/Resources/DWARF"
            if not (relative == "Contents/Info.plist" or dwarf or
                    (relative.startswith("Contents/Resources/Relocations/") and path.suffix == ".yml")):
                raise ReleaseError(f"Unexpected file in public dSYM bundle: {relative}")
            files.append(path)
            if dwarf:
                identities[path.relative_to(root).as_posix()] = macho_uuids(path)
        if not any(name.startswith(bundle.name + "/") for name in identities):
            raise ReleaseError(f"No DWARF symbols in {bundle.name}")
    available = {uuid for uuids in identities.values() for uuid in uuids}
    # Validate the exported binary, not only the pre-export archive. Export may
    # thin architectures; every shipped app/extension UUID must have symbols.
    with zipfile.ZipFile(ipa) as package, tempfile.TemporaryDirectory() as directory:
        plists = [name for name in package.namelist() if name.startswith("Payload/")
                  and name.endswith((".app/Info.plist", ".appex/Info.plist"))]
        if not plists:
            raise ReleaseError("IPA contains no app bundles")
        for name in plists:
            executable = plistlib.loads(package.read(name))["CFBundleExecutable"]
            if not executable or Path(executable).name != executable:
                raise ReleaseError("Invalid bundle executable name")
            binary = Path(directory) / "binary"
            with package.open(name.removesuffix("Info.plist") + executable) as source, binary.open("wb") as target:
                shutil.copyfileobj(source, target)
            if not set(macho_uuids(binary)) <= available:
                raise ReleaseError(f"Missing matching dSYM UUIDs for {executable}")
    # Deterministic ZIP metadata lets retries reuse identical symbol bundles.
    # Only reviewed dSYM contents are included, never the archive or IPA.
    with zipfile.ZipFile(destination, "w", compression=zipfile.ZIP_DEFLATED) as package:
        for path in files:
            info = zipfile.ZipInfo("dSYMs/" + path.relative_to(root).as_posix())
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o100644 << 16
            with path.open("rb") as source, package.open(info, "w") as target:
                shutil.copyfileobj(source, target)
    return identities


def check_symbols() -> None:
    identities = package_symbols(Path(os.environ["ARCHIVE"]), Path(os.environ["IPA"]), Path(os.environ["DSYM_ZIP"]))
    print(json.dumps(identities, indent=2))


def flag(name: str) -> bool:
    value = os.environ.get(name, "")
    if value not in ("", "0", "1"):
        raise ReleaseError(f"{name} must be 0 or 1")
    return value == "1"


def confirm() -> bool:
    if flag("DRY_RUN"):
        print("DRY_RUN=1: no commit, tag, push, dispatch, or upload.")
        return False
    if not flag("YES"):
        try:
            with open("/dev/tty", "r+") as terminal:
                terminal.write("Proceed? [y/N] ")
                terminal.flush()
                answer = terminal.readline().strip().lower()
        except OSError as error:
            raise ReleaseError("No terminal; review DRY_RUN=1, then use YES=1") from error
        if answer not in ("y", "yes"):
            raise ReleaseError("Aborted")
    return True


def version_tuple(value: str) -> tuple[int, ...]:
    if not re.fullmatch(VERSION_PATTERN, value):
        raise ReleaseError(f"VERSION must be numeric X.Y.Z, got {value!r}")
    return tuple(map(int, value.split(".")))


def versions(ref: str | None = None) -> tuple[str, int]:
    values = []
    for name in VERSION_FILES:
        text = run("git", "show", f"{ref}:{name}") if ref else Path(name).read_text()
        separator, end = (r': "', '"') if name.endswith("yml") else (r" = ", ";")
        fields = []
        for key in ("MARKETING_VERSION", "CURRENT_PROJECT_VERSION"):
            found = re.findall(rf"(?m)^\s*{key}{separator}([^\n]+){end}$", text)
            if not found or len(set(found)) != 1:
                raise ReleaseError(f"{name}: {key} must agree in every target")
            fields.append(found)
        if len(fields[0]) != len(fields[1]):
            raise ReleaseError(f"{name}: version/build target counts differ")
        version, build = fields[0][0], fields[1][0]
        version_tuple(version)
        if not re.fullmatch(r"[1-9][0-9]*", build):
            raise ReleaseError("CURRENT_PROJECT_VERSION must be a positive integer")
        values.append((version, int(build)))
    if values[0] != values[1]:
        raise ReleaseError("Committed Xcode project disagrees with project.yml; regenerate it")
    return values[0]


@dataclass(frozen=True)
class Candidate:
    tag: str
    version: str
    build: int
    source: str
    plugin: str
    bundle_id: str = BUNDLE_ID
    platform: str = "IOS"
    builder: str = GITHUB
    run: str = ""


def stored(value) -> dict:
    data = asdict(value)
    candidate = data.get("candidate", data)
    if candidate["builder"] == GITHUB:
        del candidate["builder"], candidate["run"]
    return data


def remote_tags() -> dict[str, str]:
    refs = dict(line.split()[::-1] for line in run("git", "ls-remote", "--tags", "origin", "refs/tags/builds/*").splitlines())
    tags = {}
    numbers = set()
    for ref in refs:
        tag = ref.removeprefix("refs/tags/")
        match = TAG_PATTERN.fullmatch(tag)
        if not match:
            continue
        if int(match[2]) in numbers:
            raise ReleaseError("Remote build tags reuse a global build number")
        numbers.add(int(match[2]))
        if ref + "^{}" not in refs:
            raise ReleaseError(f"{tag} is not annotated")
        tags[tag] = refs[ref + "^{}"]
    return tags


def latest_tag(tags: dict[str, str]) -> str:
    return max(tags, key=lambda tag: int(tag.rsplit("/", 1)[1]), default="")


class GitHub:
    def __init__(self):
        remote = run("git", "remote", "get-url", "origin")
        self.repo = run("gh", "repo", "view", remote, "--json", "nameWithOwner", "--jq", ".nameWithOwner")

    def api(self, path: str, body: dict | None = None, method: str = "GET", missing=False):
        args = ["gh", "api", "--method", method]
        if body is not None:
            args += ["--input", "-"]
        args += [f"repos/{self.repo}/{path}"]
        result = subprocess.run(args, input=json.dumps(body) if body is not None else None,
                                text=True, capture_output=True)
        if missing and result.returncode and "HTTP 404" in result.stderr:
            return None
        if result.returncode:
            raise ReleaseError(f"GitHub request failed: {result.stderr.strip()}")
        return json.loads(result.stdout) if result.stdout.strip() else None

    def release(self, tag: str):
        # The tag endpoint only finds published releases. Checkpoints are
        # drafts, visible only to collaborators, so use the paginated list.
        page = 1
        while True:
            releases = self.api(f"releases?per_page=100&page={page}")
            for release in releases:
                if release["tag_name"] == tag:
                    return release
            if len(releases) < 100:
                return None
            page += 1

    def has_asset(self, release: dict, name: str, sha256: str) -> bool:
        assets = [asset for asset in release.get("assets", []) if asset["name"] == name]
        if not assets:
            return False
        if len(assets) != 1 or assets[0]["state"] != "uploaded":
            raise ReleaseError(f"Incomplete or conflicting asset: {name}; reconcile without replacing it")
        asset = assets[0]
        digest = asset.get("digest")
        if digest is None:
            # GitHub permits a null digest. Stream the download instead of
            # trusting its filename/size or loading a large ZIP into memory.
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "asset"
                with path.open("wb") as handle:
                    result = subprocess.run(["gh", "api", "-H", "Accept: application/octet-stream",
                                             f"repos/{self.repo}/releases/assets/{asset['id']}"],
                                            stdout=handle, stderr=subprocess.PIPE)
                if result.returncode:
                    raise ReleaseError(f"Cannot verify retained asset: {name}")
                digest = "sha256:" + file_sha256(path)
        if digest != "sha256:" + sha256:
            raise ReleaseError(f"Asset digest conflicts with the checkpoint: {name}")
        return True


RECORD_MARKER = "<!-- heeler-build-record:v1 -->"
# The record folds above the notes. Older records, such as 0.1.17 (40)'s,
# have no <details> wrapper.
RECORD_BODY = re.compile(re.escape(RECORD_MARKER)
                         + r"\n(?:<details><summary>Build record</summary>\n\n)?```json\n(.+?)\n```", re.S)


@dataclass
class BuildRecord:
    candidate: Candidate
    state: str
    run_id: str
    run_attempt: str
    observed_at: str
    ipa_sha256: str = ""
    toolchain: str = ""
    apple_build_id: str = ""
    apple_processing_state: str = ""
    dsym_asset: str = ""
    dsym_sha256: str = ""
    dsym_uuids: dict[str, list[str]] = field(default_factory=dict)

    @classmethod
    def read(cls, release: dict) -> BuildRecord:
        # Saving a release on github.com rewrites its body with CRLF endings.
        match = RECORD_BODY.match((release.get("body") or "").replace("\r\n", "\n"))
        if not match:
            raise ReleaseError("Missing build checkpoint; reconcile before retrying")
        try:
            data = json.loads(match[1])
            data["candidate"] = Candidate(**data["candidate"])
            record = cls(**data)
        except (KeyError, TypeError, ValueError) as error:
            raise ReleaseError("Invalid build checkpoint") from error
        if record.state not in ("reserved", "prepared", "upload_started", "processing", "valid", "rejected"):
            raise ReleaseError("Unknown checkpoint state")
        return record

    def has_manifest(self, github: GitHub, release: dict) -> bool:
        assets = [asset for asset in release.get("assets", []) if asset["name"] == "build-manifest.json"]
        if not assets:
            return False
        if len(assets) != 1:
            raise ReleaseError("Conflicting build manifests; reconcile the record")
        manifest = json.loads(run("gh", "api", "-H", "Accept: application/octet-stream",
                                  f"repos/{github.repo}/releases/assets/{assets[0]['id']}"))
        if manifest != stored(self):
            raise ReleaseError("Build manifest conflicts with the checkpoint; preserve it and reconcile")
        return True

    def has_symbols(self, github: GitHub, release: dict) -> bool:
        return bool(self.dsym_asset and self.dsym_sha256 and self.dsym_uuids
                    and github.has_asset(release, self.dsym_asset, self.dsym_sha256))

    def save(self, github: GitHub, release: dict | None) -> dict:
        notes = build_notes(run("git", "show", f"{self.candidate.source}:CHANGELOG.md"), self.candidate.version)
        notes = run(sys.executable, "scripts/format-release-notes.py", input=notes)
        body = (f"{RECORD_MARKER}\n<details><summary>Build record</summary>\n\n```json\n"
                + json.dumps(stored(self), indent=2) + "\n```\n\n</details>\n\n" + notes)
        payload = {"tag_name": self.candidate.tag, "name": f"{self.candidate.version} ({self.candidate.build}) - TestFlight",
                   "body": body, "draft": True if release is None else release["draft"],
                   "prerelease": True, "make_latest": "false"}
        if release is None:
            return github.api("releases", payload, "POST")
        return github.api(f"releases/{release['id']}", payload, "PATCH")


# release.yml's first job. Every later job needs it, and it succeeds only
# after saving the checkpoint.
CANDIDATE_JOB = "Resolve the candidate"


def unreserved_problem(github: GitHub, tag: str, source: str) -> str | None:
    """Why a tag without a checkpoint is unresolved, or None when it is void.

    A rerun refuses to create a missing checkpoint and the tag cannot be pushed
    again, so once the tag's push run has ended without its candidate job ever
    succeeding, no job can reserve or upload that build.
    """
    runs = [workflow_run for workflow_run in github.api(
        f"actions/workflows/release.yml/runs?event=push&head_sha={source}&per_page=100")["workflow_runs"]
        if workflow_run["head_branch"] == tag and workflow_run["head_sha"] == source]
    if not runs:
        return "no checkpoint or workflow yet"
    if len(runs) != 1:
        return "no checkpoint, several workflow runs; reconcile them"
    if runs[0]["status"] != "completed":
        return "no checkpoint, workflow still active"
    page = github.api(f"actions/runs/{runs[0]['id']}/jobs?filter=all&per_page=100")
    jobs = page["jobs"]
    if page["total_count"] != len(jobs):
        return "no checkpoint, too many jobs to inspect; reconcile them"
    if any(job["name"] == CANDIDATE_JOB and job["conclusion"] == "success" for job in jobs):
        return "no checkpoint although the candidate job succeeded; reconcile it"
    if any(job["name"] != CANDIDATE_JOB and job["conclusion"] != "skipped" for job in jobs):
        return "no checkpoint although later jobs ran; reconcile it"
    return None


def tag_builder(tag: str) -> tuple[str, str]:
    ref = f"refs/tags/{tag}"
    run("git", "fetch", "--quiet", "origin", f"+{ref}:{ref}")
    try:
        annotation = json.loads(run("git", "cat-file", "-p", ref).split("\n\n", 1)[1])
        return annotation.get("builder", GITHUB), annotation.get("run", "")
    except (IndexError, ValueError, AttributeError):
        return GITHUB, ""


def team_api() -> AppStoreConnect:
    return AppStoreConnect() if os.environ.get("CI") else local_apple()


def cloud_unreserved_problem(run_id: str) -> str | None:
    found = team_api().cloud_run(run_id) if run_id else None
    return None if found is None or found.finished else "no checkpoint, Xcode Cloud build still active"


@dataclass(frozen=True)
class RunState:
    source: str
    finished: bool
    stopped: bool
    succeeded: bool
    event: str
    summary: str


def run_state(github: GitHub, record: BuildRecord) -> RunState:
    candidate = record.candidate
    if candidate.builder == XCODE_CLOUD:
        found = team_api().cloud_run(record.run_id)
        if found is None:
            return RunState(candidate.source, True, True, False, XCODE_CLOUD, "expired")
        return RunState(found.commit or candidate.source, found.finished, found.finished,
                        found.completion == "SUCCEEDED", XCODE_CLOUD, f"{found.progress} / {found.completion or None}")
    workflow_run = github.api(f"actions/runs/{record.run_id}")
    conclusion = workflow_run.get("conclusion")
    return RunState(workflow_run["head_sha"], workflow_run["status"] == "completed",
                    conclusion in ("failure", "cancelled", "timed_out", "startup_failure"), conclusion == "success",
                    workflow_run.get("event", ""), f"{workflow_run['status']} / {conclusion}")


# GitHub's annotation on a job it never gave a runner, as when macOS arm64
# capacity runs out.
NO_RUNNER = "The job was not acquired by Runner"
# The push run and at most two automatic retries; later ones need a person.
AUTOMATIC_ATTEMPTS = 3


def runner_shortage_problem(github: GitHub, run_id: str, attempt: int) -> str | None:
    """Why an attempt's failure needs a person, or None when every failed job
    never got a runner."""
    page = github.api(f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")
    jobs = page["jobs"]
    if page["total_count"] != len(jobs):
        return "too many jobs to inspect"
    starved = False
    for job in jobs:
        if job["conclusion"] in ("success", "skipped"):
            continue
        if not job["steps"] and any(
                annotation["annotation_level"] == "failure" and annotation["message"].startswith(NO_RUNNER)
                for annotation in github.api(f"check-runs/{job['id']}/annotations")):
            starved = True
        else:
            return f"{job['name']} ended {job['conclusion']} for another reason"
    return None if starved else "every job got a runner"


def automatic_retry() -> None:
    """Release retry's job: rerun an attempt that failed only for lack of runners."""
    run_id, attempt = os.environ["RUN_ID"], int(os.environ["RUN_ATTEMPT"])
    if attempt >= AUTOMATIC_ATTEMPTS:
        print(f"Attempt {attempt} was the last automatic one; review it before make testflight-retry.")
        return
    github = GitHub()
    latest = github.api(f"actions/runs/{run_id}")["run_attempt"]
    if latest != attempt:
        print(f"Attempt {latest} has already started; nothing to retry.")
        return
    problem = runner_shortage_problem(github, run_id, attempt)
    if problem:
        print(f"No automatic retry: {problem}.")
        return
    status(retry=True, run_id=run_id)


def require_settled(github: GitHub, tags: dict[str, str]) -> None:
    for tag in sorted(tags, key=lambda value: int(value.rsplit("/", 1)[1]), reverse=True):
        release = github.release(tag)
        if release is None:
            builder, cloud_run = tag_builder(tag)
            problem = (cloud_unreserved_problem(cloud_run) if builder == XCODE_CLOUD
                       else unreserved_problem(github, tag, tags[tag]))
            if problem:
                raise ReleaseError(f"{tag} is unresolved ({problem})")
            # Void: it never reserved its number, so check the older tags.
            continue
        record = BuildRecord.read(release)
        if record.candidate.tag != tag or record.candidate.source != tags[tag]:
            raise ReleaseError("Checkpoint identity does not match the immutable tag")
        # Promoting the published record on github.com, to Latest or out of
        # prerelease, changes nothing about its upload.
        if (record.state == "valid" and not release["draft"]
                and record.has_manifest(github, release) and record.has_symbols(github, release)):
            # This upload passed the same predecessor gate. Its durable record
            # remains sufficient after GitHub expires the workflow run.
            return
        state = run_state(github, record)
        if state.source != tags[tag] or not state.finished:
            raise ReleaseError(f"{tag} is unresolved (workflow still active or identity mismatch)")
        before_upload_failure = record.state in ("reserved", "prepared") and state.stopped
        if not (before_upload_failure or record.state == "rejected"):
            raise ReleaseError(f"{tag} is unresolved ({record.state}); run make testflight-retry TAG={tag}")
        # A failed newer reservation must not hide an older uncertain upload.


def candidate_from_tag(tag: str) -> Candidate:
    match = TAG_PATTERN.fullmatch(tag)
    if not match:
        raise ReleaseError("TAG must be builds/X.Y.Z/N")
    ref = f"refs/tags/{tag}"
    # Forced: on a tag push, actions/checkout leaves a lightweight tag at the
    # commit, which a plain fetch refuses to replace, failing with no output.
    # The checks below still require the remote's annotated tag.
    run("git", "fetch", "--quiet", "origin", f"+{ref}:{ref}", "+refs/heads/main:refs/remotes/origin/main")
    if run("git", "cat-file", "-t", ref) != "tag":
        raise ReleaseError("Build tag must be annotated")
    source = run("git", "rev-parse", ref + "^{commit}")
    run("git", "merge-base", "--is-ancestor", source, "origin/main")
    # The tag names the version and build. The archive sets both in every
    # target, whatever the source's project files say (ADR 0039).
    version, build = match[1], int(match[2])
    plugin_text = run("git", "show", f"{source}:plugin/herdr-plugin.toml")
    plugin = re.search(r'(?m)^version = "([^"]+)"$', plugin_text)
    if plugin is None:
        raise ReleaseError("Candidate has no plugin version")
    annotation = json.loads(run("git", "cat-file", "-p", ref).split("\n\n", 1)[1])
    if not isinstance(annotation, dict):
        raise ReleaseError("Tag and annotation disagree")
    candidate = Candidate(tag, version, build, source, plugin[1],
                          builder=annotation.get("builder", GITHUB), run=annotation.get("run", ""))
    if (candidate.builder not in (GITHUB, XCODE_CLOUD) or (candidate.builder == XCODE_CLOUD) != bool(candidate.run)
            or annotation != stored(candidate)):
        raise ReleaseError("Tag and annotation disagree")
    if remote_tags().get(tag) != source:
        raise ReleaseError("Remote tag identity changed")
    return candidate


def output(**values) -> None:
    for key, value in values.items():
        print(f"{key}={value}")
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a") as handle:
            for key, value in values.items():
                handle.write(f"{key}={value}\n")


def initialize() -> None:
    if os.environ.get("GITHUB_EVENT_NAME") != "push":
        if os.environ.get("GITHUB_REF") != "refs/heads/main":
            raise ReleaseError("Rehearsals run from main only")
        version = os.environ.get("VERSION", "")
        version_tuple(version)
        _, floor, build = next_build(latest_tag(remote_tags()))
        if version_tuple(version) < version_tuple(floor):
            raise ReleaseError("Rehearsal VERSION cannot decrease")
        output(mode="rehearsal", version=version, build=build)
        return
    candidate = candidate_from_tag(os.environ.get("GITHUB_REF_NAME", ""))
    if candidate.source != os.environ.get("GITHUB_SHA") or candidate.source != run("git", "rev-parse", "HEAD"):
        raise ReleaseError("Workflow checkout does not match the candidate")
    if candidate.builder != GITHUB:
        print(f"{candidate.tag} belongs to {candidate.builder}; nothing to build here.")
        output(mode="external")
        return
    github = GitHub()
    release = github.release(candidate.tag)
    if release is None:
        if os.environ.get("GITHUB_RUN_ATTEMPT") != "1":
            raise ReleaseError("Missing checkpoint on a rerun; reconcile original run evidence")
        BuildRecord(candidate, "reserved", os.environ["GITHUB_RUN_ID"], "1", "").save(github, None)
    elif BuildRecord.read(release).candidate != candidate:
        raise ReleaseError("Existing checkpoint identifies different source")
    output(mode="candidate", tag=candidate.tag, version=candidate.version, build=candidate.build)


def context() -> tuple[GitHub, dict, BuildRecord]:
    if in_cloud():
        return cloud_context()
    if os.environ.get("GITHUB_EVENT_NAME") != "push":
        raise ReleaseError("Only a build-tag push can authorize candidate side effects")
    candidate = candidate_from_tag(os.environ.get("GITHUB_REF_NAME", ""))
    if candidate.source != os.environ.get("GITHUB_SHA") or candidate.source != run("git", "rev-parse", "HEAD"):
        raise ReleaseError("Checkout does not match the candidate")
    if candidate.builder != GITHUB:
        raise ReleaseError(f"This candidate belongs to {candidate.builder}")
    github = GitHub()
    release = github.release(candidate.tag)
    if release is None:
        raise ReleaseError("Missing checkpoint; reconcile original run evidence")
    record = BuildRecord.read(release)
    if record.candidate != candidate or record.run_id != os.environ.get("GITHUB_RUN_ID"):
        raise ReleaseError("Checkpoint source or workflow run mismatch")
    return github, release, record


def check_unused(github: GitHub, candidate: Candidate, inventory: Inventory) -> None:
    if inventory.selected:
        raise ReleaseError("Apple already has this build without a matching upload checkpoint; reconcile it")
    if inventory.highest_number >= candidate.build:
        raise ReleaseError("Apple build counter is ahead of this candidate; reconcile the global floor")
    if inventory.closed:
        raise ReleaseError("Apple has closed this marketing version; choose the next VERSION explicitly")
    tags = remote_tags()
    if latest_tag(tags) != candidate.tag:
        raise ReleaseError("A newer candidate is reserved; an older tag cannot start an upload")
    # The workflow's app-wide concurrency lock, unlike the local cutter, spans
    # this check and upload. Earlier retries cannot change state in between.
    require_settled(github, {tag: source for tag, source in tags.items() if tag != candidate.tag})


def plan() -> None:
    apple = AppStoreConnect()
    if os.environ.get("MODE") == "rehearsal":
        if os.environ.get("GITHUB_EVENT_NAME") != "workflow_dispatch" or os.environ.get("GITHUB_REF") != "refs/heads/main":
            raise ReleaseError("Rehearsals run from main only")
        inventory = apple.inventory(BUNDLE_ID, os.environ["VERSION"], int(os.environ["BUILD"]))
        if inventory.selected or inventory.highest_number >= int(os.environ["BUILD"]) or inventory.closed:
            raise ReleaseError("Rehearsal identity is unavailable; reconcile Apple inventory first")
        output(action="archive")
        return
    github, _, record = context()
    candidate = record.candidate
    inventory = apple.inventory(candidate.bundle_id, candidate.version, candidate.build)
    if record.state == "rejected":
        raise ReleaseError("Apple rejected this binary; create a new candidate")
    if record.state in ("upload_started", "processing", "valid"):
        output(action="observe")
    else:
        check_unused(github, candidate, inventory)
        output(action="archive")


def upload() -> None:
    github, release, record = context()
    if record.state not in ("reserved", "prepared"):
        raise ReleaseError("Upload was already attempted; observe Apple, never upload again")
    candidate = record.candidate
    apple = AppStoreConnect()
    check_unused(github, candidate, apple.inventory(candidate.bundle_id, candidate.version, candidate.build))
    ipa = Path(os.environ["IPA"])
    record.ipa_sha256 = file_sha256(ipa)
    record.toolchain = run("xcodebuild", "-version")
    record.run_attempt = "1" if in_cloud() else os.environ["GITHUB_RUN_ATTEMPT"]
    with tempfile.TemporaryDirectory() as directory:
        symbols = Path(directory) / "dSYMs.zip"
        record.dsym_uuids = package_symbols(Path(os.environ["ARCHIVE"]), ipa, symbols)
        record.dsym_sha256 = file_sha256(symbols)
        record.dsym_asset = f"Heeler-{candidate.version}-{candidate.build}-dSYMs-{record.dsym_sha256}.zip"
        symbols = symbols.rename(symbols.with_name(record.dsym_asset))
        record.state = "prepared"
        release = record.save(github, release)
        if not record.has_symbols(github, release):
            run("gh", "release", "upload", candidate.tag, str(symbols), "--repo", github.repo)
            release = github.release(candidate.tag)
        if release is None or not record.has_symbols(github, release):
            raise ReleaseError("dSYM retention is unresolved; no Apple upload is authorized")
    check_unused(github, candidate, apple.inventory(candidate.bundle_id, candidate.version, candidate.build))
    # Persist BEFORE starting the external side effect. A lost response, runner
    # cancellation, or failed checkpoint write must never authorize re-upload.
    record.state = "upload_started"
    release = record.save(github, release)
    try:
        run("xcrun", "altool", "--upload-app", "-f", str(ipa), "-t", "ios",
            "--apiKey", os.environ["ASC_API_KEY_ID"], "--apiIssuer", os.environ["ASC_API_ISSUER_ID"])
    except ReleaseError as error:
        raise ReleaseError(f"Upload outcome is unknown; retry observation only. {error}") from error
    record.state = "processing"
    record.save(github, release)


def observe(found=None, apple: AppStoreConnect | None = None, attempts: int = 30) -> None:
    github, release, record = found or context()
    if record.state not in ("upload_started", "processing", "valid"):
        raise ReleaseError("No upload checkpoint to observe")
    if record.state == "valid":
        print("Apple processing was already recorded as valid; preserve the original observation.")
        return
    candidate = record.candidate
    apple = apple or AppStoreConnect()
    for attempt in range(attempts):
        inventory = apple.inventory(candidate.bundle_id, candidate.version, candidate.build)
        build = inventory.selected
        if build:
            if record.apple_build_id and record.apple_build_id != build.id:
                raise ReleaseError("Apple build ID changed; reconcile before proceeding")
            record.apple_build_id = build.id
            record.apple_processing_state = build.state
            record.observed_at = datetime.now(UTC).isoformat()
            if build.state == "VALID":
                record.state = "valid"
            elif build.state in ("FAILED", "INVALID"):
                record.state = "rejected"
            else:
                record.state = "processing"
            release = record.save(github, release)
            if record.state == "valid":
                print(f"Apple processed {candidate.version} ({candidate.build}); tester distribution may still be pending.")
                return
            if record.state == "rejected":
                raise ReleaseError("Apple processing rejected this binary; fix it in a new numbered candidate")
        if attempt < attempts - 1:
            time.sleep(30)
    raise ReleaseError("Apple visibility/processing is unresolved; keep the reservation and retry observation only")


def publish_record(found=None) -> None:
    github, release, record = found or context()
    if record.state != "valid" or not record.apple_build_id or not record.ipa_sha256:
        raise ReleaseError("Only a processed build with upload provenance can have a public record")
    if not record.has_symbols(github, release):
        raise ReleaseError("Missing retained dSYM asset; restore the original symbols before publication")
    # Never replace an existing asset: a retry must preserve published evidence.
    # The matching symbols are already attached; never attach IPA/signing files.
    if not record.has_manifest(github, release):
        with tempfile.TemporaryDirectory() as directory:
            manifest = Path(directory) / "build-manifest.json"
            manifest.write_text(json.dumps(stored(record), indent=2) + "\n")
            run("gh", "release", "upload", record.candidate.tag, str(manifest), "--repo", github.repo)
        release = github.release(record.candidate.tag)
        if release is None or not record.has_manifest(github, release):
            raise ReleaseError("Manifest attachment is unresolved; retry record repair")
    release["draft"] = False
    release = record.save(github, release)
    if release["draft"] or not release["prerelease"]:
        raise ReleaseError("Build record was not published as a prerelease")
    print(f"Recorded {record.candidate.tag}; no App Store submission was made.")


def status(retry=False, run_id: str | None = None) -> None:
    candidate = candidate_from_tag(os.environ.get("TAG", ""))
    github = GitHub()
    release = github.release(candidate.tag)
    if release is None:
        raise ReleaseError("Reserved tag has no checkpoint; inspect its original workflow before reconciliation")
    record = BuildRecord.read(release)
    if record.candidate != candidate:
        raise ReleaseError("Checkpoint source mismatch")
    if run_id is not None and record.run_id != run_id:
        raise ReleaseError("Checkpoint names another workflow run")
    state = run_state(github, record)
    cloud = candidate.builder == XCODE_CLOUD
    if state.source != candidate.source or not (cloud or state.event == "push"):
        raise ReleaseError("Workflow source mismatch")
    print(json.dumps(stored(record), indent=2))
    print(f"Workflow: {state.summary}\n"
          f"Draft: {release['draft']}. This is recorded Apple processing state, not live App Store status.")
    if not retry:
        return
    if not state.finished:
        raise ReleaseError("Original workflow is still active; do not start a competing retry")
    if record.state == "rejected":
        raise ReleaseError("Rejected binary; create a new candidate")
    if (record.state == "valid" and not release["draft"] and (cloud or state.succeeded)
            and record.has_manifest(github, release) and record.has_symbols(github, release)):
        print("Candidate is already recorded; nothing to retry.")
        return
    if cloud:
        if record.state in ("reserved", "prepared"):
            raise ReleaseError("Xcode Cloud never builds a number twice; cut a new build with "
                               "make testflight BUILDER=xcode-cloud")
        print("Finish from this Mac: observe Apple and repair the record; no rebuild or upload.")
        if confirm():
            observe((github, release, record), local_apple())
            release = github.release(candidate.tag)
            publish_record((github, release, BuildRecord.read(release)))
        return
    if record.state in ("reserved", "prepared"):
        if latest_tag(remote_tags()) != candidate.tag:
            raise ReleaseError("A newer candidate is reserved; this retry cannot upload")
        print("Resume building the original tag; Apple is checked again before upload.")
    else:
        print("Resume Apple observation / record repair only; no rebuild or upload.")
    print(f"gh run rerun {record.run_id} --failed --repo {github.repo}")
    if confirm():
        run("gh", "run", "rerun", record.run_id, "--failed", "--repo", github.repo)


def chosen_builder() -> str:
    builder = os.environ.get("BUILDER", "") or GITHUB
    if builder not in (GITHUB, XCODE_CLOUD):
        raise ReleaseError(f"BUILDER must be {GITHUB} or {XCODE_CLOUD}")
    return builder


def check() -> None:
    if chosen_builder() == XCODE_CLOUD:
        rehearse_in_cloud()
        return
    version = os.environ.get("VERSION", "")
    version_tuple(version)
    github = GitHub()
    print(f"Rehearse signing and validation from origin/main for {version}; no tag or upload.\n"
          f"gh workflow run release.yml --ref main -f version={version} --repo {github.repo}")
    if confirm():
        run("gh", "workflow", "run", "release.yml", "--ref", "main", "-f", f"version={version}", "--repo", github.repo)


def rehearse_in_cloud() -> None:
    branch = run("git", "branch", "--show-current")
    if branch in ("", "main"):
        raise ReleaseError("Xcode Cloud rehearses a pushed branch other than main; its build of main waits for a build tag")
    run("git", "fetch", "--quiet", "origin", f"+refs/heads/{branch}:refs/remotes/origin/{branch}")
    source = run("git", "rev-parse", "HEAD")
    if run("git", "status", "--porcelain") or source != run("git", "rev-parse", f"origin/{branch}"):
        raise ReleaseError(f"Commit and push {branch} first; Xcode Cloud builds what origin has")
    apple = local_apple()
    workflow, repository = apple.cloud_workflow(apple.app_id(BUNDLE_ID, **apple.CLOUD), CLOUD_WORKFLOW)
    reference = apple.cloud_branch(repository, branch)
    print(f"Rehearse {branch} at {source[:12]} in the Xcode Cloud workflow {CLOUD_WORKFLOW!r}: archive, sign and "
          "validate; no tag, upload or record.")
    if confirm():
        print(f"Xcode Cloud build {apple.start_cloud_run(workflow, reference).number} started.")


def in_cloud() -> bool:
    return os.environ.get("CI_XCODE_CLOUD") == "TRUE"


def cloud_environment() -> None:
    if not in_cloud():
        raise ReleaseError("This command runs in Xcode Cloud")
    key = os.environ.get("ASC_API_KEY_P8", "")
    if key and "PRIVATE KEY" not in key:
        try:
            os.environ["ASC_API_KEY_P8"] = base64.b64decode("".join(key.split()), validate=True).decode()
        except ValueError:
            raise ReleaseError("ASC_API_KEY_P8 must be the .p8 file in base64") from None


def cloud_rehearsal() -> bool:
    branch = os.environ.get("CI_BRANCH") or os.environ.get("CI_GIT_REF", "").removeprefix("refs/heads/")
    return branch not in ("", "main")


def cloud_candidate(wait: int) -> Candidate:
    number = int(os.environ["CI_BUILD_NUMBER"])
    deadline = time.monotonic() + wait
    while True:
        tags = remote_tags()
        own = [tag for tag in tags if int(tag.rsplit("/", 1)[1]) == number]
        if own:
            break
        newest = latest_tag(tags)
        if newest and int(newest.rsplit("/", 1)[1]) > number:
            raise ReleaseError(f"Xcode Cloud numbered this build {number}, below {newest}; raise Next Build Number "
                               "in App Store Connect (Xcode Cloud, Settings, Build Number)")
        if time.monotonic() >= deadline:
            raise ReleaseError(f"No build tag names Xcode Cloud build {number}; start builds of main with "
                               "make testflight BUILDER=xcode-cloud")
        time.sleep(10)
    candidate = candidate_from_tag(own[0])
    if candidate.builder != XCODE_CLOUD or candidate.run != os.environ["CI_BUILD_ID"]:
        raise ReleaseError(f"{candidate.tag} names another build; raise Next Build Number in App Store Connect "
                           "(Xcode Cloud, Settings, Build Number)")
    if candidate.source != os.environ["CI_COMMIT"] or candidate.source != run("git", "rev-parse", "HEAD"):
        raise ReleaseError("Checkout does not match the candidate")
    return candidate


def cloud_identity() -> tuple[str, int, str, Candidate | None]:
    if not cloud_rehearsal():
        candidate = cloud_candidate(0)
        return candidate.version, candidate.build, candidate.source, candidate
    number = int(os.environ["CI_BUILD_NUMBER"])
    current, floor, _ = next_build(latest_tag(remote_tags()))
    version = current or floor
    if AppStoreConnect().inventory(BUNDLE_ID, version, number).closed:
        major, minor, patch = version_tuple(version)
        version = f"{major}.{minor}.{patch + 1}"
    return version, number, run("git", "rev-parse", "HEAD"), None


def cloud_context() -> tuple[GitHub, dict, BuildRecord]:
    candidate = cloud_candidate(0)
    github = GitHub()
    release = github.release(candidate.tag)
    if release is None:
        raise ReleaseError("Missing checkpoint; reconcile original run evidence")
    record = BuildRecord.read(release)
    if record.candidate != candidate or record.run_id != candidate.run:
        raise ReleaseError("Checkpoint source or workflow run mismatch")
    return github, release, record


def cloud_init() -> None:
    cloud_environment()
    if cloud_rehearsal():
        version, build, source, _ = cloud_identity()
        found = AppStoreConnect().cloud_run(os.environ["CI_BUILD_ID"])
        if found is None or found.number != build:
            raise ReleaseError("App Store Connect does not know this build by CI_BUILD_ID")
        GitHub().api("releases?per_page=1")
        print(f"Rehearsing {source[:12]} as {version} ({build}): no tag, upload or record.")
        return
    candidate = cloud_candidate(CLOUD_TAG_WAIT)
    github = GitHub()
    if github.release(candidate.tag) is not None:
        raise ReleaseError("This build already has a checkpoint; Xcode Cloud never builds a number twice")
    BuildRecord(candidate, "reserved", candidate.run, "1", "").save(github, None)
    check_unused(github, candidate,
                 AppStoreConnect().inventory(candidate.bundle_id, candidate.version, candidate.build))
    print(f"Reserved {candidate.tag} for this Xcode Cloud build.")


def cloud_configure() -> None:
    cloud_environment()
    version, build, source, _ = cloud_identity()
    configured = os.environ.get("XCODE_XCCONFIG_FILE", "")
    if not Path(configured).is_file() or not os.path.samefile(configured, CLOUD_XCCONFIG):
        raise ReleaseError(f"Set XCODE_XCCONFIG_FILE to {ROOT / CLOUD_XCCONFIG} on the Xcode Cloud workflow")
    Path(CLOUD_GENERATED_XCCONFIG).write_text(
        f"MARKETING_VERSION = {version}\nCURRENT_PROJECT_VERSION = {build}\nHEELER_SOURCE_REVISION = {source}\n")
    print(f"Archiving {version} ({build}) from {source[:12]}.")


@contextlib.contextmanager
def altool_key():
    with tempfile.TemporaryDirectory() as directory:
        key = Path(directory) / f"AuthKey_{os.environ['ASC_API_KEY_ID']}.p8"
        key.touch(mode=0o600)
        key.write_text(os.environ["ASC_API_KEY_P8"].strip() + "\n")
        os.environ["API_PRIVATE_KEYS_DIR"] = directory
        try:
            yield
        finally:
            del os.environ["API_PRIVATE_KEYS_DIR"]


def validate(ipa: Path) -> None:
    run("xcrun", "altool", "--validate-app", "-f", str(ipa), "-t", "ios",
        "--apiKey", os.environ["ASC_API_KEY_ID"], "--apiIssuer", os.environ["ASC_API_ISSUER_ID"])
    print(f"App Store Connect validated {ipa.name}.")


def cloud_upload() -> None:
    cloud_environment()
    if os.environ.get("CI_XCODEBUILD_EXIT_CODE") != "0":
        raise ReleaseError("The archive failed; nothing was uploaded")
    version, build, source, candidate = cloud_identity()
    exports = list(Path(os.environ["CI_APP_STORE_SIGNED_APP_PATH"]).rglob("*.ipa"))
    if len(exports) != 1:
        raise ReleaseError("Expected exactly one IPA in CI_APP_STORE_SIGNED_APP_PATH")
    ipa, archive = exports[0], Path(os.environ["CI_ARCHIVE_PATH"])
    print(run(sys.executable, "scripts/release-signing.py", "verify-ipa", str(ipa),
              "--version", version, "--build", str(build)))
    with zipfile.ZipFile(ipa) as package:
        revision = plistlib.loads(package.read("Payload/Heeler.app/Info.plist")).get("HeelerSourceRevision")
    if revision != source:
        raise ReleaseError(f"{CLOUD_XCCONFIG} did not reach the archive; check XCODE_XCCONFIG_FILE on the workflow")
    os.environ.update(ARCHIVE=str(archive), IPA=str(ipa))
    with altool_key():
        if candidate is None:
            inventory = AppStoreConnect().inventory(BUNDLE_ID, version, build)
            if inventory.selected or inventory.highest_number >= build:
                print(f"Skipped App Store Connect validation: Apple already has build {inventory.highest_number}.")
            else:
                validate(ipa)
            with tempfile.TemporaryDirectory() as directory:
                package_symbols(archive, ipa, Path(directory) / "dSYMs.zip")
            print(f"Rehearsed {version} ({build}); nothing was uploaded or recorded.")
            return
        validate(ipa)
        upload()
    observe(attempts=CLOUD_OBSERVATIONS)
    publish_record()


# External TestFlight testing. Locally the Team API key comes from the login
# Keychain: one generic password per variable, the .p8 base64-encoded.
KEYCHAIN_SERVICE = "heeler-app-store-connect"
EXTERNAL_GROUP = "Public Beta"
WHATS_NEW_LIMIT = 4000
SUBMITTED = ("WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW", "BETA_APPROVED", "READY_FOR_BETA_TESTING", "IN_BETA_TESTING")


def local_apple() -> AppStoreConnect:
    """A client with the Team API key from the environment or the Keychain. The
    key stays in this process, out of the git and gh children that follow."""
    credentials = {}
    for name in ("ASC_API_KEY_ID", "ASC_API_ISSUER_ID", "ASC_API_KEY_P8"):
        if os.environ.get(name):
            credentials[name] = os.environ[name]
            continue
        result = subprocess.run(["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-a", name, "-w"],
                                text=True, capture_output=True)
        if result.returncode:
            raise ReleaseError(f"No {name} in the Keychain item {KEYCHAIN_SERVICE}; see docs/guides/releasing.md")
        credentials[name] = result.stdout.strip()
    if not os.environ.get("ASC_API_KEY_P8"):
        try:
            credentials["ASC_API_KEY_P8"] = base64.b64decode(credentials["ASC_API_KEY_P8"], validate=True).decode()
        except ValueError:
            # The decoder's message can quote the key's bytes.
            raise ReleaseError(f"ASC_API_KEY_P8 in {KEYCHAIN_SERVICE} must be the .p8 file in base64") from None
    return AppStoreConnect(credentials)


def changelog_entries(text: str) -> list[tuple[str, str]]:
    """(category, entry) for every entry, each on one line. [Unreleased] counts:
    a build from that commit has those changes."""
    entries, category, entry = [], None, None
    for line in text.splitlines():
        if line.startswith("## "):
            category, entry = None, None
        elif line.startswith("### "):
            category, entry = line[4:].strip(), None
        elif category and line.startswith("- "):
            entry = [line[2:].strip()]
            entries.append((category, entry))
        elif entry is not None and line.startswith("  ") and line.strip():
            entry.append(line.strip())
        else:
            entry = None
    return [(category, " ".join(parts)) for category, parts in entries]


def external_source(previous: GroupBuild) -> str:
    """The commit a build in the external group was built from."""
    tag = f"builds/{previous.version}/{previous.number}"
    if tag in remote_tags():
        return candidate_from_tag(tag).source
    # Builds through 0.1.17 (38) came from v* release tags.
    legacy = f"refs/tags/v{previous.version}"
    try:
        run("git", "fetch", "--quiet", "origin", f"+{legacy}:{legacy}")
        source = run("git", "rev-parse", legacy + "^{commit}")
        if versions(source) == (previous.version, previous.number):
            return source
    except ReleaseError:
        pass
    raise ReleaseError(f"No source for {previous.version} ({previous.number}); pass SINCE=<commit>")


def beta_notes() -> None:
    """Changelog entries added since the build external testers have now."""
    candidate = candidate_from_tag(os.environ.get("TAG", ""))
    since = os.environ.get("SINCE", "")
    if since:
        source = run("git", "rev-parse", since + "^{commit}")
        print(f"Since {since} ({source[:8]})")
    else:
        apple = local_apple()
        app_id = apple.app_id(candidate.bundle_id, **apple.BETA)
        group = os.environ.get("GROUP") or EXTERNAL_GROUP
        previous = next((build for build in apple.group_builds(app_id, apple.external_group(app_id, group))
                         if (build.version, build.number) != (candidate.version, candidate.build)), None)
        if previous is None:
            raise ReleaseError(f"{group} has no earlier build; pass SINCE=<commit>")
        if version_tuple(previous.version) > version_tuple(candidate.version) or previous.number > candidate.build:
            raise ReleaseError(f"{group} already has a newer build, {previous.version} ({previous.number})")
        source = external_source(previous)
        print(f"{group} has {previous.version} ({previous.number}), built from {source[:8]}")
    try:
        run("git", "merge-base", "--is-ancestor", source, candidate.source)
    except ReleaseError:
        raise ReleaseError(f"{source[:8]} is not an ancestor of {candidate.tag}") from None
    before = set(changelog_entries(run("git", "show", f"{source}:CHANGELOG.md")))
    added = [entry for entry in changelog_entries(run("git", "show", f"{candidate.source}:CHANGELOG.md"))
             if entry not in before]
    print(f"Changelog entries new in {candidate.tag}:" if added else f"No changelog entries are new in {candidate.tag}.")
    for category in dict.fromkeys(category for category, _ in added):
        print(f"\n### {category}\n")
        for entry in (text for kind, text in added if kind == category):
            print(f"- {entry}")


def read_whats_new(path: str) -> str:
    if not path:
        raise ReleaseError("NOTES must name a text file with the What to Test notes")
    text = Path(path).read_text().strip()
    if not text:
        raise ReleaseError("NOTES is empty")
    if len(text) > WHATS_NEW_LIMIT:
        raise ReleaseError(f"NOTES is {len(text)} characters; What to Test allows {WHATS_NEW_LIMIT}")
    return text


def external_beta() -> None:
    """Set What to Test in every Test Information locale, add a processed build
    to the external group, and submit it for Beta App Review. Reruns change only
    what differs."""
    candidate = candidate_from_tag(os.environ.get("TAG", ""))
    notes = read_whats_new(os.environ.get("NOTES", ""))
    release = GitHub().release(candidate.tag)
    if release is None or BuildRecord.read(release).state != "valid":
        raise ReleaseError(f"{candidate.tag} has not reached TestFlight; check make release-status")
    apple = local_apple()
    app_id = apple.app_id(candidate.bundle_id, **apple.BETA)
    group = os.environ.get("GROUP") or EXTERNAL_GROUP
    group_id = apple.external_group(app_id, group)
    build = apple.beta_build(app_id, candidate.version, candidate.build)
    if build.processing_state != "VALID":
        raise ReleaseError(f"Apple reports {build.processing_state} for {candidate.tag}")
    if build.external_state != "READY_FOR_BETA_SUBMISSION" and build.external_state not in SUBMITTED:
        raise ReleaseError(f"External testing state is {build.external_state}; resolve it in App Store Connect")
    locales = apple.beta_locales(app_id)
    changed = [locale for locale in locales if build.whats_new.get(locale, ("", ""))[1] != notes]
    for locale in locales:
        action = ("update" if locale in build.whats_new else "create") if locale in changed else "unchanged"
        print(f"What to Test ({locale}): {action}")
    print(f"{group}: {'has the build' if group_id in build.groups else 'add the build'}")
    print("Beta App Review: " + ("submit" if build.external_state == "READY_FOR_BETA_SUBMISSION"
                                 else build.external_state))
    if not confirm():
        return
    for locale in changed:
        apple.set_whats_new(build, locale, notes)
    if group_id not in build.groups:
        apple.add_to_group(group_id, build.id)
    # Re-read: adding the build to a group may have submitted it already.
    state = apple.beta_build(app_id, candidate.version, candidate.build).external_state
    if state == "READY_FOR_BETA_SUBMISSION":
        apple.submit_for_review(build.id)
        state = "submitted for review"
    print(f"{candidate.tag} is in {group} ({state}).")


def notes_for(text: str, version: str) -> str:
    matches = list(re.finditer(rf"(?m)^## \[{re.escape(version)}\][^\n]*$", text))
    if len(matches) != 1:
        raise ReleaseError(f"CHANGELOG needs exactly one [{version}] section")
    rest = text[matches[0].end():]
    return re.split(r"(?m)^## ", rest, maxsplit=1)[0].strip()


def build_notes(text: str, version: str) -> str:
    """A build's cumulative notes: [Unreleased] folded into its version's
    section. The file itself is never rewritten for a build (ADR 0039)."""
    return notes_for(cut_notes(text, version), version)


def cut_notes(text: str, version: str) -> str:
    headings = list(re.finditer(r"(?m)^## \[([^\]]+)\]([^\n]*)$", text))
    if not headings or headings[0][1] != "Unreleased":
        raise ReleaseError("CHANGELOG must start with an [Unreleased] section")
    existing = [heading for heading in headings if heading[1] == version]
    if len(existing) > 1 or (existing and (existing[0] != headings[1] or existing[0][2].strip())):
        raise ReleaseError("Refusing to merge a historical, duplicate, or out-of-order version section")
    fresh = notes_for(text, "Unreleased")
    previous = notes_for(text, version) if existing else ""
    if not previous and not fresh:
        raise ReleaseError("A new version needs release notes")
    sections: dict[str, str] = {}
    for body in (previous, fresh):
        if not body:
            continue
        parts = re.split(r"(?m)^### (.+)\n", body + "\n")
        if parts[0].strip() or len(parts) == 1:
            raise ReleaseError("Release notes must use ### category headings")
        seen = set()
        for category, content in zip(parts[1::2], parts[2::2], strict=True):
            if category in seen:
                raise ReleaseError("Ambiguous duplicate release-note category")
            seen.add(category)
            old = sections.get(category, "")
            content = content.strip()
            if old and set(re.split(r"\n(?=- )", old)) & set(re.split(r"\n(?=- )", content)):
                raise ReleaseError("Ambiguous duplicate release note; reconcile it before cutting")
            sections[category] = "\n".join(part for part in (old, content) if part)
    stop = headings[2 if existing else 1].start() if len(headings) > (2 if existing else 1) else len(text)
    merged = "\n\n".join(f"### {category}\n\n{body}" for category, body in sections.items())
    return text[:headings[0].start()] + f"## [Unreleased]\n\n## [{version}]\n\n{merged}\n\n" + text[stop:]


def require_no_mentions(notes: str) -> None:
    prose = re.sub(r"(?ms)^(`{3,}|~{3,}).*?^\1[^\n]*$|`[^`\n]*`", "", notes)
    found = sorted(set(re.findall(r"(?<![A-Za-z0-9_/])@[A-Za-z0-9][A-Za-z0-9-]*", prose)))
    if found:
        raise ReleaseError(f"Release notes mention {', '.join(found)} outside backticks; GitHub would link the "
                           "release to those users and notify them")


def next_build(latest: str) -> tuple[str, str, int]:
    """The version a cut continues (the newest build tag's, empty before the
    first), the lowest version it may take, and the next build number. Builds
    cut before ADR 0039 committed their version and number, so the committed
    values stay floors."""
    committed, counter = versions()
    if not latest:
        return "", committed, counter + 1
    current = latest.split("/")[1]
    return current, current, max(counter, int(latest.rsplit("/", 1)[1])) + 1


def require_new_source(github: GitHub, latest: str, latest_source: str, source: str, version: str,
                       builder: str = GITHUB) -> None:
    """Refuse to spend a number on the source the newest build already has.

    A void tag or a rejected binary may be built again from the same commit."""
    if latest_source != source:
        return
    release = github.release(latest)
    if release is None:
        return
    record = BuildRecord.read(release)
    if record.state in ("reserved", "prepared"):
        if builder == record.candidate.builder == GITHUB:
            raise ReleaseError(f"main is still {latest}'s source, which failed before upload; "
                               f"run make testflight-retry TAG={latest} instead of spending a new number")
        return
    if record.state != "rejected" and record.candidate.version == version:
        raise ReleaseError(f"main is still {latest}'s source; merge a change or pass a new VERSION")


def require_folded(notes: str, latest: str, latest_source: str, version: str) -> None:
    """A new version's notes must not repeat what the newest build included."""
    previous = latest.split("/")[1]
    included = set(changelog_entries(build_notes(run("git", "show", f"{latest_source}:CHANGELOG.md"), previous)))
    carried = [entry for entry in changelog_entries(notes) if entry in included]
    if carried:
        raise ReleaseError(f"[Unreleased] still has {len(carried)} of {latest}'s entries; "
                           f"move them under ## [{previous}] before cutting {version}")


def merged_changes(since: str) -> list[tuple[str, str]]:
    changes = []
    log = run("git", "log", "--first-parent", "--format=%h%x1f%s%x1f%b%x1e", f"{since}..HEAD" if since else "HEAD")
    for record in filter(None, (item.strip("\n") for item in log.split("\x1e"))):
        commit, subject, body = record.split("\x1f")
        if merge := re.match(r"Merge pull request #([0-9]+) ", subject):
            changes.append((f"#{merge[1]}", next(filter(None, body.splitlines()), subject)))
        elif squash := re.fullmatch(r"(.+) \(#([0-9]+)\)", subject):
            changes.append((f"#{squash[2]}", squash[1]))
        else:
            changes.append((commit, subject))
    return changes


def check_changelog() -> None:
    run("git", "fetch", "--quiet", "origin", "+refs/heads/main:refs/remotes/origin/main")
    if run("git", "rev-list", "--count", "HEAD..origin/main") != "0":
        raise ReleaseError("HEAD is behind origin/main; update it before checking the changelog")
    tags = remote_tags()
    latest = latest_tag(tags)
    current, floor, _ = next_build(latest)
    version = os.environ.get("VERSION", "") or current
    if not version:
        raise ReleaseError("Pass VERSION=X.Y.Z for the first candidate")
    if version_tuple(version) < version_tuple(floor):
        raise ReleaseError("VERSION cannot decrease")
    since = latest_tag({tag: source for tag, source in tags.items() if tag.split("/")[1] != version})
    text = Path("CHANGELOG.md").read_text()
    cited = set(re.findall(r"#[0-9]+", text))
    missing = [(name, title) for name, title in merged_changes(tags.get(since, "")) if name not in cited]
    print(f"Merged since {since or 'the first commit'}, cited by no changelog entry: {len(missing)}")
    for name, title in missing:
        print(f"  {name} {title}")
    if latest:
        before = changelog_entries(build_notes(run("git", "show", f"{tags[latest]}:CHANGELOG.md"), current))
        kept = set(changelog_entries(text))
        gone = [entry for category, entry in before if (category, entry) not in kept]
        print(f"In {latest}'s notes, but removed or reworded since: {len(gone)}")
        for entry in gone:
            print(f"  {entry}")
    sys.stdout.flush()
    notes = build_notes(text, version)
    require_no_mentions(notes)
    if latest and version != current:
        require_folded(notes, latest, tags[latest], version)
    entries = changelog_entries(notes)
    counts = ", ".join(f"{sum(kind == category for kind, _ in entries)} {category}"
                       for category in dict.fromkeys(category for category, _ in entries))
    print(f"The changelog is ready for {version}: {counts}")


def require_green_ci(github: GitHub, source: str) -> None:
    raw = run(
        "gh", "run", "list",
        "--repo", github.repo,
        "--workflow", CI_FULL_WORKFLOW,
        "--branch", "main",
        "--commit", source,
        "--limit", "1",
        "--json", "databaseId,status,conclusion,headSha,url",
    )
    try:
        runs = json.loads(raw) if raw else []
    except ValueError as error:
        raise ReleaseError(f"Could not parse {CI_FULL_WORKFLOW} status from gh") from error
    if not isinstance(runs, list) or not runs:
        raise ReleaseError(
            f"No {CI_FULL_WORKFLOW} run found for main ({source[:12]}); "
            "run ci-full.yml first or pass --skip-ci-check (SKIP_CI_CHECK=1)"
        )
    latest = runs[0]
    if latest.get("headSha") and latest["headSha"] != source:
        raise ReleaseError(
            f"Latest {CI_FULL_WORKFLOW} run is for {latest['headSha'][:12]}, not {source[:12]}; "
            "run ci-full.yml first or pass --skip-ci-check (SKIP_CI_CHECK=1)"
        )
    status_value = latest.get("status") or "unknown"
    conclusion = latest.get("conclusion") or "none"
    detail = latest.get("url") or f"run {latest.get('databaseId', '?')}"
    if status_value != "completed":
        raise ReleaseError(
            f"Latest {CI_FULL_WORKFLOW} run for {source[:12]} is still {status_value} ({detail}); "
            "wait for it to pass or pass --skip-ci-check (SKIP_CI_CHECK=1)"
        )
    if conclusion != "success":
        raise ReleaseError(
            f"Latest {CI_FULL_WORKFLOW} run for {source[:12]} ended {conclusion} ({detail}); "
            "fix and rerun ci-full.yml or pass --skip-ci-check (SKIP_CI_CHECK=1)"
        )


def push_tag(tag: str, attempts: int) -> None:
    for attempt in range(attempts):
        try:
            run("git", "push", "origin", f"refs/tags/{tag}")
            return
        except ReleaseError as error:
            if attempt == attempts - 1:
                raise ReleaseError(f"{error}\nPush outcome may be unknown. Preserve the local tag and inspect "
                                   "the remote tags before retrying. Never force or reuse the number.") from error


def cloud_tag(apple: AppStoreConnect, started, version: str, floor: int, source: str) -> str:
    number = started.number
    print(f"Xcode Cloud started build {number}.")
    left = f"Build {number} gets no tag and stops by itself."
    taken = max(floor - 1, apple.inventory(BUNDLE_ID, version, number).highest_number)
    if number <= taken:
        raise ReleaseError(f"Xcode Cloud numbered this build {number}, but builds through {taken} exist. Set Next "
                           f"Build Number to {taken + 1} in App Store Connect (Xcode Cloud, Settings, Build Number) "
                           f"and cut again. {left}")
    if started.commit and started.commit != source:
        raise ReleaseError(f"Xcode Cloud is building {started.commit[:12]}, not {source[:12]}. {left}")
    tag = f"builds/{version}/{number}"
    if subprocess.run(["git", "show-ref", "--verify", "--quiet", f"refs/tags/{tag}"]).returncode == 0:
        raise ReleaseError(f"Local {tag} already exists; inspect it before proceeding. {left}")
    return tag


def cut(skip_ci_check: bool = False) -> None:
    if os.environ.get("BUILD"):
        raise ReleaseError("BUILD overrides are not supported; the command allocates the next build")
    builder = chosen_builder()
    for tool in ("git", "gh"):
        if not shutil.which(tool):
            raise ReleaseError(f"{tool} is required")
    run("gh", "auth", "status")
    if run("git", "status", "--porcelain"):
        raise ReleaseError("Working tree must be clean")
    if run("git", "branch", "--show-current") != "main":
        raise ReleaseError("Cut candidates from main")
    run("git", "fetch", "--quiet", "origin", "+refs/heads/main:refs/remotes/origin/main")
    source = run("git", "rev-parse", "HEAD")
    if source != run("git", "rev-parse", "origin/main"):
        raise ReleaseError("main differs from origin/main; reconcile it before cutting")
    tags = remote_tags()
    latest = latest_tag(tags)
    current, floor, build = next_build(latest)
    version = os.environ.get("VERSION", "") or current
    if not version:
        raise ReleaseError("Pass VERSION=X.Y.Z for the first candidate")
    if version_tuple(version) < version_tuple(floor):
        raise ReleaseError("VERSION cannot decrease")
    github = GitHub()
    if latest:
        require_settled(github, tags)
        require_new_source(github, latest, tags[latest], source, version, builder)
    if not (skip_ci_check or flag("SKIP_CI_CHECK")):
        require_green_ci(github, source)
    cloud = builder == XCODE_CLOUD
    tag = f"builds/{version}/{build}"
    if not cloud and subprocess.run(["git", "show-ref", "--verify", "--quiet", f"refs/tags/{tag}"]).returncode == 0:
        raise ReleaseError(f"Local {tag} already exists; inspect the previous push before proceeding")
    plugin = run("bash", "scripts/check-plugin-published.sh")
    notes = build_notes(Path("CHANGELOG.md").read_text(), version)
    require_no_mentions(notes)
    if latest and version != current:
        require_folded(notes, latest, tags[latest], version)
    if cloud:
        apple = local_apple()
        workflow, repository = apple.cloud_workflow(apple.app_id(BUNDLE_ID, **apple.CLOUD), CLOUD_WORKFLOW)
        reference = apple.cloud_branch(repository, "main")
        if apple.inventory(BUNDLE_ID, version, build).closed:
            raise ReleaseError("Apple has closed this marketing version; choose the next VERSION explicitly")
        print(f"TestFlight {version} (Xcode Cloud names the build, {build} or higher)\n"
              f"Start: Xcode Cloud workflow {CLOUD_WORKFLOW!r} on main at {source[:12]}\n"
              f"Tag: builds/{version}/<build>, pushed once Xcode Cloud names the build\nPlugin: {plugin}\n"
              f"Xcode Cloud archives it and uploads it. No tests run.\n\n" + notes)
    else:
        print(f"TestFlight {version} ({build})\nTag: {tag} on {source[:12]}, main\nPlugin: {plugin}\n"
              f"Push: git push origin refs/tags/{tag}\n"
              f"GitHub Actions archives it as {version} ({build}) and uploads it. No tests run.\n\n" + notes)
    if not confirm():
        return
    # The prompt may have been open while somebody retried the previous
    # candidate or cut another. Recheck before reserving the number.
    tags = remote_tags()
    if latest_tag(tags) != latest:
        raise ReleaseError("Another candidate was reserved meanwhile; cut again")
    if latest:
        require_settled(GitHub(), tags)
    if cloud:
        started = apple.start_cloud_run(workflow, reference)
        tag = cloud_tag(apple, started, version, build, source)
        candidate = Candidate(tag, version, started.number, source, plugin, builder=XCODE_CLOUD, run=started.id)
    else:
        candidate = Candidate(tag, version, build, source, plugin)
    run("git", "tag", "-a", tag, "-m", json.dumps(stored(candidate), sort_keys=True))
    push_tag(tag, 3 if cloud else 1)
    if cloud:
        print(f"Pushed {tag}; Xcode Cloud build {candidate.build} archives and uploads it. "
              "No App Store submission was made.")
    else:
        print(f"Pushed {tag}; follow .github/workflows/release.yml. No App Store submission was made.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = {"cut": cut, "status": status, "retry": lambda: status(retry=True), "check": check,
                "changelog": check_changelog, "notes": beta_notes, "beta": external_beta,
                "ci-init": initialize, "ci-plan": plan, "ci-upload": upload, "ci-retry": automatic_retry,
                "ci-observe": observe, "ci-publish": publish_record, "ci-symbols": check_symbols,
                "cloud-init": cloud_init, "cloud-configure": cloud_configure, "cloud-upload": cloud_upload}
    parser.add_argument("command", choices=commands)
    parser.add_argument("--skip-ci-check", action="store_true",
                        help="skip the ci-full.yml green check when cutting")
    args = parser.parse_args()
    os.chdir(ROOT)
    try:
        if args.skip_ci_check and args.command != "cut":
            raise ReleaseError("--skip-ci-check is only supported for cut")
        if args.command == "cut":
            cut(skip_ci_check=args.skip_ci_check)
        else:
            commands[args.command]()
    except (ReleaseError, AppleError, OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
        print(f"testflight: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
