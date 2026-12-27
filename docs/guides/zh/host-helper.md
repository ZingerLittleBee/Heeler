<!-- Translated from docs/guides/host-helper.md at 9dcc1b3ff -->
# Host Helper

Host Helper 是 Heeler 在每台 macOS 或 Linux 主机上安装一次的共享后台服务，为 [Herdr Core](herdr-core.md)、[Tmux](tmux.md) 和 [Rex](rex.md) Server 提供 Agent 通知、Live Activity、Usage 以及 Pi / Oh My Pi 聊天扩展。

[Herdr TUI](herdr-tui.md) 改用 [Heeler 插件](herdr-tui.md#heeler-插件)，原生 Windows 主机不运行 Host Helper。

## 开始之前

- 在 iPhone 或 iPad 上安装 [Heeler](https://apps.apple.com/app/id6797263135)，并已连接到开启了 [Herdr Core](herdr-core.md)、[Tmux](tmux.md) 或 [Rex](rex.md) 的 macOS 或 Linux Host。Rex 需要 Host Helper 0.5.14 或更新版本。
- Host 上装有 [Node.js](https://nodejs.org/) 20 或更新版本。注意 Ubuntu 24.04 和 Debian 12 的 `sudo apt install nodejs` 默认安装 Node 18，会被 Host Helper 拒绝；请改用 [NodeSource](https://nodesource.com/)、`fnm`、`nvm` 或 Homebrew 安装 Node 20+。与 Heeler 插件不同，Host Helper 不需要 `npm`。
- 在 Linux 上需要 `systemd` 用户服务（`systemd --user`）。原生 Windows 以及没有 `systemd` 的 Linux 环境不支持 Host Helper。

## 它提供哪些功能

每台机器只需安装一次 Host Helper，这一个服务即可同时覆盖该 Host 上的所有 **Herdr Core**、**Tmux** 和 **Rex** Server。不安装它，连接、实时终端和日常 Chat 也都能正常工作。

| 功能 | 未安装 Host Helper | 已安装 Host Helper |
| --- | --- | --- |
| 连接、实时终端，以及 Claude Code、Codex、Grok Build、Antigravity CLI、Devin CLI、Droid、Amp 和 OpenCode 的 Chat | 可用 | 可用 |
| **[Agent 通知](notifications.md)** | Herdr Core 和 Tmux 无通知；[Rex 仅在 Heeler 打开时显示应用内横幅](rex.md#前台提醒) | **Blocked**、**Error** 和 **Done**，关闭 Heeler 后也能收到 |
| **[Live Activity](notifications.md)** | 无 | 关闭 Heeler 后仍持续更新 |
| **[Usage](usage.md)** | 无 | Token Usage、Usage Limits 以及主屏幕和锁定屏幕小组件 |
| **Pi** 与 **Oh My Pi** 的 Chat | Pi 仅在由 Heeler 启动时绑定（或在 [Rex 上手动安装扩展](rex.md#pi-与-oh-my-pi)）；Oh My Pi 在首条消息后绑定 | 自动安装 Heeler 扩展，使 Chat 始终跟随当前会话，包括 `/new` 之后的新会话 |
| **Tmux** 额外状态支持 | Claude Code 使用 [Claude Code hooks](tmux.md#claude-code-hooks) | 额外上报 Codex、Grok Build、OpenCode、Oh My Pi 和 Antigravity CLI 的 OSC 7501 状态，以及 Claude Code 的桌面端 Esc 清理 |

Host Helper 绝不会启动 Herdr Core、Tmux 或 Rex；没有服务端运行时，它只会静默等待。安装前会完整列出将写入的文件，**Remove** 会将其文件和服务一并删除。安装 Host Helper 期间，Heeler 绝不会修改 Claude Code 的设置或 Codex 的 hooks。

## 安装 Helper

Host Helper 内置在 Heeler App 中，无需在 Host 上运行安装命令，直接在 Heeler 中安装和管理即可。可以从两个入口打开它：

- **从 Host 页面：** 在 **Hosts** 中打开该 Host，滚动到 **Plugin & Helper**，轻点 **Host Helper**。
- **从 Server 页面：** 在 **Hosts** 中打开该 Host，轻点它的 **Herdr Core**、**Tmux** 或 **Rex** Server，再轻点 **Host Helper**。

### 1. 查看将写入的文件

安装前，在 **Host Helper** 面板的 **Files This Writes** 下查看将写入的内容：

- **Helper：** Linux 上为 `~/.local/share/heeler/host-helper`，macOS 上为 `~/Library/Application Support/heeler/host-helper`。
- **systemd Unit**（Linux）或 **LaunchAgent**（macOS）：使用你的 Node.js 可执行文件运行 Helper 的用户服务配置。
- **Pi & Oh My Pi：** Heeler 写入 `heeler-session.js` 的 `agent/extensions` 文件夹。

<a href="../images/herdr-core/host-helper-sheet.png"><img src="../images/herdr-core/host-helper-sheet.png" width="300" alt="安装前的 Host Helper 面板：显示 Not Installed 和 Install 按钮，Files This Writes 下列出 Helper、LaunchAgent 和 Pi & Oh My Pi 及其文件数"></a>

### 2. 安装并开启 Linger

1. 轻点 **Install**。
2. 在 Linux 上，如果出现 **Systemd Linger**，请轻点 **Turn On Linger**，以便在无人登录时保持 Host Helper 运行。该按钮会运行不带 `sudo` 的 `loginctl --no-ask-password enable-linger`。如果 Host 拒绝执行，面板会给出供管理员运行的 `sudo loginctl enable-linger <user>`。

**成功的标志是** **Host Helper** 行显示已安装的版本号，且面板显示 **The Host Helper is running.**

在 macOS 上，系统可能会提示 `node` 可在后台运行，并将其列在“登录项”中。Mac 重启后，只有当打开该 Host 或 Server 的页面，或允许通知的设备连接并由 Heeler 读取 Helper 时，Helper 才会重新运行。在 Mac 上，Claude Code 的 Usage Limits 可能会显示 **need your own login on this Mac**，但 Token Usage 仍会正常统计。

### 3. 开启通知

1. 前往 **Settings > Notifications**，打开 **Agent Notifications**。首次开启时，轻点 **Continue**，并在 iOS 询问时允许通知。
2. 在同一页选择 **Done** 和 **Live Activity**，它们对所有 Host 生效。
3. 轻点 **Hosts**，确认该 Host 的开关已打开。每台新添加的 Host 默认开启。

<a href="../images/herdr-core/notifications.png"><img src="../images/herdr-core/notifications.png" width="260" alt="Notifications 页面：Agent Notifications、Done、Live Activity 和 In-App Banner Sound 均已开启，Hosts 显示 1 of 1"></a>

**成功的标志是**该 Host 不再出现在 **Settings > Notifications > Hosts** 的 **Needs Setup** 列表中。此后即使关闭 Heeler，**Blocked**、**Error** 和 **Done** 通知也会送达你的 iPhone 或 iPad，[Usage](usage.md) 也会开始自动记录。

每种通知的含义，以及收不到通知时该检查什么，参见[接收 Agent 通知与 Live Activity](notifications.md)。

## 检查与修复

从 Host 页面（**Plugin & Helper**）或任意 **Herdr Core**、**Tmux** 或 **Rex** Server 页面打开 **Host Helper** 即可检查状态：

| 行显示 | 含义 |
| --- | --- |
| **Not Installed** | 轻点 **Install**。 |
| 版本号 | 正在运行。当 Heeler 内置了更新版本时，轻点 **Update**。如果该 Helper 是由更新版本的 Heeler 安装的，面板会显示 **“A newer version of Heeler installed this Host Helper. Update the app to change it.”**，并在你更新 Heeler 之前隐藏 **Update** 按钮。 |
| **Damaged** | Helper 文件被修改或缺失。轻点 **Repair**。 |
| **Node.js Missing** | 安装 Node.js 20 或更新版本（请勿使用 Ubuntu 24.04 / Debian 12 的 `apt` 自带 Node 18），然后轻点 **Run Checks Again**。该行详情会给出最低版本要求。 |
| **Linger Off** | 在 Linux 上注销后会停止运行。轻点 **Turn On Linger**。 |
| **Node.js Moved** | 服务记录的 Node.js 路径已变动或被移除。轻点 **Repair** 让服务指向当前的 Node.js。 |
| **Service Failed** | 服务已停止或无法保持运行。轻点 **Repair**。 |
| **Not Available** | 原生 Windows 与无 `systemd` 的 Linux 不支持 Host Helper。 |

- **更新：** 当 Heeler 附带更新的 Host Helper 时，可以通过 **Hosts** 中的 **Updates** 卡片一次更新所有 Host，也可以在 Host 页面的 **Plugin & Helper** 或 **Host Helper** 面板中更新。参见[更新 Heeler 插件与 Host Helper](updates.md)。
- **移除：** 打开 **Host Helper** 并轻点 **Remove**，即可停止服务并删除其文件、Pi / Oh My Pi 扩展与目录。移除 Host Helper 会清除该 Host 的通知注册（重新安装后会在下次连接时重新注册当前设备），且不会影响你为 Tmux 添加的 [Claude Code hooks](tmux.md#claude-code-hooks)。

最后核对于 2026-12-27，核对依据为 Host Helper 0.5.28。
