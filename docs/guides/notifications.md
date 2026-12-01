# Get Agent Notifications and Live Activity

Get a push on your iPhone or iPad when Claude Code, Codex, or another coding Agent needs your answer or finishes a turn, even with Heeler closed, and follow a Host's Agents in a Live Activity on the iPhone Lock Screen.

Your Host sends these, not Heeler running in the background: the Heeler plugin on Herdr TUI, and the Host Helper on Herdr Core, Tmux, and Rex. Each notification is encrypted on the Host, and only your device can read it.

## What sends a notification

| Status | When |
| --- | --- |
| **Blocked** | The Agent is waiting for your answer, such as a permission prompt. |
| **Done** | The Agent finished a turn you haven't looked at yet. On Herdr Core, Tmux, and Rex, opening the Agent in Heeler counts as looking, on that device only. |
| **Error** | On Herdr Core, Tmux, and Rex, the Agent reported an error. It follows the same settings as **Blocked**. |

A notification names the Workspace and the Agent, such as **Heeler · Claude**, above **Blocked — waiting for input**, **Done**, or **Error**. Tap it to open that Agent.

- **Changes only.** A status has to hold for about five seconds before the Host sends it, so a status that flickers sends nothing, and the same status is not sent twice in a row. An Agent that is already Blocked when you turn notifications on notifies the next time it becomes Blocked.
- **While Heeler is open,** iOS shows no notification for it. Heeler shows its own banner at the top of the screen instead, except for the Agent you are looking at.
- **Done is optional.** Each Host has a **Done Notifications** switch. Blocked can't be turned off on its own; turn the Host off instead.

## Live Activity

On iPhone, a Live Activity keeps one Host's Agents on the Lock Screen and in the Dynamic Island while any of them is **Working**, **Blocked**, or **Done**. Idle and Unknown Agents are left out.

- The Lock Screen shows up to two Agents, Blocked first, and counts the rest. The Dynamic Island shows how many Agents are in each status. A Blocked or Error Agent reads **Needs you**. Tap an Agent to open it.
- It starts while Heeler is open. After that, the Host keeps it up to date with Heeler closed, and ends it once no Agent is Working, Blocked, or Done.
- When 15 minutes pass without an update, it reads **May be out of date**.
- iOS ends a Live Activity after eight hours; Heeler starts a new one the next time you open it. If you swipe one away, Heeler starts a new one once that Host's Agents change.

## Where notifications come from

