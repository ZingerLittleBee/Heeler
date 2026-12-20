---
name: promo-video
description: Record promo video scenes of a Heeler feature for social posts. Stages each scene on the store-shots rig with real Agents, records and drives the Simulator, cuts full-screen clips with sped-up waits and tap markers, reviews every frame, on request frames a clip with titles for landscape feeds and adds royalty-free music, and drafts the post. Use when asked for a promo, demo or social video of a feature, 宣传视频, or a landscape (横版) cut or music (配乐) for one.
---

# Promo videos

A promo clip is one scene of a feature, start to finish, full screen, filmed on
the store-shots rig while real Agents do real work in its throwaway repos. The
maintainer edits the scenes into a video: deliver clean scenes, and add
captions, an intro or framing only when asked. Release status plays no part in
recording; it only picks the link in the post.

## 1. Settle the scenes

Read the feature's `## [Unreleased]` or released entries in `CHANGELOG.md`, or
its merged PRs when it has no entry yet. Propose one scene per way into the
feature, each 15 to 40 seconds once cut, with its story: the repo, what the
Agent is asked, what the viewer sees happen. Ask the maintainer to pick.

Done when the maintainer has picked the scenes.

## 2. Stage the content

Work under `build/promo-media/<feature>/` (ignored) in the main checkout, the
first path of `git worktree list`, where every earlier promo is: finished clips
and posters at the top, and in `source/` the raw takes, tap logs, edit lists and
the staging and take scripts, so a later session can recut or retake.

Set up the simulator, rig and driver as steps 1 to 3 of "Record the media" in
[the whats-new skill](../whats-new/SKILL.md) describe, with the driver's folder at
`source/driver`, then stage each scene's state. The rig's gotchas:

- **Prompts** show up in previews, list rows and titles: write them as a person
  would type them.
- **Replies** stay short with a `CLAUDE.local.md` in the demo repo.
- **Approvals**: an Agent the app launches (New Agent, Resume) runs without the
  rig's `--settings`. Put the language, `permissions.defaultMode: acceptEdits`
  and an allow list for every command it will run in the demo repo's
  `.claude/settings.local.json`, and add both files to that repo's
  `.git/info/exclude` so its diff and Changes stay clean.
- **Closed conversations**: create a workspace through
  `scripts/isolated-herdr-backend.py --root /tmp/heeler-shots run`, start and
  prompt the Agent in it, wait until it is idle, then close the workspace.
- **Antigravity**: `private` rebuilds the rig home's `.gemini` with no
  Antigravity conversation. Generate one with `agy -p` under a separate `HOME`
  and copy its `conversations/<id>.db` and `brain/<id>/` into the rig home's
  `.gemini/antigravity-cli/` after the last `private` run.
- **Order**: lists sort by modification time; set it with `touch -h -t` after
  copying or regenerating.
- **Claude Code's home** is the maintainer's own `~/.claude`: the rig's
  transcripts land in `~/.claude/projects/-private-tmp-heeler-shots-…`, and
  typing `/` lists the maintainer's skills.

Run `private` once the last conversation has started, then copy Antigravity's
in.

Done when each scene's starting state is on screen and holds only rig content.

## 3. Rehearse and snapshot

Write each take as a script of driver commands and rehearse it once,
unrecorded. A rehearsal leaves state behind: the Agent's edits, its transcript,
the order of lists, an Agent it opened. Snapshot every file the take changes
(the demo repo's tree, the transcript, the mtimes) beforehand, and write a reset
script that restores them and closes the Agents the take opens.

Done when a rehearsal ran to its end and the reset script brings the scene back
to its starting state.

## 4. Record

Reset, run `scripts/whats-new-media.py record <udid> source/<scene>-raw.mov` in
the background, run the take script, then stop the recording with `kill -INT`
and copy the driver's `taps.log` to `source/<scene>-raw.taps`. Type one key per
`type` command with `sleep 0.15` between keys, and dismiss the keyboard with
the Dismiss keyboard button: a drag scrolls the Chat instead.

Done when each scene has a raw take that went as rehearsed.

## 5. Cut

Write `source/<scene>.json` (fields in `whats-new-media.py promo --help`) and
run `promo`:

- Taps, and every screen the viewer must read, at 1x.
- Typing at about 4x and an Agent's work at about 6x; idle waits cut outright.
- The result held 1.5 to 2 seconds at the end.
- The poster on the frame that explains the scene alone.
- A label per step for the sheet.

Done when every scene has its clip and poster.

## 6. Review

Run `whats-new-media.py sheet source/contact-sheet.png <edit lists>` to check
the flow, then look at every frame around each cut, speed change, navigation
and Agent reply, tiled with ffmpeg's `tile` filter. A frame passes when:

- Everything in it comes from the rig: no real name, path, Host, fingerprint or
  maintainer skill.
- Nothing in it comes from a rehearsal. After a restore the Chat can draw the
  rehearsal's cached reply for a frame or two.
- It shows no approval prompt, suggestion, Pinyin or paste bar, nothing blank
  or half drawn, and no count left over from before the reset (a diff badge).
- Each tap marker stands out (a white marker vanishes on a white button).

Cut what fails, or reset and retake.

Done when every frame passes, apart from blemishes only a retake could fix,
which go in the report for the maintainer to judge.

## 7. Frame for landscape

When the maintainer asks for a landscape or framed video, follow
[references/landscape.md](references/landscape.md) on the reviewed clip.

Done when the landscape video passed that file's review, or none was asked
for.

## 8. Add music

When the maintainer asks for music, follow
[references/music.md](references/music.md) on every file to be posted.

Done when the maintainer picked a version, or no music was asked for.

## 9. Write the post

Draft it for the platform the maintainer names, in English unless asked: what
the feature lets someone do, how to reach it, and which clip goes where. Facts
come from the CHANGELOG entries or merged PRs of step 1. The link is the App
Store one in `README.md` once a released version has the feature
(`gh release list`), else the TestFlight one beside it. On X, keep each post
within 280 characters and a thread to three posts.

## 10. Hand off

Write `build/promo-media/<feature>/README.md`: what each clip shows, its
speed-ups and cuts in clip and raw times, where the content came from, and the
recut commands. For a landscape video, add its timeline in output seconds and
every choice the maintainer did not make. Report the clips, their lengths, the
posters, any blemish and the post.

Keep the rig, simulator and driver until the maintainer says no retake is
needed; then stop the driver, run `store-shots.py down`, delete the simulator
and any separate Antigravity `HOME`. The media stays under `build/`; nothing is
committed.
