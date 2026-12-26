---
name: verify-heeler
description: Verify Heeler changes end-to-end on a leased iOS Simulator. Runs pre-flight doctor checks, builds and drives real UI flows with reproducible before/after evidence, cleans transient test state without deleting evidence, and audits feature-map drift. Use when verifying a Heeler bug fix, reproducing an issue, running Simulator QA on a PR or local branch, or maintaining the verification feature map.
---

# Verify Heeler

End-to-end verification playbook for Heeler on a leased iOS Simulator. Ground every claim in real Simulator runtime behavior, real UI interactions, and preserved visual or behavioral evidence.

## 1. Doctor (Pre-Flight)

Run the pre-flight health check from the repository root before building, booting a simulator, or driving UI:

```sh
.agents/skills/verify-heeler/scripts/doctor.sh
```

For machine-readable output (such as CI or external automation):

```sh
.agents/skills/verify-heeler/scripts/doctor.sh --json
```

The doctor checks `xcodebuild -version`, `xcrun simctl list devices booted` and available runtimes, `project.yml` versus `Heeler.xcodeproj/project.pbxproj` freshness, `.ci/source-packages` cache presence, `herdr` and `rex` CLI availability, `xcodegen` availability, and free disk space.

Stop immediately when doctor exits non-zero and resolve the reported failure:

- Stale `Heeler.xcodeproj/project.pbxproj`: run `make generate`.
- Missing `.ci/source-packages`: run `make resolve`.
- Missing booted simulator when a flow expects one: lease or boot an explicit UUID with `xcrun simctl boot <udid>`.
- Low disk space: reclaim old `build/` or Simulator artifacts before building.

Done when doctor exits 0 (or every remaining warning is outside the tested flow and recorded in the run notes).

## 2. Launch and Drive

### Lease an explicit Simulator

Always pass the full hyphenated Simulator UUID (`SIMULATOR_UDID`). Never target `booted` or a bare device name, because multiple simulators and runtimes coexist on the host.

Inspect available devices and effective Xcode GUI tooling:

```sh
python3 scripts/simulator-ui.py
```

When no dedicated simulator is already leased for the task, create one (iPhone 17 Pro or iPad Pro 13-inch on the newest iOS runtime) with `xcrun simctl create` and record its UUID for every command below.

### Build, install, and launch

Build every commit, baseline included, through the make targets (`sim-id`, `build-sim`, `build-device`): they reuse the compile cache shared by all checkouts and take the machine-wide build slot. `sim-id` builds the current checkout, boots `<udid>`, installs `Heeler.app`, and launches `dev.bybee.heeler`:

```sh
make sim-id SIMULATOR_UDID=<udid> SIM_DESTINATION="platform=iOS Simulator,id=<udid>"
```

`build-slot: all 1 build slot(s) busy (...); waiting` means another checkout is building; the build starts on its own when that one ends.

LLDB resolves file-name breakpoints and Swift `expr` on these builds as usual. Debug info roots sources at `/^src` (the app's checkout, or a package's own directory), so before `source list` run `settings set target.source-map /^src <checkout>` for app sources, or `/^src <checkout>/Packages/<Package>` for that package's.

### Stage the scenario

Pick the lightest staging that exercises the real code path under test:

- **Deterministic UI and layout flows (Debug Simulator only)**: relaunch with `DemoScreenshotMode` flags from `Sources/Heeler/Demo/DemoScreenshotMode.swift`:
  ```sh
  xcrun simctl launch --terminate-running-process <udid> dev.bybee.heeler --demo-screenshots
  ```
  Optional flags: `--demo-chat`, `--demo-pi-chat`, `--demo-host-problems`, `--demo-plugin-states`.
- **Live Agents, Chat, Changes, Resume, Usage, and Hosts flows**: start the store-shots rig (`python3 scripts/store-shots.py --workspace /tmp/heeler-shots/home/workspace up`), seed the simulator with `python3 scripts/store-shots.py seed <udid> "<ssh-ed25519 ...>"`, and run `python3 scripts/store-shots.py private` before capturing any conversation-listing view. See [store-shots-rig.md](../whats-new/references/store-shots-rig.md) for rig setup details.
- **Custom single-backend SSH or multi-server flows**: start an isolated backend with `python3 scripts/isolated-herdr-backend.py --root <tmp-dir> start`.

### Drive the UI and capture screens

Start a dedicated XCUITest driver for this run under the run directory:

```sh
python3 scripts/sim-driver.py start <udid> <run-dir>/driver
```

Inspect the live accessibility hierarchy before tapping:

```sh
python3 scripts/sim-driver.py send <run-dir>/driver dump
```

Read `<run-dir>/driver/dump.txt` and drive controls via accessibility identifiers or labels:

- `tapb <id-or-label>` taps a button by accessibility identifier or label.
- `tapt <id-or-label>` taps any element by accessibility identifier or label.
- `tap X Y` / `press X Y 0.15` taps or holds coordinates (Host Server switches require a 0.15s hold).
- `type <text>` types into the focused field (send one key per command with `sleep 0.15` when testing live typing).
- `wait 15 <id-or-label>` and `gone 15 <id-or-label>` go on the moment an element appears or disappears, and fail after 15 seconds.
- `waittap <label> X Y`, `home`, `lock`, `land`, `port`, `sleep <seconds>`.

