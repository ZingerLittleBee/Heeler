# Add a Host manually

Connect Heeler to a macOS, Linux, or Windows Host over SSH by hand. On macOS or Linux, you can skip the form and [pair by QR code](pairing.md) instead; on Windows, enable OpenSSH first with [Windows setup](windows-setup.md#1-enable-ssh).

## Prepare the Host

Run these steps on the Host as the SSH account Heeler will sign in with (for Windows, follow [Windows setup](windows-setup.md#1-enable-ssh)):

1. **Install and start your backend:** [Herdr TUI](herdr-tui.md#install-and-start-herdr-tui), [Herdr Core](herdr-core.md#install-and-start-herdr-core), [Tmux 3.3+](tmux.md#install-or-upgrade-tmux), or [Rex](rex.md#install-and-start-rex).
2. **Turn on SSH:**
   - **macOS:** turn on **System Settings > General > Sharing > Remote Login**, allow your account ([Apple's guide](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac)), and keep the Mac awake.
   - **Linux (Debian/Ubuntu):** run `sudo apt install openssh-server && sudo systemctl enable --now ssh` and allow TCP port 22 in your firewall.
3. **Note your username and SSH host-key fingerprint** to verify in Heeler:

   ```sh
   id -un
   ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```

   If Heeler shows another key type, inspect that type's `.pub` file in `/etc/ssh/` instead.
4. **Set up sign-in (Device Key recommended):** In Heeler, go to **Hosts**, tap **+** (or **Add Manually** when empty), choose **SSH**, keep **Device Key**, tap **Copy authorized_keys Line**, and install it on the Host:

   ```sh
   mkdir -p ~/.ssh && chmod 700 ~/.ssh
   echo 'PASTE_THE_LINE_HERE' >> ~/.ssh/authorized_keys
   chmod 600 ~/.ssh/authorized_keys
   ```

   Strict `700`/`600` permissions keep OpenSSH `StrictModes` happy. On Windows, follow [Set up Device Key on Windows](windows-setup.md#set-up-device-key-on-windows). You can also sign in with **RSA Key** (**Copy RSA Public Key**), **Password**, or an **SSH Certificate** profile added in **Settings > SSH Identity**.

## 1. Connect

1. In **Hosts**, tap **+** (or **Add Manually** when empty), then choose **SSH**.
2. Enter the Host's **Address** and SSH **User**. Open **More Options** to set a custom port, a [Jump Host](vps-jump-host-setup.md), or an [overlay network](overlay-networks.md).
3. Pick **Device Key**, **RSA Key**, or **Password**, then tap **Connect**.
4. Compare the SSH host-key fingerprint with your Host and tap **Trust and Continue**.

| Connect | Trust |
| --- | --- |
| <a href="images/hosts/add-host-connect.png"><img src="images/hosts/add-host-connect.png" width="260" alt="New Host sheet on the Connect step with Address, User, More Options, and the Connect button"></a> | <a href="images/hosts/add-host-trust.png"><img src="images/hosts/add-host-trust.png" width="260" alt="New Host sheet on the Trust step showing Trust this Host?, the key fingerprint, Copy the Command That Prints It, and Trust and Continue"></a> |

<details>
<summary>Two-factor authentication or Duo prompts during sign-in</summary>

If the Host asks for a second step after your key or password (such as a Duo push or one-time code), Heeler shows its prompt in a **Sign In** sheet: enter the answer and tap **Continue**.

When the answer is not hidden as you type (for example `1` for a Duo push), turn on **Remember Answer** so Heeler sends it automatically next time. Clear a saved answer anytime with **Forget Sign-In Answer** on the Host's page.

</details>

## 2. Choose the Servers

Heeler inspects the machine once without starting any backend and lists every Server it finds (**Herdr TUI**, **Herdr Core**, each **Tmux** socket, and **Rex**):

<a href="images/hosts/add-host-servers.png"><img src="images/hosts/add-host-servers.png" width="300" alt="New Host sheet on the Servers step listing Herdr TUI, Herdr Core, and Tmux as checked and Rex as not running, an optional Name field, and Add Host with 3 Servers"></a>

1. Leave each Server you want checked. Multiple backends on the same machine are Servers of this one Host.
2. Optionally give the Host a name, then tap **Add Host with N Server(s)**. If a backend wasn't running yet, add the Host anyway, start the backend, open the Host, tap **Scan Again**, and switch it on.

Each Server has a switch on the Host's page. Tap an enabled Server to open its checks and **Plugin & Helper** settings; manage connection addresses under **Routes** (see [Host routes](host-routes.md)).

To enable a stopped named session (**Herdr TUI** `--session`, **Herdr Core** `HC_SESSION`, or **Tmux** `-L <name>`) before starting it, open the Host, tap **Add by Name…**, choose the Server kind, enter the name, and tap **Turn On**. (Rex has one Server per Host and does not appear in **Add by Name…**.)

| The Host's page | Add by Name |
| --- | --- |
| <a href="images/hosts/host-page.png"><img src="images/hosts/host-page.png" width="260" alt="Host page for Studio Mac showing Herdr TUI, Herdr Core, and Tmux running with their switches on, Rex not running, Scan Again, Add by Name…, Routes with the route in use, and Plugin & Helper"></a> | <a href="images/hosts/add-by-name.png"><img src="images/hosts/add-by-name.png" width="260" alt="Add by Name sheet with a Kind picker, a name field, and Turn On"></a> |

**It worked if** the Host's row in **Hosts** shows green Server tags and its Agents and terminals load in [Agents and Terminals](agents-and-terminals.md).

<a href="images/hosts/hosts-list.png"><img src="images/hosts/hosts-list.png" width="300" alt="Hosts tab showing Studio Mac connected with green tags for Herdr TUI, Herdr Core, and Tmux"></a>

Last checked on 2026-12-27 across Herdr TUI, Herdr Core, Tmux, and Rex.