| Host runs | What sends them | Statuses | Live Activity |
| --- | --- | --- | --- |
| Herdr TUI on macOS or Linux | The [Heeler plugin](pairing.md#2-install-the-heeler-plugin), which Herdr runs when an Agent's status changes | Blocked, Done | Yes |
| Herdr desktop (Herdr Core) on macOS or Linux | The [Host Helper](herdr-core.md#host-helper) | Blocked, Error, Done | Yes |
| Tmux on macOS or Linux | The [Host Helper](tmux.md#host-helper) | Blocked, Error, Done | Yes |
| Rex on macOS or Linux | The [Host Helper](rex.md#host-helper) 0.5.14 or newer | Blocked, Error, Done | Yes |
| Native Windows | Nothing yet | None | No |

- **Agents need a status.** On Herdr Core, Tmux, and Rex, an Agent that reads **Unknown** has reported no status, so it sends nothing. Tap **Unknown** to see what that program needs.
- **Tmux.** Claude Code reports its status through [Heeler's hooks](tmux.md#claude-code-hooks), which Agents started from **New Agent** get automatically. The Host Helper reads Codex, Grok Build, OpenCode, Oh My Pi, and Antigravity CLI, and installs Heeler's extension for Pi and Oh My Pi.
- **Rex without the Host Helper.** **Rex In-App Banners** still show Blocked and Error, and Done if you choose, while Heeler is open. See [Foreground alerts](rex.md#foreground-alerts).
- **Native Windows.** Herdr TUI on Windows has no notification registration, and Herdr Core and Rex on Windows have no Host Helper, so Windows Hosts get no notifications, in-app banners, or Live Activity.

## How notifications stay private

- When you turn a Host on, Heeler creates a Notification Key for that Host on your device, keeps it in the Keychain, and copies it to the Host over SSH along with your device's Apple push token.
- The Host encrypts each notification with that key and sends it to Heeler's push relay, which forwards it to Apple's push service (APNs). The relay never receives the key, so it can't read the project, task, Agent, or Host names inside. Your device decrypts the notification before showing it.
- The relay has no accounts, database, or message history. It sees your device's push token, the encrypted notification, your Host's IP address, and when and how often the Host sends. For a Live Activity, the relay and Apple also see the number of Working, Blocked, and Done Agents and the update's timing, which iOS needs to show it.
- A notification your device can't decrypt shows **Agent update** instead of its content.
- Turning a Host off deletes this device's token and key from that Host.

In Heeler, **Settings > Notifications > How notifications stay private** lists what the relay sees and what it can't. The [privacy policy](../../PRIVACY.md#agent-notifications-and-the-push-relay) has the details.

## Set up notifications

### 1. Set up the Host

- **Herdr TUI:** Install the Heeler plugin on the Mac or Linux machine. It needs Herdr 0.7.5 or newer and Node.js 20 or newer. If you [paired the Host](pairing.md) with a Pairing Code from Herdr, it is already installed.

  ```sh
  herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
  ```

- **Herdr Core, Tmux, or Rex:** Install the Host Helper from the Server's page in Heeler, as [Connect Herdr Core](herdr-core.md#host-helper), [Connect Tmux](tmux.md#host-helper), or [Connect Rex](rex.md#host-helper) describes. It needs Node.js 20 or newer, and `systemd` on Linux.
- **Tmux and Claude Code you start yourself:** Also add [Claude Code hooks](tmux.md#claude-code-hooks), so those Agents report a status.

### 2. Allow notifications on this device

1. In Heeler, go to **Settings > Notifications** and tap **Enable Notifications**.
2. Read what the push relay sees, tap **Continue**, and allow notifications when iOS asks.

**It worked if** the row reads **Ready to configure Host notifications** with a check mark, and a **Hosts** section appears below it.

### 3. Turn on each Host

The Host must be connected, because Heeler writes the setting to the Host over SSH.

1. Under **Hosts** in **Settings > Notifications**, turn on the Host's switch. A Host with more than one Server lists each Server on its own row.
2. Tap the Host to turn off **Done Notifications** or to turn on **Live Activity**, which starts off.

**It worked if** the switch stays on and the line under the Host's name lists what is on, such as **Blocked, Done · Live Activity**, with no orange note.

Each iPhone or iPad turns on its Hosts for itself.

## Troubleshooting

**Settings > Notifications** shows what each Host holds for this device. Heeler checks the iOS permission each time you return to it and reads each Host again when it connects, so open Heeler and let the Host connect before you check.

| What you see | What to do |
| --- | --- |
| **Notifications are turned off for Heeler.** | Tap **Open Heeler Settings** and allow notifications. |
| No **Hosts** section | It appears once Apple has registered this device. If the row stays on **Registering with Apple**, check the device's internet connection. After **Could not register for push notifications.**, tap **Try Again**. |
| **The Host is not connected.** or **The Host did not answer in time.** | Open the Host from **Hosts** and wait for it to connect, then come back and tap **Check Again** on the Host's page. A Host that has never connected can't be turned on. |
| **The Heeler plugin is missing or turned off on this Host.** | Install the plugin with the command above, or turn it on from the **Herdr TUI** Server's page, then tap **Check Again**. |
| A **Host Helper:** note | Tap the Host, then **Host Helper** (on Rex, open the Host in **Hosts**, tap its **Rex** Server, then **Host Helper**), and fix the status with the [Host Helper status table](herdr-core.md#2-install-the-helper). |
| Notifications stopped after the Mac restarted (Herdr Core, Tmux, or Rex) | Open Heeler and let the Host connect. After a restart, the Host Helper runs again once Heeler reads it. |
| Notifications stop after you log out of Linux | The Host Helper reads **Linger Off**. Tap **Turn On Linger**. |
| Nothing from Herdr TUI after the Host restarted | The plugin runs inside Herdr, so start Herdr again. |
| No banner while Heeler is open | Heeler shows no banner for the Agent on screen. Other Agents get Heeler's own banner instead of an iOS notification. |
| Notifications arrive silently or only in Notification Center | Check **Settings > Notifications > Heeler** in iOS, including sounds and Scheduled Summary. Heeler's notifications don't break through a Focus, so allow Heeler in any Focus you use. |
| Only Blocked notifications arrive | Turn on **Done Notifications** on the Host's page. |
| An Agent reads **Unknown** | It reports no status, so it sends nothing. On Herdr Core, Tmux, and Rex, tap **Unknown** to see what it needs. |
| No notification for an Agent that was already Blocked | Only a change notifies. The next time it becomes Blocked, it notifies. |
| The Host's switch reads **Off** again | A Host that no longer holds an entry for this device reads **Off**, which can happen after you reinstall Heeler or restore it onto a new device. Turn it on again. With two Hosts in Heeler for the same machine and Server, only the one turned on last stays on: keep one Host and give it [another route](host-routes.md#add-a-route) instead. |
| No Live Activity | Turn on **Live Activity** on the Host's page and allow Live Activities for Heeler in iOS Settings. A line starting **Live Activity:** under the switches says why none is showing. One starts only while Heeler is open, once the Host has a Working, Blocked, or Done Agent. |
| **Agent update** with no details | This device couldn't decrypt it, usually because it no longer holds that Host's Notification Key, as after removing the Host while it was offline. Connect a Host on that machine: when Heeler reads it, it removes this device's entries it can't decrypt. |
| A **Custom Push Relay** is set | Clear it, since App Store and TestFlight builds receive notifications only through Heeler's relay. Then turn the Host off and on. |
| A Windows Host | Notifications aren't available there yet. See [Where notifications come from](#where-notifications-come-from). |

After you remove the Host Helper and install it again, turn the Host back on under **Settings > Notifications** ([Update the Host Helper by hand](updates.md#update-the-host-helper-by-hand)).
