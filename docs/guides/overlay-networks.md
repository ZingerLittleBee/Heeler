# Connect Heeler through an Overlay Network

Use Tailscale, ZeroTier, EasyTier, or tailcat to reach a Host (macOS, Linux, or Windows running Herdr TUI, Herdr Core, Tmux, or Rex) when you can't connect to it directly, for example from cellular.

You need a Heeler version with **Settings > Overlay Networks**.

Heeler joins the network by itself, so the phone needs no Tailscale, ZeroTier, EasyTier, or tailcat app and no VPN setting. The Host runs the provider's software, an OpenSSH server, and your chosen backend (Herdr TUI, Herdr Core, Tmux, or Rex). You still log in to the Host over SSH as usual.

## Choose a setup

Prepare the Host below, then follow one provider guide. It sends you to [Connect from Heeler](#connect-from-heeler) when it is time to add the Host.

| Guide | You need | Away from home |
| --- | --- | --- |
| [Tailscale](tailscale.md) | A Tailscale account and Tailscale on the Host | Works |
| [Tailscale without a VPN on macOS (advanced)](tailscale.md#run-tailscale-without-a-vpn-on-the-mac-advanced) | A Tailscale account and Homebrew | Works |
| [ZeroTier](zerotier.md) | A ZeroTier Central account and ZeroTier One on the Host | Works |
| [EasyTier](easytier.md) | No account; EasyTier on the Host | Needs a relay you run, such as a small VPS, or a Host reachable from the internet ([how](easytier.md#reaching-a-mac-outside-the-lan)) |
| [tailcat](tailcat.md) | No account; `tailcat serve` on the Host. Reaches that one machine | Works |

If you're new to this, start with Tailscale. The provider walkthroughs use macOS commands as their primary example; on Linux or Windows, install the provider's client from its official docs and then follow the same Heeler steps. Windows Hosts also need [Windows setup](windows-setup.md).

These guides all join a network from inside Heeler. Prefer not to run an overlay network? Use [Cloudflare Tunnel](cloudflare-tunnel.md) (no open ports; uses Cloudflare's VPN app or a VPS) or a [Jump Host](vps-jump-host-setup.md) (reverse SSH tunnel through a Debian/Ubuntu VPS you control, no provider account).

## Heeler setup screenshots

Go to **Settings > Overlay Networks > Add Network**. Each provider has its own form; EasyTier has two. Tap an image to see it full size.

| Tailscale | ZeroTier |
| --- | --- |
| <a href="images/overlay-networks/tailscale-form.png"><img src="images/overlay-networks/tailscale-form.png" width="260" alt="Tailscale form with Name, Device name, and an Advanced row"></a> | <a href="images/overlay-networks/zerotier-form.png"><img src="images/overlay-networks/zerotier-form.png" width="260" alt="ZeroTier form with Name, Network ID, and an Advanced row"></a> |
| Leave **Advanced** blank and tap **Continue to Sign In**. [Tailscale setup](tailscale.md#3-join-the-same-tailnet-from-heeler) | Enter the network ID and tap **Add and Connect**. [ZeroTier setup](zerotier.md#3-heeler-and-central-join-and-authorize-the-app) |

| EasyTier Network | EasyTier Config Server |
| --- | --- |
| <a href="images/overlay-networks/easytier-manual-form.png"><img src="images/overlay-networks/easytier-manual-form.png" width="260" alt="EasyTier Network form with network name, secret, and peers"></a> | <a href="images/overlay-networks/easytier-config-server-form.png"><img src="images/overlay-networks/easytier-config-server-form.png" width="260" alt="EasyTier Config Server form with a server URL and this device's Machine ID"></a> |
| Enter the Mac's network name and secret, and add its peer address. [Network setup](easytier.md#3-add-the-network-in-heeler) | Enter the server URL, then assign a network to the Machine ID. [Config Server setup](easytier.md#2-register-heelers-device) |

| tailcat |
| --- |
| <a href="images/overlay-networks/tailcat-form.png"><img src="images/overlay-networks/tailcat-form.png" width="260" alt="tailcat form with Name and an empty Address field"></a> |
| Paste the address `tailcat serve` prints and tap **Add and Connect**. [tailcat setup](tailcat.md#3-heeler-add-the-tunnel) |

The values shown are examples.

## Prepare the Host

Do these steps on the machine Heeler will connect to, signed in as the SSH account Heeler will use. (For a Windows Host, follow [Windows setup](windows-setup.md#1-enable-ssh) instead.)

1. **Install and start your backend:**
   - **Herdr TUI:** follow [Install and start Herdr TUI](herdr-tui.md#install-and-start-herdr-tui).
   - **Herdr Core / Herdr desktop:** follow [Install and start Herdr Core](herdr-core.md#install-and-start-herdr-core).
   - **Tmux (3.3+):** follow [Install or upgrade Tmux](tmux.md#install-or-upgrade-tmux) and start `tmux`.
   - **Rex:** follow [Install and start Rex](rex.md#install-and-start-rex).
2. **Turn on SSH:**
   - **macOS:** turn on **System Settings > General > Sharing > Remote Login** and allow your account ([Apple's guide](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac)). Keep the Mac awake.
   - **Linux (Debian/Ubuntu):** install and start OpenSSH (`sudo apt install openssh-server && sudo systemctl enable --now ssh`) and allow TCP port 22 in your firewall.
3. **Note your username and SSH host-key fingerprint** so you can verify it in Heeler later:

   ```sh
   id -un
   ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```

   If Heeler shows a different key type, read that type's `.pub` file in `/etc/ssh/` instead.
4. **Pick how Heeler signs in.** For **Device Key** (recommended), go to Heeler > **Hosts**, tap **+** (or **Add Manually** when empty), keep **Device Key**, tap **Copy authorized_keys Line**, then tap **Cancel**. Copy the line to the Host and run:

   ```sh
   mkdir -p ~/.ssh
   chmod 700 ~/.ssh
   echo 'PASTE_THE_LINE_HERE' >> ~/.ssh/authorized_keys
   chmod 600 ~/.ssh/authorized_keys
   ```

   Setting `700`/`600` permissions prevents OpenSSH `StrictModes` from rejecting the key on shared-group Linux accounts. For **RSA Key**, do the same with **Copy RSA Public Key**. For **Password**, use your system account password. For **SSH Certificates**, add a profile in **Settings > SSH Identity** and select it under **Device Key**. A key enrolled via [QR pairing](pairing.md) also works.

On macOS and Linux, Herdr TUI, Herdr Core, and Rex reach their Unix sockets over SSH `direct-streamlocal` (so keep stream-local forwarding enabled and avoid `no-port-forwarding` in `authorized_keys`), while Tmux uses SSH `exec`. Native Windows backends (Herdr TUI, Herdr Core, and Rex) also connect over SSH `exec` rather than `direct-streamlocal`; see [Windows setup](windows-setup.md).

## Connect from Heeler

Come here from your provider guide once the Mac and Heeler are on the same network.

1. Open **Hosts** and tap **+**. Tap **More Options**, set **Network** to your saved network, fill in **Address** and **Port**, and go back. For Tailscale, EasyTier, and tailcat, you can instead open the network in Settings and tap **Add** next to the Mac; this pre-fills the address and network. (**Direct** means Heeler does not use the overlay network.)
2. Fill in **User** and the sign-in method from the table below, and tap **Connect**.
3. Tap **Trust and Continue** only if the fingerprint matches the one from the Mac.
4. Leave the Servers you want checked, name the Host if you like, and add it. If nothing connects afterwards, open the Host, tap the Server, fix what its checks name, and tap **Run Checks Again**.

| Connect | Servers |
| --- | --- |
| <a href="images/hosts/add-host-connect.png"><img src="images/hosts/add-host-connect.png" width="260" alt="New Host sheet on the Connect step with Address, User, More Options, and the Connect button"></a> | <a href="images/hosts/add-host-servers.png"><img src="images/hosts/add-host-servers.png" width="260" alt="New Host sheet on the Servers step listing Herdr TUI, Herdr Core, and Tmux as checked and Rex as not running, an optional Name field, and Add Host with 3 Servers"></a> |

| Field | Value |
| --- | --- |
| Address | The Mac's IP address on the network, with no port or `/24`-style suffix |
| User | Your Mac username (from `id -un`) |
| Network (in More Options) | Your saved overlay network |
| Port (in More Options) | `22`, unless your guide says otherwise |
| Jump Host (in More Options) | Leave blank |
| Authentication | The sign-in method you picked |
| Name (last step) | Any label for this Mac |

To fill in the address under **More Options**, Tailscale offers **Choose from Tailnet…** (keep **IP Address** selected) and EasyTier offers **Choose from Network…**. For ZeroTier, copy the Mac's IP address from ZeroTier Central. For a tailcat tunnel, Heeler fills in the address when you choose the tunnel; it is a name ending in `.tailcat`, not an IP address.

## Verify the connection

<a href="images/overlay-networks/networks-connected.png"><img src="images/overlay-networks/networks-connected.png" width="300" alt="Overlay Networks list with three connected networks and their switches on"></a>

**Connected** here means Heeler has joined the network, not that a Host is using it. Follow the checks below to verify the Host's route. Network names have been anonymized; you only need the network you chose, not all three. Tap the image to enlarge it.

1. The network shows **Connected** in **Settings > Overlay Networks**.
2. Open the Host from **Hosts** and check which route is marked **In Use** under **Routes**. Confirm it uses the overlay network you are testing. If another route wins, this connection does not verify the overlay route. See [which route is in use](host-routes.md#see-which-route-is-in-use).
3. The Host checks pass and the session's Agents or Terminals load.
4. In a **New Terminal**, `pwd` prints a folder on the Mac. Use a new terminal for tests, not an Agent's terminal.
5. Turn off Wi-Fi on the phone and repeat over cellular, checking **In Use** again. Another available route, such as a Jump Host or a different overlay network, can still win.
6. Leave Heeler for more than 20 seconds, then come back. The Host and terminal reconnect; check **In Use** again to confirm which route reconnected. (Heeler disconnects from the network while you're away; it isn't an always-on VPN.)

## Troubleshooting

| What you see | What to do |
| --- | --- |
| No **Overlay Networks** in Settings | Update Heeler; your version doesn't have this feature yet. |
| **Not signed in**, **Needs sign-in**, or **Signed out** (Tailscale) | Tap **Sign In** and finish in the browser. |
| **Waiting for approval** (Tailscale) | Approve the device in the Tailscale admin console. |
| **Waiting for authorization** (ZeroTier) | Authorize Heeler's device in ZeroTier Central. |
| **Waiting for a network** (EasyTier Config Server) | Assign a network to Heeler's Machine ID in the EasyTier console. |
| Network is connected, but SSH times out | Check the route's Network, address, and port. Make sure the Mac is awake and Remote Login is on. |
| SSH login fails | Check the username, Remote Login access, and the key or password. |
| SSH works, backend checks fail | Read the failing check on the Server's page. Usually the backend (Herdr TUI, Herdr Core, Tmux, or Rex) isn't installed or running for this account, isn't on `PATH`, or the wrong Server is switched on. |
| Network turns back on after you switch it off | A Host route is using it. To keep it off, change that route's **Network** or remove the Host. |

Last checked on 2026-12-07 on macOS and Linux.
