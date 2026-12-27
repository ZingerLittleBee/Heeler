# Pair a Host by scanning a code

Connect your iPhone or iPad to a macOS or Linux Host over SSH by scanning a Pairing Code. One command pairs any of Heeler's four backends: [Herdr TUI](herdr-tui.md), [Herdr Core](herdr-core.md), [Tmux](tmux.md), and [Rex](rex.md).

Show a Pairing Code on the machine and scan it in Heeler. The Host is added with its Device Key and SSH host key fingerprint already set up, with no form to fill in.

## Before you start

- [Heeler](https://apps.apple.com/app/id6797263135) installed on your iPhone or iPad (0.1.21 or newer for `heeler-pair`).
- A Mac or Linux machine with [Node.js](https://nodejs.org/) 20 or newer. On Ubuntu 24.04 and Debian 12, `sudo apt install nodejs` installs Node 18, which is too old; install Node 20+ via [NodeSource](https://nodesource.com/), `fnm`, `nvm`, or Homebrew.
- Any supported backend installed or ready on the machine: [Herdr TUI](herdr-tui.md), [Herdr Core](herdr-core.md) (including the Herdr desktop app), [Tmux](tmux.md), or [Rex](rex.md). The `npx -y heeler-pair@latest` flow below works for all four; if you already use the Heeler plugin inside Herdr TUI, you can also [pair from Herdr TUI's plugin](#pair-from-herdr-tuis-plugin).
- **Windows** Hosts cannot pair by QR code; add them manually with [Windows setup](windows-setup.md).
- Your iPhone or iPad on the same network as the machine, such as the same Wi-Fi, or connected to the same VPN. Pairing does not use the networks in Heeler's **Settings > Overlay Networks**; you can add those afterwards for [use away from home](#use-it-away-from-home).
- About two minutes: a Pairing Code works once and expires after two minutes.

## 1. Turn on SSH

**Run on: Mac or Linux**

On a Mac, turn on **System Settings > General > Sharing > Remote Login** and allow your account ([Apple's guide](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac)). Keep the Mac awake.

On Linux, install and start the OpenSSH server. On Debian or Ubuntu:

```sh
sudo apt install openssh-server
sudo systemctl enable --now ssh
```

If a firewall is on, allow SSH (port 22).

Then check the Node.js version from [Before you start](#before-you-start):

```sh
node --version
```

## 2. Show a Pairing Code

**Run on: Mac or Linux**

Start the backend you want Heeler to detect (Herdr TUI, the Herdr desktop app / Herdr Core, Tmux, or Rex) under the account Heeler should sign in to. You can also turn on Servers later from the Host's page.

Open a terminal window at least 34 lines tall and 63 columns wide (about 40 × 90 recommended) so the whole QR code fits, and run:

```sh
npx -y heeler-pair@latest
```

`npx` downloads the command and runs it; nothing stays installed on the machine.

1. The screen lists the machine's network addresses. Check each one your iPhone or iPad can reach, usually the machine's Wi-Fi or Ethernet address: use the arrow keys to move and Space to check or uncheck. Each checked address becomes a route of the Host, so checking more than one is fine. If none of them is reachable from your iPhone or iPad (for example behind NAT, Docker, or a cloud VM), see [Pair through a port mapping](#pair-through-a-port-mapping).
2. Press Enter. A QR code appears, along with the time it stops working.

Leave the terminal open and don't press any keys while you scan. Any key except `c` closes it and cancels the code.

## 3. Scan it in Heeler

**Run on: iPhone or iPad**

1. Open **Hosts** and tap **Scan to Pair** (the QR code button next to **+**). On an iPad with the sidebar, open **Hosts** from the bottom of the sidebar.

   <a href="images/hosts/hosts-list.png"><img src="images/hosts/hosts-list.png" width="300" alt="Hosts tab with the Scan to Pair QR code button next to + at the top right, and a connected Host below"></a>

2. Allow camera access and, if iOS asks, access to devices on your local network. Then point the camera at the QR code.
3. Pairing starts right away and Heeler shows each step as it completes. There is no fingerprint to compare: the code carries it.
4. When pairing finishes, Heeler scans the machine and lists every Server it finds: **Herdr TUI**, **Herdr Core**, each **Tmux** server, and **Rex**. Leave the ones you want checked, name the Host if you like, and tap **Add Host with 1 Server** (the number follows what you checked).

If you can't use the camera, press `c` while the QR code is shown. On a Mac this copies the code; get it onto your iPhone or iPad (for example with Universal Clipboard) and tap **Paste Pairing Code** in **Scan to Pair**. On Linux, `c` prints the code below the QR code instead: send it to your iPhone or iPad, for example in a note or message to yourself, then copy it there and paste it the same way.

**Then run on: Mac or Linux**

The terminal shows **Device paired** and the key that was just added. If you didn't pair a device just now, press `r` to revoke it. Any other key closes the screen.

**It worked if** the terminal shows **Device paired**, the Host appears in **Hosts**, and its Agents or Terminals load.

## After pairing

- Open **Agents** to see coding Agents across your connected Hosts. Open one to use its terminal or [Chat](chat.md).
- **Using Chat:** [Set up the Host](chat.md#set-up-the-host) says what your backend needs. On Herdr TUI, run `herdr integration status` on the Host and install integrations (`herdr integration install claude`, `codex`, etc.) if any do not read `current`. On every backend, start Codex with `codex --no-daemon` (or add `alias codex='codex --no-daemon'` to your shell profile).
- The Host is named after your username and its address. To rename it, open it from **Hosts** and tap **Edit**.
- Heeler signs in with this device's Device Key. To pair another iPhone or iPad, repeat [step 2](#2-show-a-pairing-code) and [step 3](#3-scan-it-in-heeler) on it.
- Pairing a machine that is already in **Hosts** under the same user and addresses adds nothing: the last step says so and turns on the Servers you check on that Host. With other addresses it becomes a second entry. Swipe left on the entry you no longer need and tap **Remove**.
- Pairing again also repairs a Host that says **The host key changed**, for example after the machine was reinstalled, or one that lost this device's key. The last step says when the key changed, and finishing it trusts the key from the new code and reconnects the Host.
- A Server you left unchecked, or one that starts later, has a switch on the Host's page.
- To get notifications on your iPhone or iPad when an Agent needs you (**Blocked**), reports an **Error**, or finishes (**Done**), install the [Host Helper](host-helper.md) for **Herdr Core**, **Tmux**, or **Rex** Servers (Rex needs Host Helper 0.5.14 or newer); for **Herdr TUI**, install the [Heeler plugin](herdr-tui.md#the-heeler-plugin) (notifies on **Blocked** and **Done**). Then go to **Settings > Notifications**, turn on **Agent Notifications**, tap **Continue**, and allow notifications when iOS asks. Every Host you add is on: check it under **Hosts**. [Get Agent Notifications and Live Activity](notifications.md) covers what each notification means and what to check when none arrive.

## Pair from Herdr TUI's plugin

**Run on: Mac or Linux**

If you run [Herdr TUI](herdr-tui.md) (0.7.5 or newer) and already plan to install the [Heeler plugin](herdr-tui.md#the-heeler-plugin) for Notifications, Live Activity, and Usage, you can also show a Pairing Code directly inside Herdr TUI instead of running `heeler-pair`:

1. Turn on SSH and verify Node.js 20+ as in [step 1](#1-turn-on-ssh).
2. Check that `herdr --version` prints 0.7.5 or newer, then install the plugin:

   ```sh
   herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
   ```

   Herdr downloads and builds the plugin (requiring Node.js 20+ and `npm`). When a newer plugin is out later, you can update it from Heeler or run the same command again: see [Update the Heeler plugin and Host Helper](updates.md).
3. Start `herdr` as the account Heeler should sign in to (running the command before `herdr` is open fails with `no Herdr server is running`), make its window at least 34 lines tall and 63 columns wide, and in one of its panes run:

   ```sh
   herdr plugin action invoke heeler.pair
   ```

4. Check the reachable addresses, press Enter, and scan the QR code as in [step 3](#3-scan-it-in-heeler).

## Use it away from home

A paired Host has only the addresses you checked, so it connects on the networks where those addresses answer. To reach it from cellular, set up an [Overlay Network](overlay-networks.md) or a [Jump Host](vps-jump-host-setup.md), then add the Host's address there as another route: see [Reach a Host on several routes](host-routes.md#add-a-route). Heeler uses whichever route answers first.

## Pair through a port mapping

**Run on: Mac or Linux**

By default, the pairing screen lists only the addresses on the machine's own network interfaces. When your iPhone or iPad reaches the Host some other way, such as a Docker container published on a NAS port, a machine behind NAT, or a cloud VM whose network interfaces hold only private `10.x` or `172.x` addresses, pass the reachable address and SSH port directly to `heeler-pair`:

```sh
npx -y heeler-pair@latest --port 2222 --address 192.168.1.10
```

The port must lead to the OpenSSH server of the machine that runs your backend, because the Pairing Code carries the fingerprint of its host key under `/etc/ssh`.

If you pair through [Herdr TUI's plugin](#pair-from-herdr-tuis-plugin) instead (plugin 0.6.2 or later), configure `pair.json`:

1. Find the plugin's config directory:

   ```sh
   herdr plugin config-dir heeler
   ```

2. In that directory, create `pair.json` with the addresses (IPs or host names) and the SSH port your iPhone or iPad reaches. For a container published as port 2222 of a NAS at 192.168.1.10:

   ```json
   {"ssh_port": 2222, "addresses": ["192.168.1.10", "nas.example.com"]}
   ```

3. Run `herdr plugin action invoke heeler.pair` again. The addresses from `pair.json` come first in the popup and are already checked. The machine's own addresses follow, unchecked.

If the popup says it could not use `pair.json`, fix the file, press `q`, and run the command again. The [plugin README](../../plugin/README.md#install) describes every field.

## Troubleshooting

The pairing screen below is `heeler-pair` in your terminal, or the plugin popup when pairing from Herdr TUI: both show the same messages.

| What you see | What to do |
| --- | --- |
| The bottom of the QR code is cut off, or **This terminal is too small for the QR code** / **This terminal is too small for the Pairing Code** | Make the window larger, or zoom out the terminal. If the code doesn't appear by itself, press `q` and run the command again. Or copy the Pairing Code directly: the Heeler plugin (0.14.0 or newer) prints it below **This terminal is too small for the QR code**, while `heeler-pair` 0.1.0 prints **This terminal is too small for the Pairing Code** (press `c` to copy it). Send the code to your iPhone or iPad and tap **Paste Pairing Code** in **Scan to Pair**. |
| **No SSH host key found under /etc/ssh.** | Turn on Remote Login, or run `sudo ssh-keygen -A`, then run the command again. |
| **No routable network address found.** | Connect the machine to Wi-Fi, Ethernet, or a VPN, then run the command again. |
| No address your iPhone or iPad can reach is listed, for example only a `172.17.x.x` container address | The Host is behind a port mapping or NAT. Pass `--address` and `--port` to `heeler-pair` (or configure `pair.json` when using Herdr TUI's plugin), as [Pair through a port mapping](#pair-through-a-port-mapping) describes, then run the command again. |
| **The Host did not answer at any of its addresses.** | Put your iPhone or iPad on the same network or VPN as the machine, check that Heeler is allowed in iOS **Settings > Privacy & Security > Local Network** and that Remote Login is on, then tap **Try Again**. |
| **This Pairing Code has expired.**, **The Host rejected this Pairing Code.**, or **The Host has no pairing in progress for this code.** | Codes work once, for two minutes, and stop working when the pairing screen closes. Press Enter for a new code, or run the command again, then tap **Scan Again**. |
| **Enrollment did not complete, likely a network hiccup.** or **This device was enrolled, but the verifying reconnect did not get through.** | Tap **Try Again**. |
| **Tailscale SSH answers port 22…** | Pairing needs OpenSSH, and Tailscale SSH takes over port 22 on the Tailscale address. Uncheck that address and pair on the LAN address, or turn off Tailscale SSH on the machine. To pair over Tailscale anyway on an alternate OpenSSH port, pass `--port` to `heeler-pair` (or set `ssh_port` in `pair.json` for Herdr TUI's plugin, as the [plugin README](../../plugin/README.md#install) describes). Then show a new code and tap **Scan Again**. |
| **The Host accepted this Pairing Code, but its pairing command ended without answering.** | Make sure the machine's own OpenSSH server (Remote Login) answers port 22. If using Herdr TUI's plugin, run the plugin install command again. Then show a new code and tap **Scan Again**. |
| A message to update the app or pairing command | If **Try Again** is shown, try once more. Otherwise update Heeler, run `npx -y heeler-pair@latest` again (or reinstall the Heeler plugin on Herdr TUI), then show a new code and tap **Scan Again**. |
| **no Herdr server is running** (Herdr TUI plugin only) | Start `herdr` first, then run `herdr plugin action invoke heeler.pair` in one of its panes (or run `npx -y heeler-pair@latest` from any shell instead). |
| **Camera Access Needed** or **Scanning Unavailable** | Tap **Open Settings** and allow the camera, or use **Paste Pairing Code**. |

Pairing errors appear on the pairing screen or in Heeler (not in Herdr's plugin log when using Herdr TUI's plugin).

Last checked on 2026-12-27 against heeler-pair and Heeler plugin 0.16.0.
