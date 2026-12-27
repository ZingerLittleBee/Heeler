# Connect Herdr Core

Agents in the Herdr desktop app belong to Herdr Core, a server separate from [Herdr TUI](herdr-tui.md). Heeler connects over SSH to Herdr Core on macOS, headless Linux, and [native Windows](#native-windows).

On a machine that also runs Herdr TUI, [Tmux](tmux.md), or [Rex](rex.md), each is a Server of the same Host in Heeler. On macOS and Linux, Agent Notifications, Live Activity, and Usage use the shared [Host Helper](host-helper.md).

## Before you start

- [Heeler](https://apps.apple.com/app/id6797263135) installed on your iPhone or iPad (see [Herdr on iPhone and iPad](https://heelerapp.com/herdr) for an overview and how Heeler compares with the official Herdr app).
- SSH enabled on the Host: [Prepare the Host](overlay-networks.md#prepare-the-host) for macOS or Linux, or [Windows setup](windows-setup.md#1-enable-ssh) for Windows.
- The Herdr desktop app or standalone Herdr Core installed and running (see [Install and start Herdr Core](#install-and-start-herdr-core) below).
- Optional: [Node.js](https://nodejs.org/) 20 or newer on macOS or Linux if you plan to use QR pairing (`npx -y heeler-pair@latest`) or the [Host Helper](host-helper.md). On Ubuntu 24.04 and Debian 12, `sudo apt install nodejs` installs Node 18, which is too old; install Node 20+ via [NodeSource](https://nodesource.com/), `fnm`, `nvm`, or Homebrew.
- A way for your phone to reach the Host: directly on the same network, over an [overlay network](overlay-networks.md), or through a [Jump Host](vps-jump-host-setup.md). A Host can have [multiple routes](host-routes.md).

## Install and start Herdr Core

Herdr offers two separate products: **Herdr Desktop** (which runs **Herdr Core** under the hood) and **Herdr TUI** (the terminal app at `herdr.dev/tui/`). You do not need Herdr TUI to use Herdr Core.

- **macOS (Herdr desktop app):** Download and open the desktop app from [herdr.dev/download](https://herdr.dev/download/). Opening the app starts Herdr Core automatically.
- **Linux (standalone Herdr Core):** Install the static binary from [herdr.dev/core](https://herdr.dev/core/) and start the server:

  ```sh
  curl -fsSL https://releases.herdr.dev/core/install.sh | sh
  ~/.local/bin/herdr-core server start
  ```

  Add `~/.local/bin` to your shell `PATH` if you want to run `herdr-core` directly. Heeler also finds `~/.local/bin/herdr-core` automatically over SSH.
- **Windows:** Install from [herdr.dev/download](https://herdr.dev/download/) or [herdr.dev/core](https://herdr.dev/core/), then follow [Native Windows](#native-windows).

## Add a Host

Heeler never starts a core when connecting or checking. Start the Herdr desktop app or Herdr Core first.

### 1. Connect

1. In **Hosts**, tap **+**, or **Add Manually** when empty. On a Mac or Linux machine you can [scan a Pairing Code](pairing.md) instead, which skips this step and goes straight to [choosing the Servers](#2-choose-the-servers).
2. Enter the **Address** and your SSH **User**. **More Options** has the port, a Jump Host and an overlay network.
3. Pick **Device Key**, **RSA Key**, or **Password**. For **Device Key**, copy the public-key line into `~/.ssh/authorized_keys` on macOS or Linux (`chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys`). On Windows, follow [Set up Device Key on Windows](windows-setup.md#set-up-device-key-on-windows), because Windows administrator accounts require `C:\ProgramData\ssh\administrators_authorized_keys` instead of `~/.ssh/authorized_keys`.
4. Tap **Connect**, check the Host's key fingerprint, and tap **Trust and Continue**.

If the Host asks for a second step after your key or password, such as a Duo push or a one-time code, Heeler shows its question in a **Sign In** sheet: type the answer and tap **Continue**. When the answer isn't hidden as you type, such as `1` for a Duo push, turn on **Remember Answer** to have Heeler give it the next time; **Forget Sign-In Answer** on the Host's page clears it.

| Connect | Trust |
| --- | --- |
| <a href="images/hosts/add-host-connect.png"><img src="images/hosts/add-host-connect.png" width="260" alt="New Host sheet on the Connect step with Address, User, More Options, and the Connect button"></a> | <a href="images/hosts/add-host-trust.png"><img src="images/hosts/add-host-trust.png" width="260" alt="New Host sheet on the Trust step showing Trust this Host?, the key fingerprint, Copy the Command That Prints It, and Trust and Continue"></a> |

### 2. Choose the Servers

Heeler looks once without starting anything and lists what the machine runs:

<a href="images/hosts/add-host-servers.png"><img src="images/hosts/add-host-servers.png" width="300" alt="New Host sheet on the Servers step listing Herdr TUI, Herdr Core, and Tmux as checked and Rex as not running, an optional Name field, and Add Host with 3 Servers"></a>

| Heeler found | What to do |
| --- | --- |
| Herdr Core | Leave it checked and tap **Add Host with 1 Server**. |
| Herdr Core beside Herdr TUI, Tmux, or Rex | Check each one you want in Heeler. They are all Servers of this one Host. |
| No Herdr Core | Add the Host anyway. Start the core, open the Host, tap **Scan Again**, and turn on **Herdr Core**. |
| A core started with `HC_SESSION=<name>` | While it runs on macOS or Linux, it is listed as **Herdr Core · name**: check each one you want. For one that is stopped, or on Windows, add the Host, open it, tap **Add by Name…**, choose **Herdr Core**, type the name, and tap **Turn On**. |

Each Server has a switch on the Host's page. Tap a Server that is on to open its own page, with its checks and **Host Helper** row; the Host's page also shows **Plugin & Helper** directly. The connection is the Host's, under **Routes**. A named core you start later appears there after **Scan Again**, switched off.

| The Host's page | Add by Name |
| --- | --- |
| <a href="images/hosts/host-page.png"><img src="images/hosts/host-page.png" width="260" alt="Host page for Studio Mac showing Herdr TUI, Herdr Core, and Tmux running with their switches on, Rex not running, Scan Again, Add by Name…, Routes with the route in use, and Plugin & Helper"></a> | <a href="images/hosts/add-by-name.png"><img src="images/hosts/add-by-name.png" width="260" alt="Add by Name sheet with a Kind picker, a name field, and Turn On"></a> |

**It worked if** the Host's row shows a green **Herdr Core** tag, the Host's page lists Herdr Core as **Running** with its version, and the Server's page shows **Herdr Core running** passing.

<a href="images/hosts/hosts-list.png"><img src="images/hosts/hosts-list.png" width="300" alt="Hosts tab showing Studio Mac connected with green tags for Herdr TUI, Herdr Core, and Tmux"></a>

## When it does not connect

While the core is stopped, Heeler rechecks on its own, or you can tap **Run Checks Again**:

| Host reads | What to do |
| --- | --- |
| **Herdr Core is not running** | Start the Herdr desktop app or Herdr Core. A core started under another name is a Server of its own: tap **Scan Again** on the Host's page and turn it on, or use **Add by Name…** on Windows. If a crash left a socket file, start the core or allow stream-local forwarding. |
| **Herdr Core is not installed** | Install Herdr Core on the SSH `PATH`, at `~/.local/bin/herdr-core`, or with its Windows installer, then tap **Run Checks Again**. |
| **Herdr Core needs an update** | Run the update command on the Server's page, then tap **Run Checks Again**. |
| **The SSH server refuses socket forwarding** | Set `AllowStreamLocalForwarding yes` in `sshd_config`, reload `sshd`, and tap **Run Checks Again**. On Fedora, RHEL, and their rebuilds with enforcing SELinux, see [SELinux on a Fedora or RHEL Host](selinux.md). |
| **The Herdr Core socket path is too long** | Use a shorter session name or socket path. |

On Linux when the core is stopped, tap **Start Herdr Core** under the checks and confirm **Start** to launch the session via your login shell and turn on systemd linger. On macOS and Windows, the Server's page shows the command to run there.

## The Console

When the core belongs to the Herdr desktop app, Heeler follows its spaces and tabs:

- **Desktop spaces and tabs:** Each desktop space is a Workspace card in the desktop app's order, with tabs labeled **Tab “name”** or **Tab N**.
- **Other Terminals:** A child Terminal joins its parent's card. Other Terminals group by git checkout or launch folder.
- **Agents and Terminals:** Coding Agents and non-shell programs reporting status appear in **Agents**. Shells stay in **Terminals**.

| Status | What it means |
| --- | --- |
| **Working** | Running a turn. |
| **Idle** | Waiting at its prompt. |
| **Blocked** | Waiting for your answer. |
| **Error** | Reported an error and sorts with **Blocked**. |
| **Done** | Finished a turn while closed here. Opening the Agent clears **Done** on this device only. |
| **Unknown** | No status reported yet. Tap **Unknown** to see why. |

On macOS and Linux, when Grok Build shows **Unknown**, tap **Turn On Grok Build's Status** and **Apply This Change** to set `program_status = "on"` in `$GROK_HOME/config.toml` or `~/.grok/config.toml`. Revert it with **Undo** or under **Harness Edits** on the Server's page.

**Move to Workspace** moves a Terminal into another desktop space or a new one, whether or not the desktop app runs. On macOS and Linux while the desktop app runs, tap **More > Agent > Rename Workspace** on an Agent (**More > Terminal** on a Terminal) to rename that space in both apps. You can also **Rename Agent** to set a management alias in Heeler and **Copy Pane ID** from a row or **More** menu.

## Starting things

- **New Agent:** Tap **New Agent**, choose a Workspace, and pick an Agent from your login shell's `PATH` or a **Preset** from **Settings > Agents & Accounts**. Heeler passes a session flag where supported and starts Codex with `--no-daemon`, unless your arguments set a session.
- **New Terminal:** Opens a Terminal in the shell the core runs, adding a tab in a desktop space.
- **New Workspace:** Choose **New Workspace** in the **Workspace** menu. On macOS and Linux while the desktop app runs, **Workspace name (optional)** names the space.
- **Templates:** Roles in `~/.config/herdr-core/templates` or `$XDG_CONFIG_HOME/herdr-core/templates` appear under **Templates** in **New Agent** and run their command directly.
- **Worktrees:** On macOS and Linux, turn on **Start in a new worktree** in **New Agent** (leaving **Branch** empty generates a `worktree/` branch, and **Base (optional)** picks a starting ref off `HEAD` by default) to check out `~/.herdr/worktrees/<repository>/<branch>`. To remove it, tap **More > Agent > Worktree Details > Remove Worktree** (**More > Terminal** on a Terminal). Heeler ends every Terminal of that Workspace first, then removes the checkout.

> [!NOTE]
> If Herdr Core inherited variables such as `CLAUDECODE` or `TMUX`, the Server's page shows **Core Environment** naming each variable and its effect. Restart the core from a clean terminal to clear them.

## Working with an Agent

Live terminals share the Host's connection, and any viewer can type without a Take Over step. Use Direct Input or the Composer:

- **Send and Stop:** **Send** pastes your draft and presses Enter only if the same Agent still holds the terminal. While **Working** with an empty draft, **Send** becomes **Stop**. On Grok Build, press **Control-C** with Direct Input or the tools keyboard.
- **Add:** Tap **Add** in the Composer or in Direct Input, then **Add Image**, **Take Photo**, **Paste Image**, or **Add File**, to upload an image or file and insert its path.
- **Close:** Closing a Tab or Pane ends its Terminal.
- **Slow connection:** Heeler checks the connection regularly. While a check waits more than 15 seconds for the core, an open Agent's title reads **Connection slow…** and you can't type or send. Once the core answers, input comes back without reconnecting. If the core sends nothing at all for 20 seconds, or doesn't answer within 30 seconds, Heeler reconnects. When Heeler returns to the foreground, it checks again and reconnects at once if the core doesn't answer within 5 seconds.

If the Host does not answer a Send step, Heeler never sends the message again and offers **Edit Draft** so you can check the terminal first. When **Send** or **Stop** cannot finish cleanly, the Composer keeps your draft and shows a notice:

| Notice | What to do |
| --- | --- |
| **stayed in the Agent's input unsubmitted** | Submit or clear the text in the terminal before sending again. |
| **may still be in the terminal** | The Agent exited before submit. Check the terminal first. |
| **not accepting a paste** | Wait for the prompt, or type with Direct Input. |
| **waiting on its question on screen** | Answer the **Blocked** prompt first, then send again. |
| **still shows Working** | Tap **Stop** again if you still want it to stop. |
| **may or may not have reached the Agent** | Heeler does not resend **Stop**. Look at the terminal first. |

## Chat

In **Chat**, you can read conversations, send messages, stop a turn, and answer **Blocked** prompts with buttons:

| Program | Session notes |
| --- | --- |
| Claude Code | Opens on macOS, Linux, and Windows. Binds at its prompt and follows `/clear` and `/resume`. |
| Devin CLI | On macOS and Linux, open a [local Devin session](chat.md#devin-cli) with a foreground ACP writer. The Host needs Python 3. |
| Droid | On macOS and Linux, **New Agent** supplies the [Droid hook](chat.md#droid). Chat follows the conversation in this terminal. |
| Codex | Opens on macOS and Linux. Binds on the first message when started with `--no-daemon`. |
| Grok Build | Opens on macOS, Linux, and Windows. Binds while Grok Build's process lists one conversation. After `/new`, restart or use **Choose a Conversation** on macOS and Linux. |
| Pi | Opens on macOS, Linux, and Windows. Binds with the [Host Helper](host-helper.md), on Windows with Heeler's extension, or when Heeler started it. Otherwise use **Choose a Conversation**. |
| Oh My Pi | Opens on macOS, Linux, and Windows. Binds with the [Host Helper](host-helper.md), on Windows with Heeler's extension, or once the first message makes it hold its session file. Otherwise use **Choose a Conversation**. |
| Antigravity CLI | Opens on macOS and Linux. Waits for its first message, from Chat or the terminal, then follows it and `/clear`. |
| Amp | On macOS and Linux, install Heeler's Amp plugin from Chat and reload plugins in Amp (**Ctrl+O** → **plugins › reload**). Chat reads and sends in the active thread; use the terminal for attachments, commands, and approvals. |
| OpenCode | Opens on macOS and Linux. Binds when Heeler started it or with Heeler's OpenCode plugin (offered from Chat). Otherwise use **Choose a Conversation**. |

- **Can't Tell the Conversation:** When Chat cannot prove the conversation, it shows **Can't Tell the Conversation** with the fix and **Check Again**. While Chat still shows saved messages, tap the **Can't Tell the Conversation** row above the message field for them. On macOS and Linux, tap **Choose a Conversation**, preview a conversation, and tap **Use This Conversation**.
- **Stop:** While Chat shows the Agent's turn, **Stop** first checks that the same turn is still running in that conversation, including one you chose. A Codex conversation you chose is the exception, because Codex can run a side chat's turn in the same terminal, so stop it in the terminal. If the terminal has moved to another conversation or the turn has ended, Stop presses nothing and says it couldn't verify the active turn. Check the conversation, or stop the Agent in its terminal.
- **Read in the background:** On macOS and Linux, Heeler reads each Agent's conversation in the background after it connects, so Chat opens with the history already read and the Agent keeps a [saved Chat](chat.md#when-the-host-is-offline). It reads a conversation only when it can tell which one the Terminal is in, or you chose one, and reads OpenCode, Amp, and Devin CLI only while their Chat is open.
- **Pi and Oh My Pi on Windows:** In Chat, tap **Add Heeler's Extension…** to review `.pi\agent\extensions`, `.omp\agent\extensions`, and Oh My Pi profile folders, tap **Add to … Folders** to write `heeler-session.js`, and restart the Agent.

## Host Helper

Everyday terminal and Chat use do not require the Host Helper. On macOS and Linux, install the shared [Host Helper](host-helper.md) once per machine (covering Herdr Core, Tmux, and Rex Servers on that Host) to enable:

- **[Agent Notifications](notifications.md)** (**Blocked**, **Error**, and **Done**, including in-app banners) and **Live Activity**, also with Heeler closed;
- **[Usage](usage.md)** (Token Usage, Usage Limits, and widgets);
- **Pi and Oh My Pi Chat:** installs Heeler's extension automatically so Chat follows each Agent's session, `/new` included.

Open **Host Helper** from the Host page under **Plugin & Helper**, or from the **Herdr Core** Server's page, and follow [Install the Helper](host-helper.md#install-the-helper). For the status table, systemd linger, and repairs, see [Check or repair](host-helper.md#check-or-repair). Native Windows has no Host Helper; [Herdr TUI](herdr-tui.md#the-heeler-plugin) uses the Heeler plugin instead.

## Native Windows

Add a Windows machine over OpenSSH (see [Windows setup](windows-setup.md) for OpenSSH, Device Key, and the Windows capability matrix):

- **Location and start:** Heeler looks for `%LOCALAPPDATA%\Programs\herdr-core\herdr-core.exe` and connects only when its named pipe exists. Start the core in a non-administrator PowerShell window in your desktop session with the command on the Server's page.
- **What works:** Workspaces, statuses, live terminals, **Files**, **New Terminal**, **New Agent**, and **New Workspace**. **New Agent** runs through Windows PowerShell and reads its profile, not PowerShell 7's. **New Workspace** uses the checkout or folder name until the desktop app names it. Composer **Send**, **Stop**, and **Add** up to 8 MiB per image or file via `terminal.put` in `%LOCALAPPDATA%\herdr-core\<session>\files\<terminal>\` work, plus **Chat** for Claude Code, Grok Build, Pi, and Oh My Pi.
- **Not offered on Windows:** **Rename Workspace**, **Worktrees**, **Changes**, **Skills**, **Choose a Conversation**, automatic configuration edits, and **Host Helper**, which reads **Not Available**.

## Known limits

- **Workspace rename and Move to Workspace:** Renaming a Workspace requires a running Herdr desktop app on macOS and Linux. Derived folder Workspaces cannot be renamed or used as move destinations.
- **Starting a new conversation with `/new`:** After `/new` in Codex, use the terminal until you exit and run `codex resume --no-daemon`. In Pi without the Host Helper, `/new` is noticed only after a Chat message fails to appear in the old conversation.
- **Federated Terminals:** Omitted. Add the other machine as its own Host.
- **Wrapper scripts:** A script that runs an Agent as its child stays in **Terminals**. Start the Agent with `exec`, as in `exec claude "$@"`, to list it in **Agents**.
- **Running as `root` on Linux:** Running `herdr-core` as `root` works for basic terminals and linger, but disables OSC 7577 resume (`herdr-core` requires an unelevated user for OSC 7577 resume). Use a regular user account when possible.
- **First-time `zsh` without `~/.zshrc`:** `zsh` opens its wizard and a new Agent waits until you finish it or create `~/.zshrc`.

Last checked on 2026-12-27 against Herdr Core 0.1.23, the Herdr desktop app 0.1.13, and Host Helper 0.5.28.