After a step that changes the screen, name what should appear with `wait` instead of guessing a `sleep`, and put the whole sequence in one `send`:

```sh
python3 scripts/sim-driver.py send <run-dir>/driver "tapb console.list-filters" "wait 15 agents.status-filter.all" dump
```

Keep `sleep` for behavior that is itself timed, such as a hold, a debounce or a poll interval under test.

Consult [references/feature-map.md](references/feature-map.md) for each feature's real entry path, Swift source files, accessibility identifiers, and pass criteria.

Capture screenshots atomically from the exact Simulator UUID:

```sh
python3 scripts/simulator-ui.py --udid <udid> --capture <evidence-dir>/<name>.png --overwrite
```

Done when the target flow has been exercised on the real Simulator app and its observable outcome is captured.

## 3. Evidence and Pairing Rules

Store all verification artifacts in a dedicated evidence directory (default `build/verify-heeler/<run-id>/`, or a caller-specified path). Keep screenshots, `dump.txt` snapshots, command logs, and a short verification summary together.

### 2x Independent Reproduction (Bugs)

Before authoring a fix for a reported bug, reproduce the failure twice independently:

1. Reproduce on the unpatched baseline build and capture evidence (run 1).
2. Reset the affected state or terminate and relaunch `dev.bybee.heeler`, then reproduce the failure a second time from scratch (run 2).
3. Proceed to fixing only when both runs confirm the exact defect. If the bug fails to reproduce cleanly twice, report the discrepancy instead of guessing.

### Verify-Existing-Fix Mode

When an open PR or recent commit on `main` already claims to fix the issue, switch to baseline-versus-patched verification rather than authoring a competing fix:

1. Build and run the base commit to confirm the baseline defect (2x independent reproduction when feasible).
2. Build and run the existing fix commit or PR on the same Simulator and scenario.
3. Record paired baseline-versus-patched evidence and report `PASS`, `PASS+NOTES`, or `FAIL`.

### Strict 1:1 Same-Screen Pairing

Every visual bug fix or UI change pairs each baseline screenshot with a matching post-fix screenshot:

- Name pairs `before-1.png` <-> `after-1.png`, `before-2.png` <-> `after-2.png`, and so on.
- Capture `before-N.png` and `after-N.png` on the exact same screen, orientation, size class, appearance, and UI state.
- Reserve `before-N.png` strictly for the target screen showing the bug or pre-change UI. Save setup, onboarding, host-list, or lobby screens under descriptive names such as `setup-hosts.png` or `setup-rig.png`.
- Omit forced `before-N.png` / `after-N.png` visual pairs for non-visual changes (transport fixes, background sync, state recovery with no visible layout delta). Preserve executable logs, accessibility dumps, and behavioral traces instead.

Done when every claimed result is backed by matching files in the evidence directory.

## 4. Cleanup (Evidence-Preserving)

Clean transient processes and simulator state after verification while keeping the entire evidence directory intact:

1. Stop the XCUITest driver:
   ```sh
   python3 scripts/sim-driver.py stop <run-dir>/driver
   ```
2. Stop any temporary backend started for the run:
   ```sh
   python3 scripts/store-shots.py down
   ```
   Or for an isolated backend:
   ```sh
   python3 scripts/isolated-herdr-backend.py --root <tmp-dir> stop
   ```
3. Restore seeded preferences on a shared simulator:
   ```sh
   python3 scripts/store-shots.py restore <udid>
   ```
   Shut down or delete only temporary simulators created specifically for this run.
4. Keep `<evidence-dir>` (`before-*.png`, `after-*.png`, `setup-*.png`, `dump.txt`, logs, summary) untouched on disk.

Done when no temporary driver, backend daemon, or temporary simulator remains running and every evidence file is still present.

## 5. Drift Maintenance (`maintain` mode)

Run the drift auditor whenever SwiftUI views or Simulator build targets change, or during periodic skill upkeep:

```sh
.agents/skills/verify-heeler/scripts/drift-audit.sh
```

For machine-readable output:

```sh
.agents/skills/verify-heeler/scripts/drift-audit.sh --json
```

The auditor reads `pinned_commit` from [references/feature-map.md](references/feature-map.md), checks that every cited Swift source file still exists, and compares changed SwiftUI files under `Sources/Heeler/` and `Makefile` targets between `pinned_commit` and `HEAD`.

Exit codes and required actions:

- `0` (`clean`): feature map matches `HEAD`. No skill edits needed.
- `1` (`changed`): read each listed drifted Swift file, missing reference, or changed `Makefile` target; update [references/feature-map.md](references/feature-map.md) (and `SKILL.md` if launch or drive commands changed); verify affected entries live on a Simulator; then update `pinned_commit` to `HEAD` and re-run the auditor until it reports `clean`.
- `2` (`blocked`): invalid or missing `pinned_commit`, shallow git history, or non-git directory. Report the blocker before editing.

Done when `drift-audit.sh` reports `clean` or the exact blocker is reported.
