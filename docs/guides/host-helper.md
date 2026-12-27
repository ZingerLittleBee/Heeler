# Host Helper

Host Helper is a single background service Heeler installs once on a macOS or Linux Host for [Herdr Core](herdr-core.md), [Tmux](tmux.md), and [Rex](rex.md) Servers. It powers Agent Notifications, Live Activity, Usage, and Pi/Oh My Pi Chat extensions.

[Herdr TUI](herdr-tui.md) uses the [Heeler plugin](herdr-tui.md#the-heeler-plugin) instead, and native Windows Hosts do not run Host Helper.

## Before you start

- [Heeler](https://apps.apple.com/app/id6797263135) on your iPhone or iPad, connected to a macOS or Linux Host with [Herdr Core](herdr-core.md), [Tmux](tmux.md), or [Rex](rex.md) turned on. Rex needs Host Helper 0.5.14 or newer.
- [Node.js](https://nodejs.org/) 20 or newer on the Host. On Ubuntu 24.04 and Debian 12, `sudo apt install nodejs` installs Node 18, which Host Helper rejects; install Node 20+ via [NodeSource](https://nodesource.com/), `fnm`, `nvm`, or Homebrew. Unlike the Heeler plugin, Host Helper does not need `npm`.
- On Linux, `systemd` user services (`systemd --user`). Native Windows and Linux environments without `systemd` do not support Host Helper.

## What it adds

You install Host Helper once per machine, and that single service covers every **Herdr Core**, **Tmux**, and **Rex** Server on the Host. Connecting, live terminals, and everyday Chat work without it.

| Feature | Without Host Helper | With Host Helper |
| --- | --- | --- |
| Connecting, live terminals, and Chat for Claude Code, Codex, Grok Build, Antigravity CLI, Devin CLI, Droid, Amp, and OpenCode | Works | Works |
| **[Agent Notifications](notifications.md)** | None on Herdr Core and Tmux; [Rex shows banners only while Heeler is open](rex.md#foreground-alerts) | **Blocked**, **Error**, and **Done**, also with Heeler closed |
| **[Live Activity](notifications.md)** | None | Keeps updating with Heeler closed |
| **[Usage](usage.md)** | None | Token Usage, Usage Limits, and Home Screen / Lock Screen widgets |
| **Pi** and **Oh My Pi** Chat | Pi binds only when started by Heeler (or with [Heeler's extension on Rex](rex.md#pi-and-oh-my-pi)); Oh My Pi binds after its first message | Installs Heeler's extension so Chat follows each session automatically, `/new` included |
| **Tmux** status extras | Claude Code uses [Claude Code hooks](tmux.md#claude-code-hooks) | Also reports OSC 7501 status for Codex, Grok Build, OpenCode, Oh My Pi, and Antigravity CLI, plus desktop Esc cleanup for Claude Code |

Host Helper never starts Herdr Core, Tmux, or Rex; while none of them is running, it waits. Everything it writes is listed before you install, and **Remove** deletes its files and service. Heeler never edits Claude Code's settings or Codex's hooks during Host Helper installation.

## Install the Helper

Host Helper is bundled inside the Heeler app, so you install and manage it from Heeler rather than running a command on the Host. You can open it from two places:

- **From the Host page:** open the Host in **Hosts**, scroll to **Plugin & Helper**, and tap **Host Helper**.
- **From a Server page:** open the Host in **Hosts**, tap its **Herdr Core**, **Tmux**, or **Rex** Server, and tap **Host Helper**.

### 1. Review the files

In the **Host Helper** sheet, browse **Files This Writes** before installing:

- **Helper:** `~/.local/share/heeler/host-helper` on Linux, or `~/Library/Application Support/heeler/host-helper` on macOS.
- **systemd Unit** (Linux) or **LaunchAgent** (macOS): the user service definition that runs the Helper with your Node.js binary.
- **Pi & Oh My Pi:** the `agent/extensions` folders where Heeler places `heeler-session.js`.

<a href="images/herdr-core/host-helper-sheet.png"><img src="images/herdr-core/host-helper-sheet.png" width="300" alt="Host Helper sheet before install: Not Installed, an Install button, and Files This Writes listing Helper, LaunchAgent, and Pi & Oh My Pi with file counts"></a>

### 2. Install and enable linger

1. Tap **Install**.
2. On Linux, if **Systemd Linger** appears, tap **Turn On Linger** to keep Host Helper running when no one is logged in. The button runs `loginctl --no-ask-password enable-linger` without `sudo`. When the Host refuses, the sheet shows `sudo loginctl enable-linger <user>` for an administrator to run.

**It worked if** the **Host Helper** row shows the installed version and the sheet reads **The Host Helper is running.**

On macOS, the system may notify that `node` can run in the background and list it under Login Items. After a Mac restart, the Helper runs again once Heeler reads it when the Host or Server page opens or a device with notifications enabled connects. On a Mac, Claude Code's Usage Limits may read **need your own login on this Mac**, while Token Usage still counts.

### 3. Turn on notifications

1. Go to **Settings > Notifications** and turn on **Agent Notifications**. The first time, tap **Continue** and allow notifications when iOS asks.
2. Choose **Done** and **Live Activity** on the same page. Those choices apply to every Host.
3. Tap **Hosts** and confirm the Host's switch is on. Every Host you add starts on.

<a href="images/herdr-core/notifications.png"><img src="images/herdr-core/notifications.png" width="260" alt="Notifications with Agent Notifications, Done, Live Activity, and In-App Banner Sound on, and Hosts reading 1 of 1"></a>

**It worked if** the Host is no longer listed under **Needs Setup** in **Settings > Notifications > Hosts**. **Blocked**, **Error**, and **Done** alerts then reach your iPhone or iPad even when Heeler is closed, and [Usage](usage.md) starts tracking automatically.

For what each notification means and what to check when alerts do not arrive, see [Get Agent Notifications and Live Activity](notifications.md).

## Check or repair

Open **Host Helper** from the Host page (**Plugin & Helper**) or from any **Herdr Core**, **Tmux**, or **Rex** Server page to check its status:

| Row reads | What it means |
| --- | --- |
| **Not Installed** | Tap **Install**. |
| A version | Running. Tap **Update** when a newer version is bundled with Heeler. If a newer version of Heeler installed the Helper, the sheet shows **"A newer version of Heeler installed this Host Helper. Update the app to change it."** and hides **Update** until you update Heeler. |
| **Damaged** | Helper files changed or are missing. Tap **Repair**. |
| **Node.js Missing** | Install Node.js 20 or newer (avoid Ubuntu 24.04 / Debian 12 `apt`'s Node 18), then tap **Run Checks Again**. The row's detail gives the minimum version. |
| **Linger Off** | On Linux, the service stops after logout. Tap **Turn On Linger**. |
| **Node.js Moved** | The Node.js binary recorded in the service moved or was removed. Tap **Repair** to point the service at your current Node.js. |
| **Service Failed** | The service stopped or is not staying up. Tap **Repair**. |
| **Not Available** | Native Windows and Linux without `systemd` do not support Host Helper. |

- **Update:** When a newer Host Helper ships with Heeler, update all Hosts at once from the **Updates** card in **Hosts**, from **Plugin & Helper** on the Host page, or from the **Host Helper** sheet. See [Update the Heeler plugin and Host Helper](updates.md).
- **Remove:** Open **Host Helper** and tap **Remove** to stop the service and delete its files, Pi/Oh My Pi extensions, and directory. Removing Host Helper clears that Host's notification registrations (reinstalling re-registers this device on the next connection) and leaves any Tmux [Claude Code hooks](tmux.md#claude-code-hooks) untouched.

Last checked on 2026-12-27 against Host Helper 0.5.28.
