# VPS Jump Host and Reverse-Tunnel Deployment

Reference architecture, trust boundaries, security policy, key rotation, and VPS migration runbook for reaching a NATed Mac or Linux Host through a restricted SSH Jump Host.

This is not a public port mapping: the Mac creates an outbound reverse SSH tunnel to the VPS, and the forwarded port stays on the VPS loopback interface (`127.0.0.1:2222`).

For the step-by-step installation commands (`ssh-keygen`, `adduser`, `60-herdr-forwarding.conf`, `known_hosts`, `launchd`, and Heeler form values), follow [Set Up Remote Access Through a VPS](vps-jump-host-setup.md). For Windows Hosts, see [Windows setup](windows-setup.md).

## Architecture

There are three systems and three distinct SSH identities:

```text
                                     persistent outbound SSH
                              +-----------------------------------+
                              |                                   |
                              v                                   |
+------------------+    +-----------------------------+    +------------------+
| iOS              |    | VPS                         |    | macOS            |
| Heeler           |    | public TCP 22               |    | Remote Login     |
|                  |    |                             |    | TCP 22           |
| Device Key       +--->| restricted Jump account     |    |                  |
| in Keychain      |    | direct-tcpip only           |    | launchd          |
|                  |    |          |                  |    | reverse SSH      |
| verifies both    |    |          v                  |    |                  |
| host keys        |    | 127.0.0.1:2222 only         +--->| 127.0.0.1:22     |
+------------------+    +-----------------------------+    +--------+---------+
                                                                    |
                                                                    v
                                            Herdr TUI, Herdr Core, Tmux, or Rex
```

The persistent path is created by the Mac:

```text
VPS 127.0.0.1:2222 -> reverse SSH channel -> Mac 127.0.0.1:22
```

An iOS connection then uses two independent SSH handshakes:

1. Heeler authenticates to the VPS Jump Host with its Device Key.
2. The Jump Host opens only `127.0.0.1:2222`.
3. Heeler performs a second SSH handshake with the Mac through that forwarded byte stream.
4. After authenticating to the Mac, Heeler reaches the backend (Herdr TUI, Herdr Core, Tmux, or Rex).

The VPS terminates the outer SSH connection and the Mac-to-VPS tunnel, while the payload between them is a second encrypted SSH session. The VPS can observe connection metadata and interrupt traffic, but it cannot passively read the inner iOS-to-Mac session as long as Heeler verifies the Mac host key.

## Public and Private Ports

| Location | Listener | Reachability | Purpose |
|---|---:|---|---|
| VPS | `0.0.0.0:22` and/or `[::]:22` | Public, subject to firewall policy | VPS SSH service |
| VPS | `127.0.0.1:2222` | VPS loopback only | Reverse-forwarded Mac SSH |
| Mac | `127.0.0.1:22` as the tunnel target | Reached through the tunnel | macOS Remote Login |

The Mac's SSH daemon may also listen on LAN interfaces when Remote Login is enabled; this setup controls only the VPS path. The VPS cloud firewall and host firewall need only allow the SSH service port. Never add a public rule for `2222`.

## Identities and Trust Boundaries

Use separate identities for separate roles:

| Identity | Stored on | Authorized on | Capability |
|---|---|---|---|
| VPS administrator key | Administrator device | VPS administrator account | VPS administration only |
| Tunnel key | Mac filesystem | Restricted VPS tunnel account | Create one reverse listener |
| Device Key | iOS Keychain | VPS Jump account and Mac login account | Reach the forwarded endpoint, then authenticate to the Mac |

Do not:

- copy the VPS administrator private key to iOS;
- use the VPS root account as the Jump Host;
- reuse the tunnel key for interactive login;
- put a private key in `authorized_keys`, documentation, shell history, or an issue;
- disable host-key verification to avoid a first-connection prompt.

Heeler verifies the Jump Host and Host independently. Confirm a new VPS host-key fingerprint through the VPS console or another trusted administrative path before accepting it in the app.

## Security Policy on the VPS

The VPS uses two unprivileged accounts (`herdr-tunnel` and `herdr-jump`):

- `herdr-tunnel`: accepts the Mac's automated connection and permits remote forwarding only.
- `herdr-jump`: accepts Device Keys and permits local forwarding only to each authorized Mac's loopback port (for example `127.0.0.1:2222`).

Both accounts deny password login, keyboard-interactive login, shell sessions, commands, SFTP, PTY allocation, agent forwarding, X11 forwarding, Unix-socket forwarding, user SSH startup scripts, and TUN/TAP tunnels.

