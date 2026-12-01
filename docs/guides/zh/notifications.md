<!-- Translated from docs/guides/notifications.md at d2b10764 -->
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

- **只在状态变化时发送。** 状态需要保持约五秒，Host 才会发送通知，因此来回闪动的状态不会发送，同一状态也不会连续发送两次。开启通知时已处于 Blocked 的 Agent，要等到下一次进入 Blocked 时才会通知。
- **Heeler 打开时，** iOS 不会为它显示通知，而是由 Heeler 在屏幕顶部显示自己的横幅；你正在查看的 Agent 不会显示横幅。
- **Done 可以关闭。** 每台 Host 都有 **Done Notifications** 开关。Blocked 不能单独关闭，如需关闭，请关掉整台 Host 的通知。

## Live Activity

在 iPhone 上，只要某台 Host 有 Agent 处于 **Working**、**Blocked** 或 **Done**，Live Activity 就会把这台 Host 的 Agent 显示在锁屏和灵动岛上。Idle 和 Unknown 的 Agent 不会显示。

- 锁屏最多显示两个 Agent，Blocked 优先，其余的只显示数量。灵动岛显示每种状态各有多少个 Agent。处于 Blocked 或 Error 的 Agent 会显示 **Needs you**。轻点某个 Agent 即可打开它。
- Live Activity 在 Heeler 打开时启动。之后即使关闭 Heeler，Host 也会持续更新它；当没有 Agent 处于 Working、Blocked 或 Done 时，Host 会结束它。
- 超过 15 分钟没有更新时，它会显示 **May be out of date**。
- iOS 会在八小时后结束 Live Activity；下次打开 Heeler 时会启动新的。如果你把它划掉，等到这台 Host 的 Agent 发生变化后，Heeler 才会启动新的。

## 通知从哪里来

