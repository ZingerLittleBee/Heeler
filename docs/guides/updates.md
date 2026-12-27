# Update the Heeler plugin and Host Helper

A new version of Heeler can bring a newer [Heeler plugin](herdr-tui.md#the-heeler-plugin) (macOS and Linux Herdr TUI) or a newer [Host Helper](host-helper.md) (shared by macOS and Linux Herdr Core, Tmux, and Rex). Update them from Heeler, or by hand if an update keeps failing. Native Windows Hosts run neither.

## Update from Heeler

When a Host holds an older version, the **Hosts** tab shows a count and an **Updates** card above the list.

1. Tap **Update All** on the card to update every Host at once.
2. To update one at a time, tap the card to open **Updates** and tap **Update** on a row, or update from **Plugin & Helper** on the Host's page (or the Server's page).

**It worked if** the card reads **All Up to Date** and disappears.

**Update All** only updates what is already installed. To install for the first time, open the Host and use **Plugin & Helper** (or the **Herdr TUI** Server page for the plugin; **Herdr Core**, **Tmux**, or **Rex** for [Host Helper](host-helper.md)).

## When an update fails

Tap the failed row to see what the Host returned (the old version keeps working unless the row reads **Damaged**), fix the cause, and tap **Try Again** (or **Copy Details** for a bug report). Both components require Node.js 20+ (and `npm` for the plugin); see [Host Helper](host-helper.md) for Node 20+ setup on Ubuntu/Debian.

<details>
<summary>Common update failures and fixes</summary>

| The row says | What to do |
| --- | --- |
| Heeler could not connect to the Host | Check that the Host is connected in **Hosts**, then tap **Try Again**. |
| Check that the Host can reach github.com | The Host downloads the Heeler plugin from GitHub. Fix its network, or [update the plugin by hand](#update-the-heeler-plugin-by-hand). |
| Node.js or npm is missing or too old | Install Node.js 20 or newer (plus `npm` for the Heeler plugin; Host Helper needs Node.js 20+ only; see [Host Helper](host-helper.md)), then tap **Try Again**. |
| The connection ended or the Host took too long | The update may still finish on the Host. Wait a minute, then pull down on **Updates**. |
| **Damaged**, with a **Repair** button | Tap **Repair**. |

</details>

## Update the Heeler plugin by hand

Run the plugin install command directly on the macOS or Linux Host (needs Node.js 20+ and `npm`).

<details>
<summary>Manual Heeler plugin update steps</summary>

**Run on: Mac or Linux**

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

For a named Herdr session, tap the **Heeler Plugin** row on its **Herdr TUI** Server page to see the command with that session filled in.

**It worked if** the **Heeler Plugin** row shows the new version after pulling down on **Updates** or reopening the Host page.

</details>

## Update the Host Helper by hand

Host Helper is bundled inside Heeler, so update, repair, or reinstall it from **Plugin & Helper** on the Host page (for status details and linger, see [Host Helper](host-helper.md#check-or-repair)).

<details>
<summary>Manual Host Helper update and reinstall steps</summary>

1. Open the Host in **Hosts** and tap **Host Helper** under **Plugin & Helper** (or from its **Herdr Core**, **Tmux**, or **Rex** Server page).
2. Tap **Update**, or **Repair** when the row reads **Damaged**.
3. If it still fails, tap **Remove**, then **Install**. (**Remove** clears that Host's notification registrations; reinstalling re-registers this device on the next connection.)

**It worked if** the **Host Helper** row shows the new version and the sheet reads **The Host Helper is running.**

</details>

Last checked on 2026-12-27 against Heeler plugin 0.16.0 and Host Helper 0.5.28.
