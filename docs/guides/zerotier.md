# Connect Heeler through ZeroTier

Use this guide to reach a Host through a private ZeroTier network. The Host runs ZeroTier One; Heeler joins the network by itself, so the phone needs no ZeroTier app or VPN.

You need a Heeler version with **Settings > Overlay Networks**.

## Before you start

- Finish [Prepare the Host](add-a-host-manually.md#prepare-the-host): SSH, your chosen backend, a sign-in method, and the Host's SSH fingerprint. (The step-by-step commands below show macOS; on Linux or Windows, install ZeroTier One from [zerotier.com/download](https://www.zerotier.com/download/) and run the same `zerotier-cli join` and authorization steps.)
- You need admin access to the Host and a ZeroTier Central account.
- Keep the machine awake during setup.

ZeroTier shows several IDs. You need two: the 16-digit **network ID** for Heeler's network form, and the Mac's **managed IP** (an address like `10.147.17.2`) for the Host form.

## 1. Central: create a private network

In [New Central](https://central.zerotier.com/) (accounts created after 5 November 2025), use your default network or choose **Networks > New Network**. Keep the network private and keep automatic IPv4 addresses on. If its address range matches your home or office network, pick another range. Copy the 16-digit network ID. Later, you will authorize devices in **Member Devices** via **Actions > Authorize**.

<details>
<summary>Using Legacy Central (older accounts at my.zerotier.com)</summary>

If your account uses [Legacy Central](https://my.zerotier.com/), choose **Networks > Create A Network**, open the network, keep it private with automatic IPv4 on, and copy the network ID. To authorize a device later, find its node ID under **Members > Address** and check **Auth?**.

</details>

## 2. Mac: install ZeroTier One and join

1. Install ZeroTier One from the [download page](https://www.zerotier.com/download/) and accept the macOS prompts.
2. Click the ZeroTier icon in the menu bar, choose **Join New Network…**, and paste the network ID. Or run this in Terminal, with your network ID in place of `YOUR_NETWORK_ID`:

   ```sh
   sudo zerotier-cli join YOUR_NETWORK_ID
   sudo zerotier-cli info
   ```

   `info` prints the Mac's node ID.
3. In Central, authorize the Mac's node ID and give it a name.
4. Check the result:

   ```sh
   sudo zerotier-cli listnetworks
   ```

**It worked if** the network shows `OK PRIVATE` and an address such as `10.147.17.2/24`. The Mac's address is the part before the `/`, here `10.147.17.2`. `ACCESS_DENIED` means the Mac is not authorized yet.

## 3. Heeler and Central: join and authorize the app

<a href="images/overlay-networks/zerotier-form.png"><img src="images/overlay-networks/zerotier-form.png" width="300" alt="ZeroTier form with Name, Network ID, and an Advanced row"></a>

1. In Heeler, open **Settings > Overlay Networks > Add Network** and choose **ZeroTier**.
2. Enter a **Name**, paste the network ID into **Network ID**, and leave **Advanced** as it is.
3. Tap **Add and Connect**. The network's screen shows **Waiting for authorization** and Heeler's node ID under **This device**.
4. In Central, authorize Heeler's node ID. Authorizing the Mac does not authorize Heeler. Heeler connects on its own once it is authorized.

**Open ZeroTier Central** opens Legacy Central. For New Central, go to central.zerotier.com yourself. If you authorize from the phone's browser, turn the network's switch back on when you return to Heeler.

**It worked if** Heeler shows **Connected** with its own address, and Central lists both devices as authorized.

## 4. Heeler: add the Mac as a Host

In **Hosts**, tap **+**, choose **SSH**, and follow [Connect from Heeler](overlay-networks.md#connect-from-heeler) with these values:

| Field | Value |
| --- | --- |
| Address | The Mac's managed IP, without the `/` part |
| User | Your Mac username |
| Network (in More Options) | The ZeroTier network you just connected |
| Port (in More Options) | The Mac's SSH port, normally `22` |
| Jump Host (in More Options) | Blank |
| Authentication | The sign-in method you picked |

Type the IP address, not a name or an ID from Heeler's network screen. Then tap **Connect**.

Tap **Trust and Continue** only if the fingerprint matches, add the Host with the Servers you want checked, then [verify the connection](overlay-networks.md#verify-the-connection).

## Troubleshooting

Check these fixes for `NOT_FOUND`, `ACCESS_DENIED`, `PORT_ERROR`, missing IPv4 addresses, or SSH failures.

<details>
<summary>Show ZeroTier troubleshooting</summary>

| Problem | What to do |
| --- | --- |
| **Add and Connect** stays grey | **Network ID** needs the 16-digit network ID, not a 10-digit node ID. Red text under **Advanced** means a Moon entry is incomplete. |
| Heeler says the network does not exist, or the Mac shows `NOT_FOUND` | Copy the network ID again from Central, then edit the network in Heeler or join again on the Mac. |
| **Waiting for authorization**, or `ACCESS_DENIED` on the Mac | Authorize that device's node ID on this network. Each device needs its own authorization. |
| `REQUESTING_CONFIGURATION` on the Mac, or Heeler never gets an address | Check the network ID and the internet connection. |
| Authorized, but no IP address | Turn on automatic IPv4 addresses for the network in Central. |
| `PORT_ERROR` on the Mac | Allow ZeroTier in **System Settings > Privacy & Security** (or **Login Items & Extensions**), then restart the Mac. See ZeroTier's [macOS fix](https://docs.zerotier.com/faq/macos-porterror/). |
| Connected, but SSH fails | Check that the Host uses this network and the Mac's managed IP. Then check Remote Login, user, port, firewall, and your key or password. |
| **No Members Yet** | Normal until Heeler has talked to another device. Connect the Host. |
| The network stops after you leave Heeler | Expected, about 20 seconds after you leave. Hosts reconnect it when you return. |

</details>

## Advanced: Planet and Moon settings

Leave Planet and Moon empty for ZeroTier Central. Only add self-hosted root servers whose operators you trust: Heeler shares one root-server set across all ZeroTier networks it joins, combining configured roots with ZeroTier's own roots.

<details>
<summary>Show Planet and Moon setup and privacy notes</summary>

If you run your own ZeroTier controller, use **Import Planet File…** and **Add Moon** under **Advanced** with the files and IDs your operator gives you, and authorize Heeler on that controller.

**Privacy:** Address lookups and relayed traffic can use any configured root server. A self-hosted root may learn which ZeroTier addresses your device looks up for other networks, and ZeroTier's roots may learn those of your self-hosted network. Separate network entries do not isolate these lookups.

</details>

## Stop using the network

Disconnect, remove the network from Heeler, or leave it on the Mac and revoke authorization in Central.

<details>
<summary>Show disconnect and removal steps</summary>

Turn off the network's switch to disconnect it; its settings stay. To remove it, move or remove its Hosts first, then delete the network. If you delete your last ZeroTier network, you'll need to authorize Heeler again the next time you add one.

To leave the network on the Mac:

```sh
sudo zerotier-cli leave YOUR_NETWORK_ID
```

Disconnecting or deleting does not revoke access. To revoke it, deauthorize the device in Central.

</details>

Commands and console labels were checked against ZeroTier's [documentation](https://docs.zerotier.com/quickstart/) on 2026-10-09.
