# Simulator terminal link checks

## Terminal links

On the isolated backend, display a plain URL and a differently labeled OSC 8
link on separate rows in an open Heeler terminal. For example, run:

```sh
printf '\033[?1003l\033[?1006l\033[?1016l\033[>0s\nhttps://example.com/first\n\033]8;;https://example.org/second\033\\Label\033]8;;\033\\\n'
```

Repeat in the modes below. Use a disposable foreground program that reads the
PTY in raw mode and records input bytes for the mouse-reporting cases. Restart
it for each mode. Emit the reset sequence first, then the mode sequence and
the two link rows. Restore the PTY settings and reset the terminal modes when
the program exits.

| Mode | Sequence for `printf` | What to verify |
| --- | --- | --- |
| Mouse reporting disabled | `\033[?1003l\033[?1006l\033[?1016l\033[>0s` | Tap and primary-click each link twice, returning to the terminal after each handoff. Verify the destination each time. A blank cell or padding leaves the terminal in place. |
| Cell mouse reporting | `\033[?1003h\033[?1006h` | Repeat the link checks. Check the PTY log after moving the pointer between rows, clicking a blank cell, and opening a link at a stationary pointer. The program sees actual motion and the blank-cell press and release. Link activation adds no mouse events. |
| Pixel mouse reporting | `\033[?1003h\033[?1016h` | Repeat the cell-mode checks. Park the pointer, touch a different row, then click with the pointer. Verify the PTY sees the actual pointer location. Include a held click with movement within one cell and a release at a different point. Check the order and coordinates of press, motion, and release in the log. |
| Cell reporting with Shift reserved by the terminal program | `\033[?1003h\033[?1006h\033[>1s` | Verify the foreground program receives its pointer clicks on both link rows and the app stays in the terminal. |

Start each gesture check from a visible link. Drag, long-press, and
double- and triple-click without activating it, and verify the native
interaction for the mode. Try Shift, Control, Option, and Command clicks, then
repeat an ordinary click with Caps Lock enabled. Dismiss an open selection
menu with a tap, then verify the next ordinary link tap. Test a link whose
destination changes between press and release to check that the original URL
cannot open from stale state. When the fixture has Port Preview available,
check a loopback HTTP link separately from external browser handoff.

Record the input device and mode for each result. Recheck physical finger and
trackpad input on iPad when both are part of acceptance.
