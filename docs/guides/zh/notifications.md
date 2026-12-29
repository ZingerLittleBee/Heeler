<!-- Translated from docs/guides/notifications.md at 7d8fe70b9 -->
# 接收 Agent 通知与 Live Activity

当 Agent 进入 **Blocked**、**Error** 或 **Done** 时，即使 Heeler 已关闭，iPhone 或 iPad 也能收到端到端加密推送，并在锁屏的 Live Activity 上追踪活跃 Agent。由 macOS 或 Linux Host 发送（原生 Windows 暂不支持）。

## 开启通知

### 1. 配置 Host

- **Herdr TUI：** 安装 [Heeler 插件](herdr-tui.md#heeler-插件)（需要 Herdr TUI 0.7.5+，Host 上还需 Node.js 20+ 与 `npm`）。在 **Hosts** 中打开该 Host，进入它的 **Herdr TUI** Server，轻点 **Heeler Plugin > Install Plugin**。如果你是[通过 Herdr TUI 插件扫码配对](pairing.md#通过-herdr-tui-插件扫码配对)的，可跳过这一步。也可以在 Mac 或 Linux Host 上手动安装：

  ```sh
  herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
  ```

- **Herdr Core、Tmux 或 Rex：** 在 Heeler 中从 Host 页面（**Plugin & Helper**）或对应 Server 页面安装 [Host Helper](host-helper.md#安装-helper)（需要 Node.js 20+，Linux 还需 `systemd`）。
- **Tmux 中自行启动的 Claude Code：** 另需添加 [Claude Code hooks](tmux.md#claude-code-hooks)，使这些 Agent 上报状态。

### 2. 在这台设备上开启通知

1. 在 Heeler 中前往 **Settings > Notifications**，打开 **Agent Notifications**。
2. 阅读推送中继可见信息说明，轻点 **Continue**，并在系统弹窗中允许通知。
3. 在 **Notify Me When** 下决定是否同时接收 **Done** 通知（**Blocked or Error** 始终开启）；如需锁屏实时卡片，打开 **Live Activity**。

这些设置对所有 Host 生效，并在每台设备上独立保存。确认开关保持开启且 **Hosts** 显示已开启数量（如 **3 of 4**）。

### 3. 检查 Host

新添加的 Host 默认开启通知；Heeler 会在下次连接时通过 SSH 写入配置。

1. 打开 Heeler 让各 Host 完成连接，然后进入 **Settings > Notifications > Hosts**。每台机器共用一个开关，无论运行多少个 Server。
2. 关闭不想接收提醒的 Host。
3. 如果某台 Host 出现在 **Needs Setup** 下，轻点它并按提示完成配置（例如安装 Host Helper）。

**成功的标志是**每台已开启 Host 下方列出发送通知的 Server（例如 **Herdr TUI and Rex**），且没有橙色标记。

## 哪些状态会通知

| 状态 | 触发时机 |
| --- | --- |
| **Blocked** | Agent 正在等待你作答，例如权限确认。 |
| **Done** | Agent 完成了一轮你尚未查看的对话（在 Herdr Core、Tmux 和 Rex 上，在 Heeler 中打开该 Agent 即视为已读，仅对本设备有效）。 |
| **Error** | 在 Herdr Core、Tmux 和 Rex 上，Agent 报告了错误（沿用 **Blocked** 设置）。 |

通知会列出 Workspace、Agent 与状态（例如 **Heeler · Claude** / **Blocked — waiting for input**），轻点即可直达该 Agent。

- **直接在通知上回复（Heeler 0.1.31+）：** **Done** 通知提供 **Reply**，可输入一行文字。它会先要求解锁，然后在 Heeler 中打开对应的 Agent，并把你的文字放进该 Agent 的草稿，等你发送；在你发送之前，不会有任何内容送达 Agent。Heeler 在你的设备上解密通知之后才添加这个按钮，因此中继服务器仍然什么都看不到。
- **仅在状态变化时发送：** 状态需持续约 5 秒才会发出，同一状态不会连续重复推送。开启通知前已处于 Blocked 的 Agent，会在下一次进入 Blocked 时提醒。
- **Heeler 打开时：** Heeler 会在顶部显示应用内横幅而非系统通知（当前正在查看的 Agent 除外）；如需静音，在 **Settings > Notifications** 关闭 **In-App Banner Sound**。
- **Done 可选：** 在 **Notify Me When** 下关闭 **Done** 可只接收 **Blocked** 与 **Error**；如需完全关闭某台机器的通知，请关闭该 Host。
- **Detailed Alerts（Herdr TUI）：** 在 **Settings > Notifications** 打开 **Detailed Alerts** 后，装有最新插件的 Herdr TUI Host 会在通知中附带标签页和启动目录（如 **Done · Claude in ~/project**）。

## Live Activity

在 iPhone 上，只要某台 Host 存在 **Working**、**Blocked** 或 **Done** 状态的 Agent，Live Activity 就会把它们显示在锁屏和灵动岛上（Idle 与 Unknown 不显示）。

- 锁屏最多展示两个 Agent（Blocked 优先）并统计其余数量，灵动岛展示各状态计数；轻点即可打开对应 Agent。
- Live Activity 在 Heeler 打开时启动，随后即使关闭应用也会由 Host 持续更新，并在不再有 Working、Blocked 或 Done 状态时自动结束。
- 超过 15 分钟未更新时会显示 **May be out of date**。
- iOS 会在 8 小时后结束 Live Activity，下次打开 Heeler 时自动重建；若手动划掉，待该 Host 的 Agent 状态变化后会重新启动。

<details>
<summary>各后端差异与原生 Windows 说明</summary>

| Host 运行环境 | 通知发送组件 | 支持的状态 | Live Activity |
| --- | --- | --- | --- |
| macOS 或 Linux 上的 Herdr TUI | [Heeler 插件](herdr-tui.md#heeler-插件) | Blocked、Done | 支持 |
| macOS 或 Linux 上的 Herdr Core | [Host Helper](host-helper.md) | Blocked、Error、Done | 支持 |
| macOS 或 Linux 上的 Tmux | [Host Helper](host-helper.md) | Blocked、Error、Done | 支持 |
| macOS 或 Linux 上的 Rex | [Host Helper](host-helper.md) 0.5.14+（未装也有应用内横幅） | Blocked、Error、Done | 支持 |
| 原生 Windows | 暂不支持 | 无 | 不支持 |

- **Agent 需上报状态：** 在 Herdr Core、Tmux 和 Rex 上，显示 **Unknown** 的 Agent 不会发送通知；轻点 **Unknown** 可查看所需配置。
- **Tmux：** Claude Code 通过 [Claude Code hooks](tmux.md#claude-code-hooks) 上报状态（从 **New Agent** 启动时自动附带）；Host Helper 负责读取 Codex、Grok Build、OpenCode、Oh My Pi 与 Antigravity CLI 状态，并为 Pi 和 Oh My Pi 安装扩展。
- **未装 Host Helper 的 Rex：** 已开启的 macOS 或 Linux [Rex](rex.md) Host 在 Heeler 打开时仍会弹出应用内横幅，并在 **Hosts** 列表中显示 **Only while Heeler is open**。
- **原生 Windows：** Windows Host 暂不支持通知注册与 Host Helper，因此不会收到推送、应用内横幅或 Live Activity。

</details>

<details>
<summary>通知如何保护隐私</summary>

- 对每台已开启的 Host，Heeler 会在本机生成 Notification Key（存入 Keychain），并通过 SSH 将该密钥与本机 Apple 推送令牌复制到 Host。
- Host 用该密钥加密每条通知并经由 Heeler 推送中继发往 Apple 推送服务（APNs）。中继从未接触密钥，无法读取其中的项目、任务、Agent 或 Host 名称；通知在本机解密后展示。
- 中继没有账号、数据库或历史记录，仅能看到推送令牌、加密载荷、Host IP 及发送时间（Live Activity 还会携带 iOS 所需的 Working、Blocked、Done 数量与时间）。
- 本机无法解密的通知会降级显示为 **Agent update**，不含详情。
- 关闭某台 Host 或关闭 **Agent Notifications** 后，Heeler 在下次连上该 Host 时会移除本设备的推送令牌与密钥。

详见 Heeler 中的 **Settings > Notifications > How notifications stay private** 或[隐私政策](../../../PRIVACY.md#agent-notifications-and-the-push-relay)。

</details>

<details>
<summary>故障排查</summary>

排查前请先打开 Heeler 并等待 Host 连接完成，**Settings > Notifications > Hosts** 展示的是各 Host 上次同步的状态。

| 现象 | 处理方法 |
| --- | --- |
| **Notifications are turned off for Heeler.** | 轻点 **Open Heeler Settings** 并允许通知权限。 |
| 一直停留在 **Registering with Apple** | 检查设备网络；若出现 **Could not register for push notifications.**，轻点 **Try Again**。 |
| Host 下方显示 **Applies when connected** | 在 **Hosts** 中打开该 Host 让其连接并同步最新设置。 |
| **The Heeler plugin is missing or turned off on this Host.** | 安装插件或在 **Herdr TUI** Server 页面开启，再重新打开 **Settings > Notifications > Hosts**。 |
| **Needs Setup** 下的 Host 提示 Host Helper | 轻点进入并参照 [Host Helper 检查与修复](host-helper.md#检查与修复)处理。 |
| Mac 重启后收不到通知（Herdr Core、Tmux、Rex） | 打开 Heeler 让 Host 重新连接，Host Helper 会随之恢复运行。 |
| 注销 Linux 后不再收到通知 | Host Helper 显示 **Linger Off** 时，轻点 **Turn On Linger**。 |
| Host 重启后收不到 Herdr TUI 通知 | 插件在 Herdr TUI 内运行，请重新启动 Herdr TUI。 |
| 通知静音或只进通知中心 | 检查系统 **设置 > 通知 > Heeler**（声音与定时推送摘要），并在当前专注模式中允许 Heeler。 |
| **Detailed Alerts** 未显示更多信息 | 仅装有最新 Heeler 插件的 Herdr TUI Host 会附带标签页与目录，请[更新插件](updates.md)。 |
| Agent 显示 **Unknown** | 轻点 **Unknown** 查看该程序上报状态所需的配置。 |
| 两台 Host 指向同一机器的同一 Server | 仅其中一台能保存设备注册；请只保留一台 Host 并[添加另一条路由](host-routes.md)。 |
| 没有 Live Activity | 在 Heeler 与 iOS 系统设置中均开启 Live Activity；它需在 Heeler 打开且存在 Working、Blocked 或 Done 的 Agent 时启动。 |
| 显示 **Agent update** 且无详情 | 本机缺少该 Host 的 Notification Key（如离线时移除过 Host）。重新连接该机器上的 Host，Heeler 会自动清理失效记录。 |
| **Push Relay** 显示 **Custom** | 轻点并清空自定义地址（App Store 与 TestFlight 版本仅支持官方中继），然后重开 **Agent Notifications**。 |

卸载并重装 Host Helper 后，Heeler 会在该 Host 下次连接时自动重新注册本设备（参见[更新指南](updates.md)）。

</details>
