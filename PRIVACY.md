# Privacy Policy

_Last updated: December 29, 2026._

Heeler is a native iOS console for [herdr](https://herdr.dev). It connects to
machines you control ("Hosts") over SSH. Heeler has no user accounts,
advertising, analytics, or tracking. Your SSH credentials, terminal output,
prompts, files, and live agent sessions do not pass through a service operated
by Heeler's developer.

Agent Notifications use the limited-purpose Push Relay described below.
Optional Overlay Networks use the Tailscale, ZeroTier, EasyTier, or tailcat
services you choose, and optional Voice Input either turns speech into text
on your device or sends recordings to the speech service you choose, as
described below.

## Data stored on your device and Hosts

- **SSH credentials.** The Device Key's private half is generated on your
  device, remains in the iOS Keychain, and never leaves the device. Host
  fingerprints are stored locally. A saved Host password is also stored in the
  Keychain.
- **Notification Keys.** A separate Notification Key is generated on your
  device for each Host. It is stored in the shared Keychain and mirrored in the
  app's shared container so Live Activities can be decrypted while the device
  is locked. The mirror is protected until first unlock and excluded from
  backups. Heeler copies the key over SSH to the corresponding Host so the
  herdr plugin or the Host Helper, whichever sends that Host's notifications,
  can encrypt them. The Push Relay never receives this key.
- **Approval Keys.** If you pair a tool on a Host for approvals, a separate key
  for it is generated in your device's Secure Enclave, and never leaves the
  device. The Host only gets its public half. Using it needs Face ID or Touch ID
  each time. Requests and answers travel over SSH. If Agent Notifications are on,
  an encrypted notification can say that a request waits, but not what it asks.
- **Host list and settings.** Your Hosts and Heeler settings are stored locally.
  Each Host stores its own notification registration and delivery preferences.
- **Live agent activity.** Terminal output, prompts, and pane contents travel
  only over the SSH connection between your device and your Host, which is
  encrypted end to end even when an Overlay Network carries it. The limited
  notification data described below takes a separate route, and so does a
  Voice Input recording sent to a speech service, which goes there before its
  text reaches the draft.
- **Changes.** For each Agent with a working directory whose row the
  Agents list shows, Heeler asks git on your Host for the Checkout's branch
  or detached commit, its upstream branch and how many commits it is ahead
  of and behind that branch, its latest commit's subject and time, and its
  changed file names and line counts: when the row first shows, when the
  Agent stops working while a row shows it (or when a row next shows it),
  and when you open Changes. Changes also asks for file contents and diffs
  as you open them. They travel only over the SSH connection between
  your device and your Host, and Heeler keeps them in memory while the
  Agent stays in the list and does not save them.
- **Chat.** When you show Chat for a Claude Code, Codex, Pi, Oh My Pi, Grok
  Build, OpenCode, Antigravity CLI, Droid, Amp or Devin CLI agent, Heeler
  reads the conversation that agent's own program records on your Host: the
  transcript file Claude Code, Codex, Pi, Oh My Pi, Grok Build 1.x and Droid
  write, and the `transcript_full.jsonl` Antigravity CLI writes for each
  conversation in its data folder, `~/.gemini/antigravity-cli` by default.
  For OpenCode and Grok Build 2.0, Heeler runs a short read-only query on
  your Host, with the sqlite3 or python3 already there or, on a Windows Host,
  the SQLite library that is part of Windows, that reads only the
  conversation Chat shows from that program's database. It never reads the
  program's settings or credentials and never changes the database.
  For Devin CLI, Heeler runs a read-only query
  of Devin's own database with the python3 already there. For Amp, a Heeler
  plugin that you choose to install on the Host gives Heeler the thread open
  in that terminal, through a socket on the Host that only your account can
  use. On a Windows Host, Heeler finds a Droid agent's conversation by
  searching Droid's own log and session files, in the `.factory` folder in
  your home folder. The search runs on the Host, and only the session's ID,
  its transcript's path and the Droid process's ID and start time come back
  to your device. Through herdr Heeler also reads the agent's screen, to
  check its input box before sending a message and to show a dialog the
  agent is waiting on. Both travel only over the direct SSH connection
  between your device and your Host, and Heeler never changes or deletes the
  transcript. Heeler saves the conversation it has read, without tool
  output, in a cache on your device. The cache uses iOS Complete file
  protection, so it cannot be read while the device is locked, is excluded
  from backups, holds at most 300 MB, and drops a conversation not opened
  for 30 days. For Grok Build, right after you send
  from Chat, Heeler reads the lines Grok Build added to the
  `prompt_history.jsonl` it keeps for the agent's working folder, to check
  which session recorded your message. Those lines can include prompts from
  other Grok Build sessions in the same folder; Heeler compares and discards
  them, without storing or showing them. For Antigravity CLI, after you send
  from Chat, Heeler reads up to 64 KiB of the lines Antigravity CLI added to
  the `history.jsonl` in its data folder, to check which conversation
  recorded your message. Every Antigravity CLI using that data folder writes
  its prompts there, so those lines can include prompts from your other
  Antigravity CLI conversations, in any working folder; Heeler compares and
  discards them, without storing or showing them.
- **Files.** When you open Files from an Agent, Heeler lists the folders you
  browse on your Host and reads the files you open, through the SFTP of the
  same SSH connection. It never changes, creates or deletes anything on the
  Host. Text is read up to 1 MB at a time. An image, video, sound or
  document you open, a text file read whole, and any file you share or save
  is copied to a cache on your device, as is an image or video from your
  Host that Chat shows or plays, so it opens again without downloading. The
  cache cannot be read while the device is locked, is excluded from backups,
  holds at most 500 MB, and drops a file not opened for 7 days. Closing an
  Agent in Heeler, or removing its saved Chat, deletes the files opened from
  it, unless another Agent opened them too. A file that changed on your Host
  downloads again. A file you share or save goes where
  you send it, and that copy is no longer Heeler's to delete.

- **Overlay Networks.** Network settings are stored locally. Tailscale auth
  keys, EasyTier network secrets, tailcat addresses, and the device's
  ZeroTier identity are stored in the Keychain. Tailscale's node state is
  stored in the app's container, protected until first unlock and excluded
  from backups.
  Deleting a network deletes its secrets and state; the ZeroTier identity
  goes with the last ZeroTier network.
- **Voice Input.** The service you choose, On Device's language, and their
  settings are stored locally. Its API key is stored in the Keychain on this device only. A
  Custom URL's key is tied to that URL, so changing the URL deletes it.
- **Diagnostics.** Settings › Diagnostics holds a redacted log of recent SSH
  events and your Hosts' recent round-trip times, both in memory until Heeler
  quits, and saves the MetricKit reports iOS delivers about Heeler. A
  round-trip sample is a time, a number of milliseconds, the kind of link
  (direct, overlay, or jump host) and whether Heeler had just launched or
  resumed; it names no Host, address, or user. Host names, IP addresses, user
  names, paths, commands, and credentials are redacted from the SSH events
  and MetricKit reports before they are stored. None of this is sent anywhere
  unless you export the report and share it yourself.

## Crash reports through Apple

Heeler includes no crash-reporting or analytics service. If you run a
TestFlight build, or an App Store build with "Share With App Developers" turned
on in iOS, Apple can send the developer crash logs and usage metrics. A crash
log holds the device model, the iOS and Heeler versions, the time, the
program's call stack, and an identifier Apple assigns that does not name you.
It does not hold your conversations, files, Hosts, or credentials. This data
comes from Apple, under Apple's terms, not from a service in the app.

## Overlay Networks

Overlay Networks are optional. When you add a Tailscale, ZeroTier, or
EasyTier network, or a tailcat tunnel, Heeler runs that network's software
inside the app to reach your Hosts. Heeler's developer operates none of these services. The
providers, the servers you choose, and the third-party servers named below
handle this data under their own privacy terms. SSH still encrypts everything
between your device and your Host, so these services and any relays see
encrypted packets and network metadata, never terminal content or SSH
credentials.

- **Tailscale.** Heeler signs in to the coordination server (Tailscale's by
  default, or one you enter, such as Headscale) and registers this device
  with its device name, keys, and network addresses. While connected, the
  device keeps a connection to a nearby DERP relay (Tailscale's, or those
  your server lists), which learns its IP address. Traffic passes through a
  relay until a direct path works, or when none does. Tailscale's log upload
  is turned off.
- **ZeroTier.** Heeler contacts ZeroTier's root servers (including for a
  network with custom roots), any custom roots or moons a network names, and
  the network's controller, such as ZeroTier Central. They learn the device's
  ZeroTier node ID, the networks it joins, and its public IP address and
  port. One ZeroTier node serves every ZeroTier network in Heeler, so each
  set of roots may also learn which ZeroTier addresses the device looks up on
  the others. To allow direct connections, the node may ask your local router
  to open a port mapping (UPnP or NAT-PMP).
