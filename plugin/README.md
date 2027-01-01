# heeler

A [herdr plugin](https://herdr.dev/docs/plugins/) that renders a **Pairing Code**
QR so the Heeler app can add this machine as a Host by scanning it
(ADR 0007). The `pair` action opens a popup pane: confirm which of the
machine's addresses go into the code, then scan the QR with the app.

The Pairing Code carries a single-use **Bootstrap Key**: the app connects with
it once, submits its Device Key public line, and the plugin's Enrollment
entrypoint appends that key to `authorized_keys` automatically. See
[Bootstrap Key lifecycle](#bootstrap-key-lifecycle).

The plugin also delivers **Agent Notifications** (ADR 0008) and per-Host
**Live Activity** updates: two independent `[[events]]` entries on
`pane.agent_status_changed`. herdr runs every matching hook for the same
event (verified on 0.8.0). The notify hook pushes encrypted Blocked/Done
alerts; the activity hook pushes the Host's eligible-agent snapshot to any
device that has registered a Live Activity token. See
[Notify hook](#notify-hook) and [Activity hook](#activity-hook). From plugin 0.17.0
a third entry records when each status changed; see
[Status time hook](#status-time-hook).

Starting with plugin 0.4.0, a startup hook also exports the Host's herdr
sidebar layout for Heeler. Both event hooks refresh it before their notification
gates. See [Sidebar layout snapshot (v1)](#sidebar-layout-snapshot-v1).

The plugin also collects Claude Code and Codex [Usage](#usage) on the Host
for the app's Usage Limits and Token Usage views.

## Claude Code answers

The startup and event hooks keep a copy of `src/claude-answer-hook.sh` at
`~/.heeler/claude-answers/hook.sh`. It does nothing until it is turned on in
Heeler under Host details, which adds `PermissionRequest`, `PostToolUse`,
`PostToolUseFailure` and `Stop` entries to Claude Code's `settings.json`.
While Claude Code asks a question or for a permission, the hook writes the
request to that folder and waits, so Chat can answer it. The terminal dialog
stays usable. The file goes once the request is answered.

## Requirements

- Node.js >= 20 on `PATH`
- herdr >= 0.7.5
- An OpenSSH server on this machine (the code pins its host key fingerprint)

## Install

On a new machine, first install the requirements above and make sure the
OpenSSH server is running. On macOS, enable **System Settings > General >
Sharing > Remote Login**. If `/etc/ssh` still has no `ssh_host_*_key.pub`
files, generate them:

```bash
sudo ssh-keygen -A
```

Confirm the command-line requirements:

```bash
herdr --version   # 0.7.5 or newer
node --version    # 20 or newer
```

Install the plugin from GitHub:

```bash
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

The `plugin` branch holds only the files the plugin runs, published from
`plugin/` on `main`, so the install skips the rest of the repository.

Herdr stores the plugin in its managed checkout and runs the manifest's
`npm ci --omit=dev` build command automatically. Verify that the plugin is installed and
enabled:

```bash
herdr plugin list --plugin heeler
herdr plugin config-dir heeler
```

Open the Pairing Code popup:

```bash
herdr plugin action invoke heeler.pair
```

The QR, and any reason pairing cannot start, appear in a Herdr popup window,
not in the terminal that ran invoke.

Scan the code in Heeler to add this machine as a Host, or press `c` on the
QR screen to copy the Pairing Code and paste it in the app (macOS uses
`pbcopy`; elsewhere the code is printed for manual selection). Then open the
Heeler settings, enable Agent Notifications, grant the iOS notification
permission, and enable Notifications for this Host. Leave **Custom Push
Relay** empty to use the production endpoint at
`https://heeler-apns.bybee.dev`.

To update an installed GitHub-managed plugin, run the same `plugin install`
command again. Plugin 0.6.0 scopes notifications to the herdr session they
come from; update it on every Host along with the app (see
[Updating to 0.6.0](#updating-to-060)). The app's Host details show the
installed version and offer this command when it is older than the plugin
the app was built alongside, and can run it on the Host over SSH (ADR 0027).
The app first looks for Node.js 20 or newer for the `npm ci` build where
version managers (nvm, fnm, Volta, asdf, mise and others), Homebrew, Nix and
system packages keep their default, then on the login shell's `PATH`, and
reports the Host's Node.js as missing or too old instead of installing.

On herdr 0.9.4, reinstalling a disabled plugin keeps it disabled, where
herdr 0.9.3 turned it back on. Turn it on afterwards:

```bash
herdr plugin enable heeler
```

Unlike `plugin install`, `plugin enable` only works through a running herdr
session: if the default session is not running, name one that is, for
example `herdr --session work plugin enable heeler`. For a disabled plugin,
the app's Host details show the enable command for the Host's session.

To inspect notification or pairing failures:

```bash
herdr plugin log list --plugin heeler --limit 20
```

For local development, link the working tree instead. Build it first because
`plugin link` does not run build commands:

```bash
cd plugin && npm ci
herdr plugin link "$(pwd)"
herdr plugin action invoke heeler.pair
```

The popup checklist: arrows or `j`/`k` move, space toggles, `a` toggles all,
enter mints a Bootstrap Key and renders the QR, `q`/escape closes (revoking
the key). On the QR screen, `c` copies the Pairing Code; any other key
closes. When the code expires, enter generates a fresh one. Once a device
enrolls, the QR is replaced by a success screen showing the enrolled Device
Key's fingerprint and label; press `r` there to revoke that key (removing its
`authorized_keys` line), or any other key to close.

Starting with plugin 0.5.0, the advertised SSH port is configurable. It is 22
by default; override it with `pair.json` in the plugin config directory when
OpenSSH listens elsewhere — for example, Tailscale SSH on port 22 with
OpenSSH on 2222:

```bash
herdr plugin config-dir heeler
# write {"ssh_port": 2222} into that directory as pair.json
herdr plugin action invoke heeler.pair
```

| Field      | Type    | Meaning |
| ---------- | ------- | ------- |
| `ssh_port` | integer | SSH port advertised in the Pairing Code, `1..65535`. Default 22. An absent `pair.json` means 22; a file that cannot be read or parsed, or an `ssh_port` outside that range, also falls back to 22 and says so in the checklist. |
| `addresses` | string[] | Addresses (IPs or host names) the phone reaches this machine on but its interfaces do not show: a container behind a published port, a NAT, a DNS name. Listed first in the checklist and pre-checked; the enumerated addresses follow unchecked. Default none. A value that is not a list of non-empty strings without whitespace is ignored and says so in the checklist. |
| `launcher` | string | Absolute path of a launcher to put in a [Pairing Code v2](#pairing-a-herdr-outside-configherdr) instead of the generated one. Used only when this herdr runs outside `~/.config/herdr`. A path with `'`, `\` or control characters is ignored and says so in the checklist. Read once when the popup opens. |

`addresses` (plugin 0.6.2 and later; older plugins ignore it) is what a
machine behind a port mapping needs, for example
herdr in a Docker container whose sshd is published as port 2222 on a NAS
at `192.168.1.10`. Inside the container the plugin only sees the bridge
address (`172.17.x.x`), which the phone cannot reach:

```json
{"ssh_port": 2222, "addresses": ["192.168.1.10", "nas.example.com"]}
```

The Pairing Code pins the host key found under `/etc/ssh` (`src/host-key.js`),
so the alternate port must be served by **the same sshd** — another `Port`
line in `sshd_config`, not a second instance with its own `HostKey`, whose
fingerprint the code would not match. `pair.json` is re-read on every
checklist repaint, so an edit made in another pane lands on the next keypress
without reopening the popup. `addresses` builds the checklist, so it is read
once when the popup opens.

The checklist and QR screen both show the advertised port, and the checklist
names an override it could not honor rather than quietly handing back 22 —
the port a Tailscale-SSH Host is trying to get away from. Pairing still
requires a real OpenSSH listener (host key under `/etc/ssh`,
`authorized_keys` forced commands); Tailscale SSH alone cannot run the
ceremony.

On a machine holding an address that *might* be a tailnet one, the popup asks
Tailscale once, after the first paint, whether it is serving SSH:
`tailscale debug prefs` (`RunSSH`), falling back to `tailscale status --json`
(this node's `sshHostKeys`). If it is, and one of the addresses
`status --json` reports as this node's own (`Self.TailscaleIPs`) is checked
while the code still advertises port 22, the checklist says so before the QR
appears — tailscaled would answer that port, and Enrollment cannot run there.

The warning matches those addresses exactly rather than the `100.64.0.0/10`
range, which is the whole carrier-grade NAT block: measured on a VPS whose
own NIC held `100.114.1.129` while `tailscale0` held `100.73.39.6`, a
range test warns about an address tailscaled never answers for. The range is
only a screen for whether asking Tailscale is worth a subprocess at all.

Measured against Tailscale 1.102.4: `RunSSH` tracks `tailscale set --ssh`
in both directions, `sshHostKeys` was absent from `Self` and from every peer
either way, and `Self.CapMap` is no substitute — its `cap/ssh` and
`ssh-behavior-v1` entries are ACL grants that survive `--ssh=false`.

Every probe only ever answers yes. No `tailscale` on `PATH` (nor in the macOS
app bundle), a logged-out tailscaled, an output shape that changed, or a
readable `RunSSH` with unreadable addresses all read as "not serving" and
warn about nothing: a false alarm on every pairing would cost more than this
warning saves.

A missed warning is caught on the phone instead. tailscaled identifies itself
as `SSH-2.0-Tailscale`, and the app skips any candidate that does before
comparing its host key or authenticating, then names Tailscale SSH and
`ssh_port` rather than reporting the Host unreachable. Stopping before
authentication matters: under a `check` policy tailscaled holds
authentication open for a browser login, and under `accept` it would run the
requested command as the user.

## Pairing Code envelope (v1)

The Pairing Code is a single-line string; the QR image is just its rendering.

```
HERDR-PAIR:<version>:<base64url(JSON, no padding)>
```

- `HERDR-PAIR` is a literal prefix; anything else is rejected (`bad_prefix`).
- `<version>` is a decimal integer. This document specifies versions `1`,
  `2` ([Pairing Code v2](#pairing-code-v2-herdr-endpoint)) and `3`
  ([Pairing Code v3](#pairing-code-v3-machine-code)); any other value is
  rejected (`unsupported_version`).
- The body is the payload JSON, UTF-8, encoded as unpadded base64url
  (RFC 4648 `-`/`_` alphabet). Invalid base64url or JSON is rejected
  (`bad_encoding`).

### Payload fields

| Wire key | Type    | Required | Meaning |
| -------- | ------- | -------- | ------- |
| `addrs`  | string[]| yes      | Candidate addresses in the order the app should try them. Non-empty; each entry a non-empty string without whitespace. IPv6 literals carry no brackets and no zone id. |
| `port`   | integer | yes      | SSH port, `1..65535`. |
| `user`   | string  | yes      | SSH username. Non-empty, no whitespace. |
| `fp`     | string  | yes      | Host key fingerprint exactly as OpenSSH prints it: `SHA256:` + 43 chars of unpadded standard base64. The app pins this instead of showing a TOFU prompt. |
| `seed`   | string  | no       | Raw 32-byte Ed25519 seed of the Bootstrap Key, unpadded base64url. Present together with `exp` or not at all. |
| `exp`    | integer | no       | Unix-seconds expiry of the Bootstrap Key. Present together with `seed` or not at all. |

A payload violating these rules is rejected (`bad_payload`). A code without
`seed`/`exp` is a config-only Pairing Code: same ceremony minus the bootstrap
connection.

### Canonical encoding

Encoders emit the keys in the order of the table above with no JSON
whitespace, so a given payload has exactly one canonical code. Decoders do not
depend on key order.

### Compatibility rules

- Decoders ignore unknown payload fields; additive metadata may appear within
  v1.
- Any breaking change (removing, renaming, or re-typing a field, or changing
  the envelope framing) bumps `<version>`, and both implementations must be
  updated together.

## Pairing Code v2 (Herdr endpoint)

Version 2 pairs a Host whose herdr lives outside the user's own config home,
such as a desktop app that bundles herdr and runs it with its own
`XDG_CONFIG_HOME` (ADR 0023). It keeps the v1 envelope, error codes, and
compatibility rules, and adds two required fields that name that herdr: its
API socket and a launcher for it.

| Wire key | Type    | Required | Meaning |
| -------- | ------- | -------- | ------- |
| `addrs`  | string[]| yes      | As v1. |
| `port`   | integer | yes      | As v1. |
| `user`   | string  | yes      | As v1. |
| `fp`     | string  | yes      | As v1. |
| `sock`   | string  | yes      | Absolute path of the herdr API socket. |
| `herdr`  | string  | yes      | Absolute path of the launcher, an executable that behaves as `herdr` for this socket. |
| `seed`   | string  | no       | As v1. |
| `exp`    | integer | no       | As v1. |

Decoders check the v1 fields first, then these rules; a violation is rejected
(`bad_payload`):

- `sock` and `herdr` are absolute paths without `'`, `\`, or ASCII control
  characters (U+0000 to U+001F, U+007F). Spaces are allowed.
- `sock` uses herdr's socket layout: it ends in `/herdr/herdr.sock` (the
  default session) or `/herdr/sessions/<name>/herdr.sock` with a valid session
  name ([herdr sessions](#herdr-sessions)), so the hooks can tell which
  session they serve.
- `sock` is at most 96 bytes of UTF-8. Attach and wake use herdr's client
  socket, named by inserting `-client` before `.sock`, and that path must
  still fit macOS `sun_path` (103 bytes plus the NUL).

Encoders emit the keys in the order of the table above with no JSON
whitespace, as in v1.

### Why a new version

Adding fields is allowed within v1, but v1 decoders ignore unknown fields. An
older app would drop `sock` and `herdr` and pair against the default socket and
the `herdr` on `PATH`, without any error. Under version 2 it refuses the code
(`unsupported_version`) and saves nothing.

Only the app decodes v2. This plugin decodes v1 and rejects v2 as
`unsupported_version`; it emits v2 only for a herdr outside `~/.config/herdr`
([below](#pairing-a-herdr-outside-configherdr)) and v1 otherwise. A v1 code
that carries `sock` or `herdr` still pairs without an endpoint. Endpoints work on macOS and Linux Hosts only; a native
Windows Host paired from a v2 code fails with an explicit error.

### Launcher contract

For every herdr command on the Host, the app runs the launcher, never a
`herdr` from `PATH`, as a positional argument of a POSIX shell body that
exports `HERDR_SOCKET_PATH` as `sock`:

```bash
LC_ALL=C /bin/sh -c 'export HERDR_SOCKET_PATH="$2"; exec "$1" session list --json' herdr '<herdr>' '<sock>'
```

The launcher must:

- `exec` the real herdr with the arguments it was given and write nothing of
  its own to stdout or stderr. `session list --json` and `plugin list --json`
  output is parsed as one JSON document, and attach runs on a PTY whose output
  goes straight to the terminal.
- Run herdr, and the server behind `sock`, with the endpoint's own
  `XDG_CONFIG_HOME` and `XDG_STATE_HOME`, so `plugin config-dir` and
  `session list` resolve this instance and neither `notifications.json` nor
  the plugin's state is shared with the user's own herdr. A shared
  `notifications.json` would let the endpoint Host's Notification Registration
  evict the user's existing Host for the same machine. `HERDR_PLUGIN_STATE_DIR`
  depends only on `XDG_STATE_HOME`, and with a shared one the two default
  sessions overwrite each other's notification markers and Live Activity
  state.
- Give herdr a `PATH` on which this plugin's `node` and the user's agents
  resolve. The app sets no `PATH`, so a server that the launcher starts
  otherwise inherits sshd's minimal `PATH`, and the hooks it runs cannot find
  `node`.
- Let `remote-client-bridge` start or reach the endpoint's server. The app runs
  it to wake herdr only when the socket file exists but refuses connections,
  and for a `sessions/<name>` socket it also exports `HERDR_SESSION`, as for a
  regular named session.

An exit status of 126 or 127 from the launcher's `session list`, `plugin list`
or attach is reported as a missing launcher, not as herdr missing from `PATH`.
A failed wake keeps the original socket error.

### Pairing a herdr outside ~/.config/herdr

A herdr run with its own `XDG_CONFIG_HOME`, such as a per-project instance or
a profile started by a wrapper script, keeps its socket and this plugin's
config dir apart from `~/.config/herdr/plugins/config/<id>`. The pairing popup
detects that from `HERDR_PLUGIN_CONFIG_DIR` and emits a Pairing Code v2 whose `sock` is its
`HERDR_SOCKET_PATH`:

- The herdr must also run with its own `XDG_STATE_HOME`, so its
  `HERDR_PLUGIN_STATE_DIR` is not `~/.local/state/herdr/plugins/<id>` (see the
  launcher contract above).
- Unless `pair.json` names a `launcher`, the popup writes one to `launcher`
  in the plugin config dir (mode 0700) each time it opens. It refuses a
  config dir other users can write. It exports the
  popup's `PATH`, its `XDG_CONFIG_HOME`, `XDG_STATE_HOME`, `XDG_DATA_HOME` and
  `XDG_CACHE_HOME` when set, and its `HERDR_*` variables except the ones herdr
  sets per process and an inherited client socket (`HERDR_SOCKET_PATH`,
  `HERDR_CLIENT_SOCKET_PATH`, `HERDR_BIN_PATH`, `HERDR_ENV`,
  `HERDR_SESSION`, `HERDR_PLUGIN_*`, `HERDR_WORKSPACE_ID`, `HERDR_TAB_ID`,
  `HERDR_PANE*`), then `exec`s
  `HERDR_BIN_PATH`. The popup runs inside the server, so these are the
  server's own settings.
- Before the launcher goes in the code, the popup runs
  `plugin config-dir <plugin id>` through it the way the app does, from a
  minimal environment, and requires this plugin's config dir back with nothing
  on stderr within 5 seconds. A generated launcher is tested under a staging
  name and replaces the previous one only when it passes.
- The checklist shows `Endpoint <sock> via <launcher>`. When the state home is
  shared, the socket or launcher breaks a v2 rule, no launcher can be written,
  or the test run fails, the popup says why and offers no code: a v1 code
  would pair the phone with the user's own herdr instead.

A herdr that shares the user's config home but listens on another socket gets
a warning instead: an endpoint there would share `notifications.json` with the
user's own herdr. The phone keeps the launcher's path, so after moving herdr
or changing the environment it starts with, opening the popup once rewrites
the launcher in place.

## Pairing Code v3 (machine code)

Version 3 is the code `heeler-pair` shows on any macOS or Linux machine,
whether it runs Herdr TUI, herdr-core, tmux or Rex (ADR 0057). Its payload is a
version 1 payload, with the same fields, rules and canonical encoding. `sock`
and `herdr` are not fields of it, so a machine code never has a Herdr endpoint.

The version carries the one thing that differs: where the code was shown. A
v1 code comes from the popup inside a running Herdr TUI, and the app lists
that server on Add Host's last step whatever its look finds. A v3 code says
nothing of what the machine runs, so the app lists only what it finds. An app
that predates v3 rejects it with `unsupported_version` and asks for an update,
where a v1 code from the command would have saved a Herdr TUI Host for a
machine that may run no herdr.

`encodePairingCode` emits v3 for a payload with `machine: true`, and refuses
one that also names an endpoint. Like v2, this plugin's decoder does not read
it; the app's does.

### `heeler-pair`

```sh
npx -y heeler-pair@latest [--port <port>] [--address <address>]...
```

The command is this plugin's pairing screens and Enrollment entrypoint behind
`src/pair-cli.js`, with no herdr around them:

- `--port` and `--address` stand in for `pair.json`'s `ssh_port` and
  `addresses`. There is no launcher.
- Ceremony state lives in `$XDG_STATE_HOME/heeler/pairing` (default
  `~/.local/state/heeler/pairing`), created `0700`.
- The forced command names the Node that ran the command and
  `src/pair-accept.js` where npm unpacked the package, which only have to
  outlive the code's two minutes.
- It runs on macOS and Linux with Node 20 or newer.

`pair-cli/package.json` is the npm package's manifest: its `files` list names
the modules the command loads, and `test/pair-cli-package.test.js` holds that
list to the entry's import closure and its dependency ranges to this plugin's.
The package has its own version, so releasing it does not change
`HeelerPluginCompatibility.bundled` or make the app ask Hosts to update the
plugin. Release it with `make pair-cli`
([releasing guide](../docs/guides/releasing.md#publishing-heeler-pair)).
`pair-cli/` never reaches the `plugin` branch.

## Bootstrap Key lifecycle

Confirming the address checklist mints an ephemeral Ed25519 **Bootstrap Key**.
Its raw 32-byte seed rides in the Pairing Code (`seed`/`exp`); its public half
is written to `~/.ssh/authorized_keys` as a restricted line:

```
restrict,command="'<node>' '<plugin>/src/pair-accept.js' --state-dir '<state>' --pairing-id <id>" ssh-ed25519 <blob> herdr-pairing:<id>:exp:<unix-seconds>
```

- `restrict` plus the forced command mean the key can do exactly one thing:
  run the Enrollment accept entrypoint. The command embeds absolute paths
  because sshd provides no plugin environment.
- The trailing `herdr-pairing:<id>:exp:<unix-seconds>` comment marks the line
  so cleanup and the sweep can find it with no state beyond the file.
- All edits to `authorized_keys` are atomic (exclusive lock, temp file +
  rename) and preserve the file mode, so sshd `StrictModes` keeps accepting
  the file.

The line is removed on successful Enrollment (self-revoke), when the 2-minute
TTL expires, when the popup exits (including SIGTERM/SIGHUP), and by a sweep
of expired lines every time the popup starts — so a killed popup leaves at
worst a line that dies with its TTL and is swept at the next start. Pending
ceremony state lives under `$HERDR_PLUGIN_STATE_DIR/pending/<id>.json`, never
in the plugin checkout. On successful Enrollment the accept entrypoint writes
`$HERDR_PLUGIN_STATE_DIR/enrolled/<id>.json` (the enrolled fingerprint and
line); the popup polls for it to show the success screen and drive the revoke,
and clears it on exit. An invalid submission does not consume the line; the
app may retry until the TTL runs out.

### Enrollment accept protocol

The app connects with the Bootstrap Key and writes its Device Key public line
(`ssh-ed25519 <blob> [comment]`, printable-ASCII comment) followed by a
newline to stdin. The forced command answers with one line on stdout:

| Response | Meaning |
| -------- | ------- |
| `HERDR-ENROLL:OK:<SHA256:fingerprint>` | Device Key appended (or already authorized); bootstrap line revoked. Exit 0. |
| `HERDR-ENROLL:ERR:invalid_key` | Submission is not a bare Ed25519 public line. Line not consumed; retry allowed. Exit 1. |
| `HERDR-ENROLL:ERR:no_input` | Nothing arrived on stdin. Line not consumed. Exit 1. |
| `HERDR-ENROLL:ERR:expired` | TTL passed; the bootstrap line was removed. Regenerate the code. Exit 1. |
| `HERDR-ENROLL:ERR:unknown_pairing` | No pending ceremony (already used, cleaned up, or never existed). Exit 1. |

Human-readable detail goes to stderr. Manual demo from another machine:

```bash
# On the phone side stand-in: seed.key holds the Bootstrap Key in any format
# ssh accepts; the app itself uses the raw seed from the Pairing Code.
ssh -i seed.key <user>@<host> < device_key.pub
```

### Shared test vectors

`test-vectors/pairing-code-v1.json` is the single source of truth for the
envelope, consumed by the Node tests here and the Swift tests in the app.
Valid vectors must decode to the given payload and (unless `decodeOnly`)
re-encode to the exact code; invalid vectors must fail with the given error
code (`bad_prefix`, `unsupported_version`, `bad_encoding`, `bad_payload` —
these map to the "parse" step of the pairing failure taxonomy).
`test-vectors/pairing-code-v2.json` has the same shape plus each endpoint's
`socketPath` and `herdrPath`. The Swift tests decode it; the Node tests encode
its canonical codes and reject its invalid ones.
`test-vectors/pairing-code-v3.json` has the v1 shape under version 3: the
Swift tests decode it and the Node tests encode its canonical codes.

## Notification envelope (v1)

The encrypted Agent Notification payload (ADR 0008): the notify hook
encrypts it on the Host, the Push Relay and APNs carry it opaquely, and the
app's service extension decrypts it. One compact JSON object:

```json
{"v": 1, "kid": "<key id>", "n": "<nonce>", "ct": "<ciphertext>"}
```

### Cleartext fields

| Wire key | Type    | Meaning |
| -------- | ------- | ------- |
| `v`      | integer | Envelope version. This document specifies version `1`; any other integer is rejected (`unsupported_version`). |
| `kid`    | string  | Key id: the first 8 bytes of SHA-256 over the raw 32-byte Notification Key, unpadded base64url. Derived on both ends, never stored. The app uses it to select the right Notification Key (and thus Host) when several Hosts are registered. |
| `n`      | string  | 12-byte AES-GCM nonce, unpadded base64url. Freshly random per envelope. |
| `ct`     | string  | AES-256-GCM ciphertext followed by the 16-byte tag, unpadded base64url. |

A missing or mistyped field, invalid base64url, or wrong nonce/tag length is
rejected (`bad_envelope`).

### Ciphertext

AES-256-GCM under the per-host Notification Key, with the UTF-8 bytes of
`HERDR-NOTIFY:1` as additional authenticated data so a ciphertext re-framed
under another version fails authentication. Tampered material or the wrong
key is rejected (`decrypt_failed`) — GCM cannot tell those apart. The
plaintext is compact JSON:

| Wire key | Type    | Meaning |
| -------- | ------- | ------- |
| `pane`   | string  | herdr pane id the Agent lives in. Non-empty. |
| `kind`   | string  | Agent kind as herdr reports it (`claude`, `codex`, ...). Non-empty. |
| `status` | string  | The new Agent Status. An open set: decoders pass unrecognized values through. Non-empty. |
| `ts`     | integer | Unix-seconds of the status transition. Positive. |
| `project`| string  | Optional, display only: the workspace label the Agent runs in — the project name the app's alert leads with. Omitted when the Host cannot resolve it. At most 256 characters (the hook trims to 80 before encrypting). |
| `title`  | string  | Optional, display only: the Agent's terminal title with status glyphs stripped — what it is working on. Same absence and length rules as `project`. |
| `tab`    | string  | Optional, display only: the label of the tab the Agent runs in, sent only when it tells tabs apart (the Live Activity `tab` field rule). Same absence and length rules as `project`. |
| `directory` | string | Optional, display only: the Agent's launch directory (herdr's `cwd`), with the Host user's home shortened to `~`. Same absence and length rules as `project`. |

A plaintext that is not JSON or violates these rules is rejected
(`bad_payload`). Every rejection is a typed error on the app side; the
service extension answers any of them with a generic fallback banner, never
a crash.

### Canonical encoding

Encoders emit both JSON objects with the keys in table order and no
whitespace, so given inputs yield exactly one envelope; the shared vectors
assert on the exact string. An optional field with no value is omitted
entirely rather than sent empty, so absent, null, and `""` all encode
identically. Decoders do not depend on key order and ignore unknown fields at
either layer (additive v1 metadata). Any breaking change bumps `v`, and both
implementations must be updated together.

### Shared test vectors

`test-vectors/notification-payload-v1.json` is the single source of truth,
consumed by the Node tests here (encrypt direction: non-`decodeOnly` valid
vectors must be reproduced byte-for-byte) and the Swift tests in the app
(decrypt direction: valid vectors must yield the payload, invalid vectors —
including tampered-ciphertext and wrong-key cases — must fail with the given
error code: `bad_envelope`, `unsupported_version`, `decrypt_failed`,
`bad_payload`).

## Notification Registration file (v1)

Where a Host learns which devices to notify: the app writes this file over
SSH during Notification Registration; the notify hook reads it and POSTs one
push per device entry. It lives at `notifications.json` inside this plugin's
config directory (the app resolves that directory via
`herdr plugin config-dir`). Writers replace the whole file atomically
(temp file + rename). The app keeps at most one entry per device token and
herdr session; removing an entry revokes that device for that session. When
it reads the file from a Host it reaches, the app also removes every entry
carrying its current device token whose `key` is none of the Notification
Keys the device holds, since the device can decrypt none of its pushes. Such
an entry is left behind when a Host is removed while unreachable, and can be
an entry from before session scoping.

```json
{
  "v": 1,
  "devices": [
    {
      "token": "a1b2c3...",
      "key": "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
      "env": "production",
      "session": "",
      "notify": { "blocked": true, "done": true },
      "live_activity": { "token": "c4d5e6...", "started_at": "2026-01-01T00:00:00Z" }
    }
  ]
}
```

| Field            | Type    | Meaning |
| ---------------- | ------- | ------- |
| `v`              | integer | File format version. This document specifies version `1`; a reader finding any other value must treat the file as absent (send nothing) rather than guess. |
| `devices`        | array   | One entry per registered device. Empty means no notifications. |
| `token`          | string  | The device's APNs device token, lowercase hex. Unique within the file per `session`: a device with Hosts on several herdr sessions of this user has one entry per session. |
| `key`            | string  | Raw 32-byte Notification Key, unpadded base64url. Generated on the device, per Host. |
| `session`        | string  | The herdr session the entry was registered for: `""` for the default session (never the literal `"default"`), otherwise the session name. See [herdr sessions](#herdr-sessions). Entries without a string `session` were written by older apps and receive every session's deliveries. |
| `env`            | string  | `production` or `sandbox`: which APNs environment the token belongs to, following the app build that registered it. |
| `notify.blocked` | boolean | Send a push when an Agent becomes Blocked. |
| `notify.done`    | boolean | Send a push when an Agent reaches Done. A missing flag means do not send (fail closed). |
| `live_activity`  | object  | Optional per-device Live Activity registration. Present while the app is showing this Host's activity. See [Activity hook](#activity-hook). |
| `live_activity.token` | string | The per-activity APNs push token, 16 to 1024 lowercase hex characters, the shape the Push Relay accepts (`test-vectors/push-token-v1.json`). An entry whose token is anything else gets no Live Activity updates. Distinct from the alert `token`. |
| `live_activity.started_at` | string | ISO 8601 timestamp the app wrote when it started (or rotated) the activity. Ignored by the hook; preserved on rewrite. |
| `live_activity.pinned_pane_ids` | string[] | Optional. Pane ids the device has pinned, most-recently-pinned first. Reorders Live Activity rows; does not change eligibility or counts. Missing, null, non-array, or any non-string entry is ignored (treated as empty). |

Readers ignore unknown fields (additive v1 metadata); breaking changes bump
`v`, honored by plugin and app together.

### herdr sessions

Every herdr session of one remote user runs this plugin's hooks with the same
config and state directories, so all sessions read the same
`notifications.json`, and pane ids repeat across sessions. Each hook process
derives its own session from `HERDR_SOCKET_PATH` (`src/session.js`), checked in
this order:

1. Unset or empty: the default session (`""`).
2. Ends with `/herdr/sessions/<name>/herdr.sock` and `<name>` is a valid herdr
   session name (1 to 64 bytes of ASCII letters, digits, `.`, `_` and `-`,
   not `.` or `..`): that name. This comes first, so a session named `herdr`
   is not mistaken for the default.
3. Ends with `/herdr/herdr.sock`: the default session (`""`).
4. Anything else (for example a custom socket override): unknown.

A hook delivers alerts and Live Activity updates only to entries whose
`session` equals its own, plus legacy entries without a string `session`,
which every session delivers to as before. A hook whose session is unknown
delivers to legacy entries only. Names compare exactly (case-sensitive), and
the name `default` gets no special treatment. The delivery check also runs
before the debounce, so a session with no entries to deliver to neither sleeps
nor calls herdr to send anything.

Per-session hook state lives under `HERDR_PLUGIN_STATE_DIR/sessions/<name>/`
for a named session (`notify/` dedupe markers, `activity/claim.json`,
`activity/last-state.json`), so one session's dedupe, debounce claim, or ended
Live Activity never affects another. The default and unknown sessions keep
the paths earlier plugin versions used, directly under
`HERDR_PLUGIN_STATE_DIR`. A `410 Unregistered` still prunes by token across
every session (see the hook sections below).

`test-vectors/notification-session-v1.json` pins the name rule, the socket
path derivation, and the delivery rule; the Node tests here and the Swift
tests in the app both read it.

### Releasing a plugin version

Bump `version` in `herdr-plugin.toml`, `package.json` and `package-lock.json`
together with `test-vectors/plugin-version-v1.json` and
`HeelerPluginCompatibility.bundled` in the app; the Node and Swift tests
check that they agree. Move the demo plugin states in
`DemoScreenshotMode.swift` that stand for the current version to it, and
the one newer than the app past it. The app recommends updating any Host whose plugin is
older, and its per-feature notes (`HeelerPluginFeature`) trust the version
alone, so bump it with every change the app relies on rather than shipping
behavior under an unchanged number, as 0.3.0 and 0.4.0 did.

Before each plugin release, [refresh and review the bundled price table](#maintaining-the-price-table).

Once the bump is on `main`, run `make plugin` from the repository root to
publish it to the `plugin` branch, before the app release that bundles it:
the app's update notice installs from that branch. See
[Publishing the herdr plugin](https://github.com/ZingerLittleBee/Heeler/blob/main/docs/guides/releasing.md#publishing-the-herdr-plugin).

### Updating to 0.6.0

- A 0.6.0 plugin with an app that does not write `session` behaves as before:
  every entry is legacy and every session delivers to it.
- An app that writes `session` with a plugin older than 0.6.0: the old plugin
  ignores `session` and delivers every entry from every session, so Hosts on
  different herdr sessions of the same remote user receive each other's
  notifications (opening the wrong pane), and one event can arrive as two
  notifications. Update the plugin on each Host to fix this.
- Downgrading the app on a device after upgrading mixes up notifications of
  Hosts that share a server; after upgrading again, re-check each Host's
  Notifications toggle.

### Updating to 0.6.1

- Plugin 0.6.0 rejected some sidebar settings that herdr 0.9 accepts
  (`letta`, `machine`, token `rules`, a UTF-8 byte-order mark) and wrote the
  default layout and sort with a diagnostic. After the update, the next
  refresh, at server start or the next Agent Status transition, replaces that
  snapshot without a config edit.
- A Host whose rows Sync from plugin replaced while 0.6.0 rejected its
  settings keeps the default fields it saved; sync it again.

### Updating to 0.6.2

- Plugin 0.6.2 reads `addresses` from `pair.json` and offers them first in
  the pairing checklist. Older plugins ignore the field and list only the
  machine's own interfaces, so a Host behind a port mapping needs 0.6.2 to
  pair. Without `addresses` the checklist is unchanged.

### Updating to 0.7.1

- Plugin 0.7.1 emits a Pairing Code v2 from a herdr that runs outside
  `~/.config/herdr` and reads `launcher` from `pair.json`. Older plugins emit
  v1 there, which pairs the phone with the user's default herdr; re-pair such
  a Host after the update. A herdr in `~/.config/herdr` pairs as before.

### Updating to 0.8.0

- Plugin 0.8.0 counts [Claude Code Accounts](#usage). When herdr's
  environment sets `CLAUDE_CONFIG_DIR`, `~/.claude` no longer counts toward
  that Host's Claude Code usage; Heeler suggests it as an Account to add.
  Without `CLAUDE_CONFIG_DIR`, the totals stay as before.
- The first refresh after the update reads the Transcripts again to
  attribute them to Accounts and reads Claude Code limits anew. Without
  `CLAUDE_CONFIG_DIR`, Usage shows the previous totals meanwhile; with it,
  the totals start over and grow as the refresh reads.
- Older plugins ignore `usage-accounts.json`: Accounts added in Heeler count
  only once the Host runs 0.8.0.

### Updating to 0.9.0

- Plugin 0.9.0 counts [Codex Accounts](#usage) too. `usage-accounts.json`
  stays version 1: Claude Code's Accounts stay in its `claude` section, and
  every other program's sit under a new `programs` object keyed by herdr
  agent kind (`programs.codex`), with the same fields plus an optional
  `variable`. Heeler may list Accounts there for programs Usage does not read
  (for its launch presets and Chat); the plugin reads only `programs.codex`.
- Without Codex Accounts, Codex Token Usage and Usage Limits stay as before,
  and its cache is kept: the Default Account's records carry no Account. The
  report's `codex` entry now lists its Default Account and suggestions.
- Older plugins ignore `programs`: Codex Accounts added in Heeler count only
  once the Host runs 0.9.0, and older apps keep the section when they rewrite
  the file.

### Updating to 0.10.0

- Plugin 0.10.0 adds [Antigravity CLI (`agy`) Usage](#usage): local Token Usage
  from `transcript_full.jsonl`, per-Host Usage Limits (on by default, disabled
  with `--no-agy-limits`) via `agy -p "/usage" --output-format json` (`agy`
  1.1.11 or newer, and `usage-agy-limits` in herdr's macOS GUI session), and
  `programs.agy` Accounts.
- Because Antigravity CLI signs in once per Host, added Antigravity Accounts
  report their own Token Usage while reporting Usage Limits on the Default
  Account (`singleSignIn`).

### Updating to 0.10.1

- Plugin 0.10.1 knows the `backend` Agent List Field, which is `tui` on a
  herdr TUI Host. Older plugins take a row layout that holds it for malformed
  and push Live Activity updates without rows, so the Live Activity shows
  each Agent's default lines. The registration keeps the layout: the rows
  return with the next update, and nothing is registered again.
- It accepts a `live_activity.token` of 16 to 1024 lowercase hex characters.
  Older plugins skip a device whose token is longer than 200 characters, so
  its Live Activity gets no updates from the Host.
- The pairing popup no longer shows a Pairing Code its pane would cut, which
  looked whole and never scanned. It says how many rows and columns the code
  needs, paints the code once the pane is large enough, and repaints it when
  the pane is resized.
- The bundled price table is dated 2026-11-21 (also in Host Helper 0.5.12).

### Updating to 0.11.0

- Plugin 0.11.0 (and Host Helper 0.5.17) reports models and the top 10
  working directories for each day, today and the last 7 days, not only for
  30 days, so Heeler can show what one day cost per directory. Older plugins
  keep the 30-day lists, which Heeler shows with a note naming the update.
- The report is built from the cache the plugin already keeps: the update
  reads no Transcript again.

### Updating to 0.12.0

- Plugin 0.12.0 (and Host Helper 0.5.19) groups the working directories by
  Git repository: a linked worktree, or a folder inside a checkout, counts
  toward the repository's main checkout, and one folder reached through a
  symlink or in another letter case counts once. A grouped directory lists
  the top 20 directories it came from as `paths`, which Heeler shows when the
  directory is tapped. Older plugins keep one entry per working directory.
- A worktree that is gone keeps the repository it was last placed in. One
  deleted before the update is placed by the worktrees beside it, by a folder
  named after a repository, or, for an Antigravity CLI worktree, by the
  workspace of the conversation that made it. Otherwise it stays on its own.
- The report is built from the cache the plugin already keeps: the update
  reads no Transcript again.

### Updating to 0.14.0

- Plugin 0.14.0 (and Host Helper 0.5.24) counts Oh My Pi (`omp`) and Pi
  (`pi`) sessions in Token Usage beside Claude Code, Codex and Antigravity
  CLI, and names each program it reports with its capabilities, so Heeler
  lists a program without knowing it in advance. Older plugins report only
  Claude Code, Codex and Antigravity CLI.
- The first report after the update reads the Transcripts again to rebuild
  the plugin's Usage cache.
- **Usage Limits** reads **Max 5x** or **Max 20x** for a Claude Max sign-in
  instead of **Max**, and each Antigravity CLI window names its group, as
  Host Helper 0.5.23 does.
- When the pane is too small for the QR code, the pairing popup shows the
  Pairing Code as text to paste in Heeler. When it finds only private
  addresses, it suggests adding a reachable one.
- The install runs `npm ci --omit=dev`, so herdr skips the plugin's
  development tools.
- The bundled price table is dated 2026-12-13 (also in Host Helper 0.5.25)
  and prices `gpt-6.3-astra`.

### Updating to 0.16.0

- Plugin 0.16.0 keeps `~/.heeler/claude-answers/hook.sh` in place, which
  **Claude Code Answers** on the Host's page in Heeler needs. See
  [Claude Code answers](#claude-code-answers). Older plugins leave it out,
  and the switch asks for the update.
- The startup and event hooks place the script, so right after the update
  the switch can still ask for it until an Agent's status changes once.

### Updating to 0.16.1

- Plugin 0.16.1 prices `claude-opus-5-6` and `claude-sonnet-5-6` in Usage
  (price table 2026-12-25). Their Fast mode stays unpriced.
- A message in a copied or resumed conversation is no longer counted twice,
  and a file whose modification time alone changed no longer causes a full
  scan. The existing cache is kept.

### Updating to 0.17.0

- Plugin 0.17.0 records when each Agent's status last changed, so Heeler's
  **Last Activity** Agent sort keeps the order of Agents that finished while the
  app was closed. Changes from before the update carry no time.

## Usage

Plugin 0.7.0 adds Usage for Claude Code and Codex on Linux and macOS Hosts,
plugin 0.10.0 (and Host Helper 0.5.8) adds Antigravity CLI (`agy`), and
plugin 0.14.0 (and Host Helper 0.5.24) adds Oh My Pi (`omp`) and Pi (`pi`).
Open the Host's Usage section in Heeler, then **View Usage Details** for
today, 7-day and 30-day Token Usage, a daily chart, per-model totals and the
top 10 working directories, for each day and range from plugin 0.11.0 and
grouped by Git repository from plugin 0.12.0. Usage Limits show the account's windows and reset times; Codex shows only its default
limit group.

The plugin reads Transcripts locally. Transcript contents stay on the Host;
only aggregated usage, model names and directory paths reach Heeler over
SSH. Token Usage makes no network requests. For Usage Limits, the plugin
asks the installed programs, which handle their own sign-in and service
requests. Neither the plugin nor Heeler reads or receives their credentials.

The plugin learns its runtime from herdr the first time any Agent changes
status, or when herdr starts or restarts. Installing or updating the plugin
does not run a startup hook. If Usage asks for a runtime, use any Agent on
the Host once, then refresh Usage; restarting herdr also records it. Queries
return cached aggregates immediately and start a background refresh when
needed. Heeler re-queries while that refresh runs.

**Claude Code limits** is off by default and saved per Host on the device.
The toggle is available in both the Host's Usage section and the full Usage
page. Enabling it asks the Host's Claude Code for its plan limits through
the undocumented `get_usage` control request. This automated use of the
subscription is not officially supported; using Claude Code's own sign-in
does not establish that the use is permitted. Turning it off hides Claude
Code limits and leaves Token Usage and Codex limits available. On macOS,
Claude Code's sign-in is in the login keychain, which SSH sessions cannot
use, so the plugin's `usage-claude-limits` action reads the limits in
herdr's session. Start herdr from a terminal on the Mac, not over SSH.

**Codex limits** is on by default per Host on the device, with a toggle in
Usage Limits to turn it off (`--no-codex-limits`, Host Helper 0.5.9). Turning
it off hides Codex plan windows across Usage and widgets, skips spawning
`codex app-server` on updated Helpers and plugins, and keeps Codex Token Usage
counted.

**Vercel Token Pass limits** are off by default and turned on per Host with a
file. Install Vercel's [fx](https://fx.sh) CLI, sign in with `fx login vercel`,
then write `{"enabled": true}` to `vercel-limits.json` in the plugin's config
directory or, for Host Helper, in the directory it is installed in
(`~/.local/share/heeler/host-helper` on Linux). Heeler runs `fx usage --json` with the `fx` on
the recorded `PATH` at most once a minute, except on a forced refresh, and
shows the monthly window and, when the plan has one, the 5-hour window.
Without the file, `fx` never runs. There is no card when `fx` is missing, is
not signed in or has no Token Pass. Token Usage is not counted.

**Claude Code Accounts** (plugin 0.8.0) keep subscriptions apart when one
Host runs several, each from its own config directory (for example an Agent
started with `CLAUDE_CONFIG_DIR=~/.claude-2`). The Default Account is the
directory Claude Code uses in herdr's environment, `CLAUDE_CONFIG_DIR` or
else `~/.claude`, with the legacy `~/.config/claude` folded in. Heeler adds up
to three more and writes the list over SFTP to `usage-accounts.json` in the
plugin's config directory, beside `runtime.json`; the plugin only reads it,
so every device and Host entry that reaches that directory shares it. Each
Account reports its own Token Usage and, with Claude Code limits on, its own
Usage Limits; the Host total adds them up. An Account whose directory is
gone, or that resolves to a directory already counted, stays listed and
adds nothing.

Heeler suggests directories to add, and counts none until the user adds it:

- the `CLAUDE_CONFIG_DIR` a running Claude Code Agent was started with. On
  that Agent's status changes, the activity hook asks herdr for the pane's
  processes (`herdr pane process-info`) at most once per pane every 10
  minutes and reads only that variable from the Claude Code process's
  environment (`ps -E` on macOS, `/proc/<pid>/environ` on Linux). It keeps
  the directory in `usage/claude-agents.json` under the plugin's state
  directory for 30 days after it was last seen. macOS hides the environment
  of Apple platform binaries, and a `CLAUDE_CONFIG_DIR` set in a settings
  file's `env` is not visible at all.
- `.claude*` directories in `$HOME` and `claude*` directories in
  `${XDG_CONFIG_HOME:-~/.config}` that hold Claude Code's `.claude.json` or
  `projects/`, from one listing of each per refresh.

Dismissed suggestions stay in the file's `ignored` list.

**Codex Accounts** (plugin 0.9.0) follow the same rules from the file's
`programs.codex` section. The Default Account is `${CODEX_HOME:-~/.codex}`
in herdr's environment. Each added Account reports its own Token Usage and
its own Usage Limits, read by running Codex with that Account's
`CODEX_HOME` on its own one-minute cadence and falling back to the last
limits its own sessions recorded; the Host total adds them up. Suggestions
come from a running Codex Agent's `CODEX_HOME` (kept in
`usage/codex-agents.json`) and from `.codex*` directories in `$HOME` that
hold `auth.json` or `sessions/`. Each program's variable, Default Account
and markers come from one table in `src/usage/programs.js`.
Oh My Pi Transcripts are read from `~/.omp/agent/sessions` (`$PI_CONFIG_DIR`
replaces `~/.omp`) and from each profile's `agent/sessions` under
`profiles/`; Pi Transcripts from `~/.pi/agent/sessions`
(`$PI_CODING_AGENT_DIR` replaces `~/.pi/agent`) and from
`$PI_CODING_AGENT_SESSION_DIR`.

Token Usage covers at most 30 days and only the Transcripts still on the
Host. The page reports coverage, skipped compressed archives and Transcripts
it could not read. **Estimated API cost** uses a bundled price table, not
subscription billing; the page shows its date and any unpriced tokens. Models or service tiers without a
known price stay unpriced, except that Oh My Pi and Pi use the cost their
Transcripts record.

### Maintaining the price table

Before each plugin release, run this from the repository root:

```sh
node scripts/generate-usage-pricing.mjs
```

Review the generated [pricing.json](src/usage/pricing.json) diff, including
the price date, source URL/hash, model coverage and service-tier rates.
The generator uses LiteLLM, falling back to models.dev if that download
fails; `--source models-dev` selects the fallback explicitly. Review its
coverage because absent service-tier prices remain unpriced. Keep
[pricing.LICENSE](src/usage/pricing.LICENSE) aligned with the selected source.
The worker only reads the bundled table; it downloads no prices at runtime.

For an offline, reproducible update, use `--input FILE --date YYYY-MM-DD`
with saved source bytes, plus `--source models-dev` if those bytes use the
fallback format. After reviewing the table, run from the repository root:

```sh
npm ci --prefix plugin
node --test plugin/test/usage-pricing.test.js plugin/test/usage-query.test.js
UPDATE_USAGE_VECTOR=1 node --test --test-name-pattern='shared v1 vector' plugin/test/usage-worker.test.js
node --test --test-name-pattern='shared v1 vector' plugin/test/usage-worker.test.js
```

The table is mirrored into the Host Helper, so a changed table is a Helper
change. Bump `helper/version.json`,
[host-helper-version-v1.json](test-vectors/host-helper-version-v1.json) and
`HostHelperCompatibility.bundled`, then, from the repository root, regenerate the
mirror and manifest, which carries the version, and run the test that checks them:

```sh
node scripts/generate-host-helper-manifest.mjs
node --test plugin/test/helper-closure.test.js
```

Review the shared [usage-v1 vector](test-vectors/usage-v1.json) diff and the
Swift usage tests. If fixture costs change, update the Swift expectations so
the producer, vector, and Swift tests stay synchronized.

## Sidebar layout snapshot (v1)

`src/sidebar-hook.js` runs through `[[startup]]` at server start and live
handoff. It needs only `HERDR_PLUGIN_CONFIG_DIR`; startup has no
`HERDR_PLUGIN_EVENT_JSON`. Startup hooks are supported by herdr 0.7.5, so the
minimum herdr version stays 0.7.5.

The hook reads the config using the server environment inherited by plugin
processes, in this order:

1. `HERDR_CONFIG_PATH`, when set, is the exact source path.
2. Otherwise, `XDG_CONFIG_HOME/herdr/config.toml`, when `XDG_CONFIG_HOME` is set.
3. Otherwise, `HOME/.config/herdr/config.toml` (the system temporary directory
   replaces `HOME/.config` when `HOME` is unset).

Named sessions share this source; they do not add a session directory to its
path. The plugin parses TOML with `smol-toml`, validates the sidebar agent
layout and sort, then writes **`HERDR_PLUGIN_CONFIG_DIR/sidebar.json`**, next
to `notify.json`. It never writes this snapshot to `HERDR_PLUGIN_STATE_DIR`.
Writes use an exclusive mode **0600** temporary file followed by atomic rename;
a newly created plugin config directory has mode **0700**.

A UTF-8 byte-order mark is handled as herdr 0.9.4 handles its usual
placements: a leading U+FEFF is stripped, and a U+FEFF at the start of a
later line is removed only when the parser's error points at it, after which
parsing is retried. A U+FEFF that is string data, such as one at a line start
inside a multi-line string, parses and is kept. herdr 0.9.4 also removes a
U+FEFF elsewhere in a line, for example after indentation or after `=`, when
its parser's error points there; the plugin reports `parse_error` for such a
file.

`smol-toml` implements TOML 1.1, while herdr 0.9.4 reads TOML 1.0, so the
plugin accepts some files that herdr rejects: a newline or trailing comma
inside an inline table and the `\e` and `\xHH` string escapes pass here
although `herdr config check` reports them. `herdr config check` remains the
authority on whether herdr accepts a file.

```json
{
  "v": 1,
  "generated_at": 1757040000,
  "source": {
    "path": "/home/u/.config/herdr/config.toml",
    "found": true,
    "mtime_ms": 1757039000123
  },
  "agent_panel_sort": "priority",
  "sidebar": {"agents": {
    "row_gap": 0,
    "rows": [
      [{"token":"state_icon"},{"token":"terminal_title_stripped","fg":"#6c7086","dim":false}],
      [{"token":"$pin_icon"},{"token":"workspace","dim":true,"rules":[{"equals":"scratch","ignore_case":true,"hide":true}]},{"token":"agent"}]
    ],
    "rows_by_agent": {"claude":[[{"token":"terminal_title_stripped"}]]}
  }},
  "diagnostics": []
}
```

| Field | Type | Meaning |
| ----- | ---- | ------- |
| `v` | integer | Snapshot version, currently `1`. Swift treats any other version as absent. |
| `generated_at` | integer | Unix seconds when the snapshot was written. Unchanged sources retain their previous snapshot and timestamp. |
| `source.path` | string | Resolved herdr config path. |
| `source.found` | boolean | Whether the source was found. Missing source is `false`; a source that can be statted but cannot be read is `true` with a diagnostic. |
| `source.mtime_ms` | number or null | Source `mtimeMs`, including fractional milliseconds; `null` when the source cannot be statted. |
| `agent_panel_sort` | string | `spaces` (default) or `priority`; the input alias `workspaces` normalizes to `spaces`. Independent of Heeler's flat / by-Host grouping. |
| `sidebar.agents.row_gap` | integer | `0..65535`, default `0`. herdr's blank terminal rows between Agent entries, not between lines of one entry. |
| `sidebar.agents.rows` | token[][] | Whole default layout, at most 16 rows and 16 tokens per row. Empty layouts and rows are valid. |
| `sidebar.agents.rows_by_agent` | object | Canonical Agent id to whole replacement rows; default `{}`. Unlisted Agents use `rows`. |
| `diagnostics` | string[] | Empty on success or a missing source. Otherwise `parse_error`, `invalid_token`, `invalid_schema`, or `read_error`. Raw config values and parser excerpts are never included. |

Every token is an object, including TOML string tokens. Builtins are
`state_icon`, `state_text`, `machine`, `workspace`, `tab`, `pane`, `agent`,
`terminal_title`, and `terminal_title_stripped`. Custom names must match
`^\$[A-Za-z0-9_-]{1,32}$` and retain their `$` in the snapshot. A styled TOML
table accepts only `token`, `fg`, `bold`, `dim`, and `rules`: `fg` must be
`#RGB` or `#RRGGBB`; `bold` and `dim` must be booleans. Optional style fields
appear only when explicitly provided, preserving `false` and the original hex
case. Other config fields are ignored. This is validation of the exported
subset, not a substitute for `herdr config check` for unrelated herdr
settings.

`rules` is an array of at most 16 tables; herdr uses the first rule that
matches the token's text, and a matching rule with `hide = true` hides the
token. Every rule has exactly one condition: `equals`, `contains`, or
`starts_with` with a string, or `gt` or `lt` with a finite integer or float.
`ignore_case` must be a boolean and is allowed only next to a text condition,
so even `ignore_case = false` beside `gt` or `lt` is invalid. A rule's `fg`
follows the token `fg` grammar, and `bold`, `dim`, and `hide` must be
booleans; any other key is invalid. Rules need a text-valued token, so
`state_icon` accepts only `rules = []`. herdr 0.9.0 does not accept `hide`,
which herdr 0.9.1 added.

The snapshot exports each rule with only the fields it gave, in the order
`equals`, `contains`, `starts_with`, `gt`, `lt`, `ignore_case`, `fg`, `bold`,
`dim`, `hide`. Thresholds are JSON numbers, so `gt = 80` exports `80`. A
token with `rules = []` exports no `rules` field. The snapshot version stays
`1`: Swift readers ignore `rules`, so a rule never restyles or hides a token
in Heeler.

`rows_by_agent` accepts the 24 canonical ids verified against herdr v0.9.4:
`pi`, `claude`, `codex`, `gemini`, `cursor`, `devin`, `agy`, `cline`, `omp`,
`mastracode`, `opencode`, `copilot`, `kimi`, `kiro`, `droid`, `amp`, `grok`,
`hermes`, `kilo`, `qodercli`, `qwen`, `letta`, `maki`, and `muse`. Aliases,
case variations, and unknown ids are invalid. A future herdr release that
adds canonical ids, built-in agent tokens, styled-token keys, or rule fields
requires updating the validator, this README and the shared vectors together.
The validator follows herdr's grammar for these fields but is not a complete
copy of it: herdr also accepts a few unusual shapes that the plugin rejects
with `invalid_schema`, such as `ui = []`, `agents = []` under `[ui.sidebar]`,
or a rule written as an array (`rules = [["x"]]`).

Missing files or fields use the snapshot defaults: sort `spaces`, `row_gap: 0`,
`rows: [[{"token":"state_icon"},{"token":"workspace"},{"token":"tab"}],
[{"token":"agent"}]]`, and `rows_by_agent: {}`. These are not herdr 0.9's
defaults: herdr 0.9.0 and later put `machine` after `state_icon` in the
first row, which Heeler does not render, and the snapshot defaults leave it
out. TOML parse errors, invalid tokens, or invalid schema revert the
**entire layout and sort** to those defaults with a diagnostic. Read errors
also produce defaults with a diagnostic and are retried at the next
invocation.

Both `notify-hook.js` and `activity-hook.js` refresh at the beginning of
`main()`, before debounce, dedupe, or no-device exits. An unchanged source
path, existence, and `mtimeMs` reuses a snapshot without diagnostics, without
reparsing or rewriting. A snapshot with diagnostics is parsed again at every
refresh, so an updated plugin replaces an older plugin's rejection without a
config edit, and it is rewritten only when the result changes. A
missing/corrupt snapshot is rebuilt. Other changes that preserve the source
mtime are not detected. Snapshot write failures are logged but do not prevent
the event hooks from delivering notifications.

There is no watcher and config reload does not run startup hooks. A config
edit with no Agent Status transition is picked up at the next transition or
server start. The snapshot reflects the file on disk, not any live TUI
`agent.view.set` sort override. It is this Host's own herdr configuration: a
herdr client elsewhere that has this Host as a saved machine renders its
sidebar from that client's own settings, as herdr's configuration docs
describe. Heeler updates this plugin only when the user asks on the Host's
page; older installations have no `sidebar.json`, which the app treats as nil
without a version gate.

Swift readers ignore unknown fields and drop individual unknown token names,
such as `machine`. The app resolves whole layouts in this order: the Host's
saved user layout, the Host's plugin snapshot, Heeler default. There is no
global user layout, and the default is never offered as a choice. Rows are
never merged across sources. Its renderer skips `state_icon` and
`state_text` because Heeler draws Agent Status itself, as the ring around
each Agent's mark or the app's own `status_badge` field; `$name`
resolves as plain text from `AgentInfo.tokens["name"]`. Heeler's Pin is
independent. Styles are retained in the Swift model; rendering may ignore
them (color is ignored by default).

### Shared test vectors

`test-vectors/sidebar-layout-v1.json` is shared by the Node parser tests and
the Swift snapshot decoder tests, and registered as a `HeelerTests` resource.
Its `valid` and `invalid` arrays contain `name`, `toml`, and a full expected
`snapshot`; invalid entries also contain the expected `error` diagnostic.
Node asserts normalized layout equality and whole-layout fallback. Swift
consumes the structured snapshots to assert decoded layout, defaults, and
diagnostics, expecting the app to drop token names it does not model, such as
`machine`, and to ignore `rules`; it does not parse TOML. A U+FEFF in a
vector is written as the JSON escape `\ufeff`, so it stays visible. Change the
contract and vectors together.

## Notify hook

The manifest `[[events]]` hook on `pane.agent_status_changed` runs
`src/notify-hook.js` as one short-lived process per Agent Status transition;
there is no long-running watcher. Only **Blocked** and **Done** notify, and
only for devices whose registration entry sets the matching `notify` flag.

Anti-noise, in order:

1. **Debounce**: the script sleeps ~5 s, re-checks the pane's current status
   through `HERDR_BIN_PATH` (`herdr agent get <pane>`), and aborts if the
   status moved on (or the agent is gone).
2. **Dedupe**: the last notified status is recorded per pane under
   `HERDR_PLUGIN_STATE_DIR/notify/` (`HERDR_PLUGIN_STATE_DIR/sessions/<name>/notify/`
   for a named [herdr session](#herdr-sessions)); a same-status repeat sends
   nothing. A *different* status that survives its own debounce re-arms the
   pane.

Each eligible device gets one `POST https://heeler-apns.bybee.dev/push` by
default (see `relay/README.md`), carrying the encrypted envelope and an opaque
per-pane `collapse` key (derived from the device's Notification Key and the
pane id, so the relay cannot guess the pane while newer statuses still replace
older notifications). Transient failures (network errors, 429, 5xx) are
retried up to 3 attempts; a `410 Unregistered` verdict prunes every entry
with that token from `notifications.json`, whatever its session (preserving
any fields this plugin does not understand);
other 4xx verdicts are final.

Plugin-side settings live in `notify.json` next to the registration file in
the plugin config dir:

| Field            | Type    | Meaning |
| ---------------- | ------- | ------- |
| `relay_url`      | string  | Optional Push Relay base URL override for a self-built app. Defaults to `https://heeler-apns.bybee.dev`; the app writes the resolved value during Notification Registration. |
| `debounce_ms`    | integer | Debounce sleep override for the alert notify hook. Default 5000. |
| `activity_debounce_ms` | integer | Latest-wins debounce sleep for the Live Activity hook. Default 1500. |
| `retry_delay_ms` | integer | Delay between retry attempts. Default 1000. |
| `quiet_while_active_seconds` | integer | On macOS, skip a Blocked or Done push while the console is unlocked and the keyboard or mouse was used within this many seconds, because the user already sees the pane; the pane counts as notified, so the same status does not push later. Herdr TUI hosts only. Default 0 (off). |

### Hook event JSON (verified against herdr 0.7.5)

`HERDR_PLUGIN_EVENT_JSON` as captured empirically from a live herdr 0.7.5
event hook invocation — note the `event` value is snake_case on the wire even
though the manifest subscribes to the dot name:

```json
{"event":"pane_agent_status_changed",
 "data":{"type":"pane_agent_status_changed","pane_id":"wV:p1",
         "workspace_id":"wV","agent_status":"blocked","agent":"claude"}}
```

`agent` (plus `title`, `display_agent`, `state_labels` per herdr source) is
optional. herdr's wire shapes carry no stability guarantee, so the hook parses
leniently: it requires only `data.pane_id` and `data.agent_status` and ignores
everything it does not recognize.

## Activity hook

The second manifest `[[events]]` hook on `pane.agent_status_changed` runs
`src/activity-hook.js` as its own short-lived process. herdr invokes both
this command and `src/notify-hook.js` for the same event (verified on
0.8.0); there is no in-plugin dispatcher. It is independent of the alert
notify hook: `notify` flags do not gate it, and a Host with no
`live_activity` registration delivered to this hook's
[herdr session](#herdr-sessions) sends nothing. The `activity/` paths below
are relative to the session's state directory.

The hook lists the Host's agents through `HERDR_BIN_PATH` (`herdr agent list`),
resolves workspace labels best-effort through `herdr workspace list`, and drives
one Live Activity per Host. Eligible statuses are **Working**,
**Blocked**, and **Done**; idle and unknown panes are hidden. The encrypted
details envelope uses the same Notification Key as alerts, sealed under AAD
`HERDR-ACTIVITY:1` (see
[live-activity-content-v1.json](test-vectors/live-activity-content-v1.json)).

Anti-noise, in order:

1. **Cheap exits**: no device has a `live_activity` object with a plausible
   hex token, valid env, and 32-byte key; or `activity/last-state.json`
   recorded `ended: true` and the incoming status is not working/blocked/done.
2. **Latest-wins debounce**: the script writes `activity/claim.json` and
   sleeps `activity_debounce_ms` (default 1500). A newer claim from an
   overlapping invocation wins; the loser exits without sending.
3. **Unchanged snapshot**: a `{pane_id: status}` map identical to last-state
   sends nothing.

An empty eligible set sends `event: end` (skipped if already ended) with zero
counts, `dismissal_date` equal to the timestamp, and an envelope whose
`agents` array is empty. Otherwise it sends `event: update` with
`stale_date` = timestamp + 900. Priority is **10** only when some pane is
blocked now and was not blocked in last-state (absent last-state counts as
empty); otherwise **5**.

Each eligible device gets one `POST /push` with `kind: liveactivity`, the
activity token, and the sealed envelope. Transient failures (network errors,
429, 5xx) are retried up to 3 attempts. A `410 Unregistered` verdict deletes
only that entry's `live_activity` field, preserving the alert `token`, `key`,
`notify` flags, and any field this plugin does not understand. A relay-origin
`413` degrades the envelope once per step (drop every `title` while retaining
the displayed workspace/kind/status, then send `agents: []`) and retries;
the hook also pre-degrades when the projected ciphertext would exceed the Live
Activity size budget.

Last-state (`activity/last-state.json`: `sent_at_ms`, `statuses`, `ended`) is
written only after at least one successful delivery. All state writes are
temp-file + rename.

For a Claude Code or Codex Agent's event, the hook also looks up the config
directory that Agent runs with, as a [Usage](#usage) Account suggestion. The lookup
runs beside the Live Activity update, gives up after 3 seconds, and never
fails the hook.

## Status time hook

The third manifest `[[events]]` hook on `pane.agent_status_changed` runs
`src/status-time-hook.js`. It reads the Agent with `herdr agent get` and sets
the pane token `heeler_status` to `<state_change_seq>:<Unix milliseconds>`,
the time the hook started, with
`herdr pane report-metadata --source heeler --seq <state_change_seq>`. herdr
accepts only a higher `--seq`, so the first time recorded for a state stays.

It stamps `working`, `blocked` and `done`, and `idle` only when
`completion_seq` equals `state_change_seq` (herdr 0.9.3 or newer), so an Agent
that merely started or was restored gets no time. The app uses the token only
while its sequence matches the Agent's `state_change_seq`, and otherwise the
time it saw the change itself. The time is the Host's clock.

herdr keeps tokens in memory and restarts the sequence with the server, so a
herdr restart drops the recorded times. No startup hook restores them.

## Tests

```bash
npm test
```

Uses Node's built-in test runner; no test dependencies.
