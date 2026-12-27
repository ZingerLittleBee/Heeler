# Run Tailscale without a VPN on macOS

Run Tailscale on a Mac in userspace mode from Terminal so macOS needs no VPN profile or network extension. Heeler still joins the same tailnet and logs in to the Mac over normal SSH.

## Before you start

- Complete [Prepare the Host](add-a-host-manually.md#prepare-the-host) on the Mac.
- [Homebrew](https://brew.sh/) installed on the Mac.
- A Tailscale account that can add devices, and [Heeler](https://apps.apple.com/app/id6797263135) with **Settings > Overlay Networks**.

This guide replaces step 2 of [Connect Heeler through Tailscale](tailscale.md).

## 1. Check SSH on the Mac

Confirm that SSH answers on the Mac itself:

```sh
nc -vz 127.0.0.1 22
```

The connection should succeed. If it is refused, check that **Remote Login** is on.

## 2. Install Tailscale with Homebrew

```sh
brew install --formula tailscale
```

Don't start it with `brew services`; use the next step instead.

## 3. Start Tailscale

Open a Terminal window (**Terminal A**) and run:

```sh
TS_BIN="$(brew --prefix tailscale)/bin"
TS_STATE_DIR="$HOME/.local/share/heeler-tailscale"
umask 077
mkdir -p "$TS_STATE_DIR"
chmod 700 "$TS_STATE_DIR"
"$TS_BIN/tailscaled" \
  --tun=userspace-networking \
  --statedir="$TS_STATE_DIR" \
  --socket="$TS_STATE_DIR/tailscaled.socket"
```

Leave Terminal A open until you finish signing in and checking the connection. To run without an open terminal after that, set up [automatic startup](#5-start-automatically-after-login-optional).

## 4. Sign the Mac in

Open a second window (**Terminal B**) and run:

```sh
TS_BIN="$(brew --prefix tailscale)/bin"
TS_STATE_DIR="$HOME/.local/share/heeler-tailscale"
"$TS_BIN/tailscale" --socket="$TS_STATE_DIR/tailscaled.socket" up \
  --hostname=heeler-mac-userspace
"$TS_BIN/tailscale" --socket="$TS_STATE_DIR/tailscaled.socket" status
"$TS_BIN/tailscale" --socket="$TS_STATE_DIR/tailscaled.socket" ip -4
```

1. Open the login link that `up` prints and sign in to the tailnet Heeler will join.
2. If your tailnet requires device approval, approve the Mac in the admin console.
3. Write down the IPv4 address that `ip -4` prints.

> [!IMPORTANT]
> In this mode, any tailnet device that is allowed to reach the Mac can connect to every service listening on the Mac itself, not only SSH. In your tailnet's [access rules](https://tailscale.com/docs/features/access-control/grants), allow Heeler to reach this Mac only on `tcp:22`.

Then continue with [Join the same tailnet from Heeler](tailscale.md#3-join-the-same-tailnet-from-heeler) through [Check that it works](tailscale.md#5-check-that-it-works). In [Add the Mac as a Host](tailscale.md#4-add-the-mac-as-a-host), tap `heeler-mac-userspace` in **Choose from Tailnet…**, or type the IPv4 address you wrote down. Keep the Mac awake and Terminal A open while you use Heeler.

## 5. Start automatically after login (optional)

Use a user LaunchAgent to start this same userspace daemon whenever you log in to the Mac, and restart it if it exits. No `sudo` or system VPN is needed. It reuses the state directory above, so you keep the same Tailscale identity and IP without signing in again unless authorization expires.

This starts **after you log in**, not before login after a reboot. It cannot run at the FileVault unlock screen or keep a sleeping Mac reachable. For unattended access before user login, a system LaunchDaemon requires separate administrator setup; that is not covered here.

First, press **Control-C** in Terminal A. Do not run the manual daemon and the LaunchAgent at the same time.

In Terminal B, find the absolute paths and create the LaunchAgents directory:

```sh
brew --prefix tailscale
printf '%s\n' "$HOME"
mkdir -p "$HOME/Library/LaunchAgents"
```

Create `~/Library/LaunchAgents/dev.heeler.tailscaled.plist` with the following content. Replace every `TAILSCALE_PREFIX` with the first command's output (normally `/opt/homebrew/opt/tailscale` on Apple Silicon or `/usr/local/opt/tailscale` on Intel), and every `MAC_HOME` with the second command's output. Use absolute paths, not `~`, `$HOME`, or shell commands inside the plist.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>dev.heeler.tailscaled</string>
    <key>ProgramArguments</key>
    <array>
        <string>TAILSCALE_PREFIX/bin/tailscaled</string>
        <string>--tun=userspace-networking</string>
        <string>--statedir=MAC_HOME/.local/share/heeler-tailscale</string>
        <string>--socket=MAC_HOME/.local/share/heeler-tailscale/tailscaled.socket</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>StandardOutPath</key>
    <string>MAC_HOME/.local/share/heeler-tailscale/tailscaled.log</string>
    <key>StandardErrorPath</key>
    <string>MAC_HOME/.local/share/heeler-tailscale/tailscaled.log</string>
</dict>
</plist>
```

Validate and load it from a terminal in your Mac desktop session:

```sh
PLIST="$HOME/Library/LaunchAgents/dev.heeler.tailscaled.plist"
chmod 600 "$PLIST"
plutil -lint "$PLIST" && launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl print "gui/$(id -u)/dev.heeler.tailscaled"
```

If validation fails, fix the plist before loading it. The service should show `state = running`. Check that Tailscale is still signed in and its IP matches the one you recorded:

```sh
"$(brew --prefix tailscale)/bin/tailscale" \
  --socket="$HOME/.local/share/heeler-tailscale/tailscaled.socket" status
"$(brew --prefix tailscale)/bin/tailscale" \
  --socket="$HOME/.local/share/heeler-tailscale/tailscaled.socket" ip -4
```

You can now close both terminals. Check the Host from Heeler again, then repeat the check after restarting the Mac and logging in. To diagnose startup failures, inspect `launchctl print` above and the log:

```sh
tail -n 50 "$HOME/.local/share/heeler-tailscale/tailscaled.log"
```

To stop the managed daemon, unload it rather than killing its process (which `KeepAlive` restarts):

```sh
launchctl bootout "gui/$(id -u)/dev.heeler.tailscaled"
```

Load it again with the `bootstrap` command above. To disable automatic startup permanently, also remove the plist after unloading it:

```sh
rm "$HOME/Library/LaunchAgents/dev.heeler.tailscaled.plist"
```

## Stop or remove the Mac

Stop the userspace `tailscaled` process or log the Mac out of the tailnet and delete its local state directory.

<details>
<summary>Show stop and removal commands</summary>

For a manual daemon, press **Control-C** in Terminal A to stop tailnet access. To start again, run [Start Tailscale](#3-start-tailscale). It also stops when you restart the Mac or log out. If you set up automatic startup, use `launchctl bootout "gui/$(id -u)/dev.heeler.tailscaled"` instead; the LaunchAgent starts again at your next login unless you remove its plist.

To remove the Mac from the tailnet, run this while the daemon is still running (manually or under the LaunchAgent):

```sh
"$(brew --prefix tailscale)/bin/tailscale" \
  --socket="$HOME/.local/share/heeler-tailscale/tailscaled.socket" logout
```

Then stop the daemon. For the LaunchAgent, unload it and remove its plist; for a manual daemon, press **Control-C** in Terminal A. Only then delete the saved state:

```sh
rm -rf "$HOME/.local/share/heeler-tailscale"
```

If the Mac still appears in the Tailscale admin console, remove it there.

</details>

## Troubleshooting

Check these fixes for userspace socket, LaunchAgent, or restart issues.

<details>
<summary>Show userspace Tailscale troubleshooting</summary>

| Problem | Try this |
| --- | --- |
| Terminal B can't connect to Tailscale, or shows a different machine | Keep Terminal A running or check the LaunchAgent, and use the guide's exact socket path (`$HOME/.local/share/heeler-tailscale/tailscaled.socket`). |
| The Mac is online, but SSH times out | Check that `nc -vz 127.0.0.1 22` works on the Mac, and that your access rules allow Heeler to reach the Mac on `tcp:22`. |
| Other Mac apps can't reach tailnet devices | Expected. In userspace mode, the Mac's own apps get no tailnet access. Tailnet devices can still reach the Mac. |
| It stopped working after a restart | With [automatic startup](#5-start-automatically-after-login-optional), log in to the Mac and check `launchctl print` and `tailscaled.log`. Otherwise, run [Start Tailscale](#3-start-tailscale) again in Terminal A. |

</details>

Commands were checked against Tailscale 1.104.1 in October 2026.
