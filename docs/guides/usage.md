# See Usage and Usage Limits

Check Claude Code, Codex, and Antigravity CLI Usage Limits on iPhone or iPad, with Home Screen and Lock Screen widgets for account limits and reset times.

Usage also shows how many tokens each Host's Claude Code, Codex, Antigravity CLI, Oh My Pi, and Pi Agents used over the last 30 days, with what those tokens would cost at API list prices (for an Oh My Pi or Pi model outside the bundled price table, the cost its Transcript records). The estimated cost is not your subscription bill.

You need [Heeler](https://apps.apple.com/app/id6797263135) on your iPhone or iPad and a macOS or Linux Host (Usage is not supported on native Windows, because neither the Heeler plugin nor the Host Helper runs on Windows). A [Herdr TUI](herdr-tui.md) Host reads Usage through the Heeler plugin 0.7.0 or newer, and a [Herdr Core](herdr-core.md), [Tmux](tmux.md), or [Rex](rex.md) Host through the [Host Helper](host-helper.md). Antigravity CLI usage requires plugin 0.10.0 or newer (or Host Helper 0.5.8 or newer), and its Usage Limits also need `agy` 1.1.11 or newer on the Host. Oh My Pi and Pi Token Usage require plugin 0.14.0 or newer (or Host Helper 0.5.24 or newer).

## Set up the Host

Usage is read on the Host: by the Heeler plugin on Herdr TUI, and by the Host Helper on the other macOS and Linux backends.

| Backend | What to set up |
| --- | --- |
| Herdr TUI (macOS or Linux) | Install or update the [Heeler plugin](herdr-tui.md#the-heeler-plugin) on the Host with the command below. |
| Herdr Core, Tmux, or Rex (macOS or Linux) | Install the [Host Helper](host-helper.md#install-the-helper) from the Host's page (**Plugin & Helper**) or the Server's page in Heeler. |
| Native Windows (any backend) | Not supported. Neither the Heeler plugin nor the Host Helper runs on native Windows. |

For **Herdr TUI** only, install or update the Heeler plugin on the Host:

**Run on: Mac or Linux**

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

If Usage asks you to use an Agent once, the plugin or Helper hasn't seen the backend run yet. On Herdr TUI, start any Agent or restart Herdr TUI. On the other backends, make sure Herdr Core, the Tmux server, or Rex is running. Then pull to refresh.

## Read Usage

Tap **Usage** in the tab bar (or choose **Usage** at the top of the sidebar on iPad).

- **All Hosts** at the top right (or in the sidebar on iPad) adds up every Host. Choose one Host to see only its figures.
- Switch between **Est. Cost** and **Tokens**, and between **Today**, **7 Days**, and **30 Days**.
- **Usage Limits** shows each program's tightest window and when it resets. Tap **Details** for every window. Limits always belong to one Host's signed-in account, so they are never added up.
- Touch and hold the chart, or tap a day in the calendar, to read that day.
- Pull down to refresh.

<a href="images/usage/usage-iphone.png"><img src="images/usage/usage-iphone.png" width="300" alt="Usage tab with 30 days of estimated API cost, Usage Limits, and a daily chart"></a>

The estimated cost is not a bill. It prices the tokens this Host's Transcripts still hold.

### Turn on Claude Code limits

Claude Code limits are off until you turn them on for each Host. In **Settings > Usage**, choose the Host, then turn on **Claude Code limits**. You can also get there from **Details** beside **Usage Limits** by tapping **Usage Settings**. The plugin, or on a Herdr Core, Tmux, or Rex Host the [Host Helper](host-helper.md), asks Claude Code on that computer for your plan limits; Heeler never handles your sign-in.

## Turn Usage off

If you don't need Usage, turn off **Usage** in **Settings**. The tab and each Host's Usage section go away, Heeler stops reading usage from your Hosts, and Usage widgets clear their figures. Turn it back on at any time. (Note: when both **Usage** and the **GitHub** tab are enabled on iPhone, **Settings** moves to the gear button at the top right of **Hosts**.)

## Add Accounts for Usage Limits

If a Host runs more than one Claude Code, Codex, or Antigravity CLI subscription, each signed in from its own config directory (for example `CLAUDE_CONFIG_DIR=~/.claude-2` or `CODEX_HOME=~/.codex-2`), add each directory as an Account in **Settings > Agents & Accounts** so Usage and Chat keep them apart. On Herdr TUI, Claude Code Accounts need Heeler plugin 0.8.0+, Codex Accounts 0.9.0+, and Antigravity CLI Accounts 0.10.0+. On Herdr Core, Tmux, and Rex, all three work with Host Helper 0.5.8 or newer. Use **Add Accounts for Another Harness** on the Host's Accounts page to add Codex or Antigravity CLI folders.

Every Host starts with the **Default** Account: the directory Claude Code uses when your backend starts it, usually `~/.claude`. Each Account you add gets its own Token Usage, listed under Claude Code. With **Claude Code limits** on, it also gets its own Usage Limits and its own line in the Usage Limits widget.

1. In Usage, choose one Host. If Heeler found directories that look like Account folders, a notice such as **Found 1 Account folder** appears; tap it. Otherwise open **Settings > Agents & Accounts**, choose the Host, and find the **Claude Code** section.
2. For a suggested folder listed there, tap **Add** to count it, or **Ignore** to stop suggesting it. Heeler suggests directories that a running Agent uses or that sit in your home folder, and counts none until you add it.
3. To add a directory Heeler didn't suggest, tap **Choose a Folder…** and pick it on the Host. It must hold a Claude Code sign-in or Transcripts: a `.claude.json` file or a `projects` folder.

A new Account counts from the next refresh. A Host can have up to four Claude Code Accounts, Default included; at four, remove one to add another.

Tap an Account to rename it. Names appear in Usage, Usage Limits, and widgets, so each Account on a Host needs its own. Clear the Default Account's name to call it Default again.

To remove an added Account, swipe left on it or touch and hold it, then tap **Remove** and **Remove Account**. Its Token Usage and Usage Limits stop showing; the directory and its sign-in stay on the Host. The Default Account can be renamed but not removed.

If the backend itself runs with `CLAUDE_CONFIG_DIR` set, for example when you start Herdr TUI, Herdr Core, the Tmux server, or Rex with it, that directory is the Default Account and `~/.claude` no longer counts toward it. Heeler suggests `~/.claude` instead, so add it if you still use it.

The Accounts are saved on the Host, so every device you connect from shows the same list.

## Add a widget

1. Touch and hold an empty spot on the Home Screen, then tap **Edit** > **Add Widget**.
2. Search for **Heeler** and pick a widget and size:
   - **Usage**: estimated cost or tokens for today, 7 days, or 30 days, on All Hosts or one Host.
   - **Usage Limits**: one Host's windows and when they reset.
3. Tap **Add Widget**, then touch and hold the widget and tap **Edit Widget** to choose the Host, what it shows, or the program. **Automatic** shows the program closest to its limit.

The Usage Limits widget leaves out a program if its Usage Limits are off or if it isn't installed or can't run, unless you choose that program or every program would be left out.

Both widgets also come in Lock Screen sizes. Touch and hold the Lock Screen, tap **Customize** > **Lock Screen**, then tap the widget area to add them.

| Home Screen | Lock Screen |
| --- | --- |
| <a href="images/usage/widgets-iphone.png"><img src="images/usage/widgets-iphone.png" width="260" alt="Usage and Usage Limits widgets in small and medium sizes on the Home Screen"></a> | <a href="images/usage/widgets-lock-iphone.png"><img src="images/usage/widgets-lock-iphone.png" width="260" alt="Lock Screen with Usage and Usage Limits widgets"></a> |

Tap a widget to open the same figures in Usage.

## When widgets update

- When you open Heeler, it reads each Host again if its widget figures are 15 minutes old or more. You don't need to open Usage.
- While Heeler is closed, iOS lets it read in the background now and then, at most every 30 minutes. Turn this on in **Settings > General > Background App Refresh**. Low Power Mode, or swiping Heeler away in the app switcher, stops it until you open Heeler again. Background reads connect only over **Direct** or **Jump Host** routes; Hosts reached only through an Overlay Network update when you open Heeler.
