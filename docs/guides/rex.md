# Connect Rex

Connect Heeler over SSH, or [over Tailscale without SSH](#connect-over-tailscale-without-ssh), to a running [Rex](https://www.superlogical.com/rex/docs/linux/installation) terminal session server on macOS, Linux, or Windows (API revisions 12–24).

Heeler 0.1.25+ is recommended (0.1.21+ for macOS/Linux, 0.1.24+ for native Windows). Rex runs as its own Server alongside [Herdr TUI](herdr-tui.md), [Herdr Core](herdr-core.md), and [Tmux](tmux.md).

## Install and start Rex

Install Rex from the [Rex installation guide](https://www.superlogical.com/rex/docs/linux/installation) and start a personal server under the same user account you sign in with over SSH (Heeler connects only to an already-running server and never starts one):

- **Linux:**

  ```sh
  curl -fsSL https://pkgs.superlogical.com/rex/install.sh | sh
  rex server install
  ```

  In containers or non-systemd shells without `systemctl --user`, run `rex server start` instead.

  > [!WARNING]
  > Do **not** run `sudo systemctl enable --now rex.service` for a personal SSH login. That system service runs under a shared `rex` account, causing **Socket found, but this account cannot use it** (or **Rex was not found on this Host**) when signing in as your own user. Always use `rex server install` (or `rex server start`) as your SSH user.

- **macOS / Windows:** Install Rex (or via WinGet on Windows) and start the Rex app or `rex server start`. On Windows, keep `rex.exe` on your SSH account's `PATH` (WinGet adds it); Heeler reaches Rex's named pipe via `rex __internal dial-stdio --autostart=false`.

## Connect

Start Rex before connecting. On macOS and Linux, keep OpenSSH Unix socket forwarding enabled (`AllowStreamLocalForwarding yes` by default):

- **macOS or Linux (fastest):** [Scan a Pairing Code](pairing.md) with `npx -y heeler-pair@latest`.
- **Manual setup (or Windows):** Follow [Add a Host manually](add-a-host-manually.md) (or [Windows setup](windows-setup.md#1-enable-ssh)).
- **One Rex Server per Host:** Heeler detects **Rex** automatically whenever Rex is installed (**Add by Name…** does not list Rex). If the Host page reads **Socket found, but this account cannot use it**, Rex runs under another user; add the machine again as a Host with that **User**.

**It worked if** the Host's row shows a green **Rex** tag, the Host's page lists Rex as **Running**, and the Server's page shows **SSH connection**, **Rex installed**, **Rex server running**, and **protocol compatible** passing. See [Agents and Terminals](agents-and-terminals.md) for everyday use.

## Connect over Tailscale without SSH

Heeler 0.1.32+ can add a Rex server by its Tailscale address, with no SSH login: no Device Key, no password, and no Remote Login or SSH service to turn on. On macOS and Linux everything works as it does over SSH. On Windows you get terminals, typing, Agent status, and New Agent; for the rest, [add the PC over SSH](windows-setup.md).

1. Serve Rex on your tailnet, signed in to the same Tailscale account you use on your iPhone or iPad:
   - **Mac app:** turn on **Settings > Server > Tailscale > Serve over Tailscale**.
   - **Command line:** run `rex server tailscale on` and open the sign-in link from `rex server status`. Start the server with `--tailscale` to keep it on after a restart.
   - **Tailscale already on the machine:** use [Tailscale Serve or a tailnet address](https://www.superlogical.com/rex/docs/linux/remote-access).

   The first two add Rex to the tailnet as its own device, named `rex` unless you choose another name. They need MagicDNS and HTTPS certificates turned on for the tailnet.
2. On Linux, also install the `openssh-server` package; its service can stay off. macOS already has what Heeler needs.
3. In Heeler, open **Hosts** and either:
   - **Scan:** tap the scan button and point the camera at the code from `rex server tailscale pair` (Mac app: **Settings > Server > Pair from Another Device**).
   - **Choose from the list:** tap **+**, then **Rex by Tailscale**, sign in to Tailscale, and tap your Rex. If you renamed its device, look under **Other Devices**.
   - **With the Tailscale app:** if it is connected on this device, tap **+**, then **Rex by Tailscale**, and enter the full name, such as `rex.<tailnet>.ts.net`. Add the port when Rex listens on another one.

Signing in to Tailscale here works inside Heeler only and turns on no VPN. For Headscale or an auth key, tap **Use Headscale or an Auth Key…** on the same page.

Rex checks who you are through Tailscale, so do not start it with `--allow-anonymous`. Heeler refuses an unencrypted address it does not reach through Tailscale.

**How Chat, files, and the rest work without SSH:** Rex itself only offers terminals. When a feature needs to read the Host, Heeler asks Rex to start a private `sshd` under your account, in a hidden Rex terminal labeled `heeler-tunnel`. It listens on a socket only your account can open, accepts one connection with a key made for that moment, opens no network port, and ends with the connection. It needs `sshd`, `ssh-keygen`, and `perl` on the Host, and at least one open Rex session, so if Usage or GitHub cannot be read, open a terminal in Rex first.

## When it does not connect

| Host reads | What to do |
| --- | --- |
| **Rex is not running** | Start Rex on the Host, then tap **Run Checks Again**. |
| **The SSH server refuses socket forwarding** | Allow forwarding to a Unix socket in `sshd_config` (`AllowStreamLocalForwarding yes`, `AllowTcpForwarding yes`), reload `sshd`, and tap **Run Checks Again**. On Fedora, RHEL, and their rebuilds with enforcing SELinux, see [SELinux on a Fedora or RHEL Host](selinux.md). |
| **Rex is not answering** | Heeler could not tell which of the two above it is. Check both, then tap **Run Checks Again**. |
| **Rex did not let this account in** | Rex runs under another account. Add the machine again as another Host with that account's **User**. |
| **This version of Rex is not supported** | Heeler works with Rex API revisions 12 to 24. Update Rex if the message says it offers an older revision; if it offers a newer one, wait for a Heeler update. |
| **Rex was not found on this Host** | Install and start Rex, then tap **Run Checks Again**. |

For a Rex Host added over Tailscale:

| Host reads | What to do |
| --- | --- |
| **Could not reach Rex** | Check that Tailscale is on for this device, and that Rex is running on the Host with a Tailscale listener. If the message adds that Tailscale answered but Rex did not, only Rex is stopped. |
| **OpenSSH is not installed on the Host** | Terminals work, and Chat, files, and the other features need it. Install the `openssh-server` package, then try again. Its service can stay off. |
| **Rex did not let this Tailscale account in** | Sign in to Tailscale with the account that owns the Rex device, or let other tailnet members in on the Host (`--tailscale-allow-tailnet-members`, or `--tailnet-allow-identified` for Tailscale on the machine). |
| **The certificate at this address is not valid for it** | Use the full Tailscale name instead of an IP address, and check that HTTPS certificates are on for the tailnet. |
| **This connection would not be encrypted** | Turn on Tailscale on this device, or edit the Host and choose **Tailscale in Heeler** under **Through**. |

## What is unique to Rex

- **Layout and API revisions (12–24):** Each Rex session is a Workspace, each window is a Tab (detached terminals share a **Detached** Tab), and each terminal is a Pane. Agents started as a terminal's direct command or with `exec` stay in **Terminals**. **Close** requires API rev 20+, and **Move to Workspace** requires API rev 22+ (single-pane non-Detached tabs only). **Copy Pane ID** copies `block:<uuid>` for `rex send -b`, `rex capture -b`, and `rex focus` (add `-s <session>` from another session). **Rename Workspace / Agent / Tab** updates Rex labels, while **Rename** in an Agent's **More** menu sets the conversation title on macOS/Linux. **Remove Worktree** (macOS/Linux) refuses while any Rex terminal is still open in that checkout.
- **Helper sessions:** Rex does not record which session started another. Give a window or a terminal of the helper session the label `heeler-lead=<lead session id>` (the lead's id: a session id, as `rex session ls --json` shows), for example `rex new 'helper' --window 'heeler-lead=<lead session id>'`, and Heeler shows the helper in its lead's group in **By Group**. Heeler leaves the marker out of the names it shows, and only reads it. Renaming that window or terminal removes the marker, and labels that name different leads leave the session alone. The rules for where a helper goes are in [Group helper Workspaces under a lead](herdr-tui.md#group-helper-workspaces-under-a-lead).
- **Fit to Screen and Sized for another device:** A Rex terminal has one size shared by all viewers. Opening a terminal fits it to your screen and gives the size back when you leave or background Heeler (Chat never resizes). If another device takes the size, Heeler keeps that size without scaling and shows **Sized for another device**: tap **Fit to Screen** to reclaim it or **×** to dismiss (leaving and returning refits it). On iPad, one window shows Rex Agent terminals at a time (**Take Over Here** moves it).
- **Slow links and restarts:** If Rex takes more than 15 seconds to answer a health check while still redrawing, an open Agent's title reads **Connection slow…** and input pauses without reconnecting; quiet links reconnect after ~5 seconds (3 seconds after a network change). When Rex restarts and restores sessions, your pins and Chat stay.

<details>
<summary>Terminal stop notices and known limits</summary>

When a terminal stops, it says why:

| Terminal reads | What to do |
| --- | --- |
| **Connection dropped** | Something you typed may not have arrived. Tap **Reattach** and check the screen before typing again. |
| **This terminal's history is too long to show** | Clear the terminal's scrollback in Rex, then tap **Reattach**. |
| **Rex stopped sending this terminal's output** | Rex stopped output while the Host stayed connected. Tap **Reattach**. |
| **This Terminal belongs to a Rex server that is gone** | Another Rex server answers without restoring this session. Reopen the terminal from **Terminals**. |

**Known limits:**

- **Colors, cursor, and history:** Rex terminals keep Rex's own colors and Heeler's cursor shape until the program sets one; scrollback behind a full-screen app appears after it closes.
- **Wide lines while sized for another device:** While another device holds a wider terminal size, lines wrap and cursor/new output can land on the wrong row until you tap **Fit to Screen**.
- **Non-systemd Linux:** Use `rex server start` instead of `rex server install`; the optional [Host Helper](host-helper.md) requires `systemd` with linger.
- **Windows:** **Changes**, **Skills**, worktrees, Host Helper, background Chat reading, and Chat for Amp/Devin are macOS/Linux only. See [Windows setup](windows-setup.md#supported-features-and-further-checks).

</details>

## Chat

Rex supports all 10 Chat programs on macOS and Linux (8 on Windows: Claude Code, Grok Build, Pi, and Oh My Pi, plus Codex, Antigravity CLI, OpenCode, and Droid in Heeler 0.1.31+). See [Chat](chat.md) and [Chat agents](chat-agents.md) for the full matrix and per-agent setup, including `heeler-session.js` for [Pi and Oh My Pi](chat-agents.md#pi-and-oh-my-pi) and foreground verification for [Antigravity CLI and Amp](chat-agents.md#antigravity-cli-and-amp).

Rex-specific behavior:

- Chat reads over SSH (or [without an SSH login](#connect-over-tailscale-without-ssh)) and types via Rex without resizing the terminal.
- **Stop** and **Blocked** cards follow the status reported to Rex: an Agent showing **Unknown** has no **Stop** or card (use its terminal), and **Stop** requires a Heeler-identified conversation (stop a manually chosen conversation in the terminal).
- SFTP uploads go to the account's temp folder (`AppData\Local\Temp` on Windows, 16 MiB images / 64 MiB files, never auto-deleted) and stop if another Rex server replaced the session.

## Foreground alerts

While Heeler is open, a macOS or Linux Rex Host enabled under **Settings > Notifications > Hosts** shows in-app banners for **Blocked**, **Error**, and (if enabled under **Notify Me When**) **Done** without Host Helper (the Host reads **Only while Heeler is open**). For background notifications with Heeler closed, see [Get Agent Notifications and Live Activity](notifications.md).

## Host Helper

Everyday terminals and Chat work without it. Install the shared [Host Helper](host-helper.md) (**0.5.14 or newer** for Rex; update first if an older Helper is installed for another Server) from **Plugin & Helper** or the **Rex** Server page ([Install the Helper](host-helper.md#install-the-helper), [Check or repair](host-helper.md#check-or-repair)) to add background Notifications, Live Activity, [Usage](usage.md), and automatic Pi/Oh My Pi extensions. Host Helper never starts Rex and is unavailable on native Windows.

Last checked on 2026-12-30 against Rex 1.0.1 on macOS and Linux (API revision 24) and Host Helper 0.5.28.
