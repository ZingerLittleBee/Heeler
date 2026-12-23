# Connect Herdr TUI

Herdr TUI is the terminal app you start with `herdr`. Heeler connects to it over SSH and shows its Workspaces, Agents, and terminals on your iPhone or iPad. Agents in the Herdr desktop app belong to [Herdr Core](herdr-core.md) instead; on a machine that runs both, each is a Server of the same Host in Heeler. On macOS and Linux, the [Heeler plugin](#the-heeler-plugin) adds QR pairing, Agent Notifications, Live Activity, and Usage.

## Before you start

- [Heeler](https://apps.apple.com/app/id6797263135) installed on your iPhone or iPad.
- SSH enabled on the Host: [Prepare the Host](overlay-networks.md#prepare-the-host) for macOS or Linux, or [Windows setup](windows-setup.md#1-enable-ssh) for Windows.
- Herdr TUI 0.7.5 or newer installed and running, or 0.9.3 or newer on native Windows (see [Install and start Herdr TUI](#install-and-start-herdr-tui) below).
- Optional: [Node.js](https://nodejs.org/) 20 or newer on macOS or Linux for the [Heeler plugin](#the-heeler-plugin). On Ubuntu 24.04 and Debian 12, `sudo apt install nodejs` installs Node 18, which is too old; install Node 20+ via [NodeSource](https://nodesource.com/), `fnm`, `nvm`, or Homebrew.
- A way for your phone to reach the Host: directly on the same network, over an [overlay network](overlay-networks.md), or through a [Jump Host](vps-jump-host-setup.md). A Host can have [multiple routes](host-routes.md).

## Install and start Herdr TUI

Install Herdr TUI from [herdr.dev/tui](https://herdr.dev/tui/) (`herdr.dev` itself leads to the Herdr desktop app). Then start it as the account Heeler signs in to:

```sh
herdr
```

`herdr --version` prints the version. A named session, started with `herdr --session work`, keeps its own Workspaces, and Heeler lists it as a Server of its own.

On Windows, follow [Windows setup](windows-setup.md), which also starts Herdr at boot.

## Add a Host

Start Herdr first. On macOS and Linux, the quickest way is to [scan a Pairing Code](pairing.md): it adds the Host with its key and fingerprint and goes straight to [choosing the Servers](#2-choose-the-servers). Otherwise add the Host by hand.

### 1. Connect

1. In **Hosts**, tap **+**, or **Add Manually** when empty.
2. Enter the **Address** and your SSH **User**. **More Options** has the port, a Jump Host and an overlay network.
3. Pick **Device Key**, **RSA Key**, or **Password**. For **Device Key**, copy the public-key line into `~/.ssh/authorized_keys` on macOS or Linux (`chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys`). On Windows, follow [Set up Device Key on Windows](windows-setup.md#set-up-device-key-on-windows).
4. Tap **Connect**, check the Host's key fingerprint, and tap **Trust and Continue**.

If the Host asks for a second step after your key or password, such as a Duo push or a one-time code, Heeler shows its question in a **Sign In** sheet: type the answer and tap **Continue**.

| Connect | Trust |
| --- | --- |
| <a href="images/hosts/add-host-connect.png"><img src="images/hosts/add-host-connect.png" width="260" alt="New Host sheet on the Connect step with Address, User, More Options, and the Connect button"></a> | <a href="images/hosts/add-host-trust.png"><img src="images/hosts/add-host-trust.png" width="260" alt="New Host sheet on the Trust step showing Trust this Host?, the key fingerprint, Copy the Command That Prints It, and Trust and Continue"></a> |

### 2. Choose the Servers

Heeler looks once without starting anything and lists what the machine runs:

<a href="images/hosts/add-host-servers.png"><img src="images/hosts/add-host-servers.png" width="300" alt="New Host sheet on the Servers step listing Herdr TUI, Herdr Core, and Tmux as checked and Rex as not running, an optional Name field, and Add Host with 3 Servers"></a>

| Heeler found | What to do |
| --- | --- |
| Herdr TUI | Leave it checked and tap **Add Host with 1 Server**. |
| Herdr TUI beside Herdr Core, Tmux, or Rex | Check each one you want in Heeler. They are all Servers of this one Host. |
| No Herdr TUI | Add the Host anyway. Start `herdr`, open the Host, tap **Scan Again**, and turn on **Herdr TUI**. |
| A named session | While it runs, it is listed as **Herdr TUI · name**: check each one you want. For one that is stopped, add the Host, open it, tap **Add by Name…**, choose **Herdr TUI**, type the name, and tap **Turn On**. |

Each Server has a switch on the Host's page. Tap a Server that is on to open its own page, with its checks and the Heeler plugin. The connection is the Host's, under **Routes**.

<a href="images/hosts/host-page.png"><img src="images/hosts/host-page.png" width="300" alt="Host page for Studio Mac showing Herdr TUI, Herdr Core, and Tmux running with their switches on, Rex not running, Scan Again, Add by Name…, Routes with the route in use, and Plugin & Helper"></a>

**It worked if** the Host's row in **Hosts** shows a green **Herdr TUI** tag and its Agents and terminals load. [Agents and Terminals](agents-and-terminals.md) covers what you can do from there.

## When it does not connect

Open the Host and tap **Herdr TUI**. **Preflight** runs five checks in order and stops at the first one that fails, with a line that says what to fix. Tap **Run Checks Again** after each fix.

| Check that fails | What to do |
| --- | --- |
| **SSH connection** | Heeler could not reach the Host or sign in. Fix what the line names: the address, the port, or the key or password. |
| **Herdr installed**, with **No Herdr socket at …** | Herdr isn't installed, has never run as this account, or runs under another session name. Install and start Herdr, or add the named session with **Add by Name…**. |
| **Herdr server running**, with **Could not open the Herdr socket at …** | Start `herdr` on the Host. If it is running, set `AllowStreamLocalForwarding yes` in `sshd_config` and reload `sshd`. On Fedora, RHEL, and their rebuilds, see [SELinux on a Fedora or RHEL Host](selinux.md). |
| **protocol compatible** | Update Herdr on the Host. |

## The Heeler plugin

The Heeler plugin runs inside Herdr TUI on macOS and Linux. Connecting, terminals, and Chat work without it. With it you also get:

- [Pairing by scanning a code](pairing.md).
- [Agent Notifications and Live Activity](notifications.md), also with Heeler closed.
- [Usage](usage.md): Token Usage and Usage Limits.
- [Claude Code Answers](chat.md#claude-code-answers) in Chat.

Install it on the Host. It needs Node.js 20 or newer:

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

Or install it from Heeler: open the Host, tap **Herdr TUI**, tap **Heeler Plugin**, and tap **Install Plugin**.

**It worked if** the **Heeler Plugin** row shows a version. When a newer plugin is out, the same row offers **Update Plugin**: see [Update the Heeler plugin and Host Helper](updates.md).

The plugin doesn't run on native Windows, where the row reads **Not supported on Windows**. Herdr Core, Tmux, and Rex Hosts use the [Host Helper](herdr-core.md#host-helper) instead.

## Helper Workspaces

In **Agents By Workspace**, a Workspace whose `heeler_lead` token holds the lead Workspace's id is shown inside its lead's card, with no `└` in its name. Herdr doesn't record which Workspace started another, so whatever creates the helper sets the token, from a pane of the lead: `herdr workspace report-metadata <helper workspace id> --source <name> --token "heeler_lead=$HERDR_WORKSPACE_ID"`. The helper's id is the one `herdr workspace list` shows, and `<name>` is any name for what sets the token. Without a token, a Workspace whose name starts with `└` is still shown inside the card of the Workspace above it. A token that names a Workspace that is not on the Host leaves the helper shown as its own card. A helper inside its lead's card sits under a **Helpers** group that you can fold. Pinning the lead keeps its helpers in its card. Pinning a helper moves it out of the card to its own place among the pins. A search that matches only the helper shows it as its own card, and a search that matches the lead shows it with only the helpers that match, and opens the group.

## Chat

**Run on: Mac or Linux**

On Herdr TUI, Chat follows each Agent through Herdr's integration for its program. Check them:

```sh
herdr integration status
```

If a program doesn't read `current`, install its integration, then restart that Agent:

```sh
herdr integration install claude
```

Replace `claude` with `codex`, `pi`, `omp`, `grok`, `opencode`, `antigravity-cli`, or `droid` as needed. OpenCode must be version 2.x, and the Host needs `sqlite3` or `python3` for it.

- **Codex:** start it with `codex --no-daemon`: see [Codex](chat.md#codex).
- **Amp, Droid, and Devin CLI:** see their sections in [Chat with an Agent](chat.md).
- **An OpenCode launcher with its own name or database:** see [OpenCode under another name](chat.md#opencode-under-another-name).
- **Native Windows:** see [Windows setup](windows-setup.md#supported-features-and-further-checks) for the programs Chat supports.

**It worked if** opening the Agent shows **Show Chat** and its conversation. If Chat reads **Waiting for Conversation**, see [Chat troubleshooting](chat-troubleshooting.md#waiting-for-conversation).

## Known limits

- The Heeler plugin, and with it Agent Notifications, Live Activity, and Usage, needs macOS or Linux.
- QR pairing needs macOS or Linux. Add a Windows Host by hand.

Checked against Herdr 0.9.5 and Heeler plugin 0.16.0 on 2026-12-23.
