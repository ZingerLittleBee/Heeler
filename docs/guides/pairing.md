# Pair a Host by scanning a code

Connect your iPhone or iPad to a Host over SSH by scanning a Pairing Code. Then monitor Claude Code, Codex, and other coding Agents from Heeler.

Show a Pairing Code on the machine and scan it in Heeler. The Host is added with its key and fingerprint already set up, no form to fill in.

## Before you start

- [Heeler](https://apps.apple.com/app/id6797263135) installed on your iPhone or iPad.
- A Mac or Linux machine with [Node.js](https://nodejs.org/) 20 or newer. On Ubuntu 24.04 and Debian 12, `sudo apt install nodejs` installs Node 18, which is too old; install Node 20+ via [NodeSource](https://nodesource.com/), `fnm`, `nvm`, or Homebrew.
- **Which pairing command to use:**
  - If you run **[Herdr TUI](herdr-tui.md)** (the terminal app, 0.7.5 or newer), follow steps 1–4 below.
  - If you run the **Herdr desktop app** (Herdr Core), standalone **Herdr Core**, **Tmux**, or **Rex** without Herdr TUI, you only need one command: skip to [Pair a machine without Herdr](#pair-a-machine-without-herdr). (Note: `herdr.dev` defaults to the Herdr desktop app; Herdr TUI is at [herdr.dev/tui/](https://herdr.dev/tui/).)
  - **Windows** Hosts can't pair by QR code; add them manually with [Windows setup](windows-setup.md).
- Your iPhone or iPad on the same network as the machine, such as the same Wi-Fi, or connected to the same VPN. Pairing doesn't use the networks in Heeler's **Settings > Overlay Networks**; you can add those afterwards for [use away from home](#use-it-away-from-home).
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

## 2. Install the Heeler plugin

**Run on: Mac or Linux**

Check that `herdr --version` prints 0.7.5 or newer, then install the plugin:

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

Herdr downloads and builds the plugin. Besides pairing, it sends Agent Notifications and reads Usage: see [The Heeler plugin](herdr-tui.md#the-heeler-plugin). When the plugin is older than your version of Heeler expects, the **Herdr TUI** Server's page in Heeler (open the Host, then the Server) says so and can update it for you; running the same command on the Host also updates it.

## 3. Show a Pairing Code

**Run on: Mac or Linux**

Start Herdr TUI first (run `herdr` as the account Heeler should sign in to — running the invoke command before `herdr` is open fails with `no Herdr server is running`), and make its window large: at least 34 lines tall and 63 columns wide (about 40 × 90 recommended) so the whole QR code fits. In one of its panes, run:

```sh
herdr plugin action invoke heeler.pair
```

The Pairing Code opens in a popup over the Herdr window.

1. The popup lists the machine's network addresses. Check each one your iPhone or iPad can reach, usually the machine's Wi-Fi or Ethernet address: use the arrow keys to move and Space to check or uncheck. Each checked address becomes a route of the Host, so checking more than one is fine. If none of them is one your iPhone or iPad can reach, see [Pair through a port mapping](#pair-through-a-port-mapping).
2. Press Enter. A QR code appears, along with the time it stops working.

Leave the popup open and don't press any keys while you scan. Any key except `c` closes it and cancels the code.

## 4. Scan it in Heeler

**Run on: iPhone or iPad**

1. Open **Hosts** and tap **Scan to Pair** (the QR code button next to **+**). On an iPad with the sidebar, open **Hosts** from the bottom of the sidebar.

   <a href="images/hosts/hosts-list.png"><img src="images/hosts/hosts-list.png" width="300" alt="Hosts tab with the Scan to Pair QR code button next to + at the top right, and a connected Host below"></a>

2. Allow camera access and, if iOS asks, access to devices on your local network. Then point the camera at the QR code.
3. Pairing starts right away and Heeler shows each step as it completes. There is no fingerprint to compare: the code carries it.

4. When pairing finishes, Heeler looks at the machine and lists what it runs: **Herdr TUI**, and **Herdr Core**, each Tmux server, and **Rex** if the machine has them. Leave the ones you want checked, name the Host if you like, and tap **Add Host with 1 Server** (the number follows what you checked).

If you can't use the camera, press `c` in the popup. On a Mac this copies the code; get it onto your iPhone or iPad (for example with Universal Clipboard) and tap **Paste Pairing Code** in **Scan to Pair**. On Linux, `c` prints the code below the QR code instead: send it to your iPhone or iPad, for example in a note or message to yourself, then copy it there and paste it the same way.

If you run Heeler on a Mac, **Scan to Pair** scans with the Mac's camera, and **Paste Pairing Code** or Command-V pastes a code you copied.

**Then run on: Mac or Linux**

The popup shows **Device paired** and the key that was just added. If you didn't pair a device just now, press `r` to revoke it. Any other key closes the popup.

**It worked if** the popup shows **Device paired**, the Host appears in **Hosts**, and its Agents or Terminals load.

## After pairing

- Open **Agents** to see coding Agents across your connected Hosts. Open one to use its terminal or [Chat](chat.md).
- **Using Chat:** [Set up the Host](chat.md#set-up-the-host) says what your backend needs. On Herdr TUI, run `herdr integration status` on the Host and install integrations (`herdr integration install claude`, `codex`, etc.) if any do not read `current`. On every backend, start Codex with `codex --no-daemon` (or add `alias codex='codex --no-daemon'` to your shell profile).
- The Host is named after your username and its address. To rename it, open it from **Hosts** and tap **Edit**.
- Heeler signs in with this device's Device Key. To pair another iPhone or iPad, repeat steps 3 and 4 on it.
- Pairing a machine that is already in **Hosts** under the same user and addresses adds nothing: the last step says so and turns on the Servers you check on that Host. With other addresses it becomes a second entry. Swipe left on the entry you no longer need and tap **Remove**.
- Pairing again also repairs a Host that says **The host key changed**, for example after the machine was reinstalled, or one that lost this device's key. The last step says when the key changed, and finishing it trusts the key from the new code and reconnects the Host.
- A Server you left unchecked, or one that starts later, has a switch on the Host's page.
- To get notifications on your iPhone or iPad when an Agent needs you (**Blocked**) or finishes (**Done**), a Herdr Core, Tmux, or Rex Server first needs the [Host Helper](#pair-a-machine-without-herdr); Herdr TUI uses the plugin you installed. Then go to **Settings > Notifications**, turn on **Agent Notifications**, tap **Continue**, and allow notifications when iOS asks. Every Host you add is on: check it under **Hosts**. [Get Agent Notifications and Live Activity](notifications.md) covers what each notification means and what to check when none arrive.

## Pair a machine without Herdr

**Run on: Mac or Linux**

A machine that runs the Herdr desktop app (Herdr Core), standalone Herdr Core, Tmux, or Rex without Herdr TUI has no plugin to show the code. Turn on SSH as in [step 1](#1-turn-on-ssh), then run this in a terminal on the machine (at least 34 lines tall and 63 columns wide), as the account Heeler should sign in to. It needs [Node.js](https://nodejs.org/) 20 or newer (on Ubuntu 24.04 / Debian 12, `apt install nodejs` ships Node 18; install Node 20+ via [NodeSource](https://nodesource.com/), `fnm`, `nvm`, or Homebrew) and a Heeler version after 0.1.20:

```sh
npx -y heeler-pair@latest
```

`npx` downloads the command and runs it; nothing stays installed. It shows the same screens as the popup: check the addresses your iPhone or iPad can reach, press Enter, then scan the QR code as in [step 4](#4-scan-it-in-heeler). Heeler lists the Servers it finds on the machine, such as **Herdr Core**, **Tmux**, and **Rex**. One that isn't running yet can be turned on later from the Host's page.

Behind a port mapping, NAT, or cloud VM (where interface addresses are private `10.x` / `172.x` IPs your phone cannot reach), pass the public or reachable address and port with `--address` and `--port` instead of writing `pair.json`:

```sh
npx -y heeler-pair@latest --port 2222 --address 192.168.1.10
```

On **Herdr Core**, **Tmux**, and **Rex** Servers, Agent Notifications, Live Activity, and Usage need the Host Helper, which Heeler offers on each Server's page: see [Connect Herdr Core](herdr-core.md#host-helper), [Connect Tmux](tmux.md#host-helper), and [Connect Rex](rex.md#host-helper). Rex needs Host Helper 0.5.14 or newer.

## Use it away from home

A paired Host has only the addresses you checked, so it connects on the networks where those addresses answer. To reach it from cellular, set up an [Overlay Network](overlay-networks.md) or a [Jump Host](vps-jump-host-setup.md), then add the Host's address there as another route: see [Reach a Host on several routes](host-routes.md#add-a-route). Heeler uses whichever route answers first.

## Pair through a port mapping

**Run on: Mac or Linux**

The popup lists only the addresses on the machine's own network interfaces. When your iPhone or iPad reaches Herdr some other way, for example Herdr runs in a Docker container whose SSH is published on a port of a NAS, or the machine sits behind NAT, tell the plugin which address and port to put in the code. This needs Heeler plugin 0.6.2 or later; to update it, run the install command from [step 2](#2-install-the-heeler-plugin) again. With `heeler-pair`, pass `--address` and `--port` instead, as [Pair a machine without Herdr](#pair-a-machine-without-herdr) shows.

1. Find the plugin's config directory:

   ```sh
   herdr plugin config-dir heeler
   ```

2. In that directory, create `pair.json` with the addresses (IPs or host names) and the SSH port your iPhone or iPad reaches. For a container published as port 2222 of a NAS at 192.168.1.10:

   ```json
   {"ssh_port": 2222, "addresses": ["192.168.1.10", "nas.example.com"]}
   ```

3. Run `herdr plugin action invoke heeler.pair` again. The addresses from `pair.json` come first in the popup and are already checked. The machine's own addresses follow, unchecked.

The port must lead to the OpenSSH server of the machine that runs Herdr, because the code carries the fingerprint of its host key under `/etc/ssh`. If the popup says it could not use `pair.json`, fix the file, press `q`, and run the command again. The [plugin README](../../plugin/README.md#install) describes every field.

## Troubleshooting

The popup below is the plugin's on Herdr TUI, or the `heeler-pair` screen on other machines: both show the same messages. Where a row says `pair.json`, pass `--address` and `--port` to `heeler-pair` instead.

| What you see | What to do |
| --- | --- |
| **no Herdr server is running** in the terminal (Herdr TUI) | Run `herdr` first, then run the command in one of its panes. |
| The bottom of the QR code is cut off, or **This terminal is too small for the QR code** | Make the window larger, or zoom out the terminal. If the code doesn't appear by itself, press `q` and run the command again. Or copy the Pairing Code printed below the message (plugin 0.14.0 or newer) to your iPhone or iPad and tap **Paste Pairing Code** in **Scan to Pair**. |
| **No SSH host key found under /etc/ssh.** (popup) | Turn on Remote Login, or run `sudo ssh-keygen -A`, then run the command again. |
| **No routable network address found.** (popup) | Connect the machine to Wi-Fi, Ethernet, or a VPN, then run the command again. |
| The popup lists no address your iPhone or iPad can reach, for example only a `172.17.x.x` container address | Herdr is behind a port mapping or NAT. Add the address your iPhone or iPad reaches to `pair.json`, as [Pair through a port mapping](#pair-through-a-port-mapping) describes, then run the command again. |
| **The Host did not answer at any of its addresses.** | Put your iPhone or iPad on the same network or VPN as the machine, check that Heeler is allowed in iOS **Settings > Privacy & Security > Local Network** and that Remote Login is on, then tap **Try Again**. |
| **This Pairing Code has expired.**, **The Host rejected this Pairing Code.**, or **The Host has no pairing in progress for this code.** | Codes work once, for two minutes, and stop working when the popup closes. Press Enter in the popup for a new code, or run the command again, then tap **Scan Again**. |
| **Enrollment did not complete, likely a network hiccup.** or **This device was enrolled, but the verifying reconnect did not get through.** | Tap **Try Again**. |
| **Tailscale SSH answers port 22…** (popup or Heeler) | Pairing needs OpenSSH, and Tailscale SSH takes over port 22 on the Tailscale address. Uncheck that address and pair on the LAN address, or turn off Tailscale SSH on the machine. To pair over Tailscale anyway, set `ssh_port` in `pair.json` as the [plugin README](../../plugin/README.md#install) describes. Then show a new code and tap **Scan Again**. |
| **The Host accepted this Pairing Code, but its pairing command ended without answering.** | On Herdr TUI, run the install command again. Make sure the machine's own OpenSSH server (Remote Login) answers port 22. Then show a new code and tap **Scan Again**. |
| A message to update the app and the pairing plugin | If **Try Again** is shown, try once more. Otherwise update Heeler and, on Herdr TUI, run the install command again, then show a new code and tap **Scan Again**. |
| **Camera Access Needed** or **Scanning Unavailable** | Tap **Open Settings** and allow the camera, or use **Paste Pairing Code**. |

Pairing errors appear in the popup or in Heeler, not in Herdr's plugin log.

## herdr-app / Herdr Core

Pairing lists every Server it finds on the machine. For Agents started in the Herdr desktop app, leave **Herdr Core** checked on the last step, or turn it on later on the Host's page. A machine with the desktop app and no `herdr` command pairs with [`heeler-pair`](#pair-a-machine-without-herdr). On Windows, [add the Host over SSH](herdr-core.md).

Checked against Heeler plugin 0.16.0 on 2026-12-23.
