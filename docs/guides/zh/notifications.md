<!-- Translated from docs/guides/notifications.md at 8c846315 -->
# 接收 Agent 通知与 Live Activity

当 Claude Code、Codex 或其他编程 Agent 等待你回答或完成一轮对话时，即使 Heeler 已关闭，iPhone 或 iPad 也能收到推送；在 iPhone 锁屏上，还可以通过 Live Activity（实时活动）随时查看某台 Host 上的 Agent。

这些通知由你的 Host 发送，而不是靠 Heeler 在后台运行：Herdr TUI 上由 Heeler 插件发送，Herdr Core、Tmux 和 Rex 上由 Host Helper 发送。每条通知都在 Host 上加密，只有你的设备能读取。

## 哪些状态会发送通知

| 状态 | 何时发送 |
| --- | --- |
| **Blocked** | Agent 正在等待你的回答，例如权限确认。 |
| **Done** | Agent 完成了一轮你还没看过的对话。在 Herdr Core、Tmux 和 Rex 上，在 Heeler 中打开该 Agent 即算看过，且只对这台设备有效。 |
| **Error** | 在 Herdr Core、Tmux 和 Rex 上，Agent 报告了错误。它与 **Blocked** 使用相同的设置。 |

通知会显示 Workspace 和 Agent，例如 **Heeler · Claude**，下方是 **Blocked — waiting for input**、**Done** 或 **Error**。轻点通知即可打开对应的 Agent。

- **直接在通知上操作。** **Blocked** 通知提供 **Approve** 和 **Deny**，**Done** 通知提供 **Reply**，可输入一行文字。每个操作都会先要求解锁，然后在 Heeler 中打开对应的 Agent。**Approve** 和 **Deny** 会直接进入该 Agent，让你在它的 Blocked 卡片上回答。**Reply** 会把你的文字留在该 Agent 的草稿中，等你发送；在你发送之前，不会有任何内容送达 Agent。Heeler 在你的设备上解密通知之后才添加这些按钮，因此中继服务器仍然什么都看不到。
- **只在状态变化时发送。** 状态需要保持约五秒，Host 才会发送通知，因此来回闪动的状态不会发送，同一状态也不会连续发送两次。开启通知时已处于 Blocked 的 Agent，要等到下一次进入 Blocked 时才会通知。
- **Heeler 打开时，** iOS 不会为它显示通知，而是由 Heeler 在屏幕顶部显示自己的横幅；你正在查看的 Agent 不会显示横幅。想保留横幅但不要提示音，在 **Settings > Notifications** 中关闭 **In-App Banner Sound**。
- **Done 可以关闭。** 在 **Settings > Notifications** 的 **Notify Me When** 下关闭 **Done**，所有 Host 就只发送 Blocked 和 Error。Blocked 和 Error 不能单独关闭，如需关闭，请关掉整台 Host。
- **Herdr TUI 可以显示更多细节。** 有 Herdr TUI Host 时，**Settings > Notifications** 中还会出现 **Detailed Alerts**：打开后，装有最新 Heeler 插件的 Herdr TUI Host 发来的通知还会写明标签页和启动目录，例如 **Done · Claude in ~/project**。

## Live Activity

在 iPhone 上，只要某台 Host 有 Agent 处于 **Working**、**Blocked** 或 **Done**，Live Activity 就会把这台 Host 的 Agent 显示在锁屏和灵动岛上。Idle 和 Unknown 的 Agent 不会显示。

- 锁屏最多显示两个 Agent，Blocked 优先，其余的只显示数量。灵动岛显示每种状态各有多少个 Agent。处于 Blocked 或 Error 的 Agent 会显示 **Needs you**。轻点某个 Agent 即可打开它。
- Live Activity 在 Heeler 打开时启动。之后即使关闭 Heeler，Host 也会持续更新它；当没有 Agent 处于 Working、Blocked 或 Done 时，Host 会结束它。
- 超过 15 分钟没有更新时，它会显示 **May be out of date**。
- iOS 会在八小时后结束 Live Activity；下次打开 Heeler 时会启动新的。如果你把它划掉，等到这台 Host 的 Agent 发生变化后，Heeler 才会启动新的。

## 通知从哪里来