| Host 运行的是 | 由谁发送 | 状态 | Live Activity |
| --- | --- | --- | --- |
| macOS 或 Linux 上的 Herdr TUI | [Heeler 插件](pairing.md#2-安装-heeler-插件)，Agent 状态变化时由 Herdr 运行 | Blocked、Done | 支持 |
| macOS 或 Linux 上的 Herdr 桌面端（Herdr Core） | [Host Helper](herdr-core.md#host-helper) | Blocked、Error、Done | 支持 |
| macOS 或 Linux 上的 Tmux | [Host Helper](tmux.md#host-helper) | Blocked、Error、Done | 支持 |
| macOS 或 Linux 上的 Rex | [Host Helper](rex.md#host-helper) 0.5.14 或更新版本 | Blocked、Error、Done | 支持 |
| 原生 Windows | 暂不支持 | 无 | 不支持 |

- **Agent 需要上报状态。** 在 Herdr Core、Tmux 和 Rex 上，显示 **Unknown** 的 Agent 没有上报任何状态，因此不会发送通知。轻点 **Unknown** 可查看该程序需要什么配置。
- **Tmux：** Claude Code 通过 [Heeler 的 hooks](tmux.md#claude-code-hooks) 上报状态，从 **New Agent** 启动的 Agent 会自动带上。Host Helper 会读取 Codex、Grok Build、OpenCode、Oh My Pi 和 Antigravity CLI 的状态，并为 Pi 和 Oh My Pi 安装 Heeler 的扩展。
- **未安装 Host Helper 的 Rex：** Heeler 打开时，**Rex In-App Banners** 仍会显示 Blocked 和 Error 横幅，也可以选择包括 Done。参见[前台提醒](rex.md#前台提醒)。
- **原生 Windows：** Windows 上的 Herdr TUI 不支持通知注册，Windows 上的 Herdr Core 和 Rex 没有 Host Helper，因此 Windows Host 收不到通知、应用内横幅和 Live Activity。

## 通知如何保护隐私

- 开启某台 Host 的通知时，Heeler 会在你的设备上为这台 Host 生成一个 Notification Key，保存在钥匙串（Keychain）中，并通过 SSH 把它连同设备的 Apple 推送令牌一起复制到 Host 上。
- Host 用这个密钥加密每条通知，然后发送给 Heeler 的推送中继，由中继转发给 Apple 推送服务（APNs）。中继从不接收这个密钥，因此无法读取其中的项目、任务、Agent 和 Host 名称。设备会先解密通知，再显示出来。
- 中继没有账号、数据库或消息历史。它能看到设备的推送令牌、加密后的通知、Host 的 IP 地址，以及 Host 发送的时间和频率。对于 Live Activity，中继和 Apple 还能看到处于 Working、Blocked 和 Done 的 Agent 数量以及更新时间，这是 iOS 显示它所必需的。
- 设备无法解密的通知会显示 **Agent update**，而不显示其内容。
- 关闭某台 Host 的通知时，会从这台 Host 上删除本设备的推送令牌和密钥。

在 Heeler 中，**Settings > Notifications > How notifications stay private** 列出了中继能看到和看不到的内容。详情请参阅[隐私政策](../../../PRIVACY.md#agent-notifications-and-the-push-relay)。

## 开启通知

### 1. 配置 Host

- **Herdr TUI：** 在 Mac 或 Linux 机器上安装 Heeler 插件。它需要 Herdr 0.7.5 或更新版本，以及 Node.js 20 或更新版本。如果你用 Herdr 显示的配对码[配对了这台 Host](pairing.md)，插件已经装好了。

  ```sh
  herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
  ```

- **Herdr Core、Tmux 或 Rex：** 在 Heeler 中从该 Server 的页面安装 Host Helper，步骤见[连接 Herdr Core](herdr-core.md#host-helper)、[连接 Tmux](tmux.md#host-helper) 或[连接 Rex](rex.md#host-helper)。它需要 Node.js 20 或更新版本，Linux 上还需要 `systemd`。
- **在 Tmux 中自行启动的 Claude Code：** 还需添加 [Claude Code hooks](tmux.md#claude-code-hooks)，这些 Agent 才会上报状态。

### 2. 在这台设备上允许通知

1. 在 Heeler 中前往 **Settings > Notifications**，轻点 **Enable Notifications**。
2. 阅读推送中继能看到的内容，轻点 **Continue**，并在 iOS 询问时允许通知。

**成功的标志是**该行显示 **Ready to configure Host notifications** 和一个对勾，并且下方出现 **Hosts** 部分。

### 3. 逐台开启 Host

Host 必须处于已连接状态，因为 Heeler 要通过 SSH 把设置写入 Host。

1. 在 **Settings > Notifications** 的 **Hosts** 下，打开该 Host 的开关。有多个 Server 的 Host 会为每个 Server 单独列出一行。
2. 轻点该 Host，可以关闭 **Done Notifications** 或开启 **Live Activity**（默认关闭）。

**成功的标志是**开关保持开启，Host 名称下方列出已开启的内容（例如 **Blocked, Done · Live Activity**），且没有橙色提示。

每台 iPhone 或 iPad 需要各自开启 Host。

## 故障排查

**Settings > Notifications** 显示的是每台 Host 为这台设备保存的设置。每次回到 Heeler 时，它都会重新检查 iOS 通知权限，并在每台 Host 连接时重新读取，因此请先打开 Heeler、等 Host 连接后再检查。

| 现象 | 处理方法 |
| --- | --- |
| **Notifications are turned off for Heeler.** | 轻点 **Open Heeler Settings** 并允许通知。 |
| 没有 **Hosts** 部分 | Apple 完成这台设备的注册后才会出现。如果一直显示 **Registering with Apple**，请检查设备的网络连接。如果显示 **Could not register for push notifications.**，请轻点 **Try Again**。 |
| **The Host is not connected.** 或 **The Host did not answer in time.** | 在 **Hosts** 中打开该 Host 并等待连接，然后回来在该 Host 的页面上轻点 **Check Again**。从未连接过的 Host 无法开启通知。 |
| **The Heeler plugin is missing or turned off on this Host.** | 用上面的命令安装插件，或在 **Herdr TUI** Server 的页面上开启它，然后轻点 **Check Again**。 |
| 出现 **Host Helper:** 提示 | 轻点该 Host，再轻点 **Host Helper**（Rex 上请在 **Hosts** 中打开该 Host，轻点它的 **Rex** Server，再轻点 **Host Helper**），并对照 [Host Helper 状态表](herdr-core.md#2-安装-helper)处理。 |
| Mac 重启后不再收到通知（Herdr Core、Tmux 或 Rex） | 打开 Heeler 并等 Host 连接。重启后，Host Helper 要在 Heeler 读取它之后才会重新运行。 |
| 注销 Linux 后不再收到通知 | Host Helper 显示 **Linger Off**。轻点 **Turn On Linger**。 |
| Host 重启后收不到 Herdr TUI 的通知 | 插件在 Herdr 内部运行，请重新启动 Herdr。 |
| Heeler 打开时没有横幅 | 正在查看的 Agent 不显示横幅。其他 Agent 会显示 Heeler 自己的横幅，而不是 iOS 通知。 |
| 通知没有声音，或只出现在通知中心 | 检查 iOS 的 **Settings > Notifications > Heeler**（设置 > 通知 > Heeler），包括声音和定时推送摘要。Heeler 的通知不会突破专注模式，请在你使用的专注模式中允许 Heeler。 |
| 只收到 Blocked 通知 | 在该 Host 的页面上开启 **Done Notifications**。 |
| Agent 显示 **Unknown** | 它没有上报状态，因此不会发送通知。在 Herdr Core、Tmux 和 Rex 上，轻点 **Unknown** 查看需要什么配置。 |
| 已处于 Blocked 的 Agent 没有通知 | 只有状态变化才会通知。它下一次进入 Blocked 时会通知。 |
| Host 的开关又变回 **Off** | Host 上不再有这台设备的记录时就会显示 **Off**，重新安装 Heeler 或把它恢复到新设备后可能出现这种情况。请重新打开开关。如果 Heeler 中有两台 Host 指向同一台机器的同一个 Server，只有最后开启的那台会保持开启：请只保留一台 Host，并为它添加[另一条路由](host-routes.md#添加路由)。 |
| 没有 Live Activity | 在该 Host 的页面上开启 **Live Activity**，并在 iOS 设置中允许 Heeler 使用实时活动。开关下方以 **Live Activity:** 开头的一行会说明原因。它只会在 Heeler 打开、且这台 Host 有处于 Working、Blocked 或 Done 的 Agent 时启动。 |
| 显示 **Agent update** 而没有详情 | 这台设备无法解密它，通常是因为设备上已没有这台 Host 的 Notification Key，例如在 Host 离线时从 Heeler 中移除了这台 Host。连接这台机器上的一台 Host：Heeler 读取它时，会删除本设备无法解密的记录。 |
| 设置了 **Custom Push Relay** | 请清空它，App Store 和 TestFlight 版本只能通过 Heeler 的中继接收通知。然后关闭再打开该 Host 的开关。 |
| Windows Host | 暂不支持通知，参见[通知从哪里来](#通知从哪里来)。 |

移除并重新安装 Host Helper 后，请在 **Settings > Notifications** 中重新开启该 Host（[手动更新 Host Helper](updates.md#手动更新-host-helper)）。
