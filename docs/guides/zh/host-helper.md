<!-- Translated from docs/guides/host-helper.md at c6b404c5c -->
# Host Helper

Host Helper 是 Heeler 在每台 macOS 或 Linux 主机上安装一次的共享后台服务，为 [Herdr Core](herdr-core.md)、[Tmux](tmux.md) 和 [Rex](rex.md) Server 提供 Agent 通知、Live Activity、Usage 以及 Pi / Oh My Pi 聊天扩展。

[Herdr TUI](herdr-tui.md) 改用 [Heeler 插件](herdr-tui.md#heeler-插件)，原生 Windows 主机不运行 Host Helper。

## 开始之前

- [Heeler](https://apps.apple.com/app/id6797263135) 已连接到开启了 [Herdr Core](herdr-core.md)、[Tmux](tmux.md) 或 [Rex](rex.md) 的 macOS / Linux Host（Rex 需要 Host Helper 0.5.14+）。
- Host 上装有 [Node.js](https://nodejs.org/) 20 或更新版本（无需 `npm`）。注意 Ubuntu 24.04 与 Debian 12 的 `sudo apt install nodejs` 默认安装 Node 18，会被 Host Helper 拒绝；请改用 [NodeSource](https://nodesource.com/)、`fnm`、`nvm` 或 Homebrew 安装 Node 20+。
- Linux 上需要 `systemd` 用户服务（`systemd --user`）。原生 Windows 和没有 `systemd` 的 Linux 环境不支持 Host Helper。

## 它提供哪些功能

每台机器只需安装一次，即可覆盖该 Host 上的所有 **Herdr Core**、**Tmux** 和 **Rex** Server。不安装它，连接、实时终端和日常 Chat 也能正常工作。

| 功能 | 未安装 Host Helper | 已安装 Host Helper |
| --- | --- | --- |
| 连接、实时终端，以及 Claude Code、Codex、Grok Build、Antigravity CLI、Devin CLI、Droid、Amp 和 OpenCode 的 Chat | 可用 | 可用 |
| **[Agent 通知](notifications.md)** | Herdr Core 和 Tmux 无通知；[Rex 仅在 Heeler 打开时显示应用内横幅](rex.md#前台提醒) | **Blocked**、**Error** 和 **Done**，关闭 Heeler 后也能收到 |
| **[Live Activity](notifications.md)** | 无 | 关闭 Heeler 后仍持续更新 |
| **[Usage](usage.md)** | 无 | Token Usage、Usage Limits 及主屏幕和锁定屏幕小组件 |
| **Pi** 与 **Oh My Pi** 的 Chat | Pi 仅在由 Heeler 启动时绑定（或安装 [Heeler 扩展](chat-agents.md#pi-与-oh-my-pi)）；Oh My Pi 在首条消息后绑定 | 自动安装 `heeler-session.js`，使 Chat 始终跟随当前会话（含 `/new`） |
| **Tmux** 额外状态支持 | Claude Code 使用 [Claude Code hooks](tmux.md#claude-code-hooks) | 额外上报 Codex、Grok Build、OpenCode、Oh My Pi 与 Antigravity CLI 的 OSC 7501 状态，以及 Claude Code 桌面端 Esc 清理 |

Host Helper 绝不会启动 Herdr Core、Tmux 或 Rex；没有服务端运行时只会静默等待。安装期间不修改 Claude Code 设置或 Codex hooks，**Remove** 会一并删除其文件和服务。

## 安装 Helper

Host Helper 内置在 Heeler App 中，可从 **主机 > 你的 Host > Plugin & Helper > Host Helper** 或任意 **Herdr Core** / **Tmux** / **Rex** Server 页面打开。

### 1. 查看将写入的文件

安装前可在 **Host Helper** 面板的 **Files This Writes** 下查看将写入的内容：

- **Helper：** Linux 为 `~/.local/share/heeler/host-helper`，macOS 为 `~/Library/Application Support/heeler/host-helper`。
- **systemd Unit**（Linux）或 **LaunchAgent**（macOS）：使用你的 Node.js 运行 Helper 的用户服务配置。
- **Pi & Oh My Pi：** 写入 `heeler-session.js` 的 `agent/extensions` 目录。

<a href="../images/herdr-core/host-helper-sheet.png"><img src="../images/herdr-core/host-helper-sheet.png" width="300" alt="安装前的 Host Helper 面板：显示 Not Installed 和 Install 按钮，Files This Writes 下列出 Helper、LaunchAgent 和 Pi & Oh My Pi 及其文件数"></a>

### 2. 安装并开启 Linger

1. 轻点 **Install**。
2. 在 Linux 上如果出现 **Systemd Linger**，轻点 **Turn On Linger**（运行 `loginctl --no-ask-password enable-linger`；若被拒绝，按面板提示运行 `sudo loginctl enable-linger <user>`）。

**成功的标志是** **Host Helper** 行显示已安装的版本号，且面板显示 **The Host Helper is running.**

在 macOS 上，`node` 可能会出现在“登录项”中；Mac 重启后，Heeler 下次连接或打开 Host 页面时会重新拉起 Helper；Claude Code 的 Usage Limits 可能提示 **need your own login on this Mac**，但 Token Usage 仍正常统计。

接着按[接收 Agent 通知与 Live Activity](notifications.md) 开启通知与实时活动；[Usage](usage.md) 会自动开始记录。

## 检查与修复

从 **Plugin & Helper** 或任意 Server 页面打开 **Host Helper** 即可查看状态（`Not Installed`、`Damaged`、`Node.js Missing`、`Linger Off`、`Node.js Moved`、`Service Failed` 或 `Not Available`）。

<details>
<summary>查看 Host Helper 全部状态与修复方法</summary>

| 行显示 | 含义 |
| --- | --- |
| **Not Installed** | 轻点 **Install**。 |
| 版本号 | 正在运行。当 Heeler 内置更新版本时轻点 **Update**。如果该 Helper 由更新版本的 Heeler 安装，面板会显示 **“A newer version of Heeler installed this Host Helper. Update the app to change it.”** 并在你更新 Heeler 前隐藏 **Update**。 |
| **Damaged** | Helper 文件被修改或缺失，轻点 **Repair**。 |
| **Node.js Missing** | 安装 Node.js 20 或更新版本，然后轻点 **Run Checks Again**（该行详情会标明最低版本）。 |
| **Linger Off** | Linux 注销后服务会停止，轻点 **Turn On Linger**。 |
| **Node.js Moved** | 服务记录的 Node.js 路径已变动或被移除，轻点 **Repair** 指向当前 Node.js。 |
| **Service Failed** | 服务已停止或无法保持运行，轻点 **Repair**。 |
| **Not Available** | 原生 Windows 与无 `systemd` 的 Linux 不支持 Host Helper。 |

</details>

- **更新：** 通过 **主机** 顶部的 **Updates** 卡片一次更新所有 Host，或在 **Plugin & Helper** / **Host Helper** 面板更新，参见[更新指南](updates.md)。
- **移除：** 打开 **Host Helper** 轻点 **Remove**，即可停止服务并删除文件、Pi/Oh My Pi 扩展与通知注册（重装后会在下次连接时重新注册；Tmux 的 [Claude Code hooks](tmux.md#claude-code-hooks) 不受影响）。

最后核对于 2026-12-27，核对依据为 Host Helper 0.5.28。
