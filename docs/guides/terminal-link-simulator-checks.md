# Simulator terminal link checks

Choose the test Simulator with `make simulator-ui` and set
`SIMULATOR_UDID` to its UUID. Run the URL policy and modifier tests on
that device.

```sh
make test-app SIM_DESTINATION="platform=iOS Simulator,id=$SIMULATOR_UDID" \
  TEST_SELECTOR=HeelerTests/TerminalLinkTests
```

For gesture checks, use a disposable herdr backend. Use the Host settings
printed by the script to connect the Simulator app and authorize its Device Key
if needed. Keep the same shell for the start and stop commands.

```sh
backend_dir=$(mktemp -d /tmp/heeler-links.XXXXXX)
python3 scripts/isolated-herdr-backend.py --root "$backend_dir" start --sessions default,work --plugin --relay
```

After the gesture checks, stop the fixture with
`python3 scripts/isolated-herdr-backend.py --root "$backend_dir" stop`.

Run the following in the isolated backend's foreground PTY. Choose `disabled`, `cell`,
`pixel`, or `remote-shift`, and give each run a fresh log path. A plain URL and
a labeled OSC 8 link appear on separate rows. Press Control-C in the terminal
to end the recorder and restore the PTY settings and mouse modes.

```sh
python3 - pixel /tmp/heeler-link-pixel.bin <<'PY'
import sys
import termios
import tty

reset = b"\x1b[?1003l\x1b[?1006l\x1b[?1016l\x1b[>0s"
modes = {
    "disabled": b"",
    "cell": b"\x1b[?1003h\x1b[?1006h",
    "pixel": b"\x1b[?1003h\x1b[?1016h",
    "remote-shift": b"\x1b[?1003h\x1b[?1006h\x1b[>1s",
}
mode, path = sys.argv[1:]
links = (b"https://example.com/first\r\n"
         b"\x1b]8;;https://example.org/second\x1b\\Label\x1b]8;;\x1b\\\r\n"
         + b"\r\n" * 8
         + b"$ https://example.com/prompt")

with open(path, "xb", buffering=0) as log, open("/dev/tty", "r+b", buffering=0) as terminal:
    settings = termios.tcgetattr(terminal)
    try:
        tty.setraw(terminal)
        terminal.write(reset + modes[mode] + links)
        while data := terminal.read(4096):
            recorded, stop, _ = data.partition(b"\x03")
            log.write(recorded)
            if stop:
                break
    finally:
        try:
            terminal.write(reset)
        finally:
            termios.tcsetattr(terminal, termios.TCSADRAIN, settings)
PY
```

Read the resulting log from another shell with
`od -An -v -t x1 -t c /tmp/heeler-link-pixel.bin`. Record the byte counts
before and after each gesture so each event can be attributed to its input.

| Mode | What to verify |
| --- | --- |
| `disabled` | Tap and primary-click each output link twice, returning to the terminal after each handoff. Verify the destination each time. A blank cell or padding leaves the terminal in place. |
| `cell` | Repeat the link checks. Check the PTY log after moving the pointer between rows, clicking a blank cell, and opening a link at a stationary pointer. The program sees actual motion and the blank-cell press and release. Link activation adds no mouse events. |
| `pixel` | Repeat the cell-mode checks. Park the pointer, touch a different row, then click with the pointer. Verify the PTY sees the actual pointer location. Double-click a visible link. During the second press, move slightly within the same cell and release at a different position. Check that both clicks reach the PTY in order, with the second press, held motion, and release at their actual pixel coordinates. |
| `remote-shift` | With Shift reserved by the foreground program, verify it receives its pointer clicks on both link rows and the app stays in the terminal. |

On iPhone with local terminal input enabled, hide the keyboard and tap the
prompt's URL with a finger. The terminal takes focus and opens the keyboard.
Type a marker and verify the PTY receives it. Hide the keyboard again and
tap the plain URL above the blank rows. Verify its destination opens.
Repeat with an alternate-screen program. Keep the output URL above both the
caret band and the bottom quarter, where a finger tap normally focuses the
keyboard. Check a prompt URL in that bottom input area and the output URL
separately.

In the recorder's `disabled` mode, use an ordinary primary pointer click on
the prompt URL and verify its destination opens. For the Composer check, use
an Agent terminal in Composer mode with a visible URL on its current prompt
row. Tap that URL with a finger and verify its destination opens.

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
