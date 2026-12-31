<!-- Translated from docs/guides/rex.md at df919e3be -->
# 连接 Rex

通过 SSH（或[通过 Tailscale，无需 SSH](#通过-tailscale-连接无需-ssh)）将 Heeler 连接到 macOS、Linux 或 Windows 上正在运行的 [Rex](https://www.superlogical.com/rex/docs/linux/installation) 终端会话服务端（支持 API revision 12–24）。

推荐 Heeler 0.1.25+（macOS/Linux 需 0.1.21+，原生 Windows 需 0.1.24+）。Host 上的 Rex 服务端作为独立 Server 与 [Herdr TUI](herdr-tui.md)、[Herdr Core](herdr-core.md) 和 [Tmux](tmux.md) 并列。

## 安装并启动 Rex

按 [Rex 安装指南](https://www.superlogical.com/rex/docs/linux/installation) 安装 Rex，并在用于 SSH 登录的同一用户账户下启动个人服务端（Heeler 只连接已运行的服务端，绝不自行启动）：

- **Linux：**

  ```sh
  curl -fsSL https://pkgs.superlogical.com/rex/install.sh | sh
  rex server install
  ```

  在容器或无法使用 `systemctl --user` 的非 systemd 环境中，请改用 `rex server start`。

  > [!WARNING]
  > 个人 SSH 登录时**不要**运行 `sudo systemctl enable --now rex.service`。该系统服务以共享的 `rex` 账户运行，会导致你用自己账户登录时出现 **已找到套接字，但此账户无法使用**（或 **在此主机上未找到 Rex**）。请始终以 Heeler 登录所用的同一 SSH 用户运行 `rex server install`（或 `rex server start`）。

- **macOS / Windows：** 安装 Rex（Windows 可通过 WinGet）并启动 Rex 应用或运行 `rex server start`。Windows 上请确保 `rex.exe` 在 SSH 账户的 `PATH` 中（WinGet 会自动加入）；Heeler 通过 `rex __internal dial-stdio --autostart=false` 连接 Rex 的命名管道。

## 连接

连接前先启动 Rex。在 macOS 和 Linux 上，请保持 OpenSSH 允许 Unix socket 转发（默认开启 `AllowStreamLocalForwarding yes`）：

- **macOS 或 Linux（最快）：** 用 `npx -y heeler-pair@latest` [扫码配对](pairing.md)。
- **手动添加（或 Windows）：** 按[手动添加 Host](add-a-host-manually.md)（Windows 参见 [Windows 配置](windows-setup.md#1-启用-ssh)）操作。
- **每台 Host 对应一个 Rex Server：** 只要装了 Rex，Heeler 就会自动列出（**按名称添加…** 中不含 Rex）。如果 Host 页面显示 **已找到套接字，但此账户无法使用**，说明 Rex 运行在另一个账户下，请以该账户重新添加一台 Host。

**成功的标志是** Host 行显示绿色 **Rex** 标签，Host 页面将其列为 **运行中**，且 Server 页面上 **SSH 连接**、**已安装 Rex**、**Rex 服务器正在运行** 和 **协议兼容** 均通过。日常使用见[浏览 Agents 与 Terminals](agents-and-terminals.md)。

## 通过 Tailscale 连接，无需 SSH

Heeler 0.1.32+ 可以用 Tailscale 地址添加 Rex 服务端，不需要 SSH 登录：不用设备密钥和密码，也不用开启“远程登录”或 SSH 服务。在 macOS 和 Linux 上，所有功能都和通过 SSH 连接时一样。在 Windows 上可以使用终端、输入、Agent 状态和新建 Agent；其他功能请[通过 SSH 添加这台电脑](windows-setup.md)。

1. 在 tailnet 上提供 Rex 服务，登录的 Tailscale 账户要与 iPhone 或 iPad 上使用的相同：
   - **Mac 应用：** 开启 **Settings > Server > Tailscale > Serve over Tailscale**。
   - **命令行：** 运行 `rex server tailscale on`，并打开 `rex server status` 中的登录链接。如需重启后仍保持开启，请用 `--tailscale` 启动服务端。
   - **机器上已有 Tailscale：** 使用 [Tailscale Serve 或 tailnet 地址](https://www.superlogical.com/rex/docs/linux/remote-access)。

   前两种方式会把 Rex 作为独立设备加入 tailnet，默认名称为 `rex`。它们要求 tailnet 已开启 MagicDNS 和 HTTPS 证书。
2. 在 Linux 上还要安装 `openssh-server` 软件包，服务可以不开启。macOS 已自带所需的程序。
3. 在 Heeler 中打开 **主机**，然后任选一种方式：
   - **扫码：** 轻点扫码按钮，将相机对准 `rex server tailscale pair` 显示的二维码（Mac 应用：**Settings > Server > Pair from Another Device**）。
   - **从列表中选择：** 轻点 **+**，再轻点 **Rex by Tailscale**，登录 Tailscale，然后轻点你的 Rex。如果改过它的设备名称，请在 **其他设备** 里找。
   - **使用 Tailscale App：** 如果此设备上的 Tailscale App 已连接，轻点 **+**，再轻点 **Rex by Tailscale**，输入完整名称，例如 `rex.<tailnet>.ts.net`。Rex 监听其他端口时，请加上端口。

这里登录的 Tailscale 只在 Heeler 里生效，不会开启 VPN。使用 Headscale 或授权密钥时，请在同一页面轻点 **使用 Headscale 或授权密钥…**。

Rex 通过 Tailscale 确认你的身份，因此不要用 `--allow-anonymous` 启动它。如果地址未加密，且不是通过 Tailscale 连接，Heeler 会拒绝连接。

**没有 SSH，Chat 和文件等功能如何工作：** Rex 本身只提供终端。当某个功能需要读取 Host 时，Heeler 会让 Rex 在一个隐藏终端（标签为 `heeler-tunnel`）里，以你的账户启动一个私有的 `sshd`。它监听的 socket 只有你的账户能打开，只接受一个连接，使用当次生成的密钥，不开放任何网络端口，连接结束后随即退出。Host 上需要有 `sshd`、`ssh-keygen` 和 `perl`，并且至少有一个打开的 Rex 会话。如果读不到用量或 GitHub，请先在 Rex 里打开一个终端。

## 无法连接时

| Host 显示 | 操作方法 |
| --- | --- |
| **Rex 未运行** | 在 Host 上启动 Rex，然后轻点 **重新检查**。 |
| **SSH 服务器拒绝套接字转发** | 在 `sshd_config` 中允许 Unix socket 转发（`AllowStreamLocalForwarding yes`、`AllowTcpForwarding yes`），重载 `sshd` 后轻点 **重新检查**。在开启 SELinux enforcing 模式的 Fedora、RHEL 及其衍生版上，参见 [Fedora 或 RHEL 主机上的 SELinux](selinux.md)。 |
| **Rex 无响应** | Heeler 无法判断是上述哪种原因，请两项都检查后轻点 **重新检查**。 |
| **Rex 拒绝了此账户的访问** | Rex 运行在另一个账户下，请以该账户重新添加一台 Host。 |
| **不支持此版本的 Rex** | Heeler 支持 Rex API revision 12 到 24。若提示 revision 过旧请升级 Rex，过新请等待 Heeler 更新。 |
| **在此主机上未找到 Rex** | 安装并启动 Rex，然后轻点 **重新检查**。 |

通过 Tailscale 添加的 Rex Host：

| Host 显示 | 操作方法 |
| --- | --- |
| **无法连接到 Rex** | 确认此设备已开启 Tailscale，并且 Host 上的 Rex 正在运行且启用了 Tailscale 监听。如果提示 Tailscale 已响应但 Rex 没有响应，说明只是 Rex 没有运行。 |
| **主机上没有安装 OpenSSH** | 终端可以使用，Chat、文件等其他功能需要它。请安装 `openssh-server` 软件包后重试，服务可以不开启。 |
| **Rex 未允许此 Tailscale 账户访问** | 使用 Rex 设备所属的账户登录 Tailscale，或在 Host 上允许 tailnet 的其他成员访问（`--tailscale-allow-tailnet-members`；使用机器自带的 Tailscale 时为 `--tailnet-allow-identified`）。 |
| **此地址的证书与其不匹配** | 使用完整的 Tailscale 名称而不是 IP 地址，并确认 tailnet 已开启 HTTPS 证书。 |
| **此连接将不会加密** | 在此设备上开启 Tailscale，或编辑该 Host，在 **通过** 中选择 **Heeler 内的 Tailscale**。 |

## Rex 专属特性

- **布局与 API 版本（12–24）：** 每个 Rex 会话对应 Workspace、窗口对应 Tab（游离终端共用 **已分离** Tab）、终端对应 Pane。作为终端直接命令或用 `exec` 启动的 Agent 会留在 **终端** 中。**关闭** 需 API rev 20+，**移到工作区** 需 API rev 22+（仅限未分离的单窗格 Tab）。**拷贝窗格 ID** 复制 `block:<uuid>`，可用于 `rex send -b`、`rex capture -b` 和 `rex focus`（跨会话运行时加 `-s <session>`）。**重命名工作区 / Agent / 标签页** 更新 Rex 标签，macOS/Linux 上 Agent **更多** 菜单中的 **重命名** 则设置对话标题。**移除工作树**（macOS/Linux）在检出目录仍有 Rex 终端打开时会拒绝移除。
- **辅助会话：** Rex 不会记录是哪个会话启动了另一个。给辅助会话的某个窗口或终端加上标签 `heeler-lead=<lead session id>`（负责人的 id，即会话 id，取自 `rex session ls --json`），例如 `rex new 'helper' --window 'heeler-lead=<lead session id>'`，Heeler 就会在 **按分组** 中把辅助会话放进负责人的分组。Heeler 不会在显示的名称里带上这个标记，也只读取它。重命名该窗口或终端会移除标记；标签指向不同负责人时，该会话保持原位。辅助会话放在哪里的规则见[让辅助 Workspace 跟随负责人分组](herdr-tui.md#让辅助-workspace-跟随负责人分组)。
- **适配屏幕与按其他设备尺寸显示：** Rex 终端只有一个尺寸，所有查看者共用。打开终端时会适配你的屏幕，离开或退到后台时交还尺寸（Chat 从不调整尺寸）。如果其他设备接管了尺寸，Heeler 会按对方尺寸原样显示并弹出 **已按其他设备尺寸调整**：轻点 **适配屏幕** 取回适配，或点 **×** 暂时关闭（离开再回来会重新适配）。在 iPad 上同一时间仅一个窗口显示 Rex Agent 终端（**在此处接管** 可切换过去）。
- **慢速连接与重启：** 如果 Rex 仍在重绘但健康检查超过 15 秒无应答，Agent 标题显示 **连接缓慢…** 并暂停输入而不立即重连；完全静默约 5 秒（网络切换后 3 秒）会自动重连。Rex 重启并恢复会话时，置顶项和 Chat 会保留。

<details>
<summary>终端停止提示与已知限制</summary>

终端停止时会说明原因：

| 终端显示 | 操作方法 |
| --- | --- |
| **连接已断开** | 刚输入的内容可能未送达。轻点 **重新连接**，确认画面后再继续输入。 |
| **此终端的历史记录过长，无法显示** | 在 Rex 中清除该终端回滚记录，然后轻点 **重新连接**。 |
| **Rex 已停止发送此终端的输出** | Host 保持连接期间 Rex 停止了输出，轻点 **重新连接**。 |
| **此终端所属的 Rex 服务器已不存在** | 应答的是另一个未恢复该会话的 Rex 服务端，请从 **终端** 重新打开。 |

**已知限制：**

- **颜色、光标与历史：** 终端保留 Rex 配色和 Heeler 光标形状（直至程序自行设置）；全屏程序后方的历史记录会在程序退出后显示。
- **按其他设备尺寸显示时的折行：** 当其他设备占用的尺寸更宽时，超宽行会折行，光标和新输出可能错行，轻点 **适配屏幕** 即可重新绘制。
- **非 systemd 的 Linux：** 请改用 `rex server start` 而非 `rex server install`；可选的 [Host Helper](host-helper.md) 在 Linux 上同样需要 `systemd` 和 linger。
- **Windows：** **更改**、**技能**、**工作树**、Host Helper、后台读取 Chat 以及 Amp / Devin 的 Chat 仅支持 macOS/Linux，详见 [Windows 配置](windows-setup.md#支持的功能与进一步检查)。

</details>

## Chat

Rex 在 macOS 和 Linux 上支持全部 10 个 Chat 程序（Windows 支持 8 个：Claude Code、Grok Build、Pi、Oh My Pi，以及 Heeler 0.1.31+ 新增的 Codex、Antigravity CLI、OpenCode、Droid）。完整矩阵与各 Agent 配置见 [Chat](chat.md) 与 [Chat Agent 说明](chat-agents.md)，包括 [Pi 与 Oh My Pi](chat-agents.md#pi-与-oh-my-pi) 的 `heeler-session.js` 以及 [Antigravity CLI 与 Amp](chat-agents.md#antigravity-cli-与-amp) 的前台校验说明。

Rex 专属行为：

- Chat 通过 SSH（或[无需 SSH 登录的方式](#通过-tailscale-连接无需-ssh)）读取对话并经由 Rex 输入，全程不调整终端尺寸。
- **停止** 与 **待处理** 卡片依赖 Agent 向 Rex 上报的状态：显示 **未知** 时无 **停止** 和卡片（请在终端中处理）；**停止** 需要 Heeler 自行识别的对话（手动选择的对话请在终端中停止）。
- SFTP 附件上传到登录账户的临时目录（Windows 为 `AppData\Local\Temp`，图片上限 16 MiB、文件上限 64 MiB，不会自动删除）；如果另一个 Rex 服务端接管了会话，上传或发送会被中止。

## 前台提醒

Heeler 打开时，在 **设置 > 通知 > 主机** 中开启的 macOS 或 Linux Rex Host 无需 Host Helper 即可在 Agent 进入 **待处理**、**错误** 或（若开启）**已完成** 时显示应用内横幅（该 Host 显示 **仅在 Heeler 打开时**）。关闭 Heeler 后的后台通知见[接收 Agent 通知与 Live Activity](notifications.md)。

## Host Helper

日常终端和 Chat 不需要它。在 Host 页面 **插件与 Helper** 或 **Rex** Server 页面安装共享的 [Host Helper](host-helper.md)（Rex 需要 **0.5.14 或更新版本**，若已有旧版请先更新；参见[安装 Helper](host-helper.md#安装-helper) 与[检查与修复](host-helper.md#检查与修复)），即可启用后台通知、Live Activity、[Usage](usage.md) 与自动 Pi/Oh My Pi 扩展。Host Helper 绝不会启动 Rex，且原生 Windows 不支持。

最后核对于 2026-12-30，核对依据为 macOS 和 Linux 上的 Rex 1.0.1（API revision 24）与 Host Helper 0.5.28。