- **EasyTier.** Heeler connects to the peers you enter or, for a Config
  Server network, to that server and the peers it assigns. A Config Server
  knows the network secrets and receives this device's machine ID, device
  name, and the state of its networks; entering only a user name uses
  EasyTier's public server at `config-server.easytier.cn`. Members of the
  network learn this device's name and IP addresses. To find direct paths,
  EasyTier also queries public STUN servers, EasyTier's own and third-party
  ones such as Xiaomi's, Bilibili's, Cloudflare's, and Twilio's, which learn
  the device's public IP address.
- **tailcat.** A tailcat address holds everything needed to reach the machine
  that printed it, so Heeler signs in to no service and registers this device
  with none. For an address that names a relay region, Heeler fetches the
  list of relays from `tailcat.dev`, which Tailscale operates, and connects
  to a relay there; an address that names its own relay uses only that one.
  The relay learns the device's IP address and the tunnel's public keys.
  Traffic passes through the relay until a direct path works, or when none
  does. tailcat uploads no logs.

Deleting a network or signing out of Tailscale in Heeler does not remove the
device from the provider. Remove it in the provider's admin console, or ask
the server's operator. Deleting a tailcat tunnel removes its address from
this device only: the address keeps working for anyone who has it until the
machine's key is replaced.

## Voice Input