- **`MaxSessions 0`:** OpenSSH documents that `MaxSessions 0` prevents shell, login, and subsystem sessions while still permitting TCP forwarding.
- **Defense in depth:** restrictions are enforced twice: in `/etc/ssh/sshd_config.d/60-herdr-forwarding.conf` (account-wide) and on each line in `authorized_keys` (per-key), so an unqualified key line cannot become a shell login.
- **`restrict` + `port-forwarding` in `authorized_keys`:** `restrict` disables all features including forwarding by default; `port-forwarding` re-enables forwarding, and `permitlisten="127.0.0.1:PORT"` or `permitopen="127.0.0.1:PORT"` narrows it to the specific endpoint.
- **`Match all` at the end of `60-herdr-forwarding.conf`:** ends the second `Match User` conditional block so any later global directives in `sshd_config` are not accidentally scoped to `herdr-jump`.
- **Multiple Macs on one VPS:** allocate a distinct loopback port to each Mac. List all active ports separated by spaces in `PermitListen` and `PermitOpen` inside `60-herdr-forwarding.conf`, while each key's `authorized_keys` line stays restricted to its own port(s).

## macOS Authentication Hardening

The reverse tunnel removes the Mac from the public internet, but VPS root and anyone holding an approved Jump Host key can reach the loopback tunnel endpoint. If the Mac still advertises password or keyboard-interactive authentication, those parties can attempt the Mac password.

Prefer public-key-only Remote Login after validating Device Key access and an independent recovery path:

```sshconfig
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
```

On the Mac's `~/.ssh/authorized_keys`, prefix the Device Key with `no-agent-forwarding,no-X11-forwarding,no-user-rc`, and never add `no-port-forwarding` (which also blocks Unix-socket forwarding needed by Herdr TUI, Herdr Core, and Rex). Because the Device Key grants exec, SFTP, and PTY access on the Mac, losing an iOS device requires revoking its key from both the VPS Jump account and the Mac.

## Failure Behavior

| Failure | Result |
|---|---|
| iOS is offline or the app is closed | The persistent Mac-to-VPS tunnel remains up |
| Mac sleeps, shuts down, or loses networking | The VPS loopback listener disappears; `launchd` reconnects when macOS resumes |
| VPS restarts | Both iOS and tunnel connections drop; `launchd` reconnects when the VPS SSH service returns |
| Tunnel key is rejected | No reverse listener is created |
| Jump Device Key is rejected | iOS cannot open the first hop |
| Mac Device Key is rejected | The Jump Host succeeds, but the inner Mac authentication fails |
| VPS host key changes | Stop and verify through the VPS console before trusting it |
| Mac host key changes | Stop and verify the Mac before trusting it |

## Adding or Migrating to a New VPS

Treat a new VPS as a new security boundary. Do not overwrite the working path in place.

### Phase 1: Prepare the New VPS in Parallel

1. Patch the operating system and install the maintained OpenSSH server.
2. Confirm the VPS host-key fingerprint through its provider console:

   ```bash
   sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```

3. Allow only the VPS SSH port in the provider firewall. Do not open the reverse-forward port.
4. Create fresh restricted tunnel and Jump accounts (`herdr-tunnel` and `herdr-jump`).
5. Generate a new tunnel key on the Mac for the new VPS. Do not reuse the old VPS tunnel key.
6. Authorize the existing Heeler Device Key on the new Jump account (its private half never leaves iOS).
7. Apply `/etc/ssh/sshd_config.d/60-herdr-forwarding.conf`, validate with `sshd -t` and `sshd -T`, and reload SSH.

The old VPS and its tunnel remain untouched during this phase.

### Phase 2: Stage a Separate Mac Path