| Host 运行的是 | 由谁发送 | 状态 | Live Activity |
| --- | --- | --- | --- |
| macOS 或 Linux 上的 Herdr TUI | [Heeler 插件](herdr-tui.md#heeler-插件)，Agent 状态变化时由 Herdr 运行 | Blocked、Done | 支持 |
| macOS 或 Linux 上的 Herdr 桌面端（Herdr Core） | [Host Helper](herdr-core.md#host-helper) | Blocked、Error、Done | 支持 |
| macOS 或 Linux 上的 Tmux | [Host Helper](tmux.md#host-helper) | Blocked、Error、Done | 支持 |
| macOS 或 Linux 上的 Rex | [Host Helper](rex.md#host-helper) 0.5.14 或更新版本 | Blocked、Error、Done | 支持 |
| 原生 Windows | 暂不支持 | 无 | 不支持 |

- **Agent 需要上报状态。** 在 Herdr Core、Tmux 和 Rex 上，显示 **Unknown** 的 Agent 没有上报任何状态，因此不会发送通知。轻点 **Unknown** 可查看该程序需要什么配置。
- **Tmux：** Claude Code 通过 [Heeler 的 hooks](tmux.md#claude-code-hooks) 上报状态，从 **New Agent** 启动的 Agent 会自动带上。Host Helper 会读取 Codex、Grok Build、OpenCode、Oh My Pi 和 Antigravity CLI 的状态，并为 Pi 和 Oh My Pi 安装 Heeler 的扩展。
- **未安装 Host Helper 的 Rex：** 已开启的 Rex Host 在 Heeler 打开时仍会以横幅显示 Blocked 和 Error，开启了 Done 时也包括 Done。它在 **Hosts** 中显示 **Only while Heeler is open**。参见[前台提醒](rex.md#前台提醒)。
- **原生 Windows：** Windows 上的 Herdr TUI 不支持通知注册，Windows 上的 Herdr Core 和 Rex 没有 Host Helper，因此 Windows Host 收不到通知、应用内横幅和 Live Activity。

## 通知如何保护隐私

- 你添加的每台 Host 都默认开启，除非你关掉它。对每台开启的 Host，Heeler 会在你的设备上为它生成一个 Notification Key，保存在钥匙串（Keychain）中，并通过 SSH 把它连同设备的 Apple 推送令牌一起复制到 Host 上。
- Host 用这个密钥加密每条通知，然后发送给 Heeler 的推送中继，由中继转发给 Apple 推送服务（APNs）。中继从不接收这个密钥，因此无法读取其中的项目、任务、Agent 和 Host 名称。设备会先解密通知，再显示出来。
- 中继没有账号、数据库或消息历史。它能看到设备的推送令牌、加密后的通知、Host 的 IP 地址，以及 Host 发送的时间和频率。对于 Live Activity，中继和 Apple 还能看到处于 Working、Blocked 和 Done 的 Agent 数量以及更新时间，这是 iOS 显示它所必需的。
- 设备无法解密的通知会显示 **Agent update**，而不显示其内容。
- 关闭某台 Host，或关闭 **Agent Notifications** 后，Heeler 一连上这台 Host 就会删除其中本设备的推送令牌和密钥。

在 Heeler 中，**Settings > Notifications > How notifications stay private** 列出了中继能看到和看不到的内容。详情请参阅[隐私政策](../../../PRIVACY.md#agent-notifications-and-the-push-relay)。

## 开启通知

### 1. 配置 Host

- **Herdr TUI：** 在 Mac 或 Linux 机器上安装 Heeler 插件。它需要 Herdr 0.7.5 或更新版本，以及 Node.js 20 或更新版本。如果你用 Herdr 显示的配对码[配对了这台 Host](pairing.md)，插件已经装好了。

  ```sh
  herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
  ```

- **Herdr Core、Tmux 或 Rex：** 在 Heeler 中从该 Server 的页面安装 Host Helper，步骤见[连接 Herdr Core](herdr-core.md#host-helper)、[连接 Tmux](tmux.md#host-helper) 或[连接 Rex](rex.md#host-helper)。它需要 Node.js 20 或更新版本，Linux 上还需要 `systemd`。
- **在 Tmux 中自行启动的 Claude Code：** 还需添加 [Claude Code hooks](tmux.md#claude-code-hooks)，这些 Agent 才会上报状态。

### 2. 在这台设备上开启通知

1. 在 Heeler 中前往 **Settings > Notifications**，打开 **Agent Notifications**。
2. 阅读推送中继能看到的内容，轻点 **Continue**，并在 iOS 询问时允许通知。
3. 在 **Notify Me When** 下选择 **Done** 是否也通知。**Blocked or Error** 始终通知。需要锁定屏幕上的实时活动时，打开 **Live Activity**。

**成功的标志是**开关保持开启、下方没有提示信息，并且 **Hosts** 显示已开启的 Host 数，例如 **3 of 4**。

这些设置对所有 Host 生效。每台 iPhone 或 iPad 各自保存自己的设置。

### 3. 检查 Host

你添加的每台 Host 都默认开启。Heeler 会在每台 Host 下次连接时通过 SSH 写入设置，所以请打开 Heeler，等 Host 连接上。

1. 在 **Settings > Notifications** 中轻点 **Hosts**。每台机器只有一个开关，不管它运行几个 Server。
2. 关闭不想接收通知的 Host。
3. 如果 **Needs Setup** 下列出了某台 Host，轻点它并按提示处理，例如安装 Host Helper。

**成功的标志是** Host 名称下方列出发送通知的 Server（例如 **Herdr TUI and Rex**），且没有橙色标记。

## 故障排查

**Settings > Notifications > Hosts** 显示的是每台 Host 上次连接时为这台设备保存的设置。每次回到 Heeler 时，它都会重新检查 iOS 通知权限，并在每台 Host 连接时重新读取，因此请先打开 Heeler、等 Host 连接后再检查。

| 现象 | 处理方法 |
| --- | --- |
| **Notifications are turned off for Heeler.** | 轻点 **Open Heeler Settings** 并允许通知。 |
| 一直显示 **Registering with Apple** | 请检查设备的网络连接。如果显示 **Could not register for push notifications.**，请轻点 **Try Again**。 |
| Host 下方显示 **Applies when connected** | 你修改设置后 Heeler 还没连上这台 Host。在 **Hosts** 中打开该 Host，等它连接。 |
| **The Heeler plugin is missing or turned off on this Host.** | 用上面的命令安装插件，或在 **Herdr TUI** Server 的页面上开启它，然后重新打开 **Settings > Notifications > Hosts**。 |
| **Needs Setup** 下的 Host 提到 Host Helper | 轻点它打开 Host Helper，并对照 [Host Helper 状态表](herdr-core.md#2-安装-helper)处理。 |
| Mac 重启后不再收到通知（Herdr Core、Tmux 或 Rex） | 打开 Heeler 并等 Host 连接。重启后，Host Helper 要在 Heeler 读取它之后才会重新运行。 |
| 注销 Linux 后不再收到通知 | Host Helper 显示 **Linger Off**。轻点 **Turn On Linger**。 |
| Host 重启后收不到 Herdr TUI 的通知 | 插件在 Herdr 内部运行，请重新启动 Herdr。 |
| Heeler 打开时没有横幅 | 正在查看的 Agent 不显示横幅。其他 Agent 会显示 Heeler 自己的横幅，而不是 iOS 通知。 |
| 通知没有声音，或只出现在通知中心 | 检查 iOS 的 **Settings > Notifications > Heeler**（设置 > 通知 > Heeler），包括声音和定时推送摘要。Heeler 的通知不会突破专注模式，请在你使用的专注模式中允许 Heeler。 |
| 只收到 Blocked 通知 | 在 **Notify Me When** 下打开 **Done**。 |
| 已打开 **Detailed Alerts**，但通知没有变化 | 只有装有最新 Heeler 插件的 Herdr TUI Host 才会发送标签页和目录：请[更新插件](updates.md#在-heeler-中更新)。 |
| Agent 显示 **Unknown** | 它没有上报状态，因此不会发送通知。在 Herdr Core、Tmux 和 Rex 上，轻点 **Unknown** 查看需要什么配置。 |
| 已处于 Blocked 的 Agent 没有通知 | 只有状态变化才会通知。它下一次进入 Blocked 时会通知。 |
| Heeler 中有两台 Host 指向同一台机器的同一个 Server | 只有其中一台能保存这台设备的记录。请只保留一台 Host，并为它添加[另一条路由](host-routes.md#添加路由)。 |
| 没有 Live Activity | 在 **Settings > Notifications** 中打开 **Live Activity**，并在 iOS 设置中允许 Heeler 使用实时活动。它只会在 Heeler 打开、且某台已开启的 Host 有处于 Working、Blocked 或 Done 的 Agent 时启动。 |
| 显示 **Agent update** 而没有详情 | 这台设备无法解密它，通常是因为设备上已没有这台 Host 的 Notification Key，例如在 Host 离线时从 Heeler 中移除了这台 Host。连接这台机器上的一台 Host：Heeler 读取它时，会删除本设备无法解密的记录。 |
| **Push Relay** 显示 **Custom** | 轻点它并清空地址，App Store 和 TestFlight 版本只能通过 Heeler 的中继接收通知。然后关闭再打开 **Agent Notifications**。 |
| Windows Host | 暂不支持通知，参见[通知从哪里来](#通知从哪里来)。 |

移除并重新安装 Host Helper 后，Heeler 会在这台 Host 下次连接时重新为本设备注册（[手动更新 Host Helper](updates.md#手动更新-host-helper)）。
