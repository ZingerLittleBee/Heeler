---
name: whats-new
description: Add What's New highlights for new features. Lists the unreleased features for the maintainer to pick, then records each pick's clip or still from the store-shots rig, adds it to the in-app catalog with its strings, checks it in the Simulator and commits. Use when asked to add, record or update What's New highlights or 新功能提醒, or when a release's features need announcing in the app.
---

# What's New highlights

A highlight is one entry of `WhatsNewHighlight.catalog` in
`Packages/HeelerKit/Sources/HeelerCore/WhatsNew/WhatsNewHighlight.swift`: a title, a summary, short
steps, a looping clip or a still, an optional action, and the Hosts it applies
to. After an update the app shows a sheet with the first three unseen
highlights that apply to the person's Hosts, at most once a week; Settings ›
What's New keeps every highlight. The maintainer picks the features in step 1.
Every later step runs to the end without asking: settle routine choices
yourself and list them in the report.

## 1. Pick the features

Read `## [Unreleased]` in `CHANGELOG.md`, then the PRs merged since the last
release for features without an entry: the maintainer writes entries only at
release time. A candidate is an added or changed feature that changes how
someone uses the app and that no highlight covers yet.
Fixes, wording, performance, docs, the website and CI are not candidates.

For each candidate settle four things:

- **Worth**: high when the way in is hidden (a typed command, a gesture, a
  setting, a menu inside a menu) or the feature is easy to miss; low when it
  announces itself.
- **Media**: a clip for an interaction, a still for a change of look.
- **Server**: the herdr rig covers what looks the same on every server. A
  feature of tmux, Rex or herdr-core alone needs that server behind the rig
  ([Servers](references/store-shots-rig.md#servers)). A feature of native Windows
  Hosts alone gets a still from a capture the maintainer provides, or waits.
- **Audience**: the `HostCapabilities` fact that decides who sees it, or everyone.

Ask with AskUserQuestion, `multiSelect`, recommended candidates first and
marked, at most four options per question and as many questions as needed. Put
worth, media, server and audience in each option's description. Recommend at
most three per release: the sheet shows three.

Done when the maintainer has picked.

## 2. Write the highlights

The version is the newest GitHub release's (`gh release list`) while it is a
TestFlight pre-release, and the next patch version once it is Latest.

Insert each pick at the top of `catalog`, newest release first:

- `id` `"<version>.<slug>"`; the slug also names its media files.
- `title`: Title Case, two to five words, what the person can now do.
- `summary`: one or two sentences, what it does and where it lives.
- `steps`: two or three imperative steps in the UI's own labels; none for a
  change of look.
- `media`: `.video("<slug>")` or `.image("<slug>")`.
- `action`: a `WhatsNewAction` that opens the feature when the app has a route
  to it (add the case and perform it in `ConsoleWhatsNew.swift` and
  `WhatsNewDetailView`); else `.openURL` to its page on docs.heelerapp.com when
  one exists; else `nil`.
- `relevance`: an existing case, or a new one backed by a `WhatsNewContext`
  field that `whatsNewContext` in `ConsoleWhatsNew.swift` derives from
  `HostCapabilities`.

A typed command or a gesture with no visible control also gets a one-time tip
where it is used, modeled on `WhatsNewChatResumeTip`. Text follows
[the localization reference](references/localization.md).

Done when every pick has its entry.

## 3. Record the media

Work under `build/whats-new-media/<version>/`; it is ignored and keeps the raw
recordings, tap logs and edit lists for recuts.

1. Create a simulator for this run (iPhone 17 Pro, newest iOS runtime) with
   `xcrun simctl create`, then build, install and launch Heeler on it with
   `make sim-id SIMULATOR_UDID=<udid> SIM_DESTINATION="platform=iOS Simulator,id=<udid>"`.
   Use the full UUID in every command: a name can match several runtimes, and
   `booted` can pick another agent's simulator.
2. Start the rig with `--workspace /tmp/heeler-shots/home/workspace`, seed the
   simulator with `--clock 9:41` and run `private`, as
   [the rig reference](references/store-shots-rig.md) describes. Stage what each take needs:
   prompt an Agent through `scripts/isolated-herdr-backend.py --root
   /tmp/heeler-shots run`, start conversations, then run `private` again.
3. Start the driver with `scripts/sim-driver.py start <udid>
   build/whats-new-media/<version>/driver` and find coordinates with `dump`
   (`--help` lists the commands). Rehearse each take once unrecorded.
4. For a clip, run `scripts/whats-new-media.py record <udid> <slug>-raw.mov` in
   the background, drive the take, then stop it with `kill -INT`. Type one key
   per `type` command with `sleep 0.15` between keys. Write `<slug>.json` (fields
   in `whats-new-media.py clip --help`): cut the waits to 8 to 10 seconds, pan
   the 4:3 band to follow the action, put the poster on the frame that explains
   the feature alone (Settings and Reduce Motion show only the poster), and add
   a label per step. Set `out` to `<slug>.mp4` and `poster` to
   `<slug>-poster.webp`; the extension picks the format. Run `clip`, which
   enforces the 400 KB budget; raise `crf` if it fails.
5. For a still, capture with `xcrun simctl io <udid> screenshot
   --mask=ignored` and cut it with
   `whats-new-media.py still --top <row> <capture> <slug>.webp`. Lock Screen
   setup is in [the rig reference](references/store-shots-rig.md#lock-screen).
6. Run `whats-new-media.py sheet contact-sheet.png <edit lists>` and look at
   every frame at full size, and at each still. A frame passes when everything
   in it comes from the rig (no real names, paths, Hosts or fingerprints) and it
   shows no suggestion, Pinyin or paste bar and nothing blank or half drawn.
   Retake what fails.
7. Copy each `<slug>.mp4` with `<slug>-poster.webp`, or `<slug>.webp`, into
   `Sources/Heeler/Resources/WhatsNew/`, run
   `python3 scripts/whats-new-media.py --check-catalog` to verify catalog
   consistency and the 400 KB budget, and run `make generate`.

Done when every pick has media in `Resources/WhatsNew` whose frames all pass.

## 4. Localize

Sync and translate the new keys into every language of the catalog as
[the localization reference](references/localization.md) describes. The catalog's diff then adds only this
run's keys: restore any other key that changed against `HEAD`, and keep
Xcode's key order and its `{ }` form for empty entries.

## 5. Check in the Simulator

With the rig still up, build and install the final app, delete
`whats-new.seen`, `whats-new.last-prompt` and `whats-new.chat-resume-tip-done`
from the app's preferences, relaunch and wait on the Agents list. Capture the
sheet on each new page, the Settings › What's New list, one detail page with
its action, and any new tip.

Done when each pick appeared in the sheet and in Settings with its clip playing
or its still shown, and its action and tip worked.

## 6. Commit and report

Commit the catalog, media, project and code as
`feat(whats-new): highlight <features>`, and the strings as
`chore(whats-new): add the <version> highlight strings`. Leave `CHANGELOG.md`
alone.

Stop the driver, run `store-shots.py down` and delete the simulator. Report the
contact sheet, the sheet captures, the commits and the choices made without
asking. Pushing and opening a PR wait for the maintainer.
