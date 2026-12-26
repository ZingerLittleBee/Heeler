<!-- Translated from docs/guides/herdr-tui.md at b605ddf0 -->
# 连接 Herdr TUI

Herdr TUI 是用 `herdr` 启动的终端应用。Heeler 通过 SSH 连接它，在 iPhone 或 iPad 上显示其中的 Workspace、Agent 和终端。Herdr 桌面端中的 Agent 则归属于 [Herdr Core](herdr-core.md)；在同时运行两者的机器上，它们各自是 Heeler 中同一个 Host 的一个 Server。在 macOS 和 Linux 上，[Heeler 插件](#heeler-插件)还提供扫码配对、Agent 通知、实时活动和用量统计。

## 开始之前

- 在 iPhone 或 iPad 上安装 [Heeler](https://apps.apple.com/app/id6797263135)（概览以及与官方 Herdr 应用的对比，参见 [Herdr on iPhone and iPad](https://heelerapp.com/herdr)）。
- 在 Host 上开启 SSH：macOS 或 Linux 参见[准备 Host](overlay-networks.md#准备-host)，Windows 参见 [Windows 配置](windows-setup.md#1-启用-ssh)。
- 已安装并运行 Herdr TUI 0.7.5 或更新版本，原生 Windows 上需要 0.9.3 或更新版本（参见下方[安装并启动 Herdr TUI](#安装并启动-herdr-tui)）。
- 可选：在 macOS 或 Linux 上使用 [Heeler 插件](#heeler-插件)需要 [Node.js](https://nodejs.org/) 20 或更新版本。注意 Ubuntu 24.04 和 Debian 12 的 `sudo apt install nodejs` 默认安装 Node 18（版本过旧），请改用 [NodeSource](https://nodesource.com/)、`fnm`、`nvm` 或 Homebrew 安装 Node 20+。
- 让手机能够连通 Host：处于同一局域网下直连、通过 [Overlay Network](overlay-networks.md) 连接，或经由 [Jump Host](vps-jump-host-setup.md) 中转。一个 Host 可以配置[多条路由](host-routes.md)。

## 安装并启动 Herdr TUI

从 [herdr.dev/tui](https://herdr.dev/tui/) 安装 Herdr TUI（`herdr.dev` 首页指向的是 Herdr 桌面端）。然后用 Heeler 登录的那个账户启动它：

```sh
herdr
```

`herdr --version` 会打印版本号。用 `herdr --session work` 启动的具名会话有自己的 Workspace，Heeler 会把它列为一个独立的 Server。

在 Windows 上，请按 [Windows 配置](windows-setup.md)操作，其中还包括让 Herdr 开机自动启动。

## 添加 Host

请先启动 Herdr。在 macOS 和 Linux 上，最快的方式是[扫描配对码](pairing.md)：它会把 Host 连同密钥和指纹一起添加，并直接进入[选择 Server](#2-选择-server)。否则请手动添加 Host。

### 1. 连接

1. 在 **主机（Hosts）** 中轻点 **+**，列表为空时轻点 **手动添加（Add Manually）**。
2. 输入 **地址（Address）** 和 SSH **用户（User）**。端口、Jump Host 和叠加网络在 **更多选项（More Options）** 中。
3. 选择 **设备密钥（Device Key）**、**RSA 密钥（RSA Key）** 或 **密码（Password）**。若选择 **设备密钥**，在 macOS 或 Linux 上将公钥行复制到 `~/.ssh/authorized_keys`（并执行 `chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys`）。在 Windows 上请遵循[在 Windows 上配置设备密钥](windows-setup.md#在-windows-上配置设备密钥)。
4. 轻点 **连接（Connect）**，核对 Host 的密钥指纹，然后轻点 **信任并继续（Trust and Continue）**。

如果 Host 在密钥或密码之后还要求第二步验证，例如 Duo 推送或一次性验证码，Heeler 会在 **Sign In** 面板中显示 Host 的提问：输入回答并轻点 **Continue**。

| Connect | Trust |
| --- | --- |
| <a href="../images/hosts/add-host-connect.png"><img src="../images/hosts/add-host-connect.png" width="260" alt="New Host 面板的 Connect 步骤，包含 Address、User、More Options 和 Connect 按钮"></a> | <a href="../images/hosts/add-host-trust.png"><img src="../images/hosts/add-host-trust.png" width="260" alt="New Host 面板的 Trust 步骤，显示 Trust this Host?、密钥指纹、Copy the Command That Prints It 和 Trust and Continue"></a> |

### 2. 选择 Server

Heeler 会在不启动任何服务的情况下查看一次，并列出这台机器上运行的内容：

<a href="../images/hosts/add-host-servers.png"><img src="../images/hosts/add-host-servers.png" width="300" alt="New Host 面板的 Servers 步骤，列出已勾选的 Herdr TUI、Herdr Core 和 Tmux，以及未运行的 Rex，可选的 Name 字段以及 Add Host with 3 Servers 按钮"></a>

| Heeler 检测到 | 操作方法 |
| --- | --- |
| Herdr TUI | 保持勾选，然后轻点 **Add Host with 1 Server**。 |
| Herdr TUI 与 Herdr Core、Tmux 或 Rex 并存 | 勾选你想在 Heeler 中使用的每一个。它们都是这同一个 Host 的 Server。 |
| 未检测到 Herdr TUI | 仍然添加该 Host。启动 `herdr`，打开该 Host，轻点 **Scan Again**，然后开启 **Herdr TUI**。 |
| 具名会话 | 运行时，它会列为 **Herdr TUI · name**：勾选你想用的每一个。已停止的会话，请添加该 Host 并打开它，轻点 **Add by Name…**，选择 **Herdr TUI**，输入该名称并轻点 **Turn On**。 |

每个 Server 在 Host 页面上都有一个开关。轻点已开启的 Server 可打开它自己的页面，其中有它的检查项和 Heeler 插件。连接属于 Host，显示在 **Routes** 下。

<a href="../images/hosts/host-page.png"><img src="../images/hosts/host-page.png" width="300" alt="Studio Mac 的 Host 页面，显示正在运行且开关均已开启的 Herdr TUI、Herdr Core 和 Tmux，未运行的 Rex，以及 Scan Again、Add by Name…、标出在用路由的 Routes 和 Plugin & Helper"></a>

**成功的标志是**该 Host 在 **Hosts** 中所在的行显示绿色的 **Herdr TUI** 标签，并且它的 Agent 和终端能够加载。接下来能做什么，参见[浏览 Agents 与 Terminals](agents-and-terminals.md)。

## 无法连接时

打开该 Host 并轻点 **Herdr TUI**。**Preflight** 会依次运行五项检查，在第一项失败处停下，并用一行文字说明该修什么。每次修好后轻点 **Run Checks Again**。

| 失败的检查 | 操作方法 |
| --- | --- |
| **SSH connection** | Heeler 连不上 Host 或登录失败。按提示修正：地址、端口，或者密钥、密码。 |
| **Herdr installed**，并提示 **No Herdr socket at …** | Herdr 未安装、从未以该账户运行过，或运行在其他会话名称下。安装并启动 Herdr，或用 **Add by Name…** 添加具名会话。 |
| **Herdr server running**，并提示 **Could not open the Herdr socket at …** | 在 Host 上启动 `herdr`。如果它已在运行，请在 `sshd_config` 中设置 `AllowStreamLocalForwarding yes` 并重载 `sshd`。在 Fedora、RHEL 及其衍生版上，参见 [Fedora 或 RHEL 主机上的 SELinux](selinux.md)。 |
| **protocol compatible** | 更新 Host 上的 Herdr。 |

## Heeler 插件

Heeler 插件在 macOS 和 Linux 上运行于 Herdr TUI 内部。不装它，连接、终端和 Chat 也都能用。装上之后还能得到：

- [扫码配对](pairing.md)。
- [Agent 通知与 Live Activity](notifications.md)，Heeler 关闭时也能收到。
- [Usage](usage.md)：Token Usage 和 Usage Limits。
- Chat 中的 [Claude Code Answers](chat.md#claude-code-answers)。

在 Host 上安装，需要 Node.js 20 或更新版本：

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

也可以从 Heeler 里安装：打开该 Host，轻点 **Herdr TUI**，轻点 **Heeler Plugin**，再轻点 **Install Plugin**。

**成功的标志是** **Heeler Plugin** 这一行显示版本号。有新版插件时，同一行会提供 **Update Plugin**：参见[更新 Heeler 插件与 Host Helper](updates.md)。

插件不支持原生 Windows，那里这一行显示 **Not supported on Windows**。Herdr Core、Tmux 和 Rex Host 改用 [Host Helper](herdr-core.md#host-helper)。

## Chat

**运行位置：Mac 或 Linux**

在 Herdr TUI 上，Chat 通过 Herdr 为各程序提供的集成（integration）来跟随每个 Agent。先检查：

```sh
herdr integration status
```

如果某个程序显示的不是 `current`，安装它的集成，然后重启该 Agent：

```sh
herdr integration install claude
```

按需把 `claude` 换成 `codex`、`pi`、`omp`、`grok`、`opencode`、`antigravity-cli` 或 `droid`。OpenCode 需要 2.x 版本，并且 Host 上要有 `sqlite3` 或 `python3`。

- **Codex：** 用 `codex --no-daemon` 启动，参见 [Codex](chat.md#codex)。
- **Amp、Droid 和 Devin CLI：** 参见[在 Chat 中使用 Agent](chat.md) 中各自的章节。
- **使用自己的名称或数据库的 OpenCode 启动器：** 参见[以其他名称运行的 OpenCode](chat.md#以其他名称运行的-opencode)。
- **原生 Windows：** Chat 支持的程序参见 [Windows 配置](windows-setup.md#支持的功能与进一步检查)。

**成功的标志是**打开 Agent 后能看到 **Show Chat** 和它的对话。如果 Chat 显示 **Waiting for Conversation**，参见 [Chat 疑难排解](chat-troubleshooting.md#waiting-for-conversation)。

## 已知限制

- Heeler 插件以及依赖它的 Agent 通知、Live Activity 和 Usage 需要 macOS 或 Linux。
- 扫码配对需要 macOS 或 Linux。Windows Host 请手动添加。

核对依据为 Herdr 0.9.5 和 Heeler 插件 0.16.0（2026-12-23）。
