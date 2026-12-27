<!-- Translated from docs/guides/herdr-core.md at 8c846315 -->
# 连接 Herdr Core

Herdr 桌面端中的 Agent 归属于 Herdr Core，这是一个独立于 [Herdr TUI](herdr-tui.md) 的服务端。在同时运行两者的机器上，它们各自是 Heeler 中同一个 Host 的一个 Server。大多数人在 Mac 上搭配 Herdr 桌面端运行 Herdr Core，Heeler 也支持连接无界面 Linux Herdr Core 与[原生 Windows](#native-windows) `herdr-core.exe`。在 macOS 和 Linux 上，Agent 通知、实时活动和用量统计需要 [Host Helper](#host-helper)。

## 开始之前

- 在 iPhone 或 iPad 上安装 [Heeler](https://apps.apple.com/app/id6797263135)（概览以及与官方 Herdr 应用的对比，参见 [Herdr on iPhone and iPad](https://heelerapp.com/herdr)）。
- 在 Host 上开启 SSH：macOS 或 Linux 参见[准备 Host](overlay-networks.md#准备-host)，Windows 参见 [Windows 配置](windows-setup.md#1-启用-ssh)。
- 已安装并运行 Herdr 桌面端或独立版 Herdr Core（参见下方[安装并启动 Herdr Core](#安装并启动-herdr-core)）。
- 可选：如果在 macOS 或 Linux 上使用扫码配对（`npx -y heeler-pair@latest`）或 [Host Helper](#host-helper)，需要 [Node.js](https://nodejs.org/) 20 或更新版本。注意 Ubuntu 24.04 和 Debian 12 的 `sudo apt install nodejs` 默认安装 Node 18（版本过旧），请改用 [NodeSource](https://nodesource.com/)、`fnm`、`nvm` 或 Homebrew 安装 Node 20+。
- 让手机能够连通 Host：处于同一局域网下直连、通过 [Overlay Network](overlay-networks.md) 连接，或经由 [Jump Host](vps-jump-host-setup.md) 中转。一个 Host 可以配置[多条路由](host-routes.md)。

## 安装并启动 Herdr Core

Herdr 提供两款独立产品：**Herdr 桌面端**（底层运行 **Herdr Core**）与 **Herdr TUI**（终端版，位于 `herdr.dev/tui/`）。使用 Herdr Core 无需安装 Herdr TUI。

- **macOS（Herdr 桌面端）：** 前往 [herdr.dev/download](https://herdr.dev/download/) 下载并打开桌面端应用，打开后会自动启动 Herdr Core。
- **Linux（独立版 Herdr Core）：** 从 [herdr.dev/core](https://herdr.dev/core/) 安装静态二进制文件并启动服务端：

  ```sh
  curl -fsSL https://releases.herdr.dev/core/install.sh | sh
  ~/.local/bin/herdr-core server start
  ```

  如需直接运行 `herdr-core`，请将 `~/.local/bin` 加入 shell 的 `PATH`。Heeler 通过 SSH 连接时也会自动检测 `~/.local/bin/herdr-core`。
- **Windows：** 前往 [herdr.dev/download](https://herdr.dev/download/) 或 [herdr.dev/core](https://herdr.dev/core/) 安装，然后参阅 [Native Windows](#native-windows)。

## 添加 Host

Heeler 在连接或检查时绝不会启动 core。请先启动 Herdr 桌面端或 Herdr Core。

### 1. 连接

1. 在 **主机（Hosts）** 中轻点 **+**，列表为空时轻点 **手动添加（Add Manually）**。在 Mac 或 Linux 机器上也可以改为[扫描配对码](pairing.md#配对没有-herdr-的机器)，跳过本步骤直接进入[选择 Server](#2-选择-server)。
2. 输入 **地址（Address）** 和 SSH **用户（User）**。端口、Jump Host 和叠加网络在 **更多选项（More Options）** 中。
3. 选择 **设备密钥（Device Key）**、**RSA 密钥（RSA Key）** 或 **密码（Password）**。若选择 **设备密钥**，在 macOS 或 Linux 上将公钥行复制到 `~/.ssh/authorized_keys`（并执行 `chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys`）。在 Windows 上请遵循[在 Windows 上配置设备密钥](windows-setup.md#在-windows-上配置设备密钥)，因为 Windows 管理员账户必须写入 `C:\ProgramData\ssh\administrators_authorized_keys` 而非 `~/.ssh/authorized_keys`。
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
| Herdr Core | 保持勾选，然后轻点 **Add Host with 1 Server**。 |
| Herdr Core 与 Herdr TUI 或 Tmux 并存 | 勾选你想在 Heeler 中使用的每一个。它们都是这同一个 Host 的 Server。 |
| 未检测到 Herdr Core | 仍然添加该 Host。启动 core，打开该 Host，轻点 **Scan Again**，然后开启 **Herdr Core**。 |
| 以 `HC_SESSION=<name>` 启动的 core | 在 macOS 或 Linux 上运行时，它会列为 **Herdr Core · name**：勾选你想用的每一个。已停止的 core，或在 Windows 上，请添加该 Host 并打开它，轻点 **Add by Name…**，选择 **Herdr Core**，输入该名称并轻点 **Turn On**。 |

每个 Server 在 Host 页面上都有一个开关。轻点已开启的 Server 可打开它自己的页面，其中有它的检查项和 Host Helper。连接属于 Host，显示在 **Routes** 下。之后才启动的具名 core，轻点 **Scan Again** 后会出现在这里，默认关闭。

| 该 Host 的页面 | Add by Name |
| --- | --- |
| <a href="../images/hosts/host-page.png"><img src="../images/hosts/host-page.png" width="260" alt="Studio Mac 的 Host 页面，显示正在运行且开关均已开启的 Herdr TUI、Herdr Core 和 Tmux，未运行的 Rex，以及 Scan Again、Add by Name…、标出在用路由的 Routes 和 Plugin & Helper"></a> | <a href="../images/hosts/add-by-name.png"><img src="../images/hosts/add-by-name.png" width="260" alt="Add by Name 面板，包含 Kind 选择器、名称输入框和 Turn On"></a> |

**成功的标志是**该 Host 所在的行显示绿色的 **Herdr Core** 标签，该 Host 的页面将 Herdr Core 列为带版本号的 **Running**，且该 Server 的页面上 **Herdr Core running** 检查通过。

<a href="../images/hosts/hosts-list.png"><img src="../images/hosts/hosts-list.png" width="300" alt="Hosts 标签页显示已连接的 Studio Mac，带有 Herdr TUI、Herdr Core 和 Tmux 的绿色标签"></a>

## 无法连接时

当 core 停止运行时，Heeler 会自动重新检查，你也可以轻点 **Run Checks Again**：

| Host 显示 | 操作方法 |
| --- | --- |
| **Herdr Core is not running** | 启动 Herdr 桌面端或 Herdr Core。以其他名称启动的 core 是一个独立的 Server：在 Host 页面上轻点 **Scan Again** 后开启它，在 Windows 上则使用 **Add by Name…**。如果崩溃留下了套接字文件，请启动 core 或允许 stream-local 转发。 |
| **Herdr Core is not installed** | 将 Herdr Core 安装到 SSH `PATH`、`~/.local/bin/herdr-core`，或使用其 Windows 安装程序安装，然后轻点 **Run Checks Again**。 |
| **Herdr Core needs an update** | 运行该 Server 的页面上显示的更新命令，然后轻点 **Run Checks Again**。 |
| **The SSH server refuses socket forwarding** | 在 `sshd_config` 中设置 `AllowStreamLocalForwarding yes`，重载 `sshd`，然后轻点 **Run Checks Again**。 |
| **The Herdr Core socket path is too long** | 使用更短的会话名称或套接字路径。 |

在 Linux 上当 core 停止时，轻点检查项下方的 **Start Herdr Core** 并确认 **Start**，即可通过登录 shell 启动该会话并开启 systemd linger。在 macOS 和 Windows 上，该 Server 的页面会显示需要在本机运行的命令。

## 控制台

当 core 归属于 Herdr 桌面端时，Heeler 会跟随它的空间与标签页：

- **桌面端空间与标签页：** 每个桌面端空间都按桌面端的顺序显示为一张工作区（Workspace）卡片，标签页显示为 **Tab “name”** 或 **Tab N**。
- **其他终端：** 子终端会加入其父终端所在的卡片。其余终端按 git 检出目录或启动文件夹分组。
- **Agents 与 Terminals：** 上报状态的编程 Agent 与非 shell 程序显示在 **Agents** 中。Shell 保留在 **Terminals** 中。

| 状态 | 含义 |
| --- | --- |
| **Working** | 正在运行一轮对话。 |
| **Idle** | 在提示符处等待。 |
| **Blocked** | 等待你的回答。 |
| **Error** | 上报了错误，并与 **Blocked** 一起排序。 |
| **Done** | 在当前设备未打开该 Agent 时完成了一轮对话。打开该 Agent 仅会清除当前设备上的 **Done**。 |
| **Unknown** | 尚未上报状态。轻点 **Unknown** 查看原因。 |

在 macOS 和 Linux 上，当 Grok Build 显示 **Unknown** 时，轻点 **Turn On Grok Build's Status** 和 **Apply This Change**，即可在 `$GROK_HOME/config.toml` 或 `~/.grok/config.toml` 中设置 `program_status = "on"`。可通过 **Undo** 或在该 Server 的页面上的 **Harness Edits** 下还原。

**Move to Workspace** 可将终端移到另一个桌面端空间或一个新空间，无论桌面端是否在运行。在 macOS 和 Linux 上且桌面端正在运行时，在 Agent 中轻点 **More > Agent > Rename Workspace**（在终端中是 **More > Terminal**），即可在两个应用中同步重命名该空间。你还可以用 **Rename Agent** 在 Heeler 中设置管理别名，并从行菜单或 **More** 菜单中 **Copy Pane ID**。

## 启动项目

- **New Agent：** 轻点 **New Agent**，选择工作区，并从登录 shell 的 `PATH` 中选择 Agent，或从 **Settings > Agents & Accounts** 中选择 **Preset**。只要你填写的参数尚未指定会话，Heeler 就会在支持时传入会话标志，并以 `--no-daemon` 启动 Codex。
- **New Terminal：** 在 core 所运行的 shell 中打开一个终端，并在桌面端空间中新增一个标签页。
- **New Workspace：** 在 **Workspace** 菜单中选择 **New Workspace**。在 macOS 和 Linux 上且桌面端正在运行时，**Workspace name (optional)** 会为该空间命名。
- **Templates：** `~/.config/herdr-core/templates` 或 `$XDG_CONFIG_HOME/herdr-core/templates` 中的角色会显示在 **New Agent** 的 **Templates** 下，并直接运行其命令。
- **Worktrees：** 在 macOS 和 Linux 上，在 **New Agent** 中开启 **Start in a new worktree**（**Branch** 留空会生成一个 `worktree/` 分支，**Base (optional)** 用于选择起始引用，默认基于 `HEAD`），即可检出 `~/.herdr/worktrees/<repository>/<branch>`。要移除它，轻点 **More > Agent > Worktree Details > Remove Worktree**（在终端中是 **More > Terminal**）。Heeler 会先结束该工作区的全部终端，再移除检出目录。

> [!NOTE]
> 如果 Herdr Core 继承了 `CLAUDECODE` 或 `TMUX` 等环境变量，该 Server 的页面会显示 **Core Environment**，列出每个变量及其影响。请从干净的终端重启 core 以清除它们。

## 使用 Agent

实时终端共享 Host 的连接，任何查看者无需 Take Over 步骤即可直接输入。你可以使用 Direct Input 或 Composer：

- **Send 与 Stop：** 仅当同一个 Agent 仍持有该终端时，**Send** 才会粘贴草稿并按下回车。当状态为 **Working** 且草稿为空时，**Send** 会变为 **Stop**。对于 Grok Build，请通过 Direct Input 或工具键盘按下 **Control-C**。
- **Add：** 在 Composer 或 Direct Input 中轻点 **Add**，再轻点 **Add Image**、**Take Photo**、**Paste Image** 或 **Add File**，即可上传图片或文件并插入其路径。
- **Close：** 关闭标签页或窗格会结束其终端。
- **连接缓慢：** Heeler 会定期检查连接。某次检查等待 core 超过 15 秒时，已打开的 Agent 的标题会显示 **Connection slow…**，此时你无法输入或发送。core 应答后，输入随即恢复，无需重新连接。如果 core 连续 20 秒没有发送任何数据，或 30 秒内仍无应答，Heeler 会重新连接。Heeler 回到前台时会再检查一次，如果 core 在 5 秒内没有应答，会立即重新连接。

如果 Host 未响应某一步 Send，Heeler 绝不会重复发送该消息，而是提供 **Edit Draft** 以便你先检查终端。当 **Send** 或 **Stop** 无法干净地完成时，Composer 会保留草稿并显示提示：

| 提示 | 操作方法 |
| --- | --- |
| **stayed in the Agent's input unsubmitted** | 再次发送前，请先在终端中提交或清空该文本。 |
| **may still be in the terminal** | Agent 在提交前已退出。请先检查终端。 |
| **not accepting a paste** | 等待提示符出现，或使用 Direct Input 输入。 |
| **waiting on its question on screen** | 请先回答 **Blocked** 提示，然后再发送。 |
| **still shows Working** | 如果仍想停止，请再次轻点 **Stop**。 |
| **may or may not have reached the Agent** | Heeler 不会重发 **Stop**。请先查看终端。 |

## Chat

在 **Chat** 中，你可以阅读对话、发送消息、停止当前轮次，并通过按钮回答 **Blocked** 提示：

| 程序 | 会话说明 |
| --- | --- |
| Claude Code | 支持 macOS、Linux 和 Windows。在提示符处绑定，并跟随 `/clear` 与 `/resume`。 |
| Devin CLI | 在 macOS 和 Linux 上，打开一个带前台 ACP 写入者的[本地 Devin 会话](chat.md#devin-cli)。Host 上需要有 Python 3。 |
| Droid | 在 macOS 和 Linux 上，**New Agent** 会提供 [Droid hook](chat.md#droid)。Chat 会跟随这个终端中的对话。 |
| Codex | 支持 macOS 和 Linux。以 `--no-daemon` 启动时在首条消息后绑定。 |
| Grok Build | 支持 macOS、Linux 和 Windows。当 Grok Build 的进程只列出一个对话时绑定。执行 `/new` 后，请重启，或在 macOS 和 Linux 上使用 **Choose a Conversation**。 |
| Pi | 支持 macOS、Linux 和 Windows。搭配 [Host Helper](#host-helper)、在 Windows 上搭配 Heeler 的扩展，或由 Heeler 启动时绑定。否则请使用 **Choose a Conversation**。 |
| Oh My Pi | 支持 macOS、Linux 和 Windows。搭配 [Host Helper](#host-helper)、在 Windows 上搭配 Heeler 的扩展，或在首条消息使其持有会话文件后绑定。否则请使用 **Choose a Conversation**。 |
| Antigravity CLI | 支持 macOS 和 Linux。等待首条消息（从 Chat 或终端发送），之后跟随该会话和 `/clear`。 |
| Amp | 在 macOS 和 Linux 上，从 Chat 安装 Heeler 的 Amp 插件，然后在 Amp 中重新加载插件（**Ctrl+O** → **plugins › reload**）。Chat 会在当前线程中阅读和发送；附件、命令和审批请使用终端。 |
| OpenCode | 支持 macOS 和 Linux。由 Heeler 启动时，或搭配 Heeler 的 OpenCode 插件（从 Chat 中提供）时绑定。否则请使用 **Choose a Conversation**。 |

- **Can't Tell the Conversation：** 当 Chat 无法证实当前对话时，会显示 **Can't Tell the Conversation** 以及解决方法和 **Check Again**。如果 Chat 仍在显示已保存的消息，轻点输入框上方的 **Can't Tell the Conversation** 一行即可看到它们。在 macOS 和 Linux 上，轻点 **Choose a Conversation**，预览对话后轻点 **Use This Conversation**。
- **Stop：** 当 Chat 显示 Agent 的当前轮次时，**Stop** 会先确认同一轮次仍在该对话中运行，你选择的对话也一样。你选择的 Codex 对话例外：Codex 可能在同一个终端的 side chat 中运行另一轮，请在终端中停止它。如果终端已切换到另一个对话，或该轮次已经结束，Stop 不会按下任何键，并提示无法确认当前轮次。请检查对话，或在 Agent 的终端中停止它。
- **后台读取：** 在 macOS 和 Linux 上，Heeler 连接后会在后台读取每个 Agent 的对话，因此打开 Chat 时历史已经读好，该 Agent 也会保留一份[已保存的 Chat](chat.md#host-离线时)。只有当 Heeler 能确定该终端处于哪个对话，或你选择过对话时，它才会读取；OpenCode、Amp 和 Devin CLI 只在其 Chat 打开时读取。
- **Windows 上的 Pi 与 Oh My Pi：** 在 Chat 中轻点 **Add Heeler's Extension…**，查看 `.pi\agent\extensions`、`.omp\agent\extensions` 以及 Oh My Pi 配置文件夹，轻点 **Add to … Folders** 写入 `heeler-session.js`，然后重启该 Agent。

## Host Helper

Host Helper 是 Heeler 安装在 macOS 或 Linux Herdr Core Host 上的一个小型后台服务。Herdr Core 无法运行插件，因此关闭 Heeler 后，Host 上没有任何程序会把 Agent 的动态告诉你的设备。Host Helper 会跟随 core，并向你的设备发送加密通知。Herdr TUI Host 由 [Heeler 插件](herdr-tui.md#heeler-插件)提供这些功能，不需要 Host Helper。

| | 未安装 Helper | 已安装 Helper |
| --- | --- | --- |
| 连接、终端，以及 Claude Code、Codex、Grok Build、Antigravity CLI、Devin CLI、Droid、Amp 和 OpenCode 的 Chat | 可用 | 可用 |
| **Agent Notifications**（含应用内横幅） | 无 | **Blocked**、**Error** 和 **Done**，关闭 Heeler 后也能收到 |
| **Live Activity** | 无 | 关闭 Heeler 后仍会持续更新 |
| **Usage** | 无 | Token Usage 和 Usage Limits |
| **Pi** 与 **Oh My Pi** 的 Chat | Pi 仅在由 Heeler 启动时绑定，Oh My Pi 在首条消息使其持有会话文件后绑定 | 跟随每个 Agent 的会话，包括 `/new` 之后的新会话 |

Host Helper 绝不会启动 core；没有 core 运行时，它会等待。它写入的所有内容都会在安装前列出，**Remove** 会将其全部删除。Heeler 绝不会修改 Claude Code 的设置或 Codex 的 hooks。

### 1. 查看将写入的文件

1. 在 **Hosts** 中打开该 Host，轻点它的 **Herdr Core** Server，再轻点 **Host Helper**。
2. 在 **Files This Writes** 下依次轻点 **Helper**、**systemd Unit**（Linux）或 **LaunchAgent**（macOS）以及 **Pi & Oh My Pi**，浏览它们的文件夹：Linux 上的 `~/.local/share/heeler/host-helper` 或 macOS 上的 `~/Library/Application Support/heeler/host-helper`、服务文件，以及 Pi 和 Oh My Pi 的 `agent/extensions` 文件夹。

<a href="../images/herdr-core/host-helper-sheet.png"><img src="../images/herdr-core/host-helper-sheet.png" width="300" alt="安装前的 Host Helper 面板：显示 Not Installed 和 Install 按钮，Files This Writes 下列出 Helper、LaunchAgent 和 Pi & Oh My Pi 及其文件数"></a>

### 2. 安装 Helper

Helper 需要 Host 上装有 Node.js 20 或更新版本，在 Linux 上以 `systemd` 用户服务运行，在 macOS 上以 `launchd` LaunchAgent 运行。Ubuntu 24.04 与 Debian 12 的 `apt install nodejs` 默认安装 Node 18，会被 Helper 拒绝；请改用 [NodeSource](https://nodesource.com/)、`fnm`、`nvm` 或 Homebrew 安装 Node 20+。

1. 轻点 **Install**。
2. 在 Linux 上，如果出现 **Systemd Linger**，请轻点 **Turn On Linger** 以在注销后保持 Helper 运行。该按钮会运行不带 `sudo` 的 `loginctl --no-ask-password enable-linger`。当 Host 拒绝时，面板会显示供管理员运行的 `sudo loginctl enable-linger <user>`。

**成功的标志是** **Host Helper** 行显示已安装的版本号，且面板显示 **The Host Helper is running.**

macOS 可能会提示 `node` 可在后台运行，并将其列在“登录项”下。Mac 重启后，只有当打开该 Server 的页面或允许通知的设备连接并由 Heeler 读取 Helper 时，Helper 才会重新运行。在 Mac 上，Claude Code 的 Usage Limits 可能会显示 **need your own login on this Mac**，而 Token Usage 仍会正常统计。

| 行显示 | 含义 |
| --- | --- |
| **Not Installed** | 轻点 **Install**。 |
| 版本号 | 正在运行。当内置了更新版本时，轻点 **Update**。 |
| **Damaged** | 文件被修改或缺失。轻点 **Repair**。 |
| **Node.js Missing** | 安装当前版本的 Node.js，然后轻点 **Run Checks Again**。该行的详情会给出最低版本要求。 |
| **Linger Off** | 注销后会停止运行。轻点 **Turn On Linger**。 |
| **Node.js Moved** | 服务所使用的 Node.js 路径已变动。轻点 **Repair**。 |
| **Service Failed** | 已停止或无法持续运行。轻点 **Repair**。 |
| **Not Available** | 原生 Windows 与无 `systemd` 的 Linux 不提供 Host Helper。 |

### 3. 开启通知

1. 前往 **Settings > Notifications**，打开 **Agent Notifications**。第一次打开时，轻点 **Continue**，并在 iOS 询问时允许通知。
2. 在同一页选择 **Done** 和 **Live Activity**，它们对所有 Host 生效。
3. 轻点 **Hosts**，确认该 Host 的开关已打开。你添加的每台 Host 都默认开启。

<a href="../images/herdr-core/notifications.png"><img src="../images/herdr-core/notifications.png" width="260" alt="Notifications 页面：Agent Notifications、Done、Live Activity 和 In-App Banner Sound 均已开启，Hosts 显示 1 of 1"></a>

**成功的标志是**该 Host 名称下方显示 **Herdr Core**，且 **Needs Setup** 下没有列出它。此后即使关闭 Heeler，这台设备也会收到 **Blocked**、**Error** 和 **Done** 通知，轻点通知即可打开对应的 Agent。

如果 **Needs Setup** 下列出了该 Host，轻点它打开 Host Helper，并对照上表处理对应状态。

每种通知的含义、Live Activity，以及收不到通知时该检查什么，参见[接收 Agent 通知与 Live Activity](notifications.md)。

### 移除 Helper

打开 **Host Helper** 并轻点 **Remove**，即可停止服务并删除其文件、扩展与目录。

## Native Windows

通过 OpenSSH 添加 Windows 机器：

- **路径与启动：** Heeler 会查找 `%LOCALAPPDATA%\Programs\herdr-core\herdr-core.exe`，且仅在其命名管道存在时连接。请在桌面会话的非管理员 PowerShell 窗口中运行该 Server 的页面给出的命令来启动 core。
- **可用功能：** 工作区、状态、实时终端、**New Terminal**、**New Agent** 与 **New Workspace**。**New Agent** 通过 Windows PowerShell 运行并读取其配置文件，而非 PowerShell 7 的配置文件。在桌面端为工作区命名之前，**New Workspace** 会使用检出目录或文件夹名称。Composer 的 **Send**、**Stop** 与在 `%LOCALAPPDATA%\herdr-core\<session>\files\<terminal>\` 下单文件上限 8 MiB 的 **Add** 均可使用，同时支持 Claude Code、Grok Build、Pi 与 Oh My Pi 的 **Chat**。
- **Windows 上不提供的功能：** **Rename Workspace**、**Worktrees**、**Changes**、**Skills**、**Choose a Conversation**、自动修改配置，以及显示为 **Not Available** 的 **Host Helper**。

## 已知限制

- **重命名工作区与 Move to Workspace：** 重命名工作区需要 macOS 和 Linux 上正在运行的 Herdr 桌面端。由文件夹派生的工作区无法重命名，也不能作为移动目标。
- **使用 `/new` 开始新对话：** 在 Codex 中执行 `/new` 后，请先使用终端，直到退出并运行 `codex resume --no-daemon`。在未安装 Host Helper 的 Pi 中，只有在从 Chat 发送的消息未出现在旧对话中之后，才会察觉到 `/new`。
- **Federated Terminals：** 不显示。请将另一台机器作为单独的 Host 添加。
- **包装脚本：** 以子进程方式运行 Agent 的脚本会留在 **Terminals** 中。请用 `exec` 启动 Agent（例如 `exec claude "$@"`），它才会显示在 **Agents** 中。
- **在 Linux 上以 `root` 运行：** 以 `root` 运行 `herdr-core` 可以正常使用基础终端和 linger，但会禁用 OSC 7577 恢复功能（`herdr-core` 要求非特权用户以启用 OSC 7577 恢复）。建议尽量使用普通用户账户。
- **首次使用无 `~/.zshrc` 的 `zsh`：** `zsh` 会打开其配置向导，新启动的 Agent 会一直等待，直到你完成向导或创建 `~/.zshrc`。

最后核对于 2026-12-07，核对依据为 Herdr Core 0.1.23 与 Herdr 桌面端 0.1.13。
