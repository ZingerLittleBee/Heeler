<!-- Translated from docs/guides/herdr-core.md at 0059a4302 -->
# 连接 Herdr Core

通过 SSH 将 Heeler 连接到 macOS、无界面 Linux 或[原生 Windows](#原生-windows) 上的 Herdr Core（Herdr 桌面端底层的服务端）。

Herdr Core 独立于 [Herdr TUI](herdr-tui.md)，可与 Herdr TUI、[Tmux](tmux.md) 和 [Rex](rex.md) 在同一台 Host 上作为独立 Server 并存（参见 [Herdr on iPhone and iPad](https://heelerapp.com/herdr)）。

## 安装并启动 Herdr Core

使用 Herdr Core 无需安装 Herdr TUI：

- **macOS（Herdr 桌面端）：** 前往 [herdr.dev/download](https://herdr.dev/download/) 下载并打开桌面端应用，打开后会自动启动 Herdr Core。
- **Linux（独立版 Herdr Core）：** 从 [herdr.dev/core](https://herdr.dev/core/) 安装静态二进制文件并启动服务端（Heeler 通过 SSH 会自动检测 `~/.local/bin/herdr-core`）：

  ```sh
  curl -fsSL https://releases.herdr.dev/core/install.sh | sh
  ~/.local/bin/herdr-core server start
  ```

- **Windows：** 从 [herdr.dev/download](https://herdr.dev/download/) 或 [herdr.dev/core](https://herdr.dev/core/) 安装，然后参见[原生 Windows](#原生-windows)。

## 连接

Heeler 在连接或检查时绝不会启动 Herdr Core，请先启动桌面端或 `herdr-core`：

- **macOS 或 Linux（最快）：** 用 `npx -y heeler-pair@latest` [扫码配对](pairing.md)。
- **手动添加（或 Windows）：** 按[手动添加 Host](add-a-host-manually.md)（Windows 参见 [Windows 配置](windows-setup.md#1-启用-ssh)）操作。
- **具名会话（`HC_SESSION=<name>`）：** 在 macOS/Linux 上运行时会显示为 **Herdr Core · name**。已停止的 core 或在 Windows 上，打开 Host 后轻点 **Add by Name…**，选择 **Herdr Core**，输入名称并轻点 **Turn On**。在 Linux 上，也可在 Server 检查项下轻点 **Start Herdr Core** 通过登录 shell 启动并开启 systemd linger。

**成功的标志是** Host 行显示绿色 **Herdr Core** 标签，Host 页面将其列为带版本号的 **Running**，且 Server 页面上 **Herdr Core running** 通过。日常使用见[浏览 Agents 与 Terminals](agents-and-terminals.md)。

## 无法连接时

当 core 停止运行时，Heeler 会自动重新检查，你也可以轻点 **Run Checks Again**：

| Host 显示 | 操作方法 |
| --- | --- |
| **Herdr Core is not running** | 启动 Herdr 桌面端或 Herdr Core。以其他名称启动的 core 是独立 Server：在 Host 页面轻点 **Scan Again** 后开启它，在 Windows 上使用 **Add by Name…**。如果崩溃残留了套接字文件，请启动 core 或允许 stream-local 转发。 |
| **Herdr Core is not installed** | 将 Herdr Core 安装到 SSH `PATH`、`~/.local/bin/herdr-core` 或使用 Windows 安装程序安装，然后轻点 **Run Checks Again**。 |
| **Herdr Core needs an update** | 运行 Server 页面显示的更新命令，然后轻点 **Run Checks Again**。 |
| **The SSH server refuses socket forwarding** | 在 `sshd_config` 中设置 `AllowStreamLocalForwarding yes`，重载 `sshd`，然后轻点 **Run Checks Again**。在开启 SELinux enforcing 模式的 Fedora、RHEL 及其衍生版上，参见 [Fedora 或 RHEL 主机上的 SELinux](selinux.md)。 |
| **The Herdr Core socket path is too long** | 使用更短的会话名称或套接字路径。 |

在 Linux 上当 core 停止时，轻点检查项下方的 **Start Herdr Core** 并确认 **Start**，即可通过登录 shell 启动该会话并开启 systemd linger。在 macOS 和 Windows 上，Server 页面会显示需要在本机运行的命令。

## Herdr Core 专属特性

- **桌面端空间与标签页：** 每个 Herdr 桌面端空间按桌面端顺序显示为工作区卡片（**Tab “name”** 或 **Tab N**；子终端归入父终端卡片，其余按 git 检出目录或启动文件夹分组）。**Move to Workspace** 无论桌面端是否运行都可用；**Rename Workspace** 需要 macOS 或 Linux 上运行中的桌面端（由文件夹派生的工作区无法重命名或作为移动目标，且无法从 Heeler 重命名已有标签页）。
- **Templates：** `~/.config/herdr-core/templates` 或 `$XDG_CONFIG_HOME/herdr-core/templates` 中的角色会出现在 **New Agent** 的 **Templates** 下并直接运行。
- **Grok Build 状态开关：** 在 macOS 和 Linux 上，Grok Build 显示 **Unknown** 时，轻点 **Unknown > Turn On Grok Build's Status > Apply This Change** 即可在 `$GROK_HOME/config.toml` 或 `~/.grok/config.toml` 中设置 `program_status = "on"`（随时可通过 **Undo** 或 Server 页面的 **Harness Edits** 还原）。
- **多端并发、Worktrees 与慢速连接：** 任何查看者无需 Take Over 即可输入（停止 Grok Build 请按 **Control-C**）。打开 Agent 仅清除当前设备上的 **Done**。**Start in a new worktree**（仅 macOS/Linux）会检出 `~/.herdr/worktrees/<repository>/<branch>`，可在 **Worktree Details > Remove Worktree** 中移除。连接检查等待超过 15 秒时标题显示 **Connection slow…** 并暂停输入；静默 20 秒或 30 秒无应答会重连（回到前台后 5 秒无应答立即重连）。

> [!NOTE]
> **Core Environment：** 如果 Herdr Core 继承了 `CLAUDECODE` 或 `TMUX` 等环境变量，Server 页面会显示 **Core Environment** 列出各变量及影响。请从干净的终端重启 core 以清除它们。

如果 Host 未响应某次 **Send**，Heeler 绝不重复发送，而是提供 **Edit Draft** 供你先检查终端。

<details>
<summary>Send/Stop 恢复提示与已知限制</summary>

当 **Send** 或 **Stop** 无法干净完成时，Composer 会保留草稿并显示提示：

| 提示 | 操作方法 |
| --- | --- |
| **stayed in the Agent's input unsubmitted** | 再次发送前，请先在终端中提交或清空该文本。 |
| **may still be in the terminal** | Agent 在提交前已退出。请先检查终端。 |
| **not accepting a paste** | 等待提示符出现，或使用 Direct Input 输入。 |
| **waiting on its question on screen** | 请先回答 **Blocked** 提示，然后再发送。 |
| **still shows Working** | 如果仍想停止，请再次轻点 **Stop**。 |
| **may or may not have reached the Agent** | Heeler 不会重发 **Stop**。请先查看终端。 |

**已知限制：**

- **执行 `/new`：** 在 Codex 中执行 `/new` 后，请先使用终端直至退出并运行 `codex resume --no-daemon`。未装 Host Helper 的 Pi 只有在 Chat 消息未出现在旧对话中之后才会察觉 `/new`。
- **Federated Terminals：** 不显示；请将另一台机器添加为独立 Host。
- **包装脚本：** 以子进程启动 Agent 的脚本会留在 **Terminals** 中，请用 `exec`（如 `exec claude "$@"`）使其进入 **Agents**。
- **在 Linux 上以 `root` 运行：** 基础终端和 linger 可用，但会禁用 OSC 7577 恢复（`herdr-core` 需要非特权用户）。
- **首次使用无 `~/.zshrc` 的 `zsh`：** `zsh` 会弹出配置向导，新 Agent 会等待你完成向导或创建 `~/.zshrc`。

</details>

## Host Helper

日常终端和 Chat 不需要它。在 macOS 和 Linux 上每台 Host 安装一次共享的 [Host Helper](host-helper.md)（在 Host 页面 **Plugin & Helper** 或 **Herdr Core** Server 页面打开），即可启用 [Agent 通知](notifications.md)、Live Activity、[Usage](usage.md) 与自动 Pi/Oh My Pi Chat 扩展：参见[安装 Helper](host-helper.md#安装-helper) 与[检查与修复](host-helper.md#检查与修复)。

## 原生 Windows

OpenSSH、Device Key 及完整 Windows 能力矩阵见 [Windows 配置](windows-setup.md)。Herdr Core 在 Windows 上的要点：

- **启动与路径：** Heeler 查找 `%LOCALAPPDATA%\Programs\herdr-core\herdr-core.exe`，并在命名管道存在时连接。请打开桌面端，或在桌面会话的非管理员 PowerShell 窗口中运行 Server 页面给出的命令。**New Agent** 通过 Windows PowerShell 运行并读取其配置文件（而非 PowerShell 7）。
- **上传与限制：** Composer 的 **Add Image / Add File** 通过 `terminal.put` 上传至 `%LOCALAPPDATA%\herdr-core\<session>\files\<terminal>\`，图片与文件上限均为 **8 MiB**。**Chat** 支持 8 个程序（Claude Code、Grok Build、Pi、Oh My Pi，以及 Heeler 0.1.31+ 新增的 Codex、Antigravity CLI、OpenCode、Droid）。Windows 上不提供 **Rename Workspace**、**Worktrees**、**Changes**、**Skills**、**Choose a Conversation**、自动修改配置（**Let Chat Follow OpenCode…** 除外）以及 **Host Helper**。

## Chat

Herdr Core 无需在 Host 上安装集成，macOS 与 Linux 支持全部 10 个 Chat 程序（原生 Windows 支持 8 个）：完整矩阵与各 Agent 配置见 [Chat](chat.md) 与 [Chat Agent 说明](chat-agents.md)。

- **后台读取与手动选择：** 在 macOS 与 Linux 上，Heeler 会在后台读取已识别的对话（OpenCode、Amp 和 Devin CLI 仅在打开时读取），并在无法确认会话时提供 **Choose a Conversation**。
- **Pi 与 Oh My Pi：** macOS/Linux 上安装 [Host Helper](host-helper.md)；Windows 上在 Chat 中轻点 **Add Heeler's Extension…** 写入 `heeler-session.js` 并重启 Agent（参见 [Pi 与 Oh My Pi](chat-agents.md#pi-与-oh-my-pi)）。

最后核对于 2026-12-27，核对依据为 Herdr Core 0.1.23、Herdr 桌面端 0.1.13 与 Host Helper 0.5.28。
