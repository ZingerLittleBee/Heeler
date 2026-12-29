# See Usage and Usage Limits

Check Claude Code, Codex, and Antigravity CLI Usage Limits and reset times, plus 30-day token usage and estimated API cost across macOS and Linux Hosts, with Home Screen and Lock Screen widgets. Native Windows is not supported.

## Set up the Host

Usage is read on each macOS or Linux Host by the Heeler plugin (Herdr TUI) or the shared [Host Helper](host-helper.md) (Herdr Core, Tmux, and Rex). If Usage prompts you for a newer version—such as for Antigravity CLI, Oh My Pi, Pi, or multi-account support—[update the plugin or Host Helper](updates.md) (and `agy` on the Host for Antigravity CLI limits).

| Backend | What to set up |
| --- | --- |
| Herdr TUI (macOS or Linux) | Install the [Heeler plugin](herdr-tui.md#the-heeler-plugin) from the **Herdr TUI** Server page (**Heeler Plugin > Install Plugin**). |
| Herdr Core, Tmux, or Rex (macOS or Linux) | Install [Host Helper](host-helper.md#install-the-helper) from **Plugin & Helper** on the Host page or the Server page. |

To install or update the Heeler plugin by hand instead:

**Run on: Mac or Linux**

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

If Usage asks you to use an Agent once, start any Agent or restart Herdr TUI (or verify Herdr Core, Tmux, or Rex is running), then pull to refresh.

## Read Usage

Tap **Usage** in the tab bar (or at the top of the sidebar on iPad).

- Switch between **All Hosts** and a single Host, **Est. Cost** and **Tokens**, and **Today**, **7 Days**, and **30 Days**.
- **Usage Limits** shows each program's tightest window and reset time (tap **Details** for all windows). Limits belong to one Host's signed-in account and are never summed across Hosts.
- Token usage covers Claude Code, Codex, Antigravity CLI, Oh My Pi, and Pi at API list prices (or the transcript's recorded cost for unlisted Pi/Oh My Pi models). Estimated cost is not your subscription bill.
- Touch and hold the chart, or tap a day in the calendar, to inspect that day; pull down to refresh.

<a href="images/usage/usage-iphone.png"><img src="images/usage/usage-iphone.png" width="300" alt="Usage tab with 30 days of estimated API cost, Usage Limits, and a daily chart"></a>

### Turn on Claude Code limits

Claude Code limits stay off until enabled per Host. Open **Settings > Usage** (or **Usage Limits > Details > Usage Settings**), pick the Host, and turn on **Claude Code limits**. The plugin or Host Helper queries Claude Code on that Host directly; Heeler never handles your sign-in.

To hide the tab and stop reading usage, turn off **Usage** in **Settings** (when both **Usage** and **GitHub** are enabled on iPhone, **Settings** moves to the gear button at the top right of **Hosts**).

## Add a widget

1. Touch and hold the Home Screen, tap **Edit** > **Add Widget**, and search for **Heeler**.
2. Pick **Usage** (cost or tokens for Today, 7 Days, or 30 Days) or **Usage Limits** (windows and reset times for one Host).
3. Tap **Add Widget**, then touch and hold it and tap **Edit Widget** to choose the Host, metric, or program (**Automatic** shows the program closest to its limit).

Both widgets are also available on the Lock Screen (**Customize** > **Lock Screen**). Tap any widget to open those figures in Usage. The Usage Limits widget omits disabled or unavailable programs unless explicitly chosen.

| Home Screen | Lock Screen |
| --- | --- |
| <a href="images/usage/widgets-iphone.png"><img src="images/usage/widgets-iphone.png" width="260" alt="Usage and Usage Limits widgets in small and medium sizes on the Home Screen"></a> | <a href="images/usage/widgets-lock-iphone.png"><img src="images/usage/widgets-lock-iphone.png" width="260" alt="Lock Screen with Usage and Usage Limits widgets"></a> |

<details>
<summary>When widgets update</summary>

- Opening Heeler refreshes any Host whose widget figures are at least 15 minutes old—you do not need to open the Usage tab.
- While Heeler is closed, iOS schedules background refreshes at most every 30 minutes when **Settings > General > Background App Refresh** is enabled. Low Power Mode or swiping Heeler away in the app switcher pauses background refreshes until you open Heeler again.
- Background refreshes connect only over **Direct** or **Jump Host** routes; Hosts reached only through an Overlay Network refresh when you open Heeler.

</details>

## Add Accounts for Usage Limits

If a Host runs multiple Claude Code, Codex, or Antigravity CLI subscriptions in separate config folders (such as `CLAUDE_CONFIG_DIR=~/.claude-2` or `CODEX_HOME=~/.codex-2`), add each folder as an Account in **Settings > Agents & Accounts** so Usage and Chat track them separately. Update the Heeler plugin or Host Helper if prompted.

<details>
<summary>Manage multiple Accounts and custom config folders</summary>

Every Host starts with a **Default** Account (usually `~/.claude`). Each added Account gets its own Token Usage under Claude Code and, with **Claude Code limits** enabled, its own Usage Limits and widget row. Use **Add Accounts for Another Harness** on the Host's Accounts page to add Codex or Antigravity CLI folders.

1. In Usage, choose one Host and tap any **Found … Account folder** banner, or go to **Settings > Agents & Accounts**, pick the Host, and open **Claude Code**.
2. Tap **Add** on a suggested folder to count it, or **Ignore** to hide the suggestion.
3. To pick a folder manually, tap **Choose a Folder…** and select a directory containing `.claude.json` or a `projects` folder.

- **Limits and names:** A Host holds up to four Claude Code Accounts (including Default). Tap an Account to rename it (clear the Default name to restore **Default**). Swipe left or touch and hold to **Remove** an added Account without deleting files on the Host.
- **Backend `CLAUDE_CONFIG_DIR`:** If your backend itself launches with `CLAUDE_CONFIG_DIR` set, that folder becomes **Default** and Heeler suggests `~/.claude` separately if you still use it.
- **Sync:** Accounts are saved on the Host, so every connected device sees the same list.

</details>