Verify the new VPS host key against the provider console and append it to `~/.ssh/known_hosts` (as in [Step 9 of the setup guide](vps-jump-host-setup.md#step-9-verify-and-trust-the-vps-host-key)). Then add new aliases to `~/.ssh/config` rather than editing the old aliases:

```sshconfig
Host new-vps-tunnel
  HostName NEW_VPS_PUBLIC_IP
  User herdr-tunnel
  Port NEW_VPS_SSH_PORT
  IdentityFile ~/.ssh/new-vps-tunnel
  IdentitiesOnly yes
  BatchMode yes
  ExitOnForwardFailure yes
  ServerAliveInterval 30
  ServerAliveCountMax 3
  StrictHostKeyChecking yes

Host new-vps-jump
  HostName NEW_VPS_PUBLIC_IP
  User herdr-jump
  Port NEW_VPS_SSH_PORT
  IdentityFile ~/.ssh/new-client
  IdentitiesOnly yes
  BatchMode yes
  StrictHostKeyChecking yes

Host new-mac
  HostName 127.0.0.1
  User MAC_USER
  Port 2222
  IdentityFile ~/.ssh/new-client
  IdentitiesOnly yes
  ProxyJump new-vps-jump
  HostKeyAlias new-mac-via-vps
  StrictHostKeyChecking yes
```

(`new-client` is an optional desktop validation key authorized on both the new Jump account and the Mac; Heeler uses its own Device Key.)

Create a second LaunchAgent with a distinct label, the `new-vps-tunnel` alias, and separate log files. Two different VPSs may use the same loopback port (`2222`); if the new path shares one VPS with another Mac, allocate a unique port instead.

Start the new tunnel and validate from a desktop client:

```bash
ssh new-mac
```

On the new VPS:

```bash
sudo ss -ltnp | grep ':2222'
```

Confirm the local-address column is exactly `127.0.0.1:2222` (never `0.0.0.0:2222` or `[::]:2222`), then terminate the new tunnel process once and prove the new LaunchAgent reconnects.

### Phase 3: Move Heeler

Open the Host in Heeler, tap **Edit**, open the route under **Routes** (or add a new route), and update only the Jump Host fields:

| Field | Value |
|---|---|
| Jump Host address (in Route) | `NEW_VPS_PUBLIC_IP` |
| Jump Host port (in Route) | `NEW_VPS_SSH_PORT` |
| Jump Host user (in Route) | new restricted Jump account |

Keep the route target and Host user unchanged:

| Field | Value |
|---|---|
| Address (in Route) | `127.0.0.1` |
| Port (in Route) | `2222` |
| User | `MAC_USER` |

Tap **Save** on the route (if adding a new route) and tap **Save** on **Edit Host**. Confirm the new VPS fingerprint when prompted, open the Server's page to complete its **Preflight** checks, confirm Agents or Terminals load, and run `pwd` in a **New Terminal**.

### Phase 4: Retire the Old VPS

Only after the new path has passed command-line and app validation:

1. Stop and unload the old LaunchAgent.
2. Confirm the new LaunchAgent remains healthy.
3. Remove old SSH aliases and the old VPS host-key entry from the Mac.
4. Remove the Device Key from the old Jump account.
5. Remove the old tunnel public key and restricted accounts.
6. Close the old VPS firewall rules or destroy the old VPS.

Keep a short rollback window when practical, but do not leave two forgotten public Jump Hosts running indefinitely.

If `remote port forwarding failed for listen port 2222` appears during a cutover, inspect tunnel ownership before changing security policy: it usually means two tunnel processes are competing for the same listener on one VPS. Never solve it by enabling `GatewayPorts yes` or opening another unrestricted port.

## Revocation and Rotation

### Lost or Replaced iOS Device

Remove its exact public-key line from:

- `/home/herdr-jump/.ssh/authorized_keys` on every active VPS;
- `~/.ssh/authorized_keys` on every reachable Mac.

Generate a new Device Key on the replacement device and enroll it independently.

### Compromised Tunnel Key

1. Generate a new dedicated tunnel key on the Mac.
2. Replace the old public key on the one VPS tunnel account.
3. Update the Mac alias and LaunchAgent.
4. Validate reconnection, then delete the old private key.

A tunnel key alone cannot open a VPS shell or authenticate to the Mac.

### Compromised VPS

Build a clean VPS with a new host key and a new tunnel key. Treat the old VPS host key, restricted accounts, logs, and firewall policy as untrusted. The Mac Device Key does not need rotation unless the attacker obtained the corresponding private key or another Mac credential.

## Validation Checklist

Audit every host-key, firewall, account restriction, and recovery invariant across the deployment.

<details>
<summary>Show deployment validation checklist</summary>

- [ ] VPS SSH host-key fingerprint verified out of band.
- [ ] VPS public firewall exposes only the intended SSH service port.
- [ ] Tunnel and Jump accounts reject passwords and have `MaxSessions 0`.
- [ ] Tunnel account permits only remote forwarding to `127.0.0.1:2222` (or the allocated loopback ports).
- [ ] Jump account permits only local forwarding to `127.0.0.1:2222` (or the allocated loopback ports).
- [ ] VPS `ss` shows `127.0.0.1:2222`, never `0.0.0.0:2222`.
- [ ] Mac-to-VPS tunnel is managed by `launchd`, and killing the tunnel process produces a new PID and a working connection.
- [ ] Heeler verifies both VPS and Mac host keys, and the Device Key is authorized on both hops.
- [ ] Heeler preflight passes, Agents or Terminals load, and a **New Terminal** works through the Jump Host.

</details>

## References

- [OpenSSH `sshd_config`](https://man.openbsd.org/sshd_config)
- [OpenSSH `authorized_keys` options](https://man.openbsd.org/sshd#AUTHORIZED_KEYS_FILE_FORMAT)
- [Apple: Allow a remote computer to access your Mac](https://support.apple.com/guide/mac-help/mchlp1066/mac)
