<!-- Translated from docs/guides/chat-troubleshooting.md at 0059a4302 -->
# Chat 疑难排解

这里是 [Chat](chat.md) 中常见提示与故障的处理方法。如果某个界面 Chat 无法直接处理，轻点 **Show Agent Terminal** 切回终端继续即可。

## 没有 Show Chat

Host 连接成功后，后端与操作系统支持的程序才会显示 **Show Chat**。支持列表见 [Chat 支持的 Agent 与兼容性](chat-agents.md#支持的程序)与 [Windows 配置](windows-setup.md)。

Amp 需要先从 Chat 安装 Heeler 的 Amp 插件并在 Amp 内重新加载（仅支持 macOS 和 Linux）。

## Waiting for Conversation

在 Herdr TUI Host 上，这表示 Herdr 尚未向 Heeler 上报该 Agent 所在的对话。在 Herdr Core、Tmux 和 Rex Host 上，Chat 通常会显示 [Can't Tell the Conversation](#cant-tell-the-conversation)。

1. Codex 每次启动或恢复后都需要发送第一条提示；OpenCode 需先在终端打开对话或发送首条消息；Droid 请在文件夹信任卡片上确认 Host 和目录（若提示切回终端，则在终端完成信任）。
2. 在 Herdr TUI Host 上运行 `herdr integration status`，为未显示 `current` 的程序安装集成（参见 [Herdr TUI 的 Chat 说明](herdr-tui.md#chat)），然后重启 Agent。
3. 轻点 **Check Again**。

在 macOS 或 Linux 的 Herdr Core、Tmux 或 Rex 上自行启动的 Droid 若提示缺少 hook，请轻点 **Install Droid Hook…**，然后在该终端恢复 Droid（参见 [Droid 配置](chat-agents.md#droid)）。如果 Codex 发过提示仍在等待，请看下一节。

## Codex Started Without --no-daemon

Codex 启动时没有加 `--no-daemon`，而共享后台服务正在运行，导致 Host 无法判断对话属于哪个终端（参见 [Codex 配置](chat-agents.md#codex)）。如果未在 shell 中设置别名，Herdr TUI 或 Herdr Core（`keep` 终端）重启后恢复的 Agent 也不会带该参数。

1. 退出 Codex，运行 `codex --no-daemon resume` 继续原来的对话。
2. 如果 Codex 提示该对话已在其他应用中打开，运行 `codex app-server daemon stop` 停止后台服务（会同时结束该服务上的其他 Codex），再重新执行恢复命令。

<details>
<summary>Another Terminal's Conversation 与上游 Codex 议题跟踪</summary>

只有该 Agent 自身的 Codex 进程持有对话时，Chat 才会显示它。在 Herdr TUI Host 上，对跑在共享后台服务上的 Codex，本提示页会替代 Herdr TUI 上报的对话（如果 Heeler 无法读取 Agent 进程，Chat 会显示上报的对话，它可能属于另一个终端）。

如果 Herdr TUI Host 上的 Chat 显示 **Another Terminal's Conversation**，说明当前 Agent 运行的是 `codex --no-daemon`，但此前在同一终端启动的后台服务仍在向这里上报其他终端的对话。等这个 Codex 在新对话发送首条提示（如 `/new` 之后）时 Chat 会重新跟上，也可以直接运行 `codex app-server daemon stop` 停止上报。

上游跟踪议题：[openai/codex#48500](https://github.com/openai/codex/issues/48500)、[openai/codex#44902](https://github.com/openai/codex/issues/44902) 与 [herdrdev/herdr#4649](https://github.com/herdrdev/herdr/issues/4649)。

</details>

## Can't Tell the Conversation

在 [Herdr Core](herdr-core.md#chat)、[Tmux](tmux.md#chat) 和 [Rex](rex.md#chat) Host 上，Chat 通过检查 Host 上运行的进程来确认对话，绝不猜测。Agent 状态变化时会自动重检，也可随时轻点 **Check Again**。在 macOS 和 Linux 上还可以轻点 **Choose a Conversation** 手动指定（当 Chat 仍显示缓存消息时，轻点输入框上方的提示条即可看到这些按钮）。

| 程序或情况 | 原因与处理方式 |
| --- | --- |
| **Codex** | 新启动的 `--no-daemon` Codex 在首条消息后绑定。执行 `/new` 后若同时开着多个会话，请退出 Codex，运行 `codex resume --no-daemon` 并选择对应对话。未带 `--no-daemon` 请看 [Codex Started Without --no-daemon](#codex-started-without---no-daemon)。 |
| **Claude Code** | 到达输入提示符后才会登记会话。请先在终端完成登录或确认信任提示。如果多个终端各自显示着后台会话（例如用 `claude attach` 打开的），请轻点 **Choose a Conversation** 选择。 |
| **Grok Build** | 执行 `/new` 后同一进程会同时列出新旧对话。请重启 Grok Build 或使用 **Choose a Conversation**。 |
| **Pi 与 Oh My Pi** | 需要通过 [Host Helper](host-helper.md) 或 **Add Heeler's Extension…** 安装 Heeler 扩展（`heeler-session.js`），并在启用扩展的情况下重启 Agent（未装扩展时，Oh My Pi 会在首条消息后绑定）。参见 [Pi 与 Oh My Pi](chat-agents.md#pi-与-oh-my-pi)。 |
| **Antigravity CLI** | 发送首条消息时才创建对话（可直接从 Chat 发送）。如果对话已在另一终端打开，第二个 `agy` 不会持有锁，请先关闭另一个终端。 |
| **OpenCode** | 从 **New Agent**（2.1+）启动，或安装 Heeler 插件（**Let Chat Follow OpenCode…**）后即可绑定。参见 [OpenCode](chat-agents.md#opencode)。 |
| **Droid** | 在 macOS 和 Linux 的 Herdr Core、Tmux 和 Rex 上，非 **New Agent** 启动的 Droid 需轻点 **Install Droid Hook…**（需要 Python 3），再重启或恢复 Droid。在原生 Windows 上，请先在终端完成登录或回答提示。参见 [Droid](chat-agents.md#droid)。 |
| **Devin CLI** | 在 macOS 或 Linux 上需要带 SQLite 的 Python 3 以及本地进程内客户端（`devin --process-model=in-process --resume SESSION`）。参见 [Devin CLI](chat-agents.md#devin-cli)。 |
| **Amp** | 需要从 Chat 安装 Heeler 的 Amp 插件并在 Amp 中重新加载（仅支持 macOS 和 Linux）。参见 [Antigravity CLI 与 Amp](chat-agents.md#antigravity-cli-与-amp)。 |
| **Windows 无法读取进程** | 请确保 `herdr-core` 或 `rex` 与 SSH 会话处于同一权限级别（均为非管理员），并避免 PowerShell 受限语言模式（Constrained Language Mode）。 |

## Conversation Not Found

- 使用自定义配置目录启动的 Agent（如 `CLAUDE_CONFIG_DIR`、`CODEX_HOME` 或 `GROK_HOME`），请在 **Settings > Agents & Accounts** 中把该目录添加为 Account，然后轻点 **Check Again**。
- 未安装 [Host Helper](host-helper.md) 的 Rex Host（含原生 Windows Rex）没有 Accounts 文件，只在默认目录查找。使用 `OPENCODE_DB` 的 OpenCode 需在 Herdr TUI 上上报其数据库路径（参见 [OpenCode](chat-agents.md#opencode)）。

## 消息被暂缓或未发出

- **The Agent's input box already has text（输入框已有内容）：** Chat 只向空的输入框键入。轻点 **Open in Terminal** 发送或清空已有文字后再点 **Send**，或轻点 **Send Anyway** 把新旧内容合并发出。
- **Chat 因其他原因暂缓发送：** Chat 会检查输入框是否可见、为空且无弹窗遮挡，也会拦截以 `!` 开头或退出命令等特殊内容。请先到终端处理，或轻点 **Send Anyway** 按原样键入。
- **Not delivered. The text is still in the Agent's input box（未投递，文字仍在输入框）：** 通常是弹窗吞掉了 Enter 或 **Stop** 退回了输入。轻点 **Show Agent Terminal** 手动按 Enter 或清空，不要从 Chat 重复发送。

## Stop 没有停下 Agent

点击 **Stop** 后，子 Agent 或后台任务仍可能让 Agent 保持运行。请查看 Agent 终端，如该回合仍在运行，再次轻点 **Stop**。

## Waiting for Input

Heeler 无法识别当前提示（例如 Pi 在文件夹信任与提问插件之外的其他提示）。使用卡片上的按键（若隐藏请先点 **Keys**）发送 Esc、Tab、方向键或 Enter，或轻点 **Open in Terminal** 到终端作答。

## SFTP is unavailable on this Host

在 macOS、Linux 以及原生 Windows 的 Herdr TUI 和 Rex 上，**Add Image** 和 **Add File** 通过 SFTP 上传（原生 Windows 的 Herdr Core 改用 `terminal.put`，详见[附件与上传限制](chat-agents.md#附件与上传限制)）。请在 Host 的 SSH 服务配置中启用 SFTP 后重试。

<details>
<summary>更多特定程序的排查（Codex、Claude Code、Grok Build、OpenCode）</summary>

- **Chat 提示终端显示的是另一个对话：** 常见于 Grok Build 执行 `/resume` 或 `/fork` 后，或 OpenCode 切换会话后。请在终端切回原对话再发送，或轻点 **Send Anyway** 发给终端当前显示的对话。
- **Chat 显示的是之前的 Codex 对话：** Codex 收到提示后 Chat 才会跟上新对话。在终端执行 `/new` 或 `/resume` 后发送一条提示即可；执行 `/fork` 或切回旧对话后若未更新，请退出 Codex，运行 `codex --no-daemon resume` 选中对话并发送提示。
- **问题卡片上的选项是灰色的（Claude Code）：** Claude Code 提问时输入框里还有未发送的文字。轻点 **Open in Terminal** 发送或清空文字后，即可回到卡片作答（**Stop** 仍可用）。
- **Reading OpenCode's conversations needs `sqlite3` or `python3` on the Host**（或 **Grok Build 2.0's**）**：** 在 Host 安装 `sqlite3` 或 Python 3 后轻点 **Check Again**。如果无法列出 OpenCode 1.x 对话，请通过 **Let Chat Follow OpenCode…** 安装插件或升级到 OpenCode 2.x。

</details>

最后核对于 2026-12-27，涵盖 Herdr TUI、Herdr Core、Tmux 与 Rex。