Voice Input is optional and stays off until you choose On Device, or a speech
service in Settings with your own API key and your agreement to send
recordings there. Heeler's developer operates none of these services and
receives no recordings, text, or keys.

With On Device, available from iOS 26, Apple's dictation model on your device
turns speech into text as you speak, using the Keywords you enter as hints.
Nothing is uploaded. Heeler downloads the language's model from Apple when you
ask in Settings.

With a speech service, when you tap the microphone in the Composer, Heeler
records until you tap again, for at most two minutes, and uploads the
recording over HTTPS (a secure WebSocket for Volcengine) to the
service you chose: OpenAI (`api.openai.com`), DeepInfra (`api.deepinfra.com`),
ElevenLabs (`api.elevenlabs.io`), SiliconFlow (`api.siliconflow.cn`),
Volcengine (`openspeech.bytedance.com`), or a Custom URL you enter. With
Volcengine's **As You Speak**, the default, Heeler sends the audio while you
speak and shows its text as it arrives; if that connection fails, it sends the
whole recording to Volcengine once you stop. The upload
carries the audio, the model name, your API key, any language hints you select,
and any Custom request fields you configure. OpenAI, DeepInfra, SiliconFlow,
and Custom also receive the Keywords and Prompt you enter in Settings.
ElevenLabs receives the Keywords only while **Send Keywords** is on, and
never the Prompt. Volcengine receives the Keywords, never the Prompt.
Heeler puts the returned text in your Composer draft. You choose when to send
it to your Agent. The service processes the
recording, and bills your key, under its own privacy terms. A Custom URL sends
the recording wherever that URL points, under the terms of whoever runs it.
Heeler refuses redirects, so a recording never goes to a different host from
the one you agreed to.

While Heeler records, the audio is kept in memory only, never in a file. It
stays there until its text arrives or you dismiss it; after a failed upload it
is kept so you can retry. It is never saved or backed up.

## Agent Notifications and the Push Relay

Agent Notifications can tell you when an agent is blocked or done while Heeler
is backgrounded or closed. Apple Push Notification service (APNs) requires an
Apple credential authorized for this app's bundle ID, so the App Store build
uses an open-source push relay hosted by the developer at
`https://heeler-apns.bybee.dev`.

