# The store-shots rig

`scripts/store-shots.py` runs real Claude Code and Codex sessions on throwaway
repositories behind an isolated backend, for captures that show Agent content.
Using quota for them is expected. Run commands from the repository root.

## Start the Agents

```sh
python3 scripts/store-shots.py up
```

This takes a few minutes. It creates `~/workspace` (the app shortens paths only
under the Host user's home), starts two herdr sessions, and runs eleven Agents:
Storefront (left Blocked), Docs, Search, Inventory (a Chat reply with a code
block and bullets), Mobile App, Analytics, Notifications and Admin Dashboard,
plus Payments API (the richest Changes page, with three staged files), Auth
Service and Release CLI on the second session. Eleven rows fill an iPhone
Console. It refuses a `~/workspace` it did not create;
pass `--workspace` to use another directory. Later commands use the
directory `up` used.

### Captures that list conversations

Resume and Chat read the Host's `$HOME`, which is the rig's own home, and the
rig links that home's `.claude`, `.codex` and `.gemini` to yours, so Resume
would list your own conversations, under paths with your user name. For any
capture that shows Resume or a conversation list, start the rig with
`--workspace /tmp/heeler-shots/home/workspace`, so its paths read
`~/workspace/...` there, and once the Agents are up run:

```sh
python3 scripts/store-shots.py private
```

It replaces those three links with folders that keep your logins and settings
but hold only the rig's conversations. Run it again after starting a
conversation, before capturing. `down` also removes the rig's lines from
`~/.codex/session_index.jsonl` and Claude Code's temporary folders for the rig's
repositories.

The plugin's hooks fill Usage, so `up` runs `npm ci` in `plugin/` when a fresh
worktree has no `node_modules`. The rig's `HOME` links your Claude Code, Codex
and Antigravity logins and `~/Library/Keychains`, which Usage Limits read, and
its `bin` links `claude`, `codex` and `agy` so the plugin records where each
program lives.

## Connect a simulator

Boot a simulator nobody else uses, install and launch Heeler, then copy the
`ssh-ed25519` line from its Add Host sheet:

```sh
python3 scripts/store-shots.py seed "$UDID" "ssh-ed25519 AAAA... heeler" --clock 9:41
```

It backs up the preferences, adds the Hosts "Studio Mac" and "Build Server",
selects dark appearance and overrides the status bar. Leave out `--clock` on
iPad: a fixed time contradicts the Dock's calendar and "Read at" labels. Undo it
with `store-shots.py restore "$UDID"`.

The Hosts row shows `user@address`, so the Hosts point at `studio-mac.local`
and `build-server.local`, which `dns-sd` answers with `127.0.0.1` until
`store-shots.py down`. Seeding also clears saved Agent List Fields, so the
Console shows the default rows from the plugin's `sidebar.json` (workspace,
then the Agent's name), and turns on each Host's Claude Code limits. Both Hosts
share one `HOME`, so Usage's All Hosts counts every session twice; pick Studio
Mac before capturing it.

On iPhone the eleven rows fit the screen, so the large title always comes with
the search field. The title collapses once the rows arrive after launch; pull
the list down to show both.

Drive the app with `scripts/sim-driver.py` (`--help` lists its commands). Before a
capture:

- `store-shots.py working` turns the Search ring.
- `store-shots.py diff` makes Payments edit files. Capture while it works, since
  its reply scrolls the colored diff away.
- Collapse the Agent header from the More menu when text behind it distracts.
- Check the keyboard's paste bar for Mac clipboard contents, and remove
  `zh-Hans-US` from a simulator's `AppleLanguages` if its keyboard shows Pinyin.

### Lock Screen

The Live Activity image is a real activity on the simulator's Lock Screen. Turn
on Settings › Notifications and the Host's switch there, start the activity from
the Host's page, then lock the simulator and allow Live Activities when the
Lock Screen first asks.

The card lists two of the Host's Agents, Blocked before Done before Working.
Payments API, Auth Service and Release CLI are on Build Server, so Studio Mac's
card never shows them. Open Done Agents until one is left. If none is left,
give an idle Agent on the Host a small task and wait for Done:

```sh
python3 scripts/isolated-herdr-backend.py --root /tmp/heeler-shots run --session default -- \
  agent prompt dark-mode "Add a short JSDoc comment above each exported function in src/settings.js."
```

Then run `store-shots.py working`, wait a few seconds after Search's ring turns
in the app so the activity has the row, lock, and press Home once: a screen
that has just locked is dim and has no status bar. Capture about three seconds
later, when "Swipe up to open" has settled. Search finishes a task it has done
before within about fifteen seconds, so a second take needs a new prompt for
`search-ranking`.

The kept capture set its clock with a full timestamp,
`simctl status_bar override --time 2026-11-22T09:41:00.000+08:00`; ISO forms
without milliseconds are rejected. The README and the landing page use a
capture taken with `--mask=ignored`, which keeps the corners square.

### Servers

This image needs one Host that runs Herdr TUI, herdr-core, tmux and Rex, which
`store-shots.py up` does not build. Start an isolated backend
(`scripts/isolated-herdr-backend.py --root DIR start`) and add the other three
behind its sshd, which runs every command with `DIR/home` as `HOME`:

- tmux: link `tmux` into `DIR/bin`, start a server with `TMUX_TMPDIR` under
  `DIR`, and export the same `TMUX_TMPDIR` from `DIR/force-command.sh`.
- herdr-core: link the binary to `DIR/home/.local/bin/herdr-core` and start a
  core with that `HOME`.
- Rex: run `rex server run --listen "DIR/home/Library/Application Support/rex/server.sock"`
  with a state directory under `DIR`.

While the Agents rig is up, `studio-mac.local` already answers. Without it,
`dns-sd -P "Studio Mac" _ssh._tcp local PORT studio-mac.local 127.0.0.1`
answers it while it runs. Check that the sshd's port is free on every address
before choosing it. Any port but 22 shows in the row.

Add the Host through Add Manually, so the wizard finds all four Servers, or
seed it in place of the Agents rig's Studio Mac and turn each Server on from
its Host page. A Server switch there ignores an instant `idb ui tap`; hold it
with `--duration 0.15`. Until a Host page has been opened, the Hosts list draws
the Servers it found as dashed tags, so open each Host once before capturing.

The image cuts the Hosts list's row and the Host page's Servers section. On iPad,
capture both pages in portrait from a window, where each is a 580-point sheet;
`compose_servers.py` rejects a capture of another size. The iPhone Duo image
reuses the iPhone captures.

## Clean up

Ask before this if the user is still reviewing images, since a retake otherwise
reruns every Agent.

```sh
python3 scripts/store-shots.py down
```

It stops the backend and removes the repositories, their Claude Code projects
and session files, their trust entries in `~/.claude.json` and
`~/.codex/config.toml`, and their Codex rollouts. `~/.claude/history.jsonl` keeps
the prompts. Shut down any simulator you booted.
