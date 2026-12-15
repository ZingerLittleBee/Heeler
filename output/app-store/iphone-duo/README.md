# iPhone Duo App Store screenshots

App Store Connect's iPhone Duo slot holds ten images (2853 x 2007, opaque
RGB), in this order:

1. `exports/01-console-and-chat.png`
2. `exports/01a-herdr-tmux-rex.png`
3. `exports/01b-just-say-it.png`
4. `exports/02-direct-input.png`
5. `exports/03-chat.png`
6. `exports/04-agent-terminal.png`
7. `exports/05-changes.png`
8. `exports/05b-code-diff.png`
9. `exports/06-shell.png`
10. `exports/07-skills.png`

Run `compose_mockups.py` to rebuild every image except `01a` and `01b`.
`../servers/compose_servers.py` and `../voice/compose_voice.py` render those
two from their own `sources/`.

- `source/<name>-capture.png` are captures of the unfolded inner display,
  showing real Claude Code sessions on throwaway demo repositories through the
  `scripts/store-shots.py` rig.
- `source/frame-template.png` and `source/<name>-template.png` supply each
  image's background, title and bezel. They are earlier screenshots,
  downloaded from App Store Connect, because the frame has no other source.
  The screen area is fully replaced, and `reletter_eyebrow.py` rewrites the
  first template's eyebrow line.

`03-chat` was captured on 2026-11-30 and `05-changes` on 2026-12-07. `01`,
`05b` and `06` were retaken on 2026-12-14 for 0.1.28, with the app built at
00b8cd82d (build 83). `02`, `04` and `07` were retaken later that day at
c78502f41, which keeps the title clear of the sidebar button (#1234), so they
belong to the version after 0.1.28. Until 2026-12-14, `02`, `04`, `05b`, `06`
and `07` existed only in App Store Connect.

Earlier history: version 0.1.17 dropped `08b-host-connected.png` to make room
for Voice Input, and 0.1.18 dropped `08-hosts.png` for Herdr desktop, which
the Servers image replaced in 0.1.21. That version also changed every eyebrow
from "HEELER FOR HERDR" to "HEELER FOR IPHONE"; `reletter_eyebrow.py`
rewrote the line on the images that were only in App Store Connect then.

Capture notes: `simctl io screenshot --display=primary-1` reads the inner
display. It returns a black image until a Device Hub window is attached to the
simulator and set to the unfolded posture. The tools panel under `02` and
`07` takes the height of the last system keyboard, and the English keyboard in
the terminal leaves room for only one full Skills row. Switch that keyboard to
Pinyin with the globe key first, then open the panel.