The relay has no accounts, database, durable queue, retry queue, or message
history. A Host encrypts the notification details with its Notification Key,
then the relay signs and forwards the push request to APNs without receiving
the key needed to decrypt those details.

### Data processed by the Push Relay

For every notification request, the relay processes:

- the Apple push token needed to address your device;
- the encrypted notification envelope (ciphertext);
- the Host's source IP address;
- request timing, frequency, and size; and
- the APNs environment and limited delivery-routing values.

For a Live Activity update, APNs must also receive the following values in
cleartext so iOS can update or end the activity without launching Heeler:

- aggregate counts of agents that are working, blocked, or done;
- the update or end event, delivery priority, and event timestamp; and
- when present, stale and dismissal timestamps.

These values describe the activity update but do not identify an individual
agent. Project names, task titles, tab labels, launch directories, agent types
and names, Host names, pane IDs, and per-agent details remain inside the
encrypted envelope. The relay and APNs
do not receive the Notification Key used to decrypt that envelope.

The herdr plugin also puts the Agent's tab label and launch directory in the
Agent Notification envelope, with the Host user's home shortened to `~`. Heeler shows them only when the user turns on Detailed Alerts
in Settings › Notifications. The setting is stored on the device and is off by default.

If a notification cannot be decrypted, Heeler shows a generic fallback instead
of displaying unverified content.

### Purpose, retention, and service providers

The developer-hosted relay uses this data only to validate requests, limit
abuse, and deliver notifications to APNs. It does not use the data for
advertising, analytics, tracking, profiling, or sale.

The relay code does not write device tokens, notification bodies, ciphertext,
or request history to application-managed durable storage. Source IP addresses
and Apple push tokens are used in volatile, per-instance memory for one-minute
rate-limit windows. This memory is not a durable user record and is discarded
when the worker instance is recycled.

The relay is hosted on Cloudflare Workers, and notifications are delivered by
Apple APNs. Cloudflare and Apple may process network and delivery metadata as
infrastructure providers under their published privacy terms. Service providers
processing data on Heeler's behalf are required to protect it consistently with
this policy and applicable law. Heeler uses them only for infrastructure and
push delivery.

- [Cloudflare Privacy Policy](https://www.cloudflare.com/privacypolicy/)
- [Apple Privacy Policy](https://www.apple.com/legal/privacy/)

## Your choices and deletion

Agent Notifications and Live Activities are optional.

- You can decline or revoke notification and Live Activity permissions in iOS
  Settings.
- While Agent Notifications is on, Heeler registers this device on every Host
  you add. Turning a Host off in Settings › Notifications › Hosts, or turning
  Agent Notifications off, removes this device's Notification Registration from
  that Host the next time Heeler connects to it.
- Removing a Host's Notification Registration deletes this device's token and
  Notification Key from that Host, then removes the local per-Host Notification
  Key record.
- Removing a Host from Heeler deletes its local Host record, any saved Host
  password, its cached Chat conversations, and the files cached from it.
- Settings shows the size of the Chat cache, and Clear Chat Cache deletes it
  along with the files cached from your Hosts. It shows the size of those
  files too, and Clear Downloaded Files deletes only them.
- Remove Key in Settings › Voice Input deletes that service's API key and
  your agreement to send it recordings. You can also turn Voice Input off, or
  revoke microphone access in iOS Settings.

Heeler has no developer-operated account or user-content database, so there is
normally no server-side profile or content for the developer to retrieve or
delete. For a privacy or deletion request, open a content-free issue in the
[project issue tracker](https://github.com/ZingerLittleBee/Heeler/issues/new)
and ask for a private follow-up channel. Do not put credentials, tokens, Host
details, or other sensitive information in a public issue.

## Custom relay URL

The herdr plugin, the Host Helper and Heeler accept a custom push relay base
URL, so you can run your own relay instead of the developer-hosted one. The
relay source is public so its behavior can be inspected.

A custom relay only works with an app you build and sign yourself. It must use
APNs credentials authorized for that app's bundle ID. Only the developer-hosted
relay is configured to deliver notifications to this App Store or TestFlight
build.

## Contact

For questions about this policy, use the
[project issue tracker](https://github.com/ZingerLittleBee/Heeler/issues) and do
not include sensitive information.
