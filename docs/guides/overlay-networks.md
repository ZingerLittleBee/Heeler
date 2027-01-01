# Connect Heeler through an Overlay Network

Use Tailscale, ZeroTier, EasyTier, or tailcat to reach a Host when you can't connect to it directly, for example from cellular.

You need a Heeler version with **Settings > Overlay Networks**.

Heeler joins the network by itself, so the phone needs no Tailscale, ZeroTier, EasyTier, or tailcat app and no VPN setting. The Host runs the provider's software, an OpenSSH server, and your backend. You still log in to the Host over SSH as usual.

## Choose a setup

Prepare the Host first, then follow one provider guide. It sends you back to [Connect from Heeler](#connect-from-heeler) when it is time to add the Host.

| Guide | You need | Away from home |
| --- | --- | --- |
| [Tailscale](tailscale.md) | A Tailscale account and Tailscale on the Host | Works |
| [Tailscale without a VPN on macOS](tailscale-without-mac-vpn.md) | A Tailscale account and Homebrew | Works |
| [ZeroTier](zerotier.md) | A ZeroTier Central account and ZeroTier One on the Host | Works |
| [EasyTier](easytier.md) | No account; EasyTier on the Host | Needs a relay you run, such as a small VPS, or a Host reachable from the internet ([how](easytier.md#reaching-a-mac-outside-the-lan)) |
| [tailcat](tailcat.md) | No account; `tailcat serve` on the Host. Reaches that one machine | Works |

If you're new to this, start with Tailscale. The provider walkthroughs use macOS commands as their primary example; on Linux or Windows, install the provider's client from its official docs and follow the same Heeler steps. Windows Hosts also need [Windows setup](windows-setup.md).

Prefer not to run an overlay network? Use [Cloudflare Tunnel](cloudflare-tunnel.md) (no open ports; uses Cloudflare's VPN app or a VPS) or a [Jump Host](vps-jump-host-setup.md) (reverse SSH tunnel through a Debian/Ubuntu VPS you control, no provider account).

## Prepare the Host

Before following a provider guide, complete [Prepare the Host](add-a-host-manually.md#prepare-the-host) to start your backend, enable SSH, note its fingerprint, and authorize Heeler's **Device Key** (or configure a certificate under **Settings > SSH Identity**). On Windows, follow [Windows setup](windows-setup.md#1-enable-ssh) instead.

## Connect from Heeler

Come here from your provider guide once the Host and Heeler are on the same overlay network.

1. Open **Hosts**, tap **+**, and choose **SSH**. Tap **More Options**, set **Network** to your saved overlay network, fill in **Address** and **Port**, and go back. For Tailscale, EasyTier, and tailcat, you can instead open the network in **Settings > Overlay Networks** and tap **Add** beside the Host to pre-fill the network and address.
2. Fill in **User** and your sign-in method (see [Add a Host Manually](add-a-host-manually.md)), then tap **Connect**.
3. Tap **Trust and Continue** only if the fingerprint matches the Host's.
4. Leave the Servers you want checked, name the Host if you like, and add it. If nothing connects afterwards, open the Host, tap the Server, fix what its checks name, and tap **Run Checks Again**.

| Field | Value |
| --- | --- |
| Network (in More Options) | Your saved overlay network (**Direct** bypasses it) |
| Address | The Host's overlay IP with no port or `/24` suffix (for tailcat, a `.tailcat` name filled in automatically) |
| Port (in More Options) | `22`, unless your guide says otherwise |
| Jump Host (in More Options) | Leave blank |
| User & Authentication | Your Host username (`id -un`) and chosen sign-in method |

To pick the address under **More Options**, Tailscale offers **Choose from Tailnet…** (keep **IP Address** selected) and EasyTier offers **Choose from Network…**. For ZeroTier, copy the Host's managed IP from ZeroTier Central. For a tailcat tunnel, Heeler fills in the `.tailcat` address automatically when you choose the tunnel.

## Verify the connection

<a href="images/overlay-networks/networks-connected.png"><img src="images/overlay-networks/networks-connected.png" width="300" alt="Overlay Networks list with three connected networks and their switches on"></a>

**Connected** here means Heeler has joined the network, not that a Host is using it. Follow the checks below to verify the Host's route. Network names have been anonymized; you only need the network you chose, not all three. Tap the image to enlarge it.

1. The network shows **Connected** in **Settings > Overlay Networks**.
2. Open the Host from **Hosts** and check which route is marked **In Use** under **Routes**. Confirm it uses the overlay network you are testing. If another route wins, this connection does not verify the overlay route. See [which route is in use](host-routes.md#see-which-route-is-in-use).
3. The Host checks pass and the session's Agents or Terminals load.
4. In a **New Terminal**, `pwd` prints a folder on the Host. Use a new terminal for tests, not an Agent's terminal.
5. Turn off Wi-Fi on the phone and repeat over cellular, checking **In Use** again. Another available route, such as a Jump Host or a different overlay network, can still win.
6. Leave Heeler for more than 20 seconds, then come back. The Host and terminal reconnect; check **In Use** again to confirm which route reconnected. (Heeler disconnects from the network while you're away; it isn't an always-on VPN.)

## Troubleshooting

Check these common overlay network sign-in, authorization, SSH, and route issues if a connection fails.

<details>
<summary>Show overlay network troubleshooting</summary>

| What you see | What to do |
| --- | --- |
| No **Overlay Networks** in Settings | Update Heeler; your version doesn't have this feature yet. |
| **Not signed in**, **Needs sign-in**, or **Signed out** (Tailscale) | Tap **Sign In** and finish in the browser. |
| **Waiting for approval** (Tailscale) | Approve the device in the Tailscale admin console. |
| **Waiting for authorization** (ZeroTier) | Authorize Heeler's device in ZeroTier Central. |
| **Waiting for a network** (EasyTier Config Server) | Assign a network to Heeler's Machine ID in the EasyTier console. |
| Network is connected, but SSH times out | Check the route's Network, address, and port. Make sure the Host is awake and SSH is on. |
| SSH login fails | Check the username, Remote Login access, and the key or password. |
| SSH works, backend checks fail | Read the failing check on the Server's page. Usually the backend (Herdr TUI, Herdr Core, Tmux, or Rex) isn't installed or running for this account, isn't on `PATH`, or the wrong Server is switched on. |
| Network turns back on after you switch it off | A Host route is using it. To keep it off, change that route's **Network** or remove the Host. |

</details>

Last checked on 2026-12-07 on macOS and Linux.
