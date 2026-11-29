<!-- Translated from docs/guides/chat.md at ac238220 -->
# 在 Chat 中使用 Agent

在 iPhone 或 iPad 上通过 Heeler 的原生 Chat 使用 Claude Code 和 Codex。你可以阅读对话并通过 SSH 回复，Agent 继续在 Host 上运行。

你需要一台运行 Herdr、[Herdr Core](herdr-core.md#chat)、[Tmux](tmux.md#chat) 或 [Rex](rex.md#chat)（仅限 Claude Code、Codex、Pi 和 Oh My Pi）的 Host，并在上面运行受支持的编程 Agent（Claude Code、Codex、Pi、Oh My Pi、Grok Build、OpenCode 或 Antigravity CLI）。

## 配置 Host

**运行位置：Mac 或 Linux**

Chat 需要 Herdr 为你使用的每个程序安装集成（integration）。先检查：

```sh
herdr integration status
```

如果某个程序显示的不是 `current`，安装它的集成，然后重启该 Agent：

```sh
herdr integration install claude
```

按需把 `claude` 换成 `codex`、`pi`、`omp`、`grok`、`opencode` 或 `antigravity-cli`。OpenCode 需要 2.x 版本，并且 Host 上要有 `sqlite3` 或 `python3`。

启动 Codex 时加上 `--no-daemon`，继续原来的对话用 `codex --no-daemon resume`：

```sh
codex --no-daemon
```

Codex 的共享后台服务无法告诉 Herdr 对话在哪个终端里，所以启动时没加 `--no-daemon` 的 Codex，Chat 不显示它的对话。只在 Codex 设置中关闭 `daemon_auto_start` 是不够的。

在 Codex 修复之前，可以在 shell 的启动文件（如 `~/.zshrc`、`~/.bashrc` 或 `~/.config/fish/config.fish`）中加一个别名。Herdr 重启后恢复的 Agent 也会用上它：

```sh
alias codex='codex --no-daemon'
```

用了别名后，直接运行 `codex` 和 `codex resume` 即可：Codex 不接受重复两次的 `--no-daemon`。

## 打开 Chat

1. 在 **Agents** 中打开一个 Agent。
2. 轻点右上角的 **Show Chat**（文字气泡图标）。要回到终端，轻点同一个按钮，此时它变成 **Show Agent Terminal**。

Heeler 会记住你的选择，之后打开的 Agent 都会先显示 Chat，直到你切回终端。草稿在两者之间切换时会保留。

如果没有 **Show Chat**，或者 Chat 显示 **Waiting for Conversation**，请参见 [Chat 疑难排解](chat-troubleshooting.md)。

## 阅读对话

- 你的消息在右侧，Agent 的回答、推理和工具步骤在左侧。
- 一轮对话结束后，其中的步骤会折叠到一行 **Worked for …** 后面。轻点这一行可以展开，轻点工具卡片可以查看输出或文件改动。
- 按住一条消息即可复制。
- 轻点工具步骤下的图片，或消息里的图片路径（前面带照片图标；代码块里独占一行的路径显示为彩色），可以打开并缩放查看。
- 向上滚动后，轻点右下角带向下 V 形箭头的圆形按钮，可回到最新消息。
- 在顶部继续下拉可加载更早的消息。

要更改字体或字号，前往 **Settings > Appearance**。

## 发送消息

在 **Message Agent** 中输入内容，然后轻点 **Send**。Chat 会替你把消息输入到 Agent 的终端并按下 Enter，同一条消息绝不会发送两次。

- **Agent 工作时**，Claude Code、Codex、Pi 和 Grok Build 会立即接收你的消息；Oh My Pi、OpenCode 和 Antigravity CLI 要等这一轮结束。
- **停止。** Agent 工作时，如果输入框是空的，**Send** 会变成 **Stop**。轻点它可以中断这一轮。
- **命令。** 输入 `/` 可以选择 `/compact` 或 Agent 的技能。其他命令（例如 `/model`）请在终端中运行。
- **图片和文件。** 在 Herdr TUI、Herdr Core、Tmux 和 Rex Host 上，轻点 **+**，再选择 **Add Image**、**Paste Image** 或 **Add File**。Paste Image 使用剪贴板里的图片，直接把图片粘贴到消息里也一样。Heeler 会把它上传到 Host，并把路径加到你的消息里。

如果 Chat 不能发送某条消息（例如以 `!` 开头的消息），它会保留你的文字，并在输入框下方说明原因。

> [!TIP]
> 在连接了键盘的 iPad 上，按 **Return** 发送，按 **Shift-Return** 换行。

## 把工作交给另一个 Agent

Agent 卡住了、额度用完了，或者你想听听别的意见时，可以把它的对话交给同一台 Host 上的另一个 Agent。

1. 在 **Agents** 中长按这个 Agent，或打开 Agent 顶部的 **More** 菜单，轻点 **Hand Off**。
2. 选择 **Take Over** 让另一个 Agent 接着做，或选择 **Second Opinion** 让它评审这份工作。
3. 选一个 Agent，或轻点 **New Agent…** 在同一目录下新开一个。

Heeler 会把对话写成 Host 上的一个文件（不含工具输出），然后打开另一个 Agent，输入框里已经放好一条指向该文件的消息。在你轻点 **Send** 之前不会发送任何内容，你可以先改写这条消息。

Hand Off 需要 Chat 能显示这个 Agent 的对话，并且 Host 能接收文件，也就是支持 **Add File** 的那些 Host。

## 回答处于 Blocked 状态的 Agent

当 Agent 请求权限或提出问题时，输入框的位置会换成一张卡片，每个答案对应一个按钮。轻点后立即作答，效果和在终端里按键一样，无法撤销。

Codex 询问 "Implement this plan?" 时，或者要在 Oh My Pi、Grok Build、OpenCode 中输入自己的答案时，请在终端中回答。对于 Pi，卡片上显示的是可以按的键，而不是按钮。

## Host 离线时

Heeler 会在设备上保存最近的对话，即使连不上 Host 也能继续阅读。这些 Agent 会留在 **Agents** 中，并带有 **Saved** 标记。Host 重新连接后，工具输出和发送功能都会恢复。

最后核对于 2026-10-25，基于 Herdr 0.9.5。
