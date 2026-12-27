# Update the Heeler plugin and Host Helper

A new version of Heeler can bring a newer [Heeler plugin](herdr-tui.md#the-heeler-plugin) for macOS and Linux Herdr TUI Hosts, or a newer [Host Helper](host-helper.md) shared by macOS and Linux Herdr Core, Tmux, and Rex Hosts. Update them from Heeler, or by hand when an update from the app keeps failing. Native Windows Hosts run neither the plugin nor Host Helper.

## Update from Heeler

When a Host holds an older version, the **Hosts** tab shows a count and a card above the Hosts list says how many updates are waiting.

1. Tap **Update All** on the card. Every Host updates at the same time.
2. To update one at a time, tap the card to open **Updates**, then tap **Update** on a row. You can also update directly under **Plugin & Helper** on a Host's page, or from the individual Server's page.

**It worked if** the card reads **All Up to Date** and then goes away.

**Update All** only updates what is already installed. To install the Heeler plugin or Host Helper for the first time, open the Host in **Hosts** and use **Plugin & Helper**, or open the Server's page (**Herdr TUI** for the plugin; **Herdr Core**, **Tmux**, or **Rex** for [Host Helper](host-helper.md)).

## When an update fails

The row says why. The old version keeps working, unless the row reads **Damaged**. Tap the row to read what the Host said. Fix the cause, then tap **Try Again**. **Copy Details** copies the whole message for a bug report.

| The row says | What to do |
| --- | --- |
| Heeler could not connect to the Host | Check that the Host is connected in **Hosts**, then tap **Try Again**. |
| Check that the Host can reach github.com | The Host downloads the Heeler plugin from GitHub. Fix its network, or [update the plugin by hand](#update-the-heeler-plugin-by-hand). |
| Node.js or npm is missing or too old | Install Node.js 20 or newer (plus `npm` for the Heeler plugin; Host Helper needs Node.js 20+ only). On Ubuntu 24.04 and Debian 12, `sudo apt install nodejs` installs Node 18, which is too old; install Node 20+ via [NodeSource](https://nodesource.com/), `fnm`, `nvm`, or Homebrew. Then tap **Try Again**. |
| The connection ended or the Host took too long | The update may still finish on the Host. Wait a minute, then pull down on **Updates**. |
| **Damaged**, with a **Repair** button | Tap **Repair**. |

If it still fails, update by hand.

## Update the Heeler plugin by hand

**Run on: Mac or Linux**

On the Host, run the command that installed the plugin. It also updates it:

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

Herdr downloads the plugin from GitHub and builds it with Node.js 20 or newer and `npm`, so the Host needs both (on Ubuntu 24.04 and Debian 12, install Node 20+ via [NodeSource](https://nodesource.com/), `fnm`, `nvm`, or Homebrew rather than `apt`'s Node 18). When the Host uses a named Herdr session, tap the **Heeler Plugin** row on its **Herdr TUI** Server's page to see the command with that session filled in.

**It worked if** the **Heeler Plugin** row shows the new version after you pull down on **Updates**, or open the Host or Server page again.

## Update the Host Helper by hand

The Host Helper comes bundled inside the Heeler app, so there is no command to run on the Host. Update or repair it one Host at a time from either the Host page (**Plugin & Helper**) or the Server's page:

1. Open the Host in **Hosts** and tap **Host Helper** under **Plugin & Helper** (or tap its **Herdr Core**, **Tmux**, or **Rex** Server, then tap **Host Helper**).
2. Tap **Update**, or **Repair** when the row reads **Damaged**. The sheet says what went wrong when it fails.
3. If it still fails, tap **Remove**, then **Install**.

**Remove** also deletes that Host's notification registrations. After you install it again, Heeler registers this device on the Host the next time it connects.

Host Helper needs Node.js 20 or newer on the Host (no `npm` required; avoid `apt`'s Node 18 on Ubuntu 24.04 and Debian 12). For installation steps, linger setup, and what every status on the **Host Helper** row means, see [Host Helper](host-helper.md#check-or-repair).

**It worked if** the **Host Helper** row shows the new version and the sheet reads **The Host Helper is running.**

Last checked on 2026-12-27 against Heeler plugin 0.16.0 and Host Helper 0.5.28.
