<!-- Translated from docs/guides/chat-agents.md at 0059a4302 -->
# Chat 支持的 Agent 与兼容性

在 Herdr TUI、Herdr Core、Tmux 和 Rex 上使用 [Chat](chat.md) 时，各编程 Agent 的配置、兼容性与行为说明。

## 支持的程序

在 macOS 和 Linux 上，全部 10 款编程 Agent 均可在四种后端中使用 Chat：**Claude Code**、**Codex**、**Pi**、**Oh My Pi**、**Grok Build**、**OpenCode**、**Antigravity CLI**、**Amp**、**Droid** 和本地 **Devin CLI**。原生 Windows 上各后端支持的程序数量请参见 [Windows 配置](windows-setup.md)。

- **Herdr TUI：** 为你使用的程序安装 Herdr 集成（`herdr integration status` / `herdr integration install <program>`）。在 macOS 和 Linux 上安装 Heeler 插件后，还可开启 [Claude Code 回答](herdr-tui.md#claude-code-回答)，通过 hook 直接提交 Blocked 回答，无需模拟终端按键。参见 [Herdr TUI 的 Chat 说明](herdr-tui.md#chat)。
- **Herdr Core、Tmux 和 Rex：** 无需预先安装集成。某个程序需要附加组件（如 [Host Helper](host-helper.md)、Heeler 的 Pi 扩展或程序插件）时，Chat 会直接提示。参见 [Herdr Core](herdr-core.md#chat)、[Tmux](tmux.md#chat) 和 [Rex](rex.md#chat)。

## Codex

**运行位置：Mac、Linux 或 Windows**

在所有后端上，启动 Codex 时都应加上 `--no-daemon`，恢复对话用 `codex --no-daemon resume`：

```sh
codex --no-daemon
```

Codex 的共享后台服务会代替终端里的 Codex 进程持有对话，导致 Chat 无法判断对话属于哪个终端。只在 Codex 设置中关闭 `daemon_auto_start` 是不够的。

在 macOS 和 Linux 上，建议在 shell 启动文件（`~/.zshrc`、`~/.bashrc` 或 `~/.config/fish/config.fish`）中加入别名，这样新建会话以及 Herdr TUI、Herdr Core（`keep` 终端）重启后恢复的 Agent 都会自动带上该参数：

```sh
alias codex='codex --no-daemon'
```

在原生 Windows 上，打开 PowerShell 配置文件：

```powershell
if (-not (Test-Path $PROFILE)) { New-Item -ItemType File -Path $PROFILE -Force }
notepad $PROFILE
```

加入下面的函数，保存后打开新的 PowerShell 窗口：

```powershell
function codex {
    $codex = (Get-Command codex -CommandType Application | Select-Object -First 1).Source
    if ($args -contains '--no-daemon') { & $codex @args } else { & $codex --no-daemon @args }
}
```

请保留对 `--no-daemon` 的判断：Herdr Core 和 Rex 上的 **New Agent** 已经会传入该参数，并且会加载这个配置文件。Windows PowerShell 和 PowerShell 7 使用不同的配置文件，请在你用到的每一个里都加上该函数。如果 PowerShell 提示禁止运行脚本，用 `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` 为你的账户允许本地脚本。

设置别名或函数后，直接运行 `codex` 和 `codex resume` 即可（Codex 不接受重复传入两次 `--no-daemon`）。

- **会话文件：** Chat 在 Codex 发送首条消息并写入对话文件后绑定。执行 `/new` 或 `/fork` 后若 Chat 仍停留在旧对话，请退出 Codex 并运行 `codex --no-daemon resume`。参见 [Chat 疑难排解](chat-troubleshooting.md#codex-started-without---no-daemon)。
- **停止手动选定的对话：** 在 Herdr Core 和 Tmux 上，即使对话是通过 **Choose a Conversation** 手动选定的，**Stop** 也会先核对当前回合；但 Codex 是例外，因为它可能在同一终端里运行侧边对话，因此需要到终端里停止手动选定的 Codex 对话。
- **计划确认：** 当 Codex 询问 "Implement this plan?" 时，请在终端中作答。

## Devin CLI

Devin CLI 的 Chat 支持 macOS 和 Linux 上的全部四种后端，要求 Host 装有带 SQLite 的 Python 3。Heeler 通过 SSH 直接读取 Devin 的本地存储，不安装插件，也不修改你的 Devin 配置。

- **启动本地会话：** **New Agent** 会以本地进程内模式启动未自定义的 Devin（已保存的预设和显式参数会保留原样）。如果终端使用的是共享 daemon，请运行 `devin --process-model=in-process --resume SESSION` 切换为本地客户端。
- **登录与信任：** 登录需在终端中完成。会话建立前，Chat 会显示文件夹信任卡片；但状态为 **Unknown** 的 Rex block 需在终端里完成信任和审批。
- **消息与权限：** 空闲或工作中均可发送消息；如果桌面端有未发草稿、打开了选择器或处于 Bash 输入状态，Chat 会暂缓发送，轻点 **Send Anyway** 可强制发出。请开启终端颜色，便于 Heeler 区分占位文字与输入内容。审批前请核对路径、命令和权限范围；不受支持的工具、显示不完整的屏幕或附带额外执行设置的提案需在终端处理。
- **问题、计划与后台任务：** 可直接在卡片中回答问题和计划审批，拒绝计划后可在反馈栏提交修改意见。打开任务栏可查看后台 shell 和子 Agent，管理运行中的任务请使用终端的任务面板。

## Droid

Droid 的 Chat 支持 macOS 和 Linux 上的全部四种后端，以及原生 Windows 上的 Herdr TUI、Herdr Core 和 Rex。

- **配置：** 在 macOS 和 Linux 的 Herdr TUI 上安装内置的 `droid` 集成（`herdr integration status`）。在 macOS 和 Linux 的 Herdr Core、Tmux 和 Rex 上，**New Agent** 会自动注入 Heeler 的 hook（如果你自己传了 `--settings`，Heeler 会保留它）。在这三个后端上手动启动的 Droid，请在 Chat 中轻点 **Install Droid Hook…**（需要 Host 装有 Python 3），然后在该终端重启或恢复 Droid。Heeler 会将处理程序写入 `~/.factory/settings.json` 并与现有 hooks 共存，同一面板中也提供 **Remove Hook from Droid Settings**。原生 Windows 不需要 hook：Heeler 通过 Windows PowerShell 读取 Droid 自己的日志，并跟随 `/new`、`/clear` 和 `/resume`。
- **登录与信任：** 标题会显示当前会话 UUID。会话建立前可使用文件夹信任卡片（状态为 **Unknown** 的 Rex block 除外）；Factory 登录需在终端完成。
- **审批与消息：** 作答前请核对命令、文件改动和权限范围。单文件补丁会直接在卡片中预览；复合补丁、多文件补丁或无法读取的补丁需打开终端处理。空闲或工作中均可发送，桌面端草稿、菜单或 Bash 模式会暂缓发送，直至轻点 **Send Anyway**。
- **后台任务与限制：** 打开任务栏可查看后台命令和子 Droid（信息完整的运行中命令可在详情里停止）。编辑队列、选择器、侧边对话、Mission Control 以及恢复 `/fork` 创建的副本，请使用终端。在原生 Windows 的 Herdr Core 上，Droid 在 **Agents** 中始终显示 **Unknown**，Chat 会根据对话内容显示轮次、卡片和 **Stop**。

## Antigravity CLI 与 Amp

**Antigravity CLI** 支持 macOS 和 Linux 上的全部四种后端，以及原生 Windows 上的 Herdr TUI、Herdr Core 和 Rex。你可以直接在 Chat 中回答文件夹信任提示并发送首条消息，也能用 Chat 浏览历史、发消息、传附件、做审批以及 **Stop**（同时结束该轮启动的后台命令）；斜杠命令请打开 Agent 终端。在原生 Windows 的 Herdr Core 上，从 **New Agent** 启动的 `agy` 会报告状态；自己启动的 `agy` 需要在启动时把 `AGY_CLI_OSC7501` 设为 `on`，否则一直显示 **Unknown**。在 **Rex** Host 上，Heeler 会自动检查前台 `agy` 是否对应官方对话（或尚无对话）：检查期间，你上次在 Chat 中查看的 Agent 会留在 Chat 并提示正在查找对话；若无匹配对话，则切换回终端。

**Amp** 通过 Heeler 的 Amp 插件支持 macOS 和 Linux 上的全部四种后端。在运行中的 Amp 终端打开 Chat，按提示确认 **Install on This Host**（或 **Update on This Host**），然后在 Amp 终端中重新加载插件（**Ctrl+O** → **plugins › reload**）。Chat 会跟随并发送到终端当前活跃的线程；附件、命令和审批请使用终端。

## Pi 与 Oh My Pi

Pi 和 Oh My Pi 通过放在其扩展目录（例如 `~/.pi/agent/extensions`）中的 Heeler 扩展（`heeler-session.js`）向 Chat 报告当前对话。

- **Herdr TUI：** 安装 Herdr 的 `pi` 或 `omp` 集成（`herdr integration install pi` / `omp`）。
- **macOS 和 Linux 上的 Herdr Core、Tmux 和 Rex：** 安装 [Host Helper](host-helper.md) 会自动把 `heeler-session.js` 放入所有 Pi 和 Oh My Pi 扩展目录。
- **未装 Host Helper（macOS/Linux Rex）或原生 Windows（Herdr Core 和 Rex）：** 打开 Agent 的 Chat，轻点 **Add Heeler's Extension…**，确认检测到的目录后轻点 **Add to This Folder**（Windows 上为 **Add to … Folders**），然后重启 Agent 以加载扩展。未装扩展时，Oh My Pi 仍会在发送首条消息后绑定对话。
- **模型与推理强度切换：** 在 **Settings > Composer Buttons** 中开启 **Model** 和 **Effort** 按钮后，只要 Host 安装了 `heeler-session.js`（经 Host Helper 安装，或在 macOS/Linux Rex 与原生 Windows Herdr Core 上通过 **Add Heeler's Extension…** 安装），即可在 Pi 和 Oh My Pi 中切换模型和推理强度。仅运行 Herdr TUI 且未装 `heeler-session.js` 的 Host 无法使用这两个按钮。如果在原生 Windows 上按钮提示更新扩展，请删除扩展目录中的 `heeler-session.js`，重启 Agent，然后重新添加扩展。
- **提示卡片：** Pi 的文件夹信任提示有交互卡片；安装了 `heeler-session.js` 时，`@juicesharp/rpiv-ask-user-question` 提问插件也会显示卡片。其他 Pi 提示只显示可按的键。

<details>
<summary>扩展行为、排查与移除</summary>

- **仍然显示 Can't Tell the Conversation：** 如果提示 Agent 未加载扩展，说明它是在安装扩展前启动的，或启动时带了 `--no-extensions`（在 Tmux 中通过 `npx` 启动 Pi 也不会加载扩展）。请启用扩展后重启 Agent。
- **原生 Windows Herdr Core 上 Pi 一直显示 Unknown：** 由较早版本的 Heeler 添加的扩展不会在那里开启 Pi 的状态上报。请删除扩展目录中的 `heeler-session.js`，重启 Agent，然后重新添加扩展。
- **`heeler-session.js` 的作用：** 在 Herdr Core、Tmux 和 Rex 中，它会在扩展目录旁边的 `heeler-session` 目录里为每个运行中的 Agent 维护一个小文件以标明当前对话，退出时自动清理。在其他后端运行时，它会跳过会话上报，仅保留提问、表单和模型切换桥接。
- **移除扩展：** 删除扩展目录中的 `heeler-session.js` 及其旁边的 `heeler-session` 目录（若由 Host Helper 安装，也可直接移除 Host Helper）。

</details>

## Grok Build

Grok Build 的 Chat 支持 macOS 和 Linux 上的全部四种后端，以及原生 Windows 上的 Herdr TUI、Herdr Core 和 Rex。Grok Build 1.x 和 2.0 的对话都能读取。

- **Grok Build 2.0：** 对话保存在 Host 的数据库里，不再是对话记录文件。在 macOS 和 Linux 上，Host 需要装有 `sqlite3` 或 `python3` 才能读取。在 2.0 中恢复 1.x 的对话时，该对话会迁移到新数据库，Chat 也会跟过去。
- **执行 `/rewind` 之后：** Grok Build 2.0 在你发送下一条消息时才保存回退结果，在那之前 Chat 仍会显示后面的回合。

## OpenCode

OpenCode 的 Chat 支持 macOS 和 Linux 上的全部四种后端，以及原生 Windows 上的 Herdr TUI、Herdr Core 和 Rex。它需要 OpenCode 2.x；在 macOS 和 Linux 上，Host 还需装有 `sqlite3` 或 `python3`。Chat 可通过 Herdr TUI 的 `opencode` 集成、从 **New Agent** 启动（OpenCode 2.1+）或通过 Heeler 的 OpenCode 插件（Chat 中的 **Let Chat Follow OpenCode…**）绑定会话。

<details>
<summary>以自定义启动器名称或数据库运行 OpenCode（Herdr TUI）</summary>

在 Herdr TUI Host 上，如果启动器以自定义名称或自定义数据库（`OPENCODE_DB`）运行未修改的 OpenCode 2.x，也可以接入 Chat。启动器需[向 Herdr 报告自己](https://herdr.dev/docs/add-herdr-support/)，并向所在 Pane 写入三个元数据 token：

```sh
herdr pane report-agent "$HERDR_PANE_ID" --source my-agent --agent my-agent --state idle
herdr pane report-metadata "$HERDR_PANE_ID" --source my-agent \
  --token heeler_opencode_agent=my-agent \
  --token heeler_opencode_session=ses_... \
  --token 'heeler_opencode_db=~/.local/share/my-agent/opencode.db'
```

- `heeler_opencode_agent`：Herdr 列出的 Agent 名称。对其他 Agent，Heeler 会忽略这些 token。
- `heeler_opencode_session`：当前显示的 OpenCode 会话 ID。切换会话时需重新发送。
- `heeler_opencode_db`：SQLite 数据库的绝对路径或 `~/` 路径（使用默认数据库时可省略）。Herdr 会将单个 token 截断至 80 个字符。

Herdr 服务端重启后会清空元数据 token，因此启动器每次启动都应重新发送。如果是带 `OPENCODE_DB` 的普通 OpenCode，可将 `heeler_opencode_agent` 设为 `opencode` 并省略 session token。**Resume Conversation** 仅列出 OpenCode 默认数据库中的对话。

</details>

## 附件与上传限制

- **SFTP 上传**（macOS 和 Linux 上的全部四种后端，以及原生 Windows 上的 Herdr TUI 和 Rex）：**图片最大 16 MiB**（JPEG 或 PNG），**文件最大 64 MiB**。
- **原生 Windows 上的 Herdr Core：** 通过 `terminal.put` 上传，图片与文件上限均为 **8 MiB**。
- Heeler 会把附件上传到 Host 的临时目录，并将路径写入你的消息；上传的文件不会自动删除。

最后核对于 2026-12-28，涵盖 Herdr TUI、Herdr Core、Tmux 与 Rex。
