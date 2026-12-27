<!-- Translated from docs/guides/rex.md at 9dcc1b3ff -->
# 连接 Rex

[Rex](https://www.superlogical.com/rex/docs/linux/installation) 是一款跨 macOS、Linux 和 Windows 的终端会话服务端，用于持久运行你的 Shell 与编程 Agent。通过 SSH 将 Heeler 连接到你账户下已在运行的 Rex 服务端，即可在 iPhone 或 iPad 上打开终端、启动新 Agent，并使用原生 [Chat](#chat)。Host 上的 Rex 服务端在 Heeler 中是该 Host 的一个 Server，与 [Herdr TUI](herdr-tui.md)、[Herdr Core](herdr-core.md) 和 [Tmux](tmux.md) 并列。

## 开始之前

- 推荐安装 [Heeler](https://apps.apple.com/app/id6797263135) 0.1.25 或更新版本（macOS/Linux 基础连接需 0.1.21+，原生 Windows 与 New Terminal 需 0.1.24+）。
- Host 上已安装并在你用于 SSH 登录的同一账户下运行 Rex（参见下方[安装并启动 Rex](#安装并启动-rex)）。Heeler 只连接已在运行的 Rex 服务端，绝不会自行启动。
- 在 Host 上开启 SSH：macOS 或 Linux 参见[准备 Host](overlay-networks.md#准备-host)，Windows 参见 [Windows 配置](windows-setup.md#1-启用-ssh)。在 Windows 上需确保 `rex.exe` 位于该账户的 `PATH` 中（WinGet 安装时会自动加入）；Heeler 通过 Rex 自带的 stdio 桥接连接服务端，Windows 上的 [Chat](#chat) 支持 Claude Code、Grok Build、Pi 和 Oh My Pi。
- 在 macOS 或 Linux 上，SSH 服务端需允许转发到 Unix socket（OpenSSH 默认即允许）。如果 `sshd_config` 设置了 `AllowStreamLocalForwarding no` 或 `AllowTcpForwarding no`，Heeler 将无法连接 Rex。在开启 SELinux enforcing 模式的 Fedora、RHEL 及其衍生版上，参见 [Fedora 或 RHEL 主机上的 SELinux](selinux.md)。
- 可选：如果在 macOS 或 Linux 上使用扫码配对（`npx -y heeler-pair@latest`）或 [Host Helper](host-helper.md)，需要 [Node.js](https://nodejs.org/) 20 或更新版本。注意 Ubuntu 24.04 和 Debian 12 的 `apt install nodejs` 默认安装 Node 18（版本过旧），请改用 [NodeSource](https://nodesource.com/)、`fnm`、`nvm` 或 Homebrew 安装 Node 20+。
- 让 iPhone 或 iPad 能够连通 Host：处于同一局域网下直连、通过 [Overlay Network](overlay-networks.md) 连接，或经由 [Jump Host](vps-jump-host-setup.md) 中转。一个 Host 可以配置[多条路由](host-routes.md)。

## 安装并启动 Rex

按 [Rex 安装指南](https://www.superlogical.com/rex/docs/linux/installation) 为你的平台安装 Rex，然后在自己的用户账户下启动个人 Rex 服务端：

- **Linux：** 安装 Rex 并启动当前用户的个人服务端：

  ```sh
  curl -fsSL https://pkgs.superlogical.com/rex/install.sh | sh
  rex server install
  ```

  在容器或无法访问 `systemctl --user` 的非 systemd 环境中，请改用 `rex server start` 直接启动服务端。

  > [!WARNING]
  > 个人 SSH 登录时**不要**运行 `sudo systemctl enable --now rex.service`。该系统服务以共享的 `rex` 账户运行，会导致你用自己的账户登录时 Heeler 提示 **Socket found, but this account cannot use it**（或 **Rex was not found on this Host**）。请始终以 Heeler 登录所用的同一 SSH 用户运行 `rex server install`（或 `rex server start`）。

- **macOS / Windows：** 从 [Rex 文档](https://www.superlogical.com/rex/docs/linux/installation)（Windows 亦可通过 WinGet）安装 Rex，并在连接前以当前登录账户启动 Rex 应用或运行 `rex server start`。

## 添加 Host

Heeler 只查找正在运行的服务端。只有当你在 **终端（Terminals）** 或 **Agent（Agents）** 中发起请求时，才会启动终端或 Agent。在 Mac 或 Linux 上它从不运行 `rex` 命令；在 Windows 上，由于 SSH 无法直接访问 Rex 的命名管道，每个连接都会运行 `rex __internal dial-stdio --autostart=false`，即 Rex 自己的命令通过 SSH 使用的桥接，它不会启动服务端。

### 1. 连接

1. 在 **主机（Hosts）** 中轻点 **+**，列表为空时轻点 **手动添加（Add Manually）**。在 macOS 和 Linux 上也可以改为[扫描配对码](pairing.md)，跳过本步骤直接进入[选择 Server](#2-选择-server)；在原生 Windows 上，请手动添加 Host。
2. 输入 **地址（Address）**，并以运行 Rex 的账户作为 SSH **用户（User）**。端口、Jump Host 和叠加网络在 **更多选项（More Options）** 中。
3. 选择 **设备密钥（Device Key）**、**RSA 密钥（RSA Key）** 或 **密码（Password）**。若选择 **设备密钥**，在 macOS 或 Linux 上将公钥行复制到 `~/.ssh/authorized_keys`（并执行 `chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys`）。在 Windows 上请遵循[在 Windows 上配置 Device Key](windows-setup.md#在-windows-上配置-device-key)（Windows 管理员账户必须写入 `C:\ProgramData\ssh\administrators_authorized_keys`）。
4. 轻点 **连接（Connect）**，核对 Host 的密钥指纹，然后轻点 **信任并继续（Trust and Continue）**。

如果 Host 在密钥或密码之后还要求第二步验证，例如 Duo 推送或一次性验证码，Heeler 会在 **Sign In** 面板中显示 Host 的提问：输入回答并轻点 **Continue**。如果回答在输入时不被隐藏（例如用 `1` 选择 Duo 推送），可以打开 **Remember Answer**，下次由 Heeler 代为回答；在 Host 页面上轻点 **Forget Sign-In Answer** 即可清除。

| Connect | Trust |
| --- | --- |
| <a href="../images/hosts/add-host-connect.png"><img src="../images/hosts/add-host-connect.png" width="260" alt="New Host 面板的 Connect 步骤，包含 Address、User、More Options 和 Connect 按钮"></a> | <a href="../images/hosts/add-host-trust.png"><img src="../images/hosts/add-host-trust.png" width="260" alt="New Host 面板的 Trust 步骤，显示 Trust this Host?、密钥指纹、Copy the Command That Prints It 和 Trust and Continue"></a> |

### 2. 选择 Server

Heeler 会通过你的登录 shell 在不启动任何服务的情况下查看一次，并列出这台机器上运行的内容。一个 Host 只有一个 Rex Server，显示为 **Rex**：

<a href="../images/hosts/add-host-servers.png"><img src="../images/hosts/add-host-servers.png" width="300" alt="New Host 面板的 Servers 步骤，列出已勾选的 Herdr TUI、Herdr Core 和 Tmux，以及未运行的 Rex，可选的 Name 字段以及 Add Host with 3 Servers 按钮"></a>

| Heeler 检测到 | 操作方法 |
| --- | --- |
| **Rex** 显示 **Running** | 保持勾选 **Rex**，然后轻点 **Add Host with 1 Server**。 |
| **Rex** 显示 **Not running** | Rex 已安装但没有运行，因此 **Rex** 默认不勾选。勾选 **Rex**，等你启动 Rex 后它就会连接。也可以先不勾选它添加 Host，然后启动 Rex，打开该 Host，轻点 **Scan Again**，再开启 **Rex**。 |
| 同时检测到 Rex 与 Herdr TUI、Herdr Core 或 Tmux | 勾选你想在 Heeler 中使用的每一个。它们都是这同一个 Host 的 Server。 |
| 没有 **Rex** | Rex 没有安装。仍然添加该 Host，安装并启动 Rex，打开该 Host，轻点 **Scan Again**，然后开启 **Rex**。 |

每个 Server 在 Host 页面上都有一个开关。**Rex** 开启后，轻点它可打开它自己的页面，其中有它的检查项和 **Host Helper** 行；Host 页面上也会直接显示 **Plugin & Helper**。连接属于 Host，显示在 **Routes** 下。**Add by Name…** 不提供 Rex：一个 Host 唯一的 Rex Server 没有需要输入的名称，而且只要装了 Rex，Heeler 就会列出它。

<a href="../images/hosts/host-page.png"><img src="../images/hosts/host-page.png" width="300" alt="Studio Mac 的 Host 页面，显示正在运行且开关均已开启的 Herdr TUI、Herdr Core 和 Tmux，未运行的 Rex，以及 Scan Again、Add by Name…、标出在用路由的 Routes 和 Plugin & Helper"></a>

如果 Host 页面上的 **Rex** 显示 **Socket found, but this account cannot use it**，说明 Rex 以另一个账户运行。请以该账户作为 **User**，把这台机器另外添加为一个 Host。

**成功的标志是**该 Host 所在的行显示绿色的 **Rex** 标签，该 Host 的页面将 Rex 列为 **Running**，且该 Server 的页面上 **SSH connection**、**Rex installed**、**Rex server running** 与 **protocol compatible** 均通过。

<a href="../images/hosts/hosts-list.png"><img src="../images/hosts/hosts-list.png" width="300" alt="Hosts 标签页显示已连接的 Host 及其绿色 Server 标签"></a>

## 无法连接时

| Host 显示 | 操作方法 |
| --- | --- |
| **Rex is not running** | 在 Host 上启动 Rex，然后轻点 **Run Checks Again**。 |
| **The SSH server refuses socket forwarding** | 在 Host 的 SSH 服务端中允许转发到 Unix socket（参见[开始之前](#开始之前)），然后轻点 **Run Checks Again**。在开启 SELinux enforcing 模式的 Fedora、RHEL 及其衍生版上，参见 [Fedora 或 RHEL 主机上的 SELinux](selinux.md)。 |
| **Rex is not answering** | Heeler 无法判断是以上哪一种情况。请两项都检查，然后轻点 **Run Checks Again**。 |
| **Rex did not let this account in** | Rex 以另一个账户运行。请以该账户作为 **User**，把这台机器另外添加为一个 Host。 |
| **This version of Rex is not supported** | Heeler 支持 Rex API revision 12 到 24。如果提示中 Rex 提供的 revision 更旧，请升级 Rex；如果更新，请等待 Heeler 更新。 |
| **Rex was not found on this Host** | 安装并启动 Rex，然后轻点 **Run Checks Again**。 |

## 控制台

Heeler 从服务端读取你的 Rex 结构。

- **Workspaces、Tabs 与 Panes：** 按 Rex 自身的顺序，每个 Rex 会话（session）是一个 Workspace，每个窗口（window）是一个 Tab，每个终端是一个 Pane。会话中不属于任何窗口的终端共用一个名为 **Detached** 的 Tab。没有终端的会话不会列出。
- **Agents 与 Terminals：** 程序为 Claude Code、Codex 或 Heeler 认识的其他编程 Agent 的终端显示在 **Agents** 中，并带有该 Agent 向 Rex 上报的状态。Shell 和其他程序显示在 **Terminals** 中；Agent 退出后，终端会回到 **Terminals**。终端全是 Agent 的会话在 **Terminals** 中显示为只含 **New Terminal** 的卡片。标题、程序与目录会随 Rex 中的变化同步更新。

| 状态 | 含义 |
| --- | --- |
| **Working** | 正在运行一轮对话。 |
| **Idle** | 在提示符处等待。 |
| **Blocked** | 等待你的回答。 |
| **Error** | 上报了错误，并与 **Blocked** 一起排序。 |
| **Done** | 在当前设备未打开该 Agent 时完成了一轮对话。打开该 Agent 仅会清除当前设备上的 **Done**。 |
| **Unknown** | 该 Agent 尚未向 Rex 上报状态，或最近一次上报来自另一个程序，例如一个已经退出的程序。 |

作为 Rex 终端自身命令（而不是从其 Shell）启动的 Agent，以及用 `exec` 启动的 Agent，会留在 **Terminals** 中。Heeler 要等终端下一次输出时才能看到其程序的变化，因此 Agent 出现在 **Agents** 中或从中离开可能会稍有延迟。

## 使用终端

在 **Terminals** 中轻点一个终端即可打开。在 **Agents** 中轻点的 Agent 会像其他 Host 上的 Agent 一样打开，带有 [Chat](#chat) 和它的终端；如果打开期间 Agent 退出，会显示 **Agent Gone**，终端回到 **Terminals**。你操作期间，其他 Rex 客户端会继续显示它：

- **打开：** 终端会在 Rex 重绘完屏幕和历史记录后显示，因此在较慢的连接上，较长的历史记录可能需要几秒钟。持续输出的程序（例如 spinner）在暂停之前，可能有几行重复或错位；暂停后 Heeler 会重新绘制。
- **输入与粘贴：** 在 Text 或 Keys 模式下输入、轻点 **Paste**，或发送 Snippet。无论终端尺寸由哪台设备设定，你都可以输入。你输入的内容按顺序到达终端，Heeler 绝不会重复发送：如果连接在 Rex 回复前断开，终端会显示 **Connection dropped** 和 **Reattach**，此后输入的内容都没有发送。Heeler 重新连接期间输入的按键同样不会发送；终端会重新连接并重新绘制。过大、无法一次发送的粘贴会被阻止而不会拆分；请分几次粘贴。
- **结束：** 当终端在 Rex 中关闭或其中的程序退出时，它的视图随之结束。
- **Rex 重启：** 当 Rex 重启并恢复其会话时，其中的终端、你的 Pin 和 Chat 都会保留。已打开的终端会重新连接并显示新屏幕，因为原先在其中运行的程序已经重新启动或结束了。
- **连接缓慢：** Heeler 回到前台或网络发生变化时，会询问 Rex 连接是否仍有应答。如果 Rex 仍在发送其他数据（例如终端重绘），但超过 15 秒仍未应答，已打开的 Agent 的标题会显示 **Connection slow…**，在它应答之前你无法输入或发送，期间不会重新连接。连接安静约 5 秒（网络变化后为 3 秒）则会重新连接。

终端停止时会说明原因：

| 终端显示 | 操作方法 |
| --- | --- |
| **Connection dropped** | 你输入的内容可能没有送达。轻点 **Reattach**，确认屏幕内容后再继续输入。 |
| **This terminal's history is too long to show** | 在 Rex 中清除该终端的回滚记录，然后轻点 **Reattach**。 |
| **Rex stopped sending this terminal's output** | Host 保持连接期间，Rex 停止了该终端的输出。轻点 **Reattach**。如果是与 Host 的连接断开，终端会自行重新连接并重新绘制，不会显示这条消息。 |
| **This Terminal belongs to a Rex server that is gone** | 应答的是另一个 Rex 服务端，且它没有恢复该终端的会话。请从 **Terminals** 重新打开该终端。 |

### 适配你的屏幕

Rex 终端只有一个尺寸，同一时间由一台设备设定。从 **Terminals** 打开 Rex 终端，或显示 Agent 的终端时，Heeler 会在显示之前先把它适配到你的屏幕。Chat 从不调整终端尺寸。Rex 调整的是终端本身而不只是你看到的视图，因此在你在这里打开它期间，所有显示它的设备（包括 Mac 上的 Rex 应用）都会变成你屏幕的尺寸。当你离开该终端、Heeler 进入后台或终端结束时，Heeler 会交还尺寸，原先设定尺寸的设备会重新拿回。再次回来时会重新适配。

### 按其他设备尺寸显示

如果在你打开终端期间，另一台设备（例如 Rex 应用）取走了尺寸，Heeler 会让该设备保留它，不会自动取回。适配没有成功时也是如此。此时 Heeler 会按该设备的尺寸显示终端，不会缩放：比屏幕宽的行会折到下一行，因此占满整行宽度的程序（例如表格或编辑器）可能显示错乱。约一秒后终端上会出现 **Sized for another device**：输出只占上半部分时它在底部，否则在顶部，以免挡住提示符：

- **Fit to Screen** 会把尺寸取回，适配你的屏幕。
- 轻点 **×** 按钮关闭提示，在你停留期间保留其他设备设定的尺寸。当又有另一台设备设定尺寸时，提示会再次出现。
- 如果轻点 **Fit to Screen** 后没有适配成功，提示会说明原因，轻点 **Try Again** 可再试一次。

离开该终端再回来，会重新适配你的屏幕。

在 iPad 上，同一 Host 的 Rex Agent 终端同一时间只在一个窗口中显示。另一个窗口打开它时会显示 **Live in Another Window**；轻点 **Take Over Here** 即可移到该窗口。

## 新建终端

Heeler 会像 Rex 自己的 New Terminal 一样，在 Rex 的新窗口中启动一个 Shell：

- **在现有 Workspace 中：** 在 **Terminals** 中轻点 Workspace 卡片末尾的 **New Terminal**，或轻点 **+** 并选择该 Workspace。Rex 会在该会话的新窗口中、以 Workspace 的目录打开 Shell。新窗口在后台打开：Mac 上的 Rex app 仍显示原来的窗口。
- **在新 Workspace 中：** 在 **+** 面板中选择 **New Workspace**，浏览到某个目录，或留空以使用你的主目录。Rex 会新建一个包含该 Shell 的会话，名称为你输入的名字；名字留空时以目录名命名。可选的 Tab 名称会成为它的窗口标签。
- **打开：** Rex 列出新终端后，它会立即在这里打开，像其他终端一样适配你的屏幕，离开时交还尺寸。
- **Rex 没有应答时：** Heeler 绝不会向 Rex 发送两次请求。如果错误提示 Rex 没有应答，终端可能仍已创建：请先查看 **Terminals** 再重试。

## New Agent 与项目工具

打开 **Agents → + → New Agent**。选择你的 Host，然后选择 **Server → Rex**、一个已安装的 Agent 和一个 Workspace。你在 **Hosts → 你的 Host → Servers** 下开启 Rex 后，表单就会显示 Rex，连接期间也会显示。Rex 是唯一的 Server 时，它的名称显示在 **Server** 旁边。如果 Rex 无法确认能否启动命令，Agent 区域会说明如何继续。可以选择已保存的启动预设，也可以在表单中填写参数。选择 **New Workspace** 可输入指定的目录。在 Windows 上，Agent 通过 Windows PowerShell 启动。在 macOS 和 Linux 上，**Start in a new worktree** 会从所选 Workspace 的检出目录，或从你为 **New Workspace** 选择的目录所在的仓库创建分支，并在它自己的 Rex 会话中打开新的检出目录。**Branch** 留空会生成一个 `worktree/` 分支，也可以在 **Base (optional)** 中选择起始引用。如果 Agent 启动失败，检出目录仍会保留在 Host 上。

在 **Terminals** 中，轻点 Workspace 旁边的铅笔即可 **Rename Workspace**，它的 Rex 会话会使用新的标签。**More > Agent** 下的 **Rename Agent** 会修改它的 Rex block 标签，清空即恢复默认。Pane 菜单中的 **Rename Tab** 会修改它的 Rex 窗口标签。在 macOS 和 Linux 上，Agent 的 **More** 菜单中的 **Rename** 则设置对话标题，适用于 Claude Code、Codex、Pi、Oh My Pi、Grok Build、OpenCode 和 Antigravity CLI。在 Agent 详情中可以打开 **Files**；在 macOS 和 Linux 上还可以打开 **Changes**，或在键盘中使用 **Skills**。在 macOS 和 Linux 上，**Agents** 中 Agent 的行还会显示其检出目录中增加和删除的行数，Agent 详情的状态行会显示它的分支和这些统计，**By Workspace** 会在仓库的卡片上显示分支。**Hosts → 你的 Host → Rex** 会列出该系统上可用的 Chat 程序和操作。

- **Close：** Rex 服务端提供 API revision 20 或更新版本时，可以从 Agent、终端或 Tab 的菜单中关闭它。Heeler 会先确认那里运行的仍是同一个程序；如果终端已被另一个程序占据，它会请你先确认再关闭。
- **Move to Workspace：** Rex 服务端提供 API revision 22 或更新版本时，从 Pane 的菜单中选择 **Move to Workspace**，即可把它所在的 Tab 连同其中运行的内容移到另一个 Workspace 或 **New Workspace**。只有仅含这一个 Pane 的 Tab 才能移动：请先在 Rex 中拆开分屏。**Detached** Tab 中的终端保持原位。
- **Copy Pane ID：** 从行菜单、终端的 **More** 菜单或 Agent 详情的菜单中选择 **Copy Pane ID**，即可复制该终端的 Rex block id（`block:<uuid>`），`rex send -b`、`rex capture -b` 和 `rex focus` 都接受它。在另一个会话的 Rex 终端中运行这些命令时，还要用 `-s <session>` 指明该 block 所在的会话。

## Chat

在 macOS 和 Linux 上，Rex 中的 Claude Code、Codex、Pi、Oh My Pi、Grok Build、OpenCode、Antigravity CLI、Amp、Droid 和 Devin CLI 可以使用 **Chat**；在 Windows 上，Rex 中的 Claude Code、Grok Build、Pi 和 Oh My Pi 可以使用。Claude Code 和 Codex 无需在 Host 上安装任何东西；Pi 和 Oh My Pi 需要 [Heeler 的扩展](#pi-与-oh-my-pi)，OpenCode 使用 Heeler 的 OpenCode 插件，Chat 会提示你添加。Heeler 通过 Host 的 SSH 连接读取对话，并经由 Rex 向终端输入，不会调整终端尺寸。你可以阅读对话、**Send** 消息、**Stop** 一轮对话，以及在 **Blocked** 提示上轻点按钮作答：

Chat 会把草稿和已暂存的附件保留在你准备它们时所在的对话中。如果你在桌面端切换了对话，请打开原来的对话找回它们。一个权限按钮只作用于一个已识别的请求。如果请求已经变化，或 Heeler 无法确认结果，请先打开 **Terminal** 查看程序在询问什么，再重新作答。

| 程序 | 会话说明 |
| --- | --- |
| Claude Code | 根据正在运行的 Claude Code 本身绑定，在 Windows 上也是如此。执行 `/clear` 或 `/resume` 后，Chat 会在发送你的下一条消息前重新检查。 |
| Devin CLI | 在 macOS 和 Linux 上，打开一个带前台 ACP 写入者的[本地 Devin 会话](chat.md#devin-cli)。Host 上需要有 Python 3。 |
| Droid | 在 macOS 和 Linux 上，[安装 Droid hook](chat.md#droid)，并在这个终端中恢复 Droid。Chat 会在发送前检查它当前的会话。 |
| Codex | 在它持有对话文件后（首条消息之后）绑定。请用 `--no-daemon` 启动它（[原因](chat.md#codex)）；否则 Chat 会显示 [**Codex Started Without --no-daemon**](chat-troubleshooting.md#codex-started-without---no-daemon)，而不显示对话。 |
| Grok Build | 本地注册表必须能确定由这个前台进程及其启动时刻持有的唯一一个对话。如果在桌面端执行 `/new` 后仍有多个条目符合，请在 macOS 和 Linux 上使用 **Choose a Conversation**，或使用终端。 |
| Pi | 通过 [Heeler 的扩展](#pi-与-oh-my-pi)绑定，Pi 一启动即可。执行 `/new` 后，Chat 会在发送你的下一条消息前重新检查。 |
| Oh My Pi | 通过 [Heeler 的扩展](#pi-与-oh-my-pi)绑定，Oh My Pi 一启动即可。没有扩展时，Chat 会在它的首条消息之后跟上对话。执行 `/new` 后，Chat 会在发送你的下一条消息前重新检查。 |
| OpenCode | 在 macOS 和 Linux 上，通过 Heeler 的 OpenCode 插件（从 Chat 中提供）绑定，插件在 OpenCode 的配置文件夹中记录前台进程的会话。没有插件时，请使用 **Choose a Conversation**。 |
| Antigravity CLI | 在 macOS 和 Linux 上，`agy` 在首条消息之前就会打开 Chat：在 Chat 中回答它的文件夹信任提示，再从 Chat 发送首条消息。其他情况下，要等前台进程持有该对话的独占写锁、且其官方 transcript 可以读取后，Chat 才会打开。在 Chat 中可以阅读历史、发送消息或附件、回答审批，以及 **Stop** 一轮对话并结束它启动的后台命令。命令请在该 Agent 的终端中运行。桌面端切换会话后，Chat 会等待识别出新的对话。 |
| Amp | 在 macOS 和 Linux 上，在正在运行的 Amp 终端中打开 Chat。如果出现 **Install on This Host** 或 **Update on This Host**，请确认。在该终端中按 **Ctrl+O**，搜索 **reload**，然后选择 **plugins › reload**。你在 Amp 中切换线程时，Chat 会跟随，并在当前线程中发送。附加文件、运行命令或回答请求，请使用 **Show Agent Terminal**。 |
| 其他 Agent | Rex Host 上暂不提供 Chat，会以其终端打开。在 Windows 上，Codex、Antigravity CLI、Amp、OpenCode、Droid 和 Devin CLI 也是如此。 |

- **Can't Tell the Conversation：** 当 Chat 无法证实 Agent 显示的是哪个对话时，会这样提示并提供 **Check Again**；如果仍在显示已保存的消息，它会在输入框上方用一行提示，轻点这一行即可看到这些按钮。对于提供 **Choose a Conversation** 的程序，轻点它，预览一个对话后轻点 **Use This Conversation**。Heeler 会在当前设备上为这个终端记住这个选择，直到该 Agent 退出或 Rex 重启。Chat 确认仍是同一个 Agent 和对话占据终端后，会把你的消息和卡片作答发送到这个对话。如果你从 Chat 发送的消息没有出现在所选对话中，Heeler 会放弃这个选择并重新询问。**Stop** 仍需要 Heeler 自行识别出的对话，因此所选对话的这一轮请在终端中停止。对于 Pi 和 Oh My Pi，请改为[添加 Heeler 的扩展](#pi-与-oh-my-pi)。
- **后台读取：** 在 macOS 和 Linux 上，Heeler 连接后会在后台读取每个 Agent 的对话，因此打开 Chat 时历史已经读好，该 Agent 也会保留一份[已保存的 Chat](chat.md#host-离线时)。只有当 Heeler 能确定 Agent 处于哪个对话，或你选择过对话时，它才会读取；OpenCode、Amp 和 Devin CLI 只在其 Chat 打开时读取。
- **Send：** **Send** 会先确认仍是同一个 Agent 占据终端、它不处于 **Blocked**，并且接受粘贴，然后粘贴你的消息并按下 Enter。终端下方的 Composer 也以同样方式发送。如果 Rex 没有回应，Heeler 绝不会重新发送该消息；请先查看终端。
- **Stop 和 Blocked 提示取决于 Agent 的状态：** 当 Agent 显示 **Working** 且消息为空时，**Stop** 会检查已绑定的对话及其当前记录的一轮，然后使用该程序的停止键。Agent 显示 **Blocked** 时会出现带按钮的卡片。对于 Heeler 无法识别的提示，卡片会显示该提示，为每个带编号的选项提供按钮，并提供可按的键；没有提示的 **Blocked** 屏幕只显示这些键（[Waiting for Input](chat-troubleshooting.md#waiting-for-input)）。不向 Rex 上报状态的 Agent 显示为 **Unknown**：既没有 **Stop**，也没有卡片，请在它的终端中停止或作答。Claude Code 的回合已经结束、但它放到后台的命令还在运行时，显示为 **Done** 或 **Idle**，你可以直接发送下一条消息；**Stop** 不会结束这条后台命令，请在终端中结束它。
- **命令：** 在 macOS 或 Linux 上，从键盘打开 Skills。Agent 空闲时，斜杠菜单还提供 /compact。
- **图片和文件：** 在 Chat 或 Agent 的终端中轻点 **+**，再选择 **Add Image**、**Take Photo**、**Paste Image** 或 **Add File**。Heeler 通过 Host 的 SSH 连接（而不是经由 Rex）把文件上传到你登录所用账户的临时目录下的一个新文件夹（在 Windows 上是其用户文件夹中的 `AppData\Local\Temp`），并把路径加到你的消息里；**Send** 会把路径连同消息一起输入，且只输入一次。图片以不超过 16 MiB 的 JPEG 或 PNG 发送，文件最大 64 MiB。Heeler 从不删除已上传到 Host 的文件。如果另一个未恢复该 Agent 会话的 Rex 服务端接管，之后开始的上传会停止并显示 **This Terminal belongs to a Rex server that is gone**；已在进行的上传会完成，文件留在 Host 上，但 **Send** 随后会以同样的提示拒绝发送。请从列表中重新打开该 Agent。

### Pi 与 Oh My Pi

Pi 和 Oh My Pi 通过 Heeler 的扩展告诉 Chat 自己正处于哪个对话。扩展是一个名为 `heeler-session.js` 的文件，放在该 Agent 自己的扩展文件夹中，例如 `~/.pi/agent/extensions`。在 macOS 和 Linux 上，[Host Helper](host-helper.md) 会把它放进每个 Pi 和 Oh My Pi 的扩展文件夹。没有 Helper 时，或在 Windows 上，由 Chat 来询问你：

1. 打开该 Agent 并显示 **Chat**。它会显示 **Can't Tell the Conversation**，并提供 **Add Heeler's Extension…**。
2. 轻点 **Add Heeler's Extension…**。Heeler 会显示它将写入的唯一一个文件夹，这个文件夹是根据正在运行的 Agent 找到的。
3. 轻点 **Add to This Folder**。Heeler 通过 Host 的 SSH 连接写入这个文件，替换其中的旧版本，不会写入其他内容。
4. 退出该 Agent，并在同一个终端中重新启动它。它会在启动时加载扩展。

**成功的标志：** Agent 启动几秒后，Chat 自行显示它的对话。

- **仍然显示 Can't Tell the Conversation：** 如果提示说该 Agent 尚未加载扩展，说明它是在你添加扩展之前启动的，或者启动时带了 `--no-extensions`。请在启用扩展的情况下重新启动它。
- **扩展做了什么：** Pi 和 Oh My Pi 会为 Host 上的每个会话加载它。在 Rex 终端中，它会在扩展文件夹旁的 `heeler-session` 文件夹里为每个正在运行的 Agent 保留一个记录对话的小文件，并在 Agent 退出时删除。在 Rex、Tmux 和 Herdr Core 之外，它会跳过会话上报（其问题、表单和模型切换桥接仍会为 Heeler 加载）。
- **移除扩展：** 从扩展文件夹中删除 `heeler-session.js`，并删除它旁边的 `heeler-session` 文件夹。

## Host Helper

日常使用终端和 Chat 不需要 Host Helper。在 macOS 或 Linux Host 上安装一次共享的 [Host Helper](host-helper.md)（需要 Node.js 20 或更新版本，Linux 上还需要 `systemd`），可以增加：

- **Agent Notifications**（**Blocked**、**Error** 和 **Done**）与 **Live Activity**，关闭 Heeler 后也能收到；
- **[Usage](usage.md)**（Token Usage、Usage Limits，以及主屏幕和锁定屏幕小组件）；
- **Pi 与 Oh My Pi 的 Chat：** 在它们的扩展文件夹中放入 [Heeler 的扩展](#pi-与-oh-my-pi)，让 Chat 在每个 Agent 一启动时就跟上它的对话。

在 Host 页面的 **Plugin & Helper** 下或 **Rex** Server 的页面中打开 **Host Helper**，然后按[安装 Helper](host-helper.md#安装-helper) 操作（状态说明、linger 与修复见[检查与修复](host-helper.md#检查与修复)）。Rex 需要 Host Helper 0.5.14 或更新版本：如果 Host 上已有为另一个 Server 安装的旧版 Helper，请先更新它。Helper 会连接正在运行的 Rex 服务端，绝不会自行启动；没有服务端运行时，它会等待。原生 Windows 没有 Host Helper。

## 前台提醒

Heeler 打开时，在 **Settings > Notifications > Hosts** 中已开启的、已识别的 macOS 或 Linux Rex Host，会在 Agent 进入 Blocked 或报告 Error 时显示横幅；**Notify Me When** 下的 **Done** 打开时，完成一轮对话也会显示。这些横幅不需要 Host Helper：没有 Helper 时，该 Host 显示 **Only while Heeler is open**。轻点横幅即可打开对应的 Agent。在那里关闭该 Host 即可停止这些横幅，不会修改它的配置。

关闭 Heeler 后的通知，以及收不到通知时该检查什么，参见[接收 Agent 通知与 Live Activity](notifications.md)。

## 尚未支持的功能

- **布局：** 拆分或重新排列 Pane、移动 Detached 终端或分屏中的单个 Pane，以及在低于 API revision 20（**Move to Workspace** 为 22）的 Rex 服务端上关闭或移动任何内容，请在 Host 上用 Rex 完成。Heeler 会显示结果。
- **移除仍在打开的 worktree：** 只要 Rex 中还有终端（包括该 Agent 自己的终端）在那个检出目录中打开，**Remove Worktree** 就会拒绝。请先关闭它们，或在 Host 上用 Git 移除。关闭窗口不会删除它的检出目录。
- **Windows：** **Changes**、**Skills**、worktree、Host Helper 及其后台通知、Live Activity 和 Usage，Codex、Antigravity CLI、Amp、OpenCode、Droid 和 Devin CLI 的 Chat，以及在后台读取 Chat，仅适用于 macOS 和 Linux 上的 Rex Host。

## 已知限制

- **支持 Rex API revision 12 到 24：** Heeler 提供 revision 24，并接受 12 及以上的 revision，由 Rex 选择双方都支持的最新 revision（包括 Rex 1.0.1，可顺利协商到 revision 24）。两者没有共同 revision 的 Rex 会被拒绝。**Close** 需要 revision 20 或更新版本，**Move to Workspace** 需要 revision 22 或更新版本。
- **颜色、光标形状和历史记录：** Rex 终端使用它自己的配色，与 Rex 中显示的一致；只有 Rex 保持内置颜色的部分才使用你的 Heeler 主题配色。Rex 不提供终端的光标形状，因此在程序重新设置之前光标保持 Heeler 的形状。全屏程序打开期间，其后方的历史记录要等程序关闭后才会显示。
- **其他设备的尺寸不会适配屏幕：** 当终端保持着其他设备设定的、比你的屏幕更宽的尺寸时（见[按其他设备尺寸显示](#按其他设备尺寸显示)），终端的行会按你的屏幕宽度折行，占满整行宽度的程序可能显示错乱。只要终端屏幕上有比你的屏幕更宽的行，光标、新的输出和你输入的内容也可能落在错误的行上，覆盖之前的文字，直到 **Fit to Screen** 重新绘制。Heeler 不会将其缩小显示，也不会截掉超出的部分。
- **非 systemd 的 Linux 环境：** `rex server install` 需要可用的 `systemctl --user` 总线。在容器或无 `pam_systemd` 的 SSH 会话中，请改用 `rex server start`。可选的 [Host Helper](host-helper.md) 在 Linux 上同样需要 `systemd` 并开启 linger。

最后核对于 2026-12-27，核对依据为 macOS 和 Linux 上的 Rex 1.0.1（API revision 24）与 Host Helper 0.5.28。
