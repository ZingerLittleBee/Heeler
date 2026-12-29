# Get Agent Notifications and Live Activity

Get end-to-end encrypted pushes on iPhone or iPad when an Agent goes **Blocked**, **Error**, or **Done**, even with Heeler closed, and track active Agents in a Lock Screen Live Activity. Sent from your macOS or Linux Host (native Windows is not supported yet).

## Set up notifications

### 1. Set up the Host

- **Herdr TUI:** Install the [Heeler plugin](herdr-tui.md#the-heeler-plugin) (requires Herdr TUI 0.7.5+, plus Node.js 20+ and `npm` on the Host). In **Hosts**, open the Host, tap its **Herdr TUI** Server, then tap **Heeler Plugin > Install Plugin**. Skip this if you [paired from Herdr TUI's plugin](pairing.md#pair-from-herdr-tuis-plugin). To install it by hand instead, run this on your Mac or Linux Host:

  ```sh
  herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
  ```

- **Herdr Core, Tmux, or Rex:** Install the [Host Helper](host-helper.md#install-the-helper) from the Host's page (**Plugin & Helper**) or the Server's page in Heeler (requires Node.js 20+, and `systemd` on Linux).
- **Tmux with manually started Claude Code:** Also add [Claude Code hooks](tmux.md#claude-code-hooks) so those Agents report status.

### 2. Turn on notifications on this device

1. In Heeler, go to **Settings > Notifications** and turn on **Agent Notifications**.
2. Read what the push relay sees, tap **Continue**, and allow notifications when iOS asks.
3. Under **Notify Me When**, choose whether **Done** also notifies (**Blocked or Error** always notifies). Turn on **Live Activity** if you want Lock Screen tracking.

These settings apply to every Host and are stored per device. Confirm that the switch stays on and **Hosts** shows your enabled count (such as **3 of 4**).

### 3. Check your Hosts

Every Host you add starts enabled; Heeler writes your notification settings over SSH the next time each Host connects.

1. Open Heeler so your Hosts connect, then go to **Settings > Notifications > Hosts**. Each machine has one switch regardless of how many Servers it runs.
2. Turn off any Host you do not want alerts from.
3. If a Host appears under **Needs Setup**, tap it and follow the prompt (for example, installing Host Helper).

**It worked if** the line under each enabled Host lists the Servers that notify (such as **Herdr TUI and Rex**) with no orange mark.

## What notifies

| Status | When |
| --- | --- |
| **Blocked** | The Agent is waiting for your answer, such as a permission prompt. |
| **Done** | The Agent finished a turn you have not looked at yet (on Herdr Core, Tmux, and Rex, opening the Agent in Heeler counts as looking on that device). |
| **Error** | On Herdr Core, Tmux, and Rex, the Agent reported an error (follows **Blocked** settings). |

Each notification shows the Workspace, Agent, and status (such as **Heeler · Claude** / **Blocked — waiting for input**); tap it to open that Agent.

- **Reply from the notification (Heeler 0.1.31+):** A **Done** notification offers **Reply**, which takes a line of text. It asks you to unlock first, then opens that Agent in Heeler with your text in its draft, ready to send; nothing reaches the Agent until you send it. Heeler adds the button after it decrypts the notification on your device, so the relay still sees nothing.
- **Changes only:** A status must hold for about five seconds before sending, and the same status is not sent twice in a row. An Agent already Blocked when you enable notifications notifies the next time it becomes Blocked.
- **While Heeler is open:** Heeler shows its own in-app banner instead of an iOS notification, except for the Agent currently on screen. Silence it with **In-App Banner Sound** in **Settings > Notifications**.
- **Done is optional:** Turn off **Done** under **Notify Me When** to get only **Blocked** and **Error**. To silence Blocked and Error for a machine, turn off that Host.
- **Detailed Alerts (Herdr TUI):** Turn on **Detailed Alerts** in **Settings > Notifications** so Herdr TUI Hosts on the latest plugin include the tab and launch folder (such as **Done · Claude in ~/project**).

## Live Activity

On iPhone, a Live Activity keeps one Host's **Working**, **Blocked**, and **Done** Agents on the Lock Screen and Dynamic Island (Idle and Unknown Agents are omitted).

- The Lock Screen shows up to two Agents (Blocked first) and counts the rest; the Dynamic Island shows status counts. Tap an Agent to open it.
- Live Activity starts while Heeler is open; the Host then updates it with Heeler closed and ends it once no Agent is Working, Blocked, or Done.
- After 15 minutes without an update, it reads **May be out of date**.
- iOS ends a Live Activity after eight hours; Heeler starts a new one the next time you open the app (or after that Host's Agents change if you swiped it away).

<details>
<summary>Backend differences and native Windows</summary>

| Host runs | What sends notifications | Statuses | Live Activity |
| --- | --- | --- | --- |
| Herdr TUI (macOS or Linux) | [Heeler plugin](herdr-tui.md#the-heeler-plugin) | Blocked, Done | Yes |
| Herdr Core (macOS or Linux) | [Host Helper](host-helper.md) | Blocked, Error, Done | Yes |
| Tmux (macOS or Linux) | [Host Helper](host-helper.md) | Blocked, Error, Done | Yes |
| Rex (macOS or Linux) | [Host Helper](host-helper.md) 0.5.14+ (in-app banners work without it) | Blocked, Error, Done | Yes |
| Native Windows | Not supported yet | None | No |

- **Agents need a status:** On Herdr Core, Tmux, and Rex, an **Unknown** Agent reports no status and sends nothing; tap **Unknown** to see what it needs.
- **Tmux:** Claude Code reports status via [Claude Code hooks](tmux.md#claude-code-hooks) (added automatically by **New Agent**); Host Helper reads Codex, Grok Build, OpenCode, Oh My Pi, and Antigravity CLI, and installs Heeler's extension for Pi and Oh My Pi.
- **Rex without Host Helper:** An enabled macOS or Linux [Rex](rex.md) Host still shows in-app banners while Heeler is open and reads **Only while Heeler is open** under **Hosts**.
- **Native Windows:** Windows Hosts currently have no notification registration or Host Helper, so they do not send pushes, in-app banners, or Live Activities.

</details>

<details>
<summary>How notifications stay private</summary>

- For each enabled Host, Heeler creates a Notification Key on your device (stored in Keychain) and copies it over SSH to the Host along with your Apple push token.
- The Host encrypts each notification with that key and sends it through Heeler's push relay to Apple Push Notification service (APNs). The relay never receives the key and cannot read project, task, Agent, or Host names; your device decrypts the payload locally.
- The relay has no accounts, database, or message history. It sees your push token, ciphertext, Host IP address, and send timing (plus Working, Blocked, and Done counts and timing for Live Activities, which iOS requires).
- A notification your device cannot decrypt displays **Agent update** with no details.
- Turning off a Host or **Agent Notifications** removes this device's token and key from the Host on its next connection.

See **Settings > Notifications > How notifications stay private** in Heeler or the [privacy policy](../../PRIVACY.md#agent-notifications-and-the-push-relay) for full details.

</details>

<details>
<summary>Troubleshooting</summary>

Open Heeler and let your Hosts connect before checking **Settings > Notifications > Hosts**, which displays each Host's last synced state.

| What you see | What to do |
| --- | --- |
| **Notifications are turned off for Heeler.** | Tap **Open Heeler Settings** and allow notifications. |
| **Registering with Apple** stays stuck | Check internet connectivity; if **Could not register for push notifications.** appears, tap **Try Again**. |
| **Applies when connected** under a Host | Open the Host from **Hosts** so Heeler can connect and sync the change. |
| **The Heeler plugin is missing or turned off on this Host.** | Install the plugin or turn it on from the **Herdr TUI** Server page, then reopen **Settings > Notifications > Hosts**. |
| A Host under **Needs Setup** names Host Helper | Tap it and resolve the status using the [Host Helper guide](host-helper.md#check-or-repair). |
| Stopped after a Mac restart (Herdr Core, Tmux, Rex) | Open Heeler and let the Host connect so Host Helper resumes. |
| Stopped after logging out of Linux | Host Helper reads **Linger Off**; tap **Turn On Linger**. |
| Nothing from Herdr TUI after a Host restart | Restart Herdr TUI so the plugin runs again. |
| Silent or only in Notification Center | Check iOS **Settings > Notifications > Heeler** (sounds, Scheduled Summary) and allow Heeler in any active Focus. |
| **Detailed Alerts** shows no extra detail | Only Herdr TUI Hosts on the latest Heeler plugin include tab and folder; [update the plugin](updates.md). |
| Agent reads **Unknown** | Tap **Unknown** to see what that program needs to report status. |
| Two Hosts for the same machine and Server | Only one holds this device's registration; keep one Host and [add another route](host-routes.md). |
| No Live Activity | Enable **Live Activity** in Heeler and in iOS Settings; one starts while Heeler is open when an enabled Host has a Working, Blocked, or Done Agent. |
| **Agent update** with no details | This device no longer holds that Host's Notification Key (for example after removing the Host offline). Reconnect a Host on that machine so Heeler cleans up stale entries. |
| **Push Relay** reads **Custom** | Tap it, clear the custom address (App Store and TestFlight builds use Heeler's relay), then toggle **Agent Notifications** off and on. |

After removing and reinstalling Host Helper, Heeler re-registers this device automatically on the Host's next connection ([Updates guide](updates.md)).

</details>
