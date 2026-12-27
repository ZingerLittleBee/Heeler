# Host Helper

Host Helper is a single background service Heeler installs once on a macOS or Linux Host for [Herdr Core](herdr-core.md), [Tmux](tmux.md), and [Rex](rex.md) Servers. It powers Agent Notifications, Live Activity, Usage, and Pi/Oh My Pi Chat extensions.

[Herdr TUI](herdr-tui.md) uses the [Heeler plugin](herdr-tui.md#the-heeler-plugin) instead, and native Windows Hosts do not run Host Helper.

## Before you start

- [Heeler](https://apps.apple.com/app/id6797263135) connected to a macOS or Linux Host with [Herdr Core](herdr-core.md), [Tmux](tmux.md), or [Rex](rex.md) turned on (Rex needs Host Helper 0.5.14+).
- [Node.js](https://nodejs.org/) 20 or newer on the Host (no `npm` needed). On Ubuntu 24.04 and Debian 12, `sudo apt install nodejs` installs Node 18, which Host Helper rejects; install Node 20+ via [NodeSource](https://nodesource.com/), `fnm`, `nvm`, or Homebrew.
- On Linux, `systemd` user services (`systemd --user`). Native Windows and non-systemd Linux environments do not support Host Helper.

## What it adds

One Host Helper covers every **Herdr Core**, **Tmux**, and **Rex** Server on the machine. Connecting, live terminals, and everyday Chat work without it.

| Feature | Without Host Helper | With Host Helper |
| --- | --- | --- |
| Connecting, live terminals, and Chat for Claude Code, Codex, Grok Build, Antigravity CLI, Devin CLI, Droid, Amp, and OpenCode | Works | Works |
| **[Agent Notifications](notifications.md)** | None on Herdr Core and Tmux; [Rex shows banners only while Heeler is open](rex.md#foreground-alerts) | **Blocked**, **Error**, and **Done**, also with Heeler closed |
| **[Live Activity](notifications.md)** | None | Keeps updating with Heeler closed |
| **[Usage](usage.md)** | None | Token Usage, Usage Limits, and Home Screen / Lock Screen widgets |
| **Pi** and **Oh My Pi** Chat | Pi binds only when started by Heeler (or via [Heeler's extension](chat-agents.md#pi-and-oh-my-pi)); Oh My Pi binds after its first message | Installs `heeler-session.js` automatically so Chat follows every session, `/new` included |
| **Tmux** status extras | Claude Code uses [Claude Code hooks](tmux.md#claude-code-hooks) | Adds OSC 7501 status for Codex, Grok Build, OpenCode, Oh My Pi, and Antigravity CLI, plus desktop Esc cleanup for Claude Code |

Host Helper never starts Herdr Core, Tmux, or Rex; while none runs, it waits. Installation never edits Claude Code's settings or Codex's hooks, and **Remove** deletes its files and service.

## Install the Helper

Host Helper is bundled inside Heeler. Open it from **Hosts > your Host > Plugin & Helper > Host Helper**, or from any **Herdr Core**, **Tmux**, or **Rex** Server page.

### 1. Review the files

In the **Host Helper** sheet, inspect **Files This Writes** before installing:

- **Helper:** `~/.local/share/heeler/host-helper` (Linux) or `~/Library/Application Support/heeler/host-helper` (macOS).
- **systemd Unit** (Linux) or **LaunchAgent** (macOS): user service running the Helper with your Node.js binary.
- **Pi & Oh My Pi:** the `agent/extensions` folders receiving `heeler-session.js`.

<a href="images/herdr-core/host-helper-sheet.png"><img src="images/herdr-core/host-helper-sheet.png" width="300" alt="Host Helper sheet before install: Not Installed, an Install button, and Files This Writes listing Helper, LaunchAgent, and Pi & Oh My Pi with file counts"></a>

### 2. Install and enable linger

1. Tap **Install**.
2. On Linux, if **Systemd Linger** appears, tap **Turn On Linger** (runs `loginctl --no-ask-password enable-linger`; if refused, run the `sudo loginctl enable-linger <user>` command shown in the sheet).

**It worked if** the **Host Helper** row shows the installed version and the sheet reads **The Host Helper is running.**

On macOS, `node` may appear under Login Items; after a reboot, the Helper starts again once Heeler connects or opens the Host page, and Claude Code Usage Limits may read **need your own login on this Mac** while Token Usage still counts.

Next, enable **Agent Notifications** and **Live Activity** in [Get Agent Notifications and Live Activity](notifications.md). [Usage](usage.md) starts tracking automatically.

## Check or repair

Open **Host Helper** from **Plugin & Helper** or any Server page to inspect its state (`Not Installed`, `Damaged`, `Node.js Missing`, `Linger Off`, `Node.js Moved`, `Service Failed`, or `Not Available`).

<details>
<summary>All Host Helper statuses and fixes</summary>

| Row reads | What it means |
| --- | --- |
| **Not Installed** | Tap **Install**. |
| A version | Running. Tap **Update** when a newer version is bundled with Heeler. If a newer version of Heeler installed the Helper, the sheet shows **"A newer version of Heeler installed this Host Helper. Update the app to change it."** and hides **Update** until you update Heeler. |
| **Damaged** | Helper files changed or are missing. Tap **Repair**. |
| **Node.js Missing** | Install Node.js 20 or newer, then tap **Run Checks Again**. The row's detail gives the minimum version. |
| **Linger Off** | On Linux, the service stops after logout. Tap **Turn On Linger**. |
| **Node.js Moved** | The Node.js binary recorded in the service moved or was removed. Tap **Repair** to point the service at your current Node.js. |
| **Service Failed** | The service stopped or is not staying up. Tap **Repair**. |
| **Not Available** | Native Windows and Linux without `systemd` do not support Host Helper. |

</details>

- **Update:** Update all Hosts at once from the **Updates** card in **Hosts**, from **Plugin & Helper**, or from the **Host Helper** sheet. See [Update the Heeler plugin and Host Helper](updates.md).
- **Remove:** Open **Host Helper** and tap **Remove** to stop the service and delete its files, Pi/Oh My Pi extensions, and notification registrations (reinstalling re-registers this device on the next connection; Tmux [Claude Code hooks](tmux.md#claude-code-hooks) stay untouched).

Last checked on 2026-12-27 against Host Helper 0.5.28.
