<!-- Translated from docs/guides/tmux.md at 5274294d4 -->
# 连接 Tmux

通过 SSH 将 Heeler 连接到你在 Mac 或 Linux Host 上运行的 Tmux 服务端，与 [Herdr TUI](herdr-tui.md)、[Herdr Core](herdr-core.md) 和 [Rex](rex.md) 并列使用。每个 Tmux socket 在 Heeler 中都是其 Host 的一个 Server，可在控制台和原生 [Chat](#chat) 中直接使用其中的会话、窗口与编程 Agent。

## 开始之前

- 在 iPhone 或 iPad 上安装 [Heeler](https://apps.apple.com/app/id6797263135)。
- 在 Host 上开启 SSH：[准备 Host](overlay-networks.md#准备-host)（macOS 远程登录或 Linux OpenSSH）。Tmux Host 不支持原生 Windows（请在 WSL 中通过 SSH 运行 Tmux）。
- 登录 shell 的 `PATH` 中装有 Tmux 3.3 或更新版本（`tmux -V`，参见下方[安装或升级 Tmux](#安装或升级-tmux)）。
- 在 macOS 上已启动 Tmux 服务端（`tmux` 或 `tmux -L <name>`）。在 Linux 上可以提前启动 Tmux，在该 Server 的页面上轻点 **Start Tmux**，或稍后通过 **New Workspace** 启动。
- 可选：如果计划使用扫码配对（`npx -y heeler-pair@latest`）或 [Host Helper](host-helper.md)，需要 [Node.js](https://nodejs.org/) 20 或更新版本。注意 Ubuntu 24.04 与 Debian 12 的 `apt install nodejs` 默认安装 Node 18（版本过旧），请改用 [NodeSource](https://nodesource.com/)、`fnm`、`nvm` 或 Homebrew 安装 Node 20+。
- 让 iPhone 或 iPad 能够连通 Host：处于同一局域网下直连、通过 [Overlay Network](overlay-networks.md) 连接，或经由 [Jump Host](vps-jump-host-setup.md) 中转。一个 Host 可以配置[多条路由](host-routes.md)。

## 安装或升级 Tmux

先运行 `tmux -V` 检查版本。Heeler 要求 **Tmux 3.3 或更新版本**（3.5+ 支持 `extended-keys` 与 Shift-Return）：

- **macOS（Homebrew）：** `brew install tmux`
- **Ubuntu 24.04+ / Debian 12+：** `sudo apt update && sudo apt install tmux`（自带 3.3a / 3.4）
- **Ubuntu 22.04 / AlmaLinux 9 / Rocky Linux 9：** 系统软件源自带 Tmux 3.2a，版本过旧。请通过 [Linux 版 Homebrew](https://brew.sh/)（`brew install tmux`）、`conda`/`pixi`（`conda install -c conda-forge tmux`）、[tmux-builds 静态构建](https://github.com/tmux/tmux-builds/releases)或[源码编译](https://github.com/tmux/tmux/wiki/Installing)安装更新版本，并确保位于登录 shell 的 `PATH` 中。

## 添加 Host

Heeler 在连接或检查时绝不会启动 Tmux 服务端。

### 1. 连接

1. 在 **主机（Hosts）** 中轻点 **+**，列表为空时轻点 **手动添加（Add Manually）**。也可以改为[扫描配对码](pairing.md)，跳过本步骤直接进入[选择 Server](#2-选择-server)。
2. 输入 **地址（Address）** 和 SSH **用户（User）**。端口、Jump Host 和叠加网络在 **更多选项（More Options）** 中。
3. 选择 **设备密钥（Device Key）**、**RSA 密钥（RSA Key）** 或 **密码（Password）**。若选择 **设备密钥**，请将公钥行复制到 Host 的 `~/.ssh/authorized_keys`（并执行 `chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys`）。
4. 轻点 **连接（Connect）**，核对 Host 的密钥指纹，然后轻点 **信任并继续（Trust and Continue）**。

如果 Host 在密钥或密码之后还要求第二步验证，例如 Duo 推送或一次性验证码，Heeler 会在 **Sign In** 面板中显示 Host 的提问：输入回答并轻点 **Continue**。如果回答在输入时不被隐藏（例如用 `1` 选择 Duo 推送），可以打开 **Remember Answer**，下次由 Heeler 代为回答；在 Host 页面上轻点 **Forget Sign-In Answer** 即可清除。

| Connect | Trust |
| --- | --- |
| <a href="../images/hosts/add-host-connect.png"><img src="../images/hosts/add-host-connect.png" width="260" alt="New Host 面板的 Connect 步骤，包含 Address、User、More Options 和 Connect 按钮"></a> | <a href="../images/hosts/add-host-trust.png"><img src="../images/hosts/add-host-trust.png" width="260" alt="New Host 面板的 Trust 步骤，显示 Trust this Host?、密钥指纹、Copy the Command That Prints It 和 Trust and Continue"></a> |

### 2. 选择 Server

Heeler 会通过你的登录 shell 在不启动任何服务的情况下查看一次，并列出这台机器上运行的内容：

<a href="../images/hosts/add-host-servers.png"><img src="../images/hosts/add-host-servers.png" width="300" alt="New Host 面板的 Servers 步骤，列出已勾选的 Herdr TUI、Herdr Core 和 Tmux，以及未运行的 Rex，可选的 Name 字段以及 Add Host with 3 Servers 按钮"></a>

| Heeler 检测到 | 操作方法 |
| --- | --- |
| 一个 Tmux 服务端 | 保持勾选 **Tmux**，然后轻点 **Add Host with 1 Server**。 |
| 多个 Tmux 服务端 | 每个 socket 按名称列出，例如 `tmux -L work` 显示为 **Tmux · work**。勾选你想要的那些。 |
| 同时检测到 Tmux 与 Herdr TUI、Herdr Core 或 Rex | 勾选你想在 Heeler 中使用的每一个。它们都是这同一个 Host 的 Server。 |
| 未检测到正在运行的服务端 | 仍然添加该 Host。启动 Tmux，打开该 Host，轻点 **Scan Again**，然后开启 **Tmux**。 |

每个 Server 在 Host 页面上都有一个开关。轻点已开启的 Server 可打开它自己的页面，其中有它的检查项和 **Host Helper** 行；Host 页面上也会直接显示 **Plugin & Helper**。连接属于 Host，显示在 **Routes** 下。要在某个 socket 的服务端运行之前开启它，请在 Host 页面上轻点 **Add by Name…**，选择 **Tmux**，输入 `-L <name>` 的 socket 名称（留空表示 `default`），然后轻点 **Turn On**。不支持手动输入自定义 socket 文件路径（`tmux -S <path>`）。

| 该 Host 的页面 | Add by Name |
| --- | --- |
| <a href="../images/hosts/host-page.png"><img src="../images/hosts/host-page.png" width="260" alt="Studio Mac 的 Host 页面，显示正在运行且开关均已开启的 Herdr TUI、Herdr Core 和 Tmux，未运行的 Rex，以及 Scan Again、Add by Name…、标出在用路由的 Routes 和 Plugin & Helper"></a> | <a href="../images/hosts/add-by-name.png"><img src="../images/hosts/add-by-name.png" width="260" alt="Add by Name 面板，包含 Kind 选择器、名称输入框和 Turn On"></a> |

**成功的标志是**该 Host 所在的行显示绿色的 **Tmux** 标签，该 Host 的页面将 Tmux 列为带版本号的 **Running**，且该 Server 的页面上 **Tmux server running** 检查通过。

<a href="../images/hosts/hosts-list.png"><img src="../images/hosts/hosts-list.png" width="300" alt="Hosts 标签页显示已连接的 Studio Mac，带有 Herdr TUI、Herdr Core 和 Tmux 的绿色标签"></a>

## 无法连接时

当 Tmux 服务端停止运行时，Heeler 会自动重新检查，你也可以轻点 **Run Checks Again**：

| Host 显示 | 操作方法 |
| --- | --- |
| **No Tmux server running** | 在 Host 上启动 `tmux`（或 `tmux -L <name>`），或在 Linux 上轻点该 Server 页面上的 **Start Tmux**，或通过 **New Agent** 或 **New Terminal** 中的 **New Workspace** 启动。 |
| **Start Tmux on the Mac first** | 在 macOS 上无服务端运行时执行 **New Workspace** 会显示此提示，因为通过 SSH 启动的服务端不在你的 Mac 登录会话中，缺少登录钥匙串。请在 Mac 的“终端”中启动 `tmux`。 |
| **Tmux is not installed** | 在登录 shell 的 `PATH` 中安装 Tmux 3.3 或更新版本，然后轻点 **Run Checks Again**。 |
| **Update required** | 将 Host 上的 Tmux 升级到 3.3 或更新版本，然后轻点 **Run Checks Again**。 |

在 Linux 上当没有 Tmux 服务端运行时，在该 Server 页面的检查项下轻点 **Start Tmux** 并确认 **Start**，或在 **New Agent** 或 **New Terminal** 中选择 **New Workspace**，即可通过你的交互式登录 shell 启动服务端，使新建窗口继承你的 shell 配置。

> [!NOTE]
> 如果某个 Agent 会话的变量泄漏到了 Tmux 中，该 Server 的页面会发出提醒并说明清理方法。

## 控制台

Heeler 会直接将你的 Tmux 结构映射到控制台中，而不会改动你原有的全局选项或快捷键绑定：

- **Workspaces、Tabs 与 Panes：** 按 Tmux 自身的顺序，每个 Tmux 会话（session）是一个 Workspace，每个窗口（window）是一个 Tab，每个窗格（pane）是一个 Pane。链接到多个会话中的同一个窗口只显示一次。
- **Agents 与 Terminals：** Heeler 会把识别出的前台程序列在 **Agents** 中，包括 Droid 和 Devin。Shell 和其他程序显示在 **Terminals** 中。
- **标题：** Agent 和终端的行会显示窗格中程序设置的终端标题（去掉开头的状态符号），搜索也能找到它。仅标题本身的变化最多可能要 5 秒才会显示。标题仍为 Tmux 默认值（即主机名）的窗格视为没有标题：它的 Agent 行显示程序名称，终端行显示命令。你命名过的窗口（用 **Rename Tab**、新建时填写的 **Tab Name**，或在 Tmux 中命名）会改为在终端行显示窗口名称，与 Herdr TUI 上命名过的 Tab 一样；Tmux 按正在运行的命令自动命名的窗口不会。

| 状态 | 含义 |
| --- | --- |
| **Working** | 正在运行一轮对话。 |
| **Idle** | 在提示符处等待。 |
| **Blocked** | 等待你的回答，或在 Claude Code 中正在运行你已批准的工具。 |
| **Error** | 上报了错误，并与 **Blocked** 一起排序。 |
| **Done** | 在当前设备未打开该 Agent 时完成了一轮对话。打开该 Agent 仅会清除当前设备上的 **Done**。 |
| **Unknown** | 尚未上报状态。轻点 **Unknown** 可查看该程序在 Tmux 中需要什么配置。 |

当 Grok Build 显示 **Unknown** 时，轻点 **Unknown**，再轻点 **Turn On Grok Build's Status** 和 **Apply This Change**，即可在 `$GROK_HOME/config.toml` 或 `~/.grok/config.toml` 中设置 `program_status = "on"`，并安装 [Host Helper](host-helper.md) 以便 Heeler 读取其状态上报。可随时通过 **Undo** 或在该 Server 页面的 **Harness Edits** 下还原该文件改动。

## 启动项目

- **New Agent：** 轻点 **New Agent**，选择工作区（Tmux 会话）与目录，并从登录 shell 的 `PATH` 中选择 Agent，或从 **Settings > Agents & Accounts** 中选择 **Preset**。Heeler 会在后台新建窗口而不切换桌面端当前所在的窗口，在你未指定会话参数时以 `--no-daemon` 启动 Codex，并为本次启动的 Claude Code 自动传入 Heeler 的状态 hooks。
- **New Terminal：** 在所选工作区中打开一个运行登录 shell 的新窗口。
- **New Workspace：** 以你输入的名称创建一个新的 Tmux 会话；留空时使用 Tmux 默认编号。
- **Rename Workspace：** 在 Agent 中轻点 **More > Agent > Rename Workspace**，或在终端中轻点 **More > Terminal > Rename Workspace**，以重命名该 Tmux 会话。
- **Move to Workspace：** 从 Pane 菜单中选择一个现有工作区或 **New Workspace**。在拆分的窗口中，所选 Pane 会成为目标中的一个独立窗口，其他窗格留在原窗口中，原窗口的其他会话链接也保持不变。只含这一个 Pane 的窗口会随它一起移动。如果另一个用户会话也持有这个单窗格窗口，Heeler 会保留其链接并说明冲突。
- **Rename Agent：** 设置或清除控制台中显示的管理名称。Heeler 会把它与前台的 Agent 进程关联起来。程序仍可独立更新它的终端标题和对话标题。
- **Rename Tab：** 从 Pane 菜单设置窗口名称。指向该窗口的所有链接都会显示新名称。被明确命名的窗口会关闭 Tmux 的自动命名。新建窗口时将 **Tab Name** 留空，即使用 Host 的命名规则。
- **Worktrees：** 在 **New Agent** 中开启 **Start in a new worktree**（**Branch** 留空会生成一个 `worktree/` 分支，**Base (optional)** 用于选择起始引用，默认基于 `HEAD`），即可在独立的 Tmux 会话中检出 `~/.heeler/worktrees/<repository>/<branch>`。要移除它，轻点 **More > Agent > Worktree Details > Remove Worktree**（在终端中是 **More > Terminal**）；Heeler 会先关闭该 worktree 会话的所有窗格，再移除检出目录。

## 使用 Agent

即使同一个 Tmux 窗口被拆分为多个窗格，实时终端也会单独打开目标 Pane，任何查看者无需 Take Over 步骤即可直接输入：

- **窗口尺寸：** 当你在 iPhone 或 iPad 上查看某个 Pane 时，Heeler 会将该窗口调整为适合屏幕的尺寸，并保持在同一窗口已打开的桌面终端范围内。离开该 Pane 后会将窗口尺寸交还给其他客户端，同一会话中的其他窗口则不会被调整尺寸。
- **滚动与轻点：** 在跟踪鼠标的程序中，拖动即可滚动，**Earlier message** 和 **Newer message** 按钮可在其中逐条跳转，轻点会作为点击传给程序，与 Tmux 的 `mouse` 设置无关。窗格处于 Tmux 复制模式或其他 Tmux 模式时，这些操作都不会传给它；请先在桌面上退出该模式。
- **复制模式：** 在终端或 **Chat** 中输入、粘贴、**Send**、**Stop** 以及在 **Blocked** 提示上轻点按钮，都会先让窗格退出 Tmux 复制模式或其他 Tmux 模式，因此正在查看该窗格回滚记录的桌面终端会回到实时画面。
- **Send 与 Stop：** **Send** 在确认同一个 Agent 仍位于窗格前台、未处于 **Blocked** 状态且可接收粘贴后，才会粘贴草稿并按下回车。当状态为 **Working** 或 **Blocked** 且草稿为空时，对所有受支持的 Agent（包括 Grok Build），**Send** 都会变为 **Stop**。
- **Add：** 在 Composer 或 Direct Input 中轻点 **Add**，再轻点 **Add Image**、**Take Photo**、**Paste Image** 或 **Add File**，通过 SFTP 上传图片或文件并插入其路径。
- **Changes 与 Skills：** 从 Agent 标题栏或 **More** 菜单打开 **Changes** 以查看所在目录未提交的 Git 变更，并在 Composer、Direct Input 或 Chat 中使用 `/` 或 **Skills** 浏览并插入 Host 上的技能。
- **Close：** 关闭 Agent 或终端会关闭其对应的窗格或窗口。

### Direct Input 中的换行键

在 Tmux 默认的 `extended-keys off` 下，Tmux 不会把 **Shift-Return** 等带修饰键的回车作为独立按键转发，Heeler 也会扣留 Tmux 尚未启用的扩展按键，以免将按键名称当作普通文本输入到窗格中：

| 按键 | 在 Tmux 中的行为 |
| --- | --- |
| **Control-J** | 无需修改 Tmux 设置，即可在 Claude Code、Codex、Grok Build、OpenCode、Pi 和 Oh My Pi 中换行。 |
| **Option-Return** | 可在 Claude Code、Codex、Grok Build、OpenCode 和 Oh My Pi 中换行；在 Pi 中会直接提交。 |
| **Shift-Return** | 在 Tmux 3.5 或更新版本且 `~/.tmux.conf` 设置了 `set -g extended-keys on` 时，可在 Claude Code、OpenCode、Pi 和 Oh My Pi 中换行。在 Codex 和 Grok Build 中从 Heeler 发送 **Shift-Return** 不会生效，请改用 **Control-J** 或 **Option-Return**。 |

当 Composer 中的 **Send** 或 **Stop** 无法干净地完成时，会保留你的草稿并显示[与 Herdr Core 相同的恢复提示](herdr-core.md#使用-agent)。

## Claude Code hooks

通过 **New Agent** 启动的 Claude Code Agent 会自动上报 **Working**、**Blocked**、**Done**、**Error** 及其会话，无需修改 `~/.claude/settings.json`。

若想让你自己在 Tmux 终端中手动启动的 Claude Code Agent 也获得同样的状态与 [Chat](#chat) 会话提示：

1. 连接该 Host，在 **Hosts** 中打开它，轻点它的 **Tmux** Server，找到 **Claude Code Hooks**。
2. 在 **Default**（`~/.claude/settings.json`）或任意已添加的 [Claude Code 账号](usage.md#添加用于用量限额的账号)上轻点 **Add Hooks**。
3. 查看 Heeler 将写入的具体设置差异与脚本文件，然后轻点 **Apply This Change**。

**成功的标志是** **Claude Code Hooks** 中该配置目录所在行显示为 **On**。

- 这些 hooks 不依赖 [Host Helper](host-helper.md) 即可生效，且当 Claude Code 在 Tmux 之外运行时（包括在 Herdr TUI 或 Herdr Core 下）不会执行任何操作。
- 在尚未信任的文件夹中，Claude Code 在你接受信任提示之前不会运行任何 hook，在此之前该 Agent 会显示 **Unknown**。
- 在 Claude Code 中批准权限请求后，耗时较长的工具执行期间 Agent 可能保持 **Blocked**，此时 Composer 中仍可使用 **Stop**。如果在 Claude Code 等待模型响应时从桌面终端按 Esc 中断，状态可能保持 **Working** 直到下一次事件。
- 日后如需移除这些 hooks，回到 **Claude Code Hooks**，轻点 **Remove Hooks**，再轻点 **Apply This Change**。

## Chat

在 **Chat** 中，你可以阅读对话、**Send** 消息、**Stop** 当前轮次，并通过按钮回答 **Blocked** 提示，全程不会改变你的 Tmux 窗口尺寸：

| 程序 | 会话说明 |
| --- | --- |
| Claude Code | 通过 **New Agent** 启动或搭配 [Claude Code hooks](#claude-code-hooks) 时跟随 `/clear` 与 `/resume`；否则请使用 **Choose a Conversation**。 |
| Devin CLI | 在 macOS 和 Linux 上，打开一个带前台 ACP 写入者的[本地 Devin 会话](chat.md#devin-cli)。Host 上需要有 Python 3。 |
| Droid | 在 macOS 和 Linux 上，**New Agent** 会提供 [Droid hook](chat.md#droid)。Chat 会跟随这个终端中的对话。 |
| Codex | 以 `--no-daemon` 启动时在首条消息后绑定（参见[为什么需要 `--no-daemon`](chat.md#codex)）。 |
| Grok Build | 当 Grok Build 只列出一个对话时绑定；执行 `/new` 后，请重启或使用 **Choose a Conversation**。 |
| Pi | 通过 **New Agent** 启动或搭配 [Host Helper](host-helper.md) 时绑定；否则请使用 **Choose a Conversation**。 |
| Oh My Pi | 搭配 [Host Helper](host-helper.md)，或在首条消息打开其会话文件后绑定；否则请使用 **Choose a Conversation**。 |
| Antigravity CLI | Chat 会跟随一个经过验证的本地 Agent 会话。 |
| Amp | 在 macOS 和 Linux 上，从 Chat 安装 Heeler 的 Amp 插件，然后在 Amp 中重新加载插件（**Ctrl+O** → **plugins › reload**）。Chat 会在当前线程中阅读和发送；附件、命令和审批请使用终端。 |
| OpenCode | 支持 macOS 和 Linux。由 Heeler 启动时，或搭配 Heeler 的 OpenCode 插件（从 Chat 中提供）时绑定。否则请使用 **Choose a Conversation**。 |

当 Chat 无法证实某个 Pane 当前显示的是哪个对话时，会显示 **Can't Tell the Conversation** 以及 **Check Again** 和 **Choose a Conversation**。如果 Chat 仍在显示已保存的消息，轻点输入框上方的 **Can't Tell the Conversation** 一行即可看到它们。选择对话并轻点 **Use This Conversation** 后，在该 Agent 或 Tmux 服务端结束之前，Heeler 都会为该 Pane 记住这一选择。

当 Chat 显示 Agent 的当前轮次时，**Stop** 会先确认同一轮次仍在该对话中运行，你选择的对话也一样。你选择的 Codex 对话例外：Codex 可能在同一个 Pane 的 side chat 中运行另一轮，请在终端中停止它。如果该 Pane 已切换到另一个对话，或该轮次已经结束，Stop 不会按下任何键，并提示无法确认当前轮次。请检查对话，或在 Agent 的终端中停止它。

Heeler 连接后会在后台读取每个 Agent 的对话，因此打开 Chat 时历史已经读好，该 Agent 也会保留一份[已保存的 Chat](chat.md#host-离线时)。只有当 Heeler 能确定该 Pane 处于哪个对话，或你选择过对话时，它才会读取；OpenCode、Amp 和 Devin CLI 只在其 Chat 打开时读取。

## Host Helper

日常使用终端与 Chat 不需要 Host Helper。在装有 Node.js 20 或更新版本的 macOS 或 Linux Host 上安装一次共享的 [Host Helper](host-helper.md)（Ubuntu 24.04 / Debian 12 请勿使用 `apt` 自带的 Node 18，改用 [NodeSource](https://nodesource.com/)、`fnm`、`nvm` 或 Homebrew 安装 Node 20+），可额外启用：

- **Agent Notifications**（**Blocked**、**Error** 与 **Done**）、应用内横幅以及 **Live Activity**；
- **[Usage](usage.md)**（Token Usage、Usage Limits 以及主屏幕和锁定屏幕小组件）；
- **Codex、Grok Build、OpenCode、Oh My Pi 与 Antigravity CLI 状态：** 为运行这些程序的窗格上报 OSC 7501 状态（Grok Build 还需开启 **Turn On Grok Build's Status**）；
- **Pi 与 Oh My Pi 状态及 Chat：** 安装 Heeler 扩展，使你手动启动的窗格也能上报 **Idle**、**Working**、**Done**、**Error** 及当前 Chat 对话；
- **Claude Code 桌面端 Esc 清理：** 当你在桌面端按 Esc 拒绝权限提示时自动清除 **Blocked**。

在 Host 页面的 **Plugin & Helper** 下或 **Tmux** Server 的页面中打开 **Host Helper**，然后按[安装 Helper](host-helper.md#安装-helper) 操作（状态说明、linger 与修复见[检查与修复](host-helper.md#检查与修复)）。移除 Host Helper 后，你已添加的 [Claude Code hooks](#claude-code-hooks) 仍会继续工作。

每种通知的含义，以及收不到通知时该检查什么，参见[接收 Agent 通知与 Live Activity](notifications.md)。

## 已知限制

- **仅限装有 Tmux 3.3 或更新版本的 macOS 和 Linux：** 不支持原生 Windows，且仅支持通过 `-L` socket 名称而非自定义 `-S` 路径指定 Tmux 服务端。
- **早于 3.5 的 Tmux：** **Shift-Return** 不会送达 Agent；请改用 **Control-J**（或在 Pi 之外使用 **Option-Return**）。
- **`window-size largest` 下缩小桌面终端：** 当其他终端自行改变尺寸时 Tmux 不会发出通知，因此在 `window-size largest` 下，若桌面终端未分离或切换窗口而直接缩小，窗口尺寸会在下一次窗口或客户端变动时才重新收紧；若读取客户端尺寸失败，Heeler 不会改动窗口尺寸。
- **同时查看：** 可以在桌面端和 Heeler 中打开同一个 Pane，两边都能输入。不提供 Templates 和窗格缩放。
- **暂无 Connection slow…：** Herdr TUI、Herdr Core 和 Rex Host 会在连接检查遇到缓慢的链路而迟迟没有应答时，在已打开的 Agent 的标题中显示 **Connection slow…**。Tmux Host 暂不显示。
- **Pi 与 Oh My Pi 扩展：** 扩展会上报 **Idle**、**Working**、**Done** 与 **Error**，不上报 **Blocked**；通过 `npx` 启动的 Pi 不会加载扩展。
- **已重定向输出的窗格：** 如果你已经在 Tmux 中自行重定向某个窗格的输出，Heeler 不会改动它，其中的 Codex、Grok Build、OpenCode、Oh My Pi 或 Antigravity CLI 会保持 **Unknown**。
- **包装脚本：** 以子进程方式启动 Agent 的脚本会留在 **Terminals** 中；请在脚本末尾使用 `exec`（例如 `exec claude "$@"`），让 Agent 直接主导窗格。

最后核对于 2026-12-27，核对依据为搭载 Tmux 3.3、3.3a、3.4 与 3.7b 的 macOS、Debian 12 和 Ubuntu 24.04 Host 以及 Host Helper 0.5.28。
