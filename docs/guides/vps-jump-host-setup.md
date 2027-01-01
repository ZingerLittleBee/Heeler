# Set Up Remote Access Through a VPS

Follow this guide when a Host is behind NAT and Heeler cannot reach it directly. The step-by-step commands below use macOS (with `launchd`); on Linux, use OpenSSH and a `systemd` service in place of Steps 1 and 12. For Windows Hosts, see [Windows setup](windows-setup.md).

The resulting connection path is:

```text
iPhone -> VPS public SSH port -> VPS 127.0.0.1:2222 -> Mac SSH port 22
```

The VPS exposes only its normal SSH service. Port `2222` remains on the VPS loopback interface and is never opened in a public firewall.

For architecture, threat boundaries, key rotation, and the full migration runbook, see [VPS Jump Host and Reverse-Tunnel Deployment](vps-jump-host.md).

## Before You Start

You need:

- an iPhone or iPad with Heeler installed;
- a Mac or Linux Host with SSH and your backend ready: see [Prepare the Host](add-a-host-manually.md#prepare-the-host);
- administrator access to a maintained Debian or Ubuntu VPS, plus a recovery path such as the provider console;
- the VPS public IP address and SSH service port (normally `22`).

Keep the current VPS administrator session open until the restricted accounts have passed validation.

Choose values for these placeholders and replace them before running any command:

| Placeholder | Example | Meaning |
|---|---|---|
| `VPS_PUBLIC_IP` | `203.0.113.10` | Public VPS address |
| `VPS_SSH_PORT` | `22` | Public VPS SSH port |
| `VPS_NAME` | `work-vps` | Short local alias |
| `MAC_USER` | `alice` | macOS login account |
| `TUNNEL_PORT` | `2222` | VPS loopback port for this Mac |

If several Macs share one VPS, give each Mac a different `TUNNEL_PORT`.

## Step 1: Enable Remote Login on the Mac

**Run on: macOS**

Open **System Settings > General > Sharing > Remote Login**, turn it on, and allow only the Mac account Heeler should use. Full Disk Access is not required.

Confirm the SSH listener:

```bash
nc -z 127.0.0.1 22 && echo 'Mac SSH is reachable'
```

Expected:

```text
Mac SSH is reachable
```

Do not continue until this succeeds.

## Step 2: Create a Dedicated Tunnel Key

**Run on: macOS**

This key keeps the reverse tunnel alive. Never reuse it for administrator or interactive login.

```bash
ssh-keygen \
  -t ed25519 \
  -a 100 \
  -N '' \
  -f ~/.ssh/VPS_NAME-tunnel \
  -C VPS_NAME-tunnel
```

Display the public key and fingerprint:

```bash
cat ~/.ssh/VPS_NAME-tunnel.pub
ssh-keygen -lf ~/.ssh/VPS_NAME-tunnel.pub
```

Copy the public-key line (`ssh-ed25519 ...`). Never copy or upload the private key file without `.pub`.

## Step 3: Copy the Heeler Device Key

**Run on: iOS**

In Heeler, open **Hosts**, tap **+**, and choose **SSH**. Under **Authentication**, keep **Device Key** selected and tap **Copy authorized_keys Line**. It looks like:

```text
ssh-ed25519 AAAA... heeler
```

The private key stays in the iOS Keychain. Record this public line as `DEVICE_PUBLIC_KEY`; it must be authorized on both the VPS Jump account and the Mac account.

## Step 4: Authorize the Device Key on the Mac

**Run on: macOS**

Replace `DEVICE_PUBLIC_KEY` with the complete line copied from Heeler:

```bash
DEVICE_KEY='DEVICE_PUBLIC_KEY'
DEVICE_ENTRY="no-agent-forwarding,no-X11-forwarding,no-user-rc $DEVICE_KEY"

mkdir -p ~/.ssh
chmod 700 ~/.ssh
grep -qxF "$DEVICE_ENTRY" ~/.ssh/authorized_keys 2>/dev/null \
  || printf '%s\n' "$DEVICE_ENTRY" >> ~/.ssh/authorized_keys
chmod 600 ~/.ssh/authorized_keys
```

> [!IMPORTANT]
> Do not add `no-port-forwarding` here. OpenSSH applies it to Unix-socket forwarding as well as TCP, which blocks Herdr TUI, Herdr Core, and Rex even though SSH login succeeds.

Checkpoint:

```bash
grep -F "$DEVICE_KEY" ~/.ssh/authorized_keys
```

The command must print one matching authorized-key line.

## Step 5: Create the Restricted VPS Accounts

**Run on: VPS**

```bash
id -u herdr-tunnel >/dev/null 2>&1 \
  || sudo adduser --disabled-password --gecos '' herdr-tunnel

id -u herdr-jump >/dev/null 2>&1 \
  || sudo adduser --disabled-password --gecos '' herdr-jump

sudo install -d -m 700 -o herdr-tunnel -g herdr-tunnel /home/herdr-tunnel/.ssh
sudo install -d -m 700 -o herdr-jump -g herdr-jump /home/herdr-jump/.ssh
```

If either account already exists, inspect it with `getent passwd herdr-tunnel herdr-jump` instead of recreating it.

## Step 6: Install the Restricted Public Keys on the VPS

**Run on: VPS**

Append the Mac tunnel public key (replace `TUNNEL_PUBLIC_KEY` with the contents of `~/.ssh/VPS_NAME-tunnel.pub`, and change `2222` if this Mac uses another port):

```bash
TUNNEL_PORT='2222'
TUNNEL_KEY='TUNNEL_PUBLIC_KEY'
TUNNEL_ENTRY="restrict,port-forwarding,permitlisten=\"127.0.0.1:${TUNNEL_PORT}\" $TUNNEL_KEY"

sudo grep -qxF "$TUNNEL_ENTRY" /home/herdr-tunnel/.ssh/authorized_keys 2>/dev/null \
  || printf '%s\n' "$TUNNEL_ENTRY" \
  | sudo tee -a /home/herdr-tunnel/.ssh/authorized_keys >/dev/null
```

Now append the Heeler Device Key (replace `DEVICE_PUBLIC_KEY` and `2222` if needed):

```bash
TUNNEL_PORT='2222'
DEVICE_KEY='DEVICE_PUBLIC_KEY'
DEVICE_ENTRY="restrict,port-forwarding,permitopen=\"127.0.0.1:${TUNNEL_PORT}\" $DEVICE_KEY"

sudo grep -qxF "$DEVICE_ENTRY" /home/herdr-jump/.ssh/authorized_keys 2>/dev/null \
  || printf '%s\n' "$DEVICE_ENTRY" \
  | sudo tee -a /home/herdr-jump/.ssh/authorized_keys >/dev/null
```

If one Device Key reaches multiple Macs on this VPS, list every Mac's port on that key's line in `/home/herdr-jump/.ssh/authorized_keys` (for example `restrict,port-forwarding,permitopen="127.0.0.1:2222",permitopen="127.0.0.1:2223" DEVICE_PUBLIC_KEY`).

Apply ownership and permissions, then inspect both files:

```bash
sudo chown -R herdr-tunnel:herdr-tunnel /home/herdr-tunnel/.ssh
sudo chmod 700 /home/herdr-tunnel/.ssh
sudo chmod 600 /home/herdr-tunnel/.ssh/authorized_keys

sudo chown -R herdr-jump:herdr-jump /home/herdr-jump/.ssh
sudo chmod 700 /home/herdr-jump/.ssh
sudo chmod 600 /home/herdr-jump/.ssh/authorized_keys

sudo cat /home/herdr-tunnel/.ssh/authorized_keys
sudo cat /home/herdr-jump/.ssh/authorized_keys
```

Confirm the tunnel line has `permitlisten="127.0.0.1:TUNNEL_PORT"`, the Device Key line has `permitopen="127.0.0.1:TUNNEL_PORT"`, and neither file contains a private key.

## Step 7: Restrict Both VPS Accounts in OpenSSH

**Run on: VPS**

Confirm the main SSH configuration includes drop-ins:

```bash
grep -nE '^[[:space:]]*Include[[:space:]]+.*/sshd_config\.d/' /etc/ssh/sshd_config
```

If there is no matching line, stop and check how your VPS distribution loads `sshd_config` drop-ins before continuing.

Create `/etc/ssh/sshd_config.d/60-herdr-forwarding.conf`:

```bash
sudoedit /etc/ssh/sshd_config.d/60-herdr-forwarding.conf
```

Insert the following, replacing both instances of `TUNNEL_PORT`:

```sshconfig
# Restrict the persistent reverse-tunnel account.
Match User herdr-tunnel
    AuthenticationMethods publickey
    PubkeyAuthentication yes
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AllowTcpForwarding remote
    AllowStreamLocalForwarding no
    PermitListen 127.0.0.1:TUNNEL_PORT
    PermitOpen none
    GatewayPorts no
    PermitTTY no
    PermitTunnel no
    PermitUserRC no
    X11Forwarding no
    AllowAgentForwarding no
    MaxSessions 0

# Restrict the external Jump Host account.
Match User herdr-jump
    AuthenticationMethods publickey
    PubkeyAuthentication yes
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AllowTcpForwarding local
    AllowStreamLocalForwarding no
    PermitListen none
    PermitOpen 127.0.0.1:TUNNEL_PORT
    GatewayPorts no
    PermitTTY no
    PermitTunnel no
    PermitUserRC no
    X11Forwarding no
    AllowAgentForwarding no
    MaxSessions 0

Match all
```

If several Macs share this VPS, list all of their loopback ports separated by spaces in both `PermitListen` and `PermitOpen` (for example `PermitListen 127.0.0.1:2222 127.0.0.1:2223` and `PermitOpen 127.0.0.1:2222 127.0.0.1:2223`). Each key's `authorized_keys` line still restricts it to its own port.

Validate syntax, check the effective restrictions, and reload:

```bash
sudo /usr/sbin/sshd -t

sudo /usr/sbin/sshd -T -C user=herdr-tunnel,host=localhost,addr=127.0.0.1 \
  | grep -E 'allowtcpforwarding|permitlisten|permitopen|gatewayports|maxsessions'

sudo /usr/sbin/sshd -T -C user=herdr-jump,host=localhost,addr=127.0.0.1 \
  | grep -E 'allowtcpforwarding|permitlisten|permitopen|gatewayports|maxsessions'

sudo systemctl reload ssh
```

Do not reload if `sshd -t` prints any error. Some distributions name the service `sshd`. Open a second administrator connection before closing the first one.

## Step 8: Configure the VPS Firewall

**Run on: VPS provider console and VPS**

Allow inbound TCP only for `VPS_SSH_PORT`. Never create a public rule for `TUNNEL_PORT`.

Inspect the host firewall without enabling or replacing it blindly:

```bash
sudo ufw status verbose
sudo nft list ruleset
```

The required result is:

```text
Public: VPS_SSH_PORT
Private loopback only: TUNNEL_PORT
```

Preserve deliberate rules for any unrelated services already hosted on the VPS.

## Step 9: Verify and Trust the VPS Host Key

**Run first on: VPS**

```bash
sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

Record the SHA-256 fingerprint through the provider console or your trusted administrator session.

**Then run on: macOS**

Fetch the VPS host key and print its fingerprint:

```bash
KEY="$(ssh-keyscan -T 10 -t ed25519 -p VPS_SSH_PORT VPS_PUBLIC_IP 2>/dev/null)"
printf '%s\n' "$KEY" | ssh-keygen -lf -
```

The fingerprints must match exactly. `ssh-keyscan` alone is discovery, not authentication. Stop if the fingerprints differ.

Only after confirming an exact match, save the verified key to `~/.ssh/known_hosts` (required because Step 10 enables `StrictHostKeyChecking yes` and `BatchMode yes`):

```bash
mkdir -p ~/.ssh && chmod 700 ~/.ssh
printf '%s\n' "$KEY" >> ~/.ssh/known_hosts
chmod 600 ~/.ssh/known_hosts
```

## Step 10: Add the Mac SSH Tunnel Alias

**Run on: macOS**

Add this block to `~/.ssh/config`, replacing every placeholder:

```sshconfig
Host VPS_NAME-tunnel
  HostName VPS_PUBLIC_IP
  User herdr-tunnel
  Port VPS_SSH_PORT
  IdentityFile ~/.ssh/VPS_NAME-tunnel
  IdentitiesOnly yes
  BatchMode yes
  ExitOnForwardFailure yes
  ServerAliveInterval 30
  ServerAliveCountMax 3
  StrictHostKeyChecking yes
```

Check the resolved values:

```bash
ssh -G VPS_NAME-tunnel \
  | grep -E '^(hostname|user|port|identityfile|stricthostkeychecking) '
```

Every value must point to the VPS and dedicated tunnel identity.

## Step 11: Test the Reverse Tunnel Manually

**Run on: macOS**

```bash
ssh -NT \
  -R 127.0.0.1:TUNNEL_PORT:127.0.0.1:22 \
  VPS_NAME-tunnel
```

Leave this command running.

**Run in another session on: VPS**

```bash
sudo ss -ltnp | grep ':TUNNEL_PORT'
```

The local-address column must show:

```text
127.0.0.1:TUNNEL_PORT
```

It must not show:

```text
0.0.0.0:TUNNEL_PORT
[::]:TUNNEL_PORT
```

Stop the interactive tunnel with **Control-C** after this checkpoint passes.

## Step 12: Install the Persistent macOS LaunchAgent

**Run on: macOS**

Create `~/Library/LaunchAgents/dev.herdr.VPS_NAME-reverse-ssh.plist`, replacing `MAC_USER`, `VPS_NAME`, and `TUNNEL_PORT`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>dev.herdr.VPS_NAME-reverse-ssh</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/ssh</string>
        <string>-NT</string>
        <string>-R</string>
        <string>127.0.0.1:TUNNEL_PORT:127.0.0.1:22</string>
        <string>VPS_NAME-tunnel</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>ProcessType</key>
    <string>Background</string>
    <key>StandardOutPath</key>
    <string>/Users/MAC_USER/Library/Logs/VPS_NAME-reverse-ssh.log</string>
    <key>StandardErrorPath</key>
    <string>/Users/MAC_USER/Library/Logs/VPS_NAME-reverse-ssh.error.log</string>
</dict>
</plist>
```

Validate, load, and check the service and error log:

```bash
PLIST=~/Library/LaunchAgents/dev.herdr.VPS_NAME-reverse-ssh.plist
LABEL=dev.herdr.VPS_NAME-reverse-ssh

plutil -lint "$PLIST"
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl kickstart -k "gui/$(id -u)/$LABEL"
launchctl print "gui/$(id -u)/$LABEL"
tail -n 50 ~/Library/Logs/VPS_NAME-reverse-ssh.error.log
```

Expected state:

```text
state = running
```

The error log should be empty. This user LaunchAgent starts after the Mac user logs in (not at the pre-login FileVault screen).

## Step 13: Add the Host in Heeler

**Run on: iOS**

In **Hosts**, tap **+**, choose **SSH**, tap **More Options** to enter the tunnel and Jump Host fields, go back, and fill in the rest of the first step:

| Field | Value |
|---|---|
| User | `MAC_USER` |
| Address | `127.0.0.1` |
| Port (in More Options) | `TUNNEL_PORT` |
| Jump Host address (in More Options) | `VPS_PUBLIC_IP` |
| Jump Host port (in More Options) | `VPS_SSH_PORT` |
| Jump Host user (in More Options) | `herdr-jump` |
| Authentication | `Device Key` |

The Jump Host port and user fields appear under **More Options** only after **Jump Host address** is filled in. Leaving **Jump Host user** blank makes Heeler reuse the Host user, which the VPS rejects.

Tap **Connect**. Heeler presents two independent host-key confirmations, one after the other: first the VPS Jump Host key, then the Mac host key reached through the reverse tunnel. Verify each fingerprint against its own system before tapping **Trust and Continue**.

On the last step, leave the Servers you want checked (**Herdr TUI**, **Herdr Core**, **Tmux**, or **Rex**; named sessions appear as **Herdr TUI · name** or **Herdr Core · name**), name the Host if you like, and add it. Open the Host, tap a Server to confirm **Preflight** passes, check that Agents or Terminals load, and run `pwd` in a **New Terminal**.

To pair this Jump Host route with a home LAN address or overlay network so Heeler picks whichever connects first, see [Reach a Host on several routes](host-routes.md).

## Step 14: Prove Automatic Recovery

**Run on: macOS**

Find and terminate only the managed tunnel process:

```bash
ps -axo pid=,command= | grep '[s]sh .*VPS_NAME-tunnel'
kill TUNNEL_PROCESS_PID
```

Wait a few seconds, then inspect the LaunchAgent:

```bash
launchctl print "gui/$(id -u)/dev.herdr.VPS_NAME-reverse-ssh"
```

It must show a new PID and `state = running`. In Heeler, tap **Run Checks Again** next to **Preflight** on the Server's page and confirm Agents or Terminals load or a **New Terminal** works.

## Step 15: Harden Mac Authentication

**Run on: macOS, only after Device Key access works**

Because VPS root and any approved Jump Host key can reach the loopback tunnel, check whether macOS still advertises password login:

```bash
ssh \
  -o BatchMode=yes \
  -o PubkeyAuthentication=no \
  -o PreferredAuthentications=none \
  MAC_USER@127.0.0.1 true
```

If the error lists `password` or `keyboard-interactive`, consider setting macOS SSH to:

```sshconfig
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
```

Do this only while physically at the Mac, after proving Device Key access and an independent recovery path, and validate the SSH configuration before restarting Remote Login.

## Final Acceptance Checklist

Verify every security boundary, LaunchAgent restart, and Heeler preflight check before relying on the tunnel.

<details>
<summary>Show acceptance checklist</summary>

- [ ] Mac Remote Login is enabled for the intended account.
- [ ] The Mac tunnel uses a dedicated key.
- [ ] The iOS Device Key is authorized on both the VPS and Mac.
- [ ] The VPS has separate tunnel and Jump accounts that reject shell, password, PTY, and unrelated forwarding.
- [ ] The provider firewall exposes only the VPS SSH service port.
- [ ] The VPS listener is exactly `127.0.0.1:TUNNEL_PORT`.
- [ ] VPS and Mac host-key fingerprints were independently verified, and the VPS host key is in `~/.ssh/known_hosts`.
- [ ] The LaunchAgent reports `state = running`, and killing the tunnel process produces a new PID.
- [ ] Heeler preflight succeeds, Agents or Terminals load, and a **New Terminal** works through the Jump Host.

</details>

## Troubleshooting

Check these boundary-by-boundary fixes for Device Key rejections, `remote port forwarding failed`, missing loopback listeners, or host-key changes.

<details>
<summary>Show VPS Jump Host troubleshooting</summary>

| Symptom | Likely boundary | Check |
|---|---|---|
| Jump Host rejects the Device Key | iOS -> VPS | Device Key line in `/home/herdr-jump/.ssh/authorized_keys` |
| `Host key verification failed` on the Mac | Mac -> VPS tunnel | Verify the VPS fingerprint and append the key to `~/.ssh/known_hosts` (Step 9) |
| `remote port forwarding failed` | Mac -> VPS tunnel | Existing listener, `PermitListen` (including all ports for multi-Mac), tunnel account key |
| VPS shows no `TUNNEL_PORT` listener | Mac -> VPS tunnel | LaunchAgent state and `VPS_NAME-reverse-ssh.error.log` |
| VPS shows `0.0.0.0:TUNNEL_PORT` | VPS security policy | Stop the tunnel; restore `GatewayPorts no` and explicit loopback binding |
| Mac asks for a password | VPS -> Mac | Device Key missing from the Mac or wrong Mac user |
| Mac host key changed | Inner SSH trust | Verify the Mac host key locally before accepting |
| VPS host key changed | Outer SSH trust | Verify through the provider console before accepting |
| App reaches Host but not the backend | Host application layer | Check the Server's failing preflight check, confirm the backend is running, and make sure `no-port-forwarding` was not added to the Mac's `authorized_keys` |

</details>

## Automate Additional Desktop Clients

To grant other Macs SSH access through this tunnel with separate revocable keys, use the repository's two helper scripts (`scripts/configure-vps-ssh-client.sh` and `scripts/manage-vps-ssh-client.sh`).

<details>
<summary>Show multi-Mac desktop client automation scripts</summary>

The automation uses a two-party approval flow: the new client generates its own private key locally, and an administrator enrolls only its public key from the Mac being exposed.

**One-time administrator prerequisite (run on the Mac being exposed)**

Make sure this Mac can reach a VPS administrator SSH destination (such as `vps-admin` or `admin@VPS_PUBLIC_IP`) whose host key is already verified. The remote administrator must be root or have non-interactive `sudo` access.

**Configure a new Mac client (run on the new client Mac from a checkout of this repository)**

```bash
scripts/configure-vps-ssh-client.sh \
  --profile VPS_NAME \
  --vps-host VPS_PUBLIC_IP \
  --vps-port VPS_SSH_PORT \
  --target-user MAC_USER \
  --jump-user herdr-jump \
  --tunnel-port TUNNEL_PORT
```

The script creates `~/.ssh/VPS_NAME-client` (prompting for a passphrase; use `--no-passphrase` only for unattended clients), installs managed `VPS_NAME-jump` and `VPS_NAME-mac` SSH aliases, validates the SSH config, prints the public-key fingerprint, and copies only the public key to the clipboard. Transfer the public key to the administrator and compare its fingerprint before approval.

**Approve the client once (run on the Mac being exposed from a checkout of this repository)**

With Universal Clipboard:

```bash
pbpaste | scripts/manage-vps-ssh-client.sh add \
  --vps-admin VPS_ADMIN_SSH_DESTINATION \
  --jump-user herdr-jump \
  --tunnel-port TUNNEL_PORT
```

Or from a `.pub` file:

```bash
scripts/manage-vps-ssh-client.sh add \
  --vps-admin VPS_ADMIN_SSH_DESTINATION \
  --jump-user herdr-jump \
  --tunnel-port TUNNEL_PORT \
  --public-key-file NEW_CLIENT_PUBLIC_KEY_FILE
```

This installs the restricted forwarding-only entry on the VPS Jump account first, then the restricted exec-capable entry on the target Mac, preserving unrelated keys and enforcing file permissions.

**Connect and verify (run on the new client Mac)**

```bash
ssh VPS_NAME-mac
```

Verify both host-key fingerprints on the first connection before accepting.

**Revoke one client (run on the Mac being exposed)**

Keep or export the old public key before deleting the client private key:

```bash
scripts/manage-vps-ssh-client.sh revoke \
  --vps-admin VPS_ADMIN_SSH_DESTINATION \
  --jump-user herdr-jump \
  --tunnel-port TUNNEL_PORT \
  --public-key-file OLD_CLIENT_PUBLIC_KEY_FILE
```

</details>

## Adding Another VPS

Always stage a new VPS in parallel instead of overwriting a working tunnel; see [Adding or Migrating to a New VPS](vps-jump-host.md#adding-or-migrating-to-a-new-vps) for the full cutover and rollback procedure.

<details>
<summary>Show quick cutover summary</summary>

1. Create a fresh tunnel key for the new VPS.
2. Configure new restricted accounts and verify and save the new VPS host key.
3. Add the existing Device Key public line to the new Jump account.
4. Create new Mac aliases and a second LaunchAgent.
5. Validate the new loopback listener and automatic recovery.
6. In Heeler, open the Host's route (or add a new route), update only the Jump Host fields, and tap **Save**.
7. Test **Preflight**, confirm Agents or Terminals load, and open a **New Terminal**.
8. Stop and remove the old path only after the new path works.

</details>
