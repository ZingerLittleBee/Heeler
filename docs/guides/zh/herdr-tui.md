<!-- Translated from docs/guides/herdr-tui.md at aab0c434a -->
# 连接 Herdr TUI

Herdr TUI 是用 `herdr` 启动的终端应用。Heeler 通过 SSH 连接它，在 iPhone 或 iPad 上显示其中的 Workspace、Agent 和终端。

一台 Host 可以同时运行 Herdr TUI 与 [Herdr Core](herdr-core.md)（包括 Herdr 桌面端）、[Tmux](tmux.md) 和 [Rex](rex.md)，它们各自是同一个 Host 下的独立 Server。在 macOS 和 Linux 上，[Heeler 插件](#heeler-插件)还提供 Agent 通知、实时活动、用量统计和 Claude Code Answers。

## 开始之前

- 在 iPhone 或 iPad 上安装 [Heeler](https://apps.apple.com/app/id6797263135)（概览以及与官方 Herdr 应用的对比，参见 [Herdr on iPhone and iPad](https://heelerapp.com/herdr)）。
- 在 Host 上开启 SSH：macOS 或 Linux 参见[准备 Host](overlay-networks.md#准备-host)，Windows 参见 [Windows 配置](windows-setup.md#1-启用-ssh)。
- 已安装并运行 Herdr TUI 0.7.5 或更新版本，原生 Windows 上需要 0.9.3 或更新版本（参见下方[安装并启动 Herdr TUI](#安装并启动-herdr-tui)）。
- 可选：在 macOS 或 Linux 上使用扫码配对或 [Heeler 插件](#heeler-插件)需要 [Node.js](https://nodejs.org/) 20 或更新版本（构建插件还需 `npm`）。注意 Ubuntu 24.04 和 Debian 12 的 `sudo apt install nodejs` 默认安装 Node 18（版本过旧），请改用 [NodeSource](https://nodesource.com/)、`fnm`、`nvm` 或 Homebrew 安装 Node 20+。
- 让手机能够连通 Host：处于同一局域网下直连、通过 [Overlay Network](overlay-networks.md) 连接，或经由 [Jump Host](vps-jump-host-setup.md) 中转。一个 Host 可以配置[多条路由](host-routes.md)。

## 安装并启动 Herdr TUI

从 [herdr.dev/tui](https://herdr.dev/tui/) 安装 Herdr TUI（`herdr.dev` 首页指向的是 Herdr 桌面端）。然后用 Heeler 登录的那个账户启动它：

```sh
herdr
```

`herdr --version` 会打印版本号。用 `herdr --session work` 启动的具名会话有自己的 Workspace，Heeler 会把它列为一个独立的 Server。

在 Windows 上，请按 [Windows 配置](windows-setup.md)操作，其中还包括让 Herdr TUI 开机自动启动。

## 添加 Host

请先启动 Herdr。在 macOS 和 Linux 上，最快的方式是用 `npx -y heeler-pair@latest` [扫描配对码](pairing.md)（或[通过 Herdr TUI 插件扫码配对](pairing.md#通过-herdr-tui-插件扫码配对)）：它会把 Host 连同密钥和指纹一起添加，并直接进入[选择 Server](#2-选择-server)。否则请手动添加 Host。

### 1. 连接

1. 在 **主机（Hosts）** 中轻点 **+**，列表为空时轻点 **手动添加（Add Manually）**。
2. 输入 **地址（Address）** 和 SSH **用户（User）**。端口、Jump Host 和叠加网络在 **更多选项（More Options）** 中。
3. 选择 **设备密钥（Device Key）**、**RSA 密钥（RSA Key）** 或 **密码（Password）**。若选择 **设备密钥**，在 macOS 或 Linux 上将公钥行复制到 `~/.ssh/authorized_keys`（并执行 `chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys`）。在 Windows 上请遵循[在 Windows 上配置 Device Key](windows-setup.md#在-windows-上配置-device-key)。
4. 轻点 **连接（Connect）**，核对 Host 的密钥指纹，然后轻点 **信任并继续（Trust and Continue）**。

如果 Host 在密钥或密码之后还要求第二步验证，例如 Duo 推送或一次性验证码，Heeler 会在 **Sign In** 面板中显示 Host 的提问：输入回答并轻点 **Continue**。如果回答在输入时不被隐藏（例如用 `1` 选择 Duo 推送），可以打开 **Remember Answer**，下次由 Heeler 代为回答；在 Host 页面上轻点 **Forget Sign-In Answer** 即可清除。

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

每个 Server 在 Host 页面上都有一个开关。轻点已开启的 Server 可打开它自己的页面，其中有它的检查项和 **Heeler Plugin** 行；Host 页面上也会直接显示 **Plugin & Helper**。连接属于 Host，显示在 **Routes** 下。

<a href="../images/hosts/host-page.png"><img src="../images/hosts/host-page.png" width="300" alt="Studio Mac 的 Host 页面，显示正在运行且开关均已开启的 Herdr TUI、Herdr Core 和 Tmux，未运行的 Rex，以及 Scan Again、Add by Name…、标出在用路由的 Routes 和 Plugin & Helper"></a>

**成功的标志是**该 Host 在 **Hosts** 中所在的行显示绿色的 **Herdr TUI** 标签，并且它的 Agent 和终端能够加载。接下来能做什么，参见[浏览 Agents 与 Terminals](agents-and-terminals.md)。

## 无法连接时

打开该 Host 并轻点 **Herdr TUI**。**Preflight** 会依次运行五项检查，在第一项失败处停下，并用一行文字说明该修什么。每次修好后轻点 **Run Checks Again**。

| 失败的检查 | 操作方法 |
| --- | --- |
| **SSH connection** | Heeler 连不上 Host 或登录失败。按提示修正：地址、端口，或者密钥、密码。 |
| **remote environment** | Heeler 无法从该账户的登录 shell 中读取到可用的绝对路径主目录。请修复 Host 上的 shell 启动报错或检查该账户的主目录配置，然后轻点 **Run Checks Again**。 |
| **Herdr installed**，并提示 **No Herdr socket at …** | Herdr 未安装、从未以该账户运行过，或运行在其他会话名称下。安装并启动 Herdr，或用 **Add by Name…** 添加具名会话。 |
| **Herdr server running**，并提示 **Could not open the Herdr socket at …** | 在 Host 上启动 `herdr`。如果它已在运行，请在 `sshd_config` 中设置 `AllowStreamLocalForwarding yes` 并重载 `sshd`。在 Fedora、RHEL 及其衍生版上，参见 [Fedora 或 RHEL 主机上的 SELinux](selinux.md)。 |
| **protocol compatible** | 更新 Host 上的 Herdr。 |

## 控制台

Heeler 会直接将你的 Herdr TUI 会话映射到控制台中：

- **Workspaces、Tabs 与 Panes：** 每个 Herdr Workspace 显示为一张 Workspace 卡片，每个 Herdr Tab 是一个 Tab，每个窗格是一个 Pane。安装 [Heeler 插件](#heeler-插件) 0.4.0 或更新版本后，还可以从插件同步侧边栏布局偏好。
- **Agents 与 Terminals：** 识别出的编程 Agent 会连同 Herdr 上报的状态显示在 **Agents** 中；Shell 和其他程序显示在 **Terminals** 中。

| 状态 | 含义 |
| --- | --- |
| **Working** | 正在运行一轮对话。 |
| **Idle** | 在提示符处等待。 |
| **Blocked** | 等待你的回答。 |
| **Error** | 上报了错误，并与 **Blocked** 一起排序。 |
| **Done** | 在当前设备未打开该 Agent 时完成了一轮对话。打开该 Agent 仅会清除当前设备上的 **Done**。 |
| **Unknown** | 尚未上报状态。如果该程序应当上报状态，请在 Host 上检查 `herdr integration status`。 |

## 启动项目

- **New Agent：** 轻点 **New Agent**，选择工作区，并从登录 shell 的 `PATH` 中选择 Agent，或从 **Settings > Agents & Accounts** 中选择 **Preset**。除非你的参数指定了会话，否则 Heeler 会以 `--no-daemon` 启动 Codex。
- **New Terminal：** 在所选工作区中打开一个 shell 窗格。
- **New Workspace：** 在 Herdr TUI 中新建工作区。
- **重命名、移动与复制 Pane ID：** 在行菜单或 **More** 菜单中使用 **Rename Agent**、**Rename Workspace**、**Rename Tab**、**Move to Workspace**、**Close Tab** 和 **Copy Pane ID**。
- **Worktrees：** 在 macOS 和 Linux 上，在 **New Agent** 中开启 **Start in a new worktree** 可在独立工作区中检出新 worktree。原生 Windows 暂不支持 worktree。

## 使用 Agent

打开 Agent 即可使用 [Chat](#chat) 或实时终端（支持 Direct Input 与 Composer）：

- **Take Over：** 与 Herdr Core、Tmux 和 Rex 不同，Herdr TUI 终端同一时间只允许一个活跃查看者。当其他客户端占用终端时，打开实时终端会提示 **Take Over**；离开终端后会立即断开附着，不会影响桌面端继续操作。
- **Send 与 Stop：** **Send** 在确认同一个 Agent 仍持有该窗格后粘贴草稿并按下回车。当状态为 **Working** 且草稿为空时，**Send** 变为 **Stop**（**Blocked** 状态下请通过提示卡片或终端作答）。
- **Add：** 在 Composer 或 Direct Input 中轻点 **Add**，再选择 **Add Image**、**Take Photo**、**Paste Image** 或 **Add File**，通过 SFTP 上传（在 macOS、Linux 和原生 Windows 上，图片上限均为 16 MiB，文件上限均为 64 MiB）并插入路径。
- **Files、Changes 与 Skills：** 在 macOS 和 Linux 上全部可用；在原生 Windows 上，**Files** 文件浏览器、**Changes** 和 **Skills** 暂不提供。
- **Close：** 关闭 Tab 或 Pane 会在 Herdr TUI 中结束对应项。
- **连接缓慢：** 当连接检查在缓慢链路上等待应答时，已打开的 Agent 标题会显示 **Connection slow…**，在 Host 应答或 Heeler 重新连接前暂停输入。

## Heeler 插件

Heeler 插件在 macOS 和 Linux 上运行于 Herdr TUI 内部。不装它，连接、终端和 Chat 也都能用。装上之后还能得到：

- [Agent 通知与 Live Activity](notifications.md)，Heeler 关闭时也能收到，并支持仅限 Herdr TUI 的 **Detailed Alerts**（附带标签页和目录详情）。
- [Usage](usage.md)：Token Usage 和 Usage Limits。
- Chat 中的 [Claude Code Answers](chat.md#claude-code-answers)（需要插件 0.16.0 或更新版本）。
- 可选的[直接从 Herdr TUI 扫码配对](pairing.md#通过-herdr-tui-插件扫码配对)以及侧边栏布局同步（需要插件 0.4.0 或更新版本）。

在 Host 上安装。构建插件需要 Node.js 20 或更新版本和 `npm`（Ubuntu 24.04 和 Debian 12 请勿使用 `apt` 自带的 Node 18）：

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

也可以从 Heeler 里安装：在 **Hosts** 中打开该 Host，滚动到 **Plugin & Helper**（或轻点 **Herdr TUI** Server），轻点 **Heeler Plugin**，再轻点 **Install Plugin**。

**成功的标志是** **Heeler Plugin** 这一行显示版本号。有新版插件时，同一行（以及 **Hosts** 中的 **Updates** 卡片）会提供 **Update Plugin**：参见[更新 Heeler 插件与 Host Helper](updates.md)。

插件不支持原生 Windows，那里这一行显示 **Not supported on Windows**。[Herdr Core](herdr-core.md)、[Tmux](tmux.md) 和 [Rex](rex.md) Host 改用共享的 [Host Helper](host-helper.md)。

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

按需把 `claude` 换成 `codex`、`pi`、`omp`、`grok`、`opencode`、`antigravity-cli` 或 `droid`。

| 程序 | 会话说明 |
| --- | --- |
| Claude Code | 支持 macOS、Linux 和原生 Windows。在 macOS 和 Linux 上安装 [Heeler 插件](#heeler-插件) 0.16.0+ 后，Chat 可通过 Claude Answer Hook 直接向 Claude Code 发送回答，而无需模拟终端按键（参见 [Claude Code Answers](chat.md#claude-code-answers)）。 |
| Codex | 支持 macOS、Linux 和原生 Windows。请用 `codex --no-daemon` 启动，参见 [Codex](chat.md#codex)。 |
| Pi | 支持 macOS、Linux 和原生 Windows。在 macOS 和 Linux 上安装 Herdr 的 `pi` 集成。 |
| Oh My Pi | 支持 macOS、Linux 和原生 Windows。在 macOS 和 Linux 上安装 Herdr 的 `omp` 集成。 |
| Grok Build | 支持 macOS、Linux 和原生 Windows。在 macOS 和 Linux 上安装 Herdr 的 `grok` 集成。 |
| OpenCode | 支持 macOS 和 Linux。需要 OpenCode 2.x，且 Host 上装有 `sqlite3` 或 `python3`。使用自定义启动器或数据库时，参见[以其他名称运行的 OpenCode](chat.md#以其他名称运行的-opencode)。 |
| Antigravity CLI | 支持 macOS、Linux 和原生 Windows。在 macOS 和 Linux 上安装 Herdr 的 `antigravity-cli` 集成。 |
| Amp | 支持 macOS 和 Linux。使用 Heeler 的 Amp 插件，参见 [Antigravity CLI 和 Amp](chat.md#antigravity-cli-和-amp)。 |
| Droid | 支持 macOS、Linux 和原生 Windows。在 macOS 和 Linux 上安装 Herdr 的 `droid` 集成，参见 [Droid](chat.md#droid)。 |
| Devin CLI | 支持 macOS 和 Linux。需要本地 Devin 会话，且 Host 上装有 Python 3，参见 [Devin CLI](chat.md#devin-cli)。 |

- **原生 Windows（Heeler 0.1.25+）：** 7 个程序（Claude Code、Codex、Grok Build、Pi、Oh My Pi、Antigravity CLI 和 Droid）可通过 SFTP 使用 Chat；OpenCode、Amp 和 Devin CLI 以终端打开。参见 [Windows 配置](windows-setup.md#支持的功能与进一步检查)。

**成功的标志是**打开 Agent 后能看到 **Show Chat** 和它的对话。如果 Chat 显示 **Waiting for Conversation**，参见 [Chat 疑难排解](chat-troubleshooting.md#waiting-for-conversation)。

## 已知限制

- Heeler 插件以及依赖它的 Agent 通知、Live Activity、Usage 和 Claude Code Answers 需要 macOS 或 Linux。
- 扫码配对需要 macOS 或 Linux。Windows Host 请手动添加。
- 在原生 Windows 上，**Files** 文件浏览器、**Changes**、**Skills**、**Worktrees** 和 **Resume** 暂不提供（通过 SFTP 上传附件和 7 个程序的 Chat 仍可使用）。

最后核对于 2026-12-27，核对依据为 Herdr 0.9.5 和 Heeler 插件 0.16.0。
