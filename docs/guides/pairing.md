# Pair a Host by scanning a code

Connect your iPhone or iPad to a macOS or Linux Host over SSH by scanning one QR code. `heeler-pair` enrolls your Device Key, verifies the SSH host key fingerprint, and detects [Herdr TUI](herdr-tui.md), [Herdr Core](herdr-core.md), [Tmux](tmux.md), and [Rex](rex.md) automatically.

You need Heeler 0.1.21+ on the same Wi-Fi or VPN as the Host, and [Node.js](https://nodejs.org/) 20 or newer on the Host. On Ubuntu 24.04 and Debian 12, `sudo apt install nodejs` installs Node 18, which is too old; install Node 20+ via [NodeSource](https://nodesource.com/), `fnm`, `nvm`, or Homebrew. Windows Hosts cannot pair by QR code; use [Windows setup](windows-setup.md).

## 1. Turn on SSH

**Run on: Mac or Linux**

- **macOS:** turn on **System Settings > General > Sharing > Remote Login**, allow your account ([Apple's guide](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac)), and keep the Mac awake.
- **Linux (Debian/Ubuntu):** install and start OpenSSH, and allow port 22 in your firewall:

  ```sh
  sudo apt install openssh-server
  sudo systemctl enable --now ssh
  ```

Check that Node.js is 20 or newer:

```sh
node --version
```

## 2. Show a Pairing Code

**Run on: Mac or Linux**

Start any backend you want Heeler to detect under the SSH account (you can also turn on Servers later). In a terminal window at least 34 lines tall and 63 columns wide (about 40 × 90 recommended), run:

```sh
npx -y heeler-pair@latest
```

`npx` runs the command without leaving anything installed.

1. Use the arrow keys and Space to check every address your iPhone or iPad can reach (usually Wi-Fi or Ethernet). Behind NAT, Docker, or a cloud VM, see [Port mapping and re-pairing](#port-mapping-and-re-pairing).
2. Press Enter to display the QR code (valid once, for two minutes). Leave the terminal open while scanning; any key except `c` cancels it.

## 3. Scan it in Heeler

**Run on: iPhone or iPad**

1. Open **Hosts** and tap **Scan to Pair** (the QR code button next to **+**; on iPad with a sidebar, open **Hosts** at the bottom).

   <a href="images/hosts/hosts-list.png"><img src="images/hosts/hosts-list.png" width="300" alt="Hosts tab with the Scan to Pair QR code button next to + at the top right, and a connected Host below"></a>

2. Allow camera and local network access if iOS asks, then scan the QR code. To paste instead of using the camera, press `c` in the terminal (copies on Mac, prints on Linux) and tap **Paste Pairing Code**.
3. When pairing finishes, Heeler lists every Server it finds (**Herdr TUI**, **Herdr Core**, each **Tmux** socket, and **Rex**). Keep the ones you want checked, name the Host if you like, and tap **Add Host with N Server(s)**.

**Then run on: Mac or Linux**

The terminal shows **Device paired** and the added key. Press `r` to revoke if you didn't just pair a device, or any other key to close.

**It worked if** the terminal shows **Device paired**, the Host appears in **Hosts**, and its Agents or Terminals load.

## After pairing

- **Use Agents & Chat:** Open **Agents** for terminals and [Chat](chat.md); see [Chat agents](chat-agents.md) for per-agent setup (such as `codex --no-daemon` or Herdr TUI integrations).
- **Use away from home:** Pairing uses local LAN/VPN addresses only. To reach the Host over cellular, add an [Overlay Network](overlay-networks.md) or [Jump Host](vps-jump-host-setup.md) as [another route](host-routes.md#add-a-route); rename the Host or toggle Servers anytime on its page.
- **Turn on notifications & Usage:** Install [Host Helper](host-helper.md) (for Herdr Core, Tmux, or Rex) or the [Heeler plugin](herdr-tui.md#the-heeler-plugin) (for Herdr TUI), then follow [Notifications](notifications.md).

## Pair from Herdr TUI's plugin

If you already run [Herdr TUI](herdr-tui.md) (0.7.5+) and want the [Heeler plugin](herdr-tui.md#the-heeler-plugin) for Notifications, Live Activity, and Usage, you can show a Pairing Code directly inside Herdr TUI instead of running `heeler-pair`.

<details>
<summary>Show steps to pair from Herdr TUI's plugin</summary>

**Run on: Mac or Linux**

1. Turn on SSH and verify Node.js 20+ (plus `npm`) as in [step 1](#1-turn-on-ssh).
2. Check that `herdr --version` prints 0.7.5 or newer, then install the plugin:

   ```sh
   herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
   ```

   When a newer plugin is out later, update it from Heeler or run the same command again: see [Update the Heeler plugin and Host Helper](updates.md).
3. Start `herdr` under the SSH account (running before `herdr` is open fails with `no Herdr server is running`), make its window at least 34 × 63, and in one of its panes run:

   ```sh
   herdr plugin action invoke heeler.pair
   ```

4. Check the reachable addresses, press Enter, and scan the QR code as in [step 3](#3-scan-it-in-heeler).

</details>

## Port mapping and re-pairing

Use `--address` and `--port` (or `pair.json` in the plugin) when the Host sits behind NAT, Docker, or a cloud VM, or run pairing again to add another iPhone/iPad or repair a changed SSH host key.

<details>
<summary>Pair through a port mapping, NAT, or Docker (`--port`, `--address`, `pair.json`)</summary>

**Run on: Mac or Linux**

Pass the reachable address and SSH port directly to `heeler-pair`:

```sh
npx -y heeler-pair@latest --port 2222 --address 192.168.1.10
```

The port must lead to the OpenSSH server of the machine running your backend, because the Pairing Code carries its host-key fingerprint from `/etc/ssh`.

When pairing through [Herdr TUI's plugin](#pair-from-herdr-tuis-plugin) (plugin 0.6.2+), create `pair.json` inside `herdr plugin config-dir heeler`:

```json
{"ssh_port": 2222, "addresses": ["192.168.1.10", "nas.example.com"]}
```

Run `herdr plugin action invoke heeler.pair` again: addresses from `pair.json` appear first and checked. If the popup rejects `pair.json`, fix it, press `q`, and re-run. See the [plugin README](../../plugin/README.md#install) for every field.

</details>

<details>
<summary>Re-pairing, multiple devices, and repairing a changed host key</summary>

- **Another iPhone or iPad:** Repeat [step 2](#2-show-a-pairing-code) and [step 3](#3-scan-it-in-heeler) on the second device to enroll its Device Key.
- **Already in Hosts:** Re-pairing the same user and addresses adds no duplicate entry and turns on any newly checked Servers. Pairing with different addresses creates a second entry; swipe left to **Remove** the old one.
- **Host key changed or lost key:** Re-pairing repairs a Host showing **The host key changed** (for example after reinstalling the OS) or missing this device's key. The final step notes the key change, trusts the new key, and reconnects.

</details>

## Troubleshooting

Common errors shown by `heeler-pair`, the Herdr TUI plugin popup, or Heeler during scanning (including terminal-too-small, Tailscale SSH on port 22, expired codes, and local-network permissions).

<details>
<summary>Pairing error messages and fixes</summary>

| What you see | What to do |
| --- | --- |
| QR code cut off, or **This terminal is too small for the QR code** | Enlarge the window or zoom out, and the QR code appears. Or copy the Pairing Code printed below the message, send it to your iPhone or iPad, and tap **Paste Pairing Code** in **Scan to Pair**. If no code is printed, press `c`, or update the command (`npx -y heeler-pair@latest`, or the Heeler plugin to 0.14.0+). |
| **No SSH host key found under /etc/ssh.** | Turn on Remote Login, or run `sudo ssh-keygen -A`, then run again. |
| **No routable network address found.** | Connect the machine to Wi-Fi, Ethernet, or a VPN, then run again. |
| Only a private container address like `172.17.x.x` is listed | Pass `--address` and `--port` to `heeler-pair` (or set `pair.json` for the plugin), then run again. |
| **The Host did not answer at any of its addresses.** | Join the same network or VPN, allow Heeler in iOS **Settings > Privacy & Security > Local Network**, confirm Remote Login is on, and tap **Try Again**. If the code holds a Tailscale address, you can also tap **Sign In to Tailscale and Try Again** (Heeler 0.1.31+). |
| **This Pairing Code has expired.**, **The Host rejected this Pairing Code.**, or **The Host has no pairing in progress for this code.** | Codes work once for two minutes and cancel if closed. Press Enter for a new code (or re-run), then tap **Scan Again**. |
| **Enrollment did not complete, likely a network hiccup.** or **This device was enrolled, but the verifying reconnect did not get through.** | Tap **Try Again**. |
| **Tailscale SSH answers port 22…** | Pairing needs OpenSSH. Uncheck the Tailscale address and pair over LAN, turn off Tailscale SSH, or pass an alternate OpenSSH port with `--port` (`ssh_port` in `pair.json`; see the [plugin README](../../plugin/README.md#install)). Show a new code and tap **Scan Again**. |
| **The Host accepted this Pairing Code, but its pairing command ended without answering.** | Ensure OpenSSH (Remote Login) answers port 22. If using the plugin, reinstall it. Show a new code and tap **Scan Again**. |
| Message to update the app or pairing command | Tap **Try Again** if offered; otherwise update Heeler, re-run `npx -y heeler-pair@latest` (or reinstall the plugin), show a new code, and tap **Scan Again**. |
| **no Herdr server is running** (Herdr TUI plugin only) | Start `herdr` first and run `herdr plugin action invoke heeler.pair` in one of its panes (or run `npx -y heeler-pair@latest` from any shell). |
| **Camera Access Needed** or **Scanning Unavailable** | Tap **Open Settings** to allow camera access, or use **Paste Pairing Code**. |

Pairing errors appear on the pairing screen or in Heeler (not in Herdr's plugin log).

</details>

Last checked on 2026-12-27 against heeler-pair and Heeler plugin 0.16.0.
