# Connect Heeler through Tailscale

Heeler runs a built-in Tailscale node inside the app and joins your tailnet by itself, so your iPhone or iPad needs no Tailscale app and does not use the iOS VPN slot.

## Before you start

- [Heeler](https://apps.apple.com/app/id6797263135) installed on your iPhone or iPad (any version with **Settings > Overlay Networks**).
- A Tailscale account that can add devices.
- To avoid installing a macOS VPN profile on your Mac, follow [Run Tailscale without a VPN on macOS](tailscale-without-mac-vpn.md) instead of step 2.

## 1. Prepare the Host

Complete [Prepare the Host](add-a-host-manually.md#prepare-the-host) (macOS, Linux, or Windows). You don't need Tailscale SSH. To use a Rex server without SSH, join the tailnet in step 3, then follow [Connect over Tailscale without SSH](rex.md#connect-over-tailscale-without-ssh).

## 2. Install Tailscale on the Host

On **Linux** or **Windows**, install Tailscale from [tailscale.com/download](https://tailscale.com/download), run `sudo tailscale up` (or sign in via the Windows app), and note the machine's Tailscale IP. On **macOS**:

1. Download the **Standalone** app from [Install Tailscale on macOS](https://tailscale.com/docs/install/mac) and open it.
2. Allow the VPN configuration when asked. On macOS 15 and later, also turn on **Tailscale Network Extension** in **System Settings > General > Login Items & Extensions > Network Extensions**. For older macOS, see [Tailscale's extension steps](https://tailscale.com/docs/concepts/macos-sysext).
3. Sign in from the menu bar icon, and approve the Mac if your tailnet asks.
4. Note the Mac's Tailscale IP on the admin console's [Machines](https://login.tailscale.com/admin/machines) page.

## 3. Join the same tailnet from Heeler

1. Go to **Settings > Overlay Networks > Add Network** and choose **Tailscale**.
2. Fill in the form:

   | Field | Value |
   | --- | --- |
   | Name | Any label, such as `Home tailnet` |
   | Device name | How Heeler appears in the tailnet (default `heeler`) |
   | Advanced | Leave blank to sign in with the browser |

   <a href="images/overlay-networks/tailscale-form.png"><img src="images/overlay-networks/tailscale-form.png" width="300" alt="Tailscale form with Name, Device name, and an Advanced row"></a>

3. Tap **Continue to Sign In** and sign in with the same account as the Mac. The page opens inside Heeler; if iOS asks whether Heeler may use the site to sign in, tap **Continue**.
4. The page closes by itself once you are signed in, and the network shows **Connected**. In 0.1.30 and earlier the page opens in your browser, so return to Heeler when you are done.

If you see **Waiting for approval**, tap **Open Admin Console** and approve Heeler. If you closed the sign-in page early, tap **Sign In with Browser**.

To skip the browser, enter an auth key under **Advanced**, or tap **Use an Auth Key Instead** on the network's screen. For Headscale, enter its HTTPS URL as the **Coordination server**.

If you've changed your tailnet's access rules, make sure Heeler can reach the Mac on port 22.

## 4. Add the Mac as a Host

Add the Host with these values (details in [Connect from Heeler](overlay-networks.md#connect-from-heeler)):

1. On the network's screen, tap **Add** beside the Mac to pre-fill its address; or go to **Hosts**, tap **+**, choose **SSH**, tap **More Options**, select your Tailscale network under **Network**, tap **Choose from Tailnet…** (with **Fill In** on **IP Address**), and pick the Mac.
2. Keep port `22` and leave **Jump Host** blank, then go back if you opened **More Options**.
3. Enter your Mac username (`User`) and the sign-in method you picked, and tap **Connect**.
4. Trust the fingerprint only if it matches the Mac's, then add the Host with the Servers you want checked.

<a href="images/overlay-networks/tailscale-machines.png"><img src="images/overlay-networks/tailscale-machines.png" width="300" alt="Connected tailnet showing This device above the Machines list, with Add beside a server and Host beside the saved Mac"></a>

Use the Mac's address under **Machines**, not the phone's address under **This device**. This screenshot shows the Mac after it has been added: its button reads **Host**, while another machine still offers **Add**. Names and addresses have been anonymized. Tap the image to enlarge it.

## 5. Check that it works

Complete [Verify the connection](overlay-networks.md#verify-the-connection), including a test over cellular. Keep the Mac awake and signed in to Tailscale.

## Troubleshooting

Check these fixes if the Mac is missing from **Choose from Tailnet…**, SSH times out, or sign-in fails.

<details>
<summary>Show Tailscale troubleshooting</summary>

| Problem | Try this |
| --- | --- |
| The Mac isn't in **Choose from Tailnet…** | Check that both are in the same tailnet and approved, or type the Mac's Tailscale IP into **Address**. |
| SSH times out | Check that the Mac is awake and online, and your access rules allow port 22. |
| SSH sign-in fails | Use the Mac account's key or password, not your Tailscale login. |
| SSH works but backend checks fail | Recheck your backend (Herdr TUI, Herdr Core, Tmux, or Rex) in [Prepare the Host](add-a-host-manually.md#prepare-the-host). |
| **Not signed in** or **Signed out** | Tap **Sign In** on the network's row, or open the network and tap **Sign In with Browser**. |

</details>

## Sign out or remove Heeler

**Sign Out**, in the network screen's **…** menu, signs out only Heeler, never the Mac. Its Hosts stay disconnected until you sign in again.

To remove Heeler's access, delete its device on the admin console's **Machines** page, and revoke any auth key you used on the **Keys** page.

Checked against Tailscale's documentation on 2026-10-09.
