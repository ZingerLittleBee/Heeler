<!-- Translated from docs/guides/chat.md at 9dcc1b3ff -->
# 在 Chat 中使用 Agent

在 iPhone 或 iPad 上通过 Heeler 的原生 Chat 使用你的编程 Agent。你可以阅读对话并通过 SSH 回复，Agent 继续在 Host 上运行。

你需要一台运行 [Herdr TUI](herdr-tui.md#chat)、[Herdr Core](herdr-core.md#chat)、[Tmux](tmux.md#chat) 或 [Rex](rex.md#chat) 的 Host，并在上面运行受支持的 10 种编程 Agent 之一（Claude Code、Codex、Pi、Oh My Pi、Grok Build、OpenCode、Antigravity CLI、Amp、Droid 或本地 Devin CLI）。可用的控制取决于各后端提供的前台依据。

## 配置 Host

在 macOS 和 Linux 上，全部 10 种程序都支持所有四种后端；在原生 Windows 上，支持的程序范围取决于后端（参见 [Windows 配置](windows-setup.md)）：

| 系统与后端 | 支持的 Chat 程序 |
| --- | --- |
| macOS 与 Linux（[Herdr TUI](herdr-tui.md#chat)、[Herdr Core](herdr-core.md#chat)、[Tmux](tmux.md#chat)、[Rex](rex.md#chat)） | 全部 10 种：Claude Code、Codex、Pi、Oh My Pi、Grok Build、OpenCode、Antigravity CLI、Amp、Droid 与本地 Devin CLI |
| 原生 Windows（[Herdr TUI](windows-setup.md)） | 7 种：Claude Code、Codex、Grok Build、Pi、Oh My Pi、Antigravity CLI 与 Droid |
| 原生 Windows（[Herdr Core](windows-setup.md) 与 [Rex](windows-setup.md)） | 4 种：Claude Code、Grok Build、Pi 与 Oh My Pi |
| 原生 Windows（Tmux） | 不支持（请通过 SSH 使用 WSL） |

Chat 在 Host 上需要什么，取决于后端：

| 后端 | 需要配置的内容 |
| --- | --- |
| Herdr TUI | 为你使用的每个程序安装 Herdr TUI 的集成：参见 [Herdr TUI 上的 Chat](herdr-tui.md#chat)。 |
| Herdr Core、Tmux 或 Rex | 不用安装集成。某个程序需要附加组件时，Chat 会提示，例如 Pi 需要 [Host Helper](host-helper.md)：参见 [Herdr Core](herdr-core.md#chat)、[Tmux](tmux.md#chat) 和 [Rex](rex.md#chat) 的程序说明。 |

### Codex

**运行位置：Mac 或 Linux**

在所有后端上，启动 Codex 时都要加上 `--no-daemon`，继续原来的对话用 `codex --no-daemon resume`：

```sh
codex --no-daemon
```

Codex 的共享后台服务会代替终端里的那个 Codex 持有对话，Host 上就没有任何东西能判断对话在哪个终端里，所以启动时没加 `--no-daemon` 的 Codex，Chat 不显示它的对话。只在 Codex 设置中关闭 `daemon_auto_start` 是不够的。

在 Codex 修复之前，可以在 shell 的启动文件（如 `~/.zshrc`、`~/.bashrc` 或 `~/.config/fish/config.fish`）中加一个别名。Herdr TUI 或 Herdr Core（`keep` 终端）重启后恢复的 Agent 也会用上它：

```sh
alias codex='codex --no-daemon'
```

用了别名后，直接运行 `codex` 和 `codex resume` 即可：Codex 不接受重复两次的 `--no-daemon`。

### Antigravity CLI 和 Amp

Antigravity CLI 的 Chat 支持 macOS 和 Linux 上的全部四种后端，以及原生 Windows 上的 Herdr TUI。你可以在 Chat 中回答它的文件夹信任提示并发送首条消息，还可以用 Chat 查看历史、发消息、传附件、做审批以及使用 **Stop**（Stop 也会结束这一轮启动的后台命令）；运行命令请打开同一个 Agent 的终端。特别地，在 macOS 或 Linux 的 **Rex** Host 上，Heeler 会自动检查前台 `agy` 是否与官方对话匹配（或尚无对话）：检查期间，你上次在 Chat 中查看的 Agent 会留在 Chat，并显示正在查找对话；如果没有匹配的对话，则显示终端。

在 macOS 和 Linux 上，Amp 的 Chat 通过 Heeler 的 Amp 插件，在 [Herdr TUI](herdr-tui.md#chat)、[Herdr Core](herdr-core.md#chat)、[Tmux](tmux.md#chat) 和 [Rex](rex.md#chat) Host 上阅读该终端中所选的线程，并向它发送消息。附件、命令和审批请使用终端。

### 以其他名称运行的 OpenCode

在 Herdr TUI Host 上，如果某个启动器以自己的名称或自己的数据库（`OPENCODE_DB`）运行未经修改的 OpenCode 2.x，Chat 也可以使用。启动器需要[向 Herdr 报告自己](https://herdr.dev/docs/add-herdr-support/)，并为它的 Pane 添加三个 token：

```sh
herdr pane report-agent "$HERDR_PANE_ID" --source my-agent --agent my-agent --state idle
herdr pane report-metadata "$HERDR_PANE_ID" --source my-agent \
  --token heeler_opencode_agent=my-agent \
  --token heeler_opencode_session=ses_... \
  --token 'heeler_opencode_db=~/.local/share/my-agent/opencode.db'
```

- `heeler_opencode_agent` 是 Herdr 列出的 Agent 名称。对其他 Agent，Heeler 会忽略这些 token，因此启动器退出后它们不会造成影响。
- `heeler_opencode_session` 是 OpenCode 当前显示的会话。切换会话后请重新发送。
- `heeler_opencode_db` 是数据库的位置，可以是绝对路径，也可以以 `~/` 开头。使用 OpenCode 的默认数据库时可以省略。Herdr 会把 token 截断为 80 个字符。

Herdr 的服务器重启后会丢失 token，因此启动器每次启动时都要发送。如果是使用 `OPENCODE_DB` 的普通 OpenCode，Agent 名称填 `opencode`，并省略会话。**Resume Conversation** 只列出 OpenCode 默认数据库中的对话。

## 打开 Chat

1. 在 **Agents** 中打开一个 Agent。
2. 轻点右上角的 **Show Chat**（文字气泡图标）。要回到终端，轻点同一个按钮，此时它变成 **Show Agent Terminal**。

Heeler 会记住你的选择，之后打开的 Agent 都会先显示 Chat，直到你切回终端。草稿在两者之间切换时会保留。

如果没有 **Show Chat**，或者 Chat 显示 **Waiting for Conversation**，请参见 [Chat 疑难排解](chat-troubleshooting.md)。

## 阅读对话

- 你的消息在右侧，Agent 的回答、推理和工具步骤在左侧。
- 一轮对话结束后，其中的步骤会折叠到一行 **Worked for …** 后面。轻点这一行可以展开，轻点工具卡片可以查看输出或文件改动。
- 你运行的命令（例如 `/context`）会在下方显示输出。输出以“…”结尾时，轻点可以看到全部内容，再轻点一次即可收起。
- Claude Code 的提示（例如插件发出的消息）会显示为灰色小字。
- 按住一条消息即可复制。
- 轻点代码块右上角的复制按钮，可复制整个代码块。按钮会变成对勾。
- 轻点文件路径可打开该文件，轻点文件夹路径则在 **Files** 中打开该文件夹。
- 轻点工具步骤下的图片，或消息里的图片路径（前面带照片图标；代码块里独占一行的路径显示为彩色），可以打开并缩放查看。
- 向上滚动后，轻点右下角带向下 V 形箭头的圆形按钮，可回到最新消息。
- 在顶部继续下拉可加载更早的消息。

要更改字体或字号，前往 **Settings > Appearance**。

## 发送消息

在 **Message Agent** 中输入内容，然后轻点 **Send**。Chat 会替你把消息输入到 Agent 的终端并按下 Enter，同一条消息绝不会发送两次。

- **Agent 工作时**，只要 Agent 终端里的输入框为空，Chat 就会立即发送你的消息，交由 Agent 排队或引导当前这一轮。输入框为空时按钮显示为 **Stop**，开始打字后会自动切回 **Send**。
- **停止。** Agent 工作时，如果输入框是空的，**Send** 会变成 **Stop**。轻点它可以中断这一轮。
- **命令。** 输入 `/` 可以选择 `/compact` 或 Agent 的技能。其他命令请在终端中运行。
- **按钮。** 收起的输入框只显示 **+** 和麦克风，轻点输入框即可显示其余按钮。要移动、隐藏或显示某个按钮，前往 **Settings > Composer Buttons**，打开一台 Host，再轻点这个按钮。
- **Shell 命令。** 轻点 **Command Mode**（**!** 按钮），输入命令，不用带 `!`。支持 Claude Code、Codex、Antigravity CLI、Pi、Oh My Pi、Grok Build 和 OpenCode。Agent 工作时发出的命令可能显示 **Queued**，直到这一轮结束。
- **模型和推理强度。** 使用 Claude Code、Codex 和 Antigravity CLI 时，轻点 Agent 顶部的标题，选择 **Model** 或 **Effort**。**Model** 和 **Effort** 按钮默认隐藏，在 **Settings > Composer Buttons** 中显示后，当 macOS 或 Linux Host 上安装了 Heeler 的 `heeler-session.js` 扩展时，也可用于 Pi 和 Oh My Pi（通过 [Host Helper](host-helper.md) 在 Herdr Core、Tmux 和 Rex 上安装，或在未装 Helper 的 macOS / Linux Rex 上通过应用内的 **Add Heeler's Extension…** 面板安装）。仅运行 Herdr TUI 且未安装 `heeler-session.js` 的 Host 无法使用这些按钮；在原生 Windows 上，**Add Heeler's Extension…** 仅用于会话绑定，不支持切换模型和推理强度。Agent 工作时做出的选择，会在它空闲后生效。
- **图片和文件。** 在 macOS 和 Linux 的全部四种后端，以及原生 Windows 的 Herdr TUI、Herdr Core 和 Rex Host 上，轻点 **+**，再选择 **Add Image**、**Take Photo**、**Paste Image** 或 **Add File**。Take Photo 会打开相机：最多连拍 10 张，然后轻点 **Done**。拍下的照片不会存入相册。Paste Image 使用剪贴板里的图片，直接把图片粘贴到消息里也一样。Heeler 会把它上传到 Host，并把路径加到你的消息里。通过 SFTP 上传支持**图片最大 16 MiB、文件最大 64 MiB**（macOS 和 Linux 上的全部四种后端，以及原生 Windows 上的 Herdr TUI 和 Rex）；原生 Windows 上的 **Herdr Core** 通过 `terminal.put` 上传，图片和文件上限均为 **8 MiB**。

### Devin CLI

在 macOS 或 Linux Host 上打开一个正在运行的本地 Devin。标题中的会话名称标明了占有 Composer 的对话。Chat 会检查前台客户端、它的 ACP 进程，以及该进程打开的会话锁。Host 上需要有带 SQLite 的 Python 3。Heeler 通过 SSH 读取 Devin 自己的存储，不会安装插件，也不会修改用户的 Devin 配置。

在 macOS 和 Linux 上，New Agent 会以它自己的写入者启动一个未经自定义的 Devin。预设和显式参数会保留各自的设置。如果终端使用的是共享 daemon，请用 `devin --process-model=in-process --resume SESSION` 打开一个本地客户端。被阻塞的登录请在终端中完成。在会话存在之前，识别出的信任卡片会显示 Host、完整路径和两个选项。状态为 Unknown 的 Rex block 会打开它的终端来处理信任和审批。

- **消息。** 在消息框为空时即可发送，无论 Devin 处于空闲还是工作状态。桌面端的草稿、正在使用的选择器或 Bash 输入会暂缓发送，轻点 **Send Anyway** 可以照样发出。请开启终端颜色，以便 Heeler 区分 Devin 的占位文字和内容相同的输入文字。切换会话会暂存旧草稿，回到那个会话时会恢复。
- **权限。** 作答前请核对路径或完整命令以及作用范围。命令选择器可能提供 Once、Session、Project 和 Always。写入权限可能提供切换到 Accept edits 或 Bypass 模式。屏幕不完整、工具不受支持，或提案带有额外的执行设置时，请在终端中处理。
- **问题和计划。** 在卡片中回答选择题，或输入 Other 答案。Devin 会进入下一个问题，并提交最后的回答。Plan 模式可能会询问切换到 Accept edits、切换到 Bypass 或拒绝。拒绝后，请通过计划反馈栏发送修改意见。
- **后台工作。** 为每个上报的 shell 或 subagent 打开任务栏。Chat 会把输出与本会话中的 shell ID 或子 Agent ID 对应起来。父级回复可能先到。Devin 尚未记录退出时，任务保持最后已知的状态。要管理正在进行的工作，请打开终端的任务面板。

### Droid

在 macOS 和 Linux 上，Herdr Core、Tmux 和 Rex 上的 **New Agent** 会通过 Droid 只作用于该进程的 `--settings` 提供一个 hook。如果你自己传入了 `--settings`，Heeler 会保留它。对于在 Herdr Core、Tmux 或 Rex 上手动启动的 Droid，请在 Chat 中选择 **Install Droid Hook…**，然后在其终端中重启或恢复 Droid。安装需要 Host 上有 Python 3。Heeler 会把它的处理程序加到 `~/.factory/settings.json` 中，与已有的 hooks 并存。安装面板还提供 **Remove Hook from Droid Settings**。Herdr TUI 使用它内置的 Droid 集成。如果终端已就绪但缺少 UUID，请在该 Host 上运行 `herdr integration status` 并检查 Droid 一项。Heeler 还会检查 Host 上 Factory 的前台进程和会话生命周期。在 Herdr 0.9.5 下，上报的 ID 可能在桌面端切换会话后仍然保留。如果无法验证前台的 UUID，请打开该 Agent 的终端。在设置中启用的 hook 会在 Droid 启动或恢复时生效。

Droid 的 Chat 会在标题中显示前台会话的 UUID。正在运行的会话请求切换目录时，拒绝该文件夹会让当前会话保持打开。在会话存在之前，经过验证的文件夹信任卡片会显示 Host、完整目录和 Droid 的两个选项。在状态为 Unknown 的 Rex block 上，请在该 block 的终端中完成信任。Factory 登录也在终端中进行。

选择回答之前，请在卡片中查看命令、文件改动、权限范围或提案。缩短显示的命令会先与 Droid 的审批详情核对，再把按键发送到终端。对于传给 `git apply` 的单个字面文件（包括带空格的带引号文件名），Chat 会显示完整的补丁。复合的补丁命令、多个操作数或无法读取的补丁，请打开该 Agent 的终端。Chat 会在作答前重新读取所显示的文件。含两个问题的 AskUser 表单有一个复核步骤；只有一个问题时，选中即提交。AskUser 的回答和 Spec 反馈各有独立的输入栏。如果桌面端已经作答，请等待下一张卡片。无法识别的请求或无法读取的补丁会提供进入终端的入口。

在 Droid 的消息框为空时即可发送，无论 Droid 处于空闲还是工作状态。等待终端写入者之后，Chat 会再次检查所显示的会话及其输入。在 Herdr Core、Tmux 和 Rex 上，它还会在按下 Enter 前检查粘贴的文本。桌面端的草稿、菜单、Bash 模式或不同的前台会话都会暂缓 Send，轻点 **Send Anyway** 可以照样发出。回到原来的 UUID 即可找回它的草稿。丢失的确认会留在时间线中等待核对。**Stop** 会重新检查所显示的会话、其 transcript 中进行中的一轮以及 Droid 的中断提示，然后才发送 Esc。编辑队列、选择器、侧边对话和 Mission Control 请使用终端。

打开任务栏可查看后台命令和子 Droid。任务运行期间，父级回复可能先到。已记录的完成会带有它自己的输出。PID 已验证、命令行完整的运行中命令，可以从其详情中查看和停止。如果终端较窄，详情中的命令也被截断，Chat 会回到上一个界面并提供终端入口。Droid 只提供了最后一次报告时，Chat 会显示这份报告。交互式的 `/fork` 会让原对话保持打开。在终端中恢复副本，Chat 就会切换到它的 UUID。

Chat 暂缓发送某条消息时（例如以 `!` 开头的消息），会保留你的文字，并在输入框下方说明原因。轻点 **Send Anyway** 会像在终端里那样把它发出去，轻点 **Open in Terminal** 则到终端里处理。

> [!TIP]
> 在连接了键盘的 iPad 上，按 **Return** 发送，按 **Shift-Return** 换行。

## 顺带提问

**Side Chat** 可以就当前任务向 Agent 提问，而不打断这一轮。在支持这些程序 Chat 的任意后端上，它都适用于 Antigravity CLI、Grok Build 和 Oh My Pi，对话有了第一条消息后即可使用。

1. 轻点对话左下角的 **Side Chat**（两个对话气泡）。
2. 输入问题并发送。麦克风和 **+** 的用法与输入框中相同。
3. 在面板中查看回答。它不会进入主对话。

轻点面板标题栏里的 **Full Screen** 可以放大面板，向下拖动面板即可收起。在 **Message Agent** 中输入的 `/btw` 会被 Chat 暂缓发送，请到 **Side Chat** 中提问。

## 给另一个 Agent 发消息

不用离开当前的 Chat，就能给同一台 Host 上的另一个 Agent 发消息。直接输入式投递支持所有支持 Chat 输入的后端（macOS 和 Linux 上的 Herdr TUI、Herdr Core、Tmux 和 Rex，以及原生 Windows 上的 Herdr TUI、Herdr Core 和 Rex）；而 Claude Code 的原生投递（依赖 `python3`）需要 macOS 或 Linux。

1. 轻点输入框，再轻点 **Send To**（弯箭头），选择一个 Agent。输入框上方会出现 **To …**。
2. 输入消息并轻点 **Send**。Chat 会显示 **Sent to …**，之后的消息又会发给当前这个 Agent。

Claude Code Agent（2.1.224 或更新版本，且 macOS 或 Linux Host 上有 `python3`）收到的消息显示为 **Message from @…**。其他 Agent 收到的是直接输入的文字，后面附一行说明发送和接收目标（Herdr TUI 和 Tmux 上为 Pane ID，Herdr Core 上为终端地址，Rex 上为 block ID）。如果 Claude Code 把消息扣下等待批准，轻点 **Open terminal**，在 5 分钟内到终端里批准。

输入 `@` 会列出这台 Host 上的 Agent，并把你所选 Agent 的名称加到消息里，发出时会带上它的目标 ID（Pane ID、终端地址或 block ID）。它不会向那个 Agent 发送任何内容。

## 把工作交给另一个 Agent

Agent 卡住了、额度用完了，或者你想听听别的意见时，可以把它的对话交给同一台 Host 上的另一个 Agent。

1. 在 **Agents** 中长按这个 Agent，或打开 Agent 顶部的 **More** 菜单，轻点 **Hand Off**。
2. 选择 **Take Over** 让另一个 Agent 接着做，或选择 **Second Opinion** 让它评审这份工作。
3. 选一个 Agent，或轻点 **New Agent…** 在同一目录下新开一个。

Heeler 会把对话写成 Host 上的一个文件（不含工具输出），然后打开另一个 Agent，输入框里已经放好一条指向该文件的消息。在你轻点 **Send** 之前不会发送任何内容，你可以先改写这条消息。

Hand Off 需要 Chat 能显示这个 Agent 的对话，并且 Host 能接收文件，也就是支持 **Add File** 的那些 Host（macOS 和 Linux 上的全部四种后端，以及原生 Windows 上的 Herdr TUI、Herdr Core 和 Rex，受各后端上传大小限制约束）。

## 回答处于 Blocked 状态的 Agent

当 Agent 请求权限或提出问题时，输入框的位置会换成一张卡片，每个答案对应一个按钮。轻点后立即作答，效果和在终端里按键一样，无法撤销。含多个问题的表单（例如 Claude Code 的）一次显示一个问题，用 **Back** 和 **Next** 切换，在你轻点 **Submit Answers** 之前不会发送任何内容。

Codex 询问 "Implement this plan?" 时，或者要在 Grok Build、OpenCode 中输入自己的答案时，请在终端中回答。Pi 的文件夹信任提示有卡片；Host 上装了 Heeler 的扩展时，它的提问插件（`@juicesharp/rpiv-ask-user-question`）也有卡片。对于 Pi 的其他提示，卡片上显示的是可以按的键，而不是按钮。

### Claude Code Answers

仅在 **Herdr TUI** Host 上，Chat 可以通过 hook 把你的回答直接交给 Claude Code，而不是在它的终端里按键。Host 上需要 [Heeler 插件](herdr-tui.md#heeler-插件) 0.16.0 或更新版本。在 **Herdr Core**、**Tmux** 和 **Rex** Host 上，回答 Blocked 卡片会直接向终端发送按键（Tmux 另有的 [Claude Code hooks](tmux.md#claude-code-hooks) 只上报 Agent 状态，不处理 Chat 作答）。

1. 在 **Hosts** 中打开这台 Host，再打开它的 **Herdr TUI** Server。
2. 在 **Claude Code Answers** 下轻点 **Add Hooks**。Heeler 会显示它要添加到 Claude Code 的 `settings.json` 中的内容。
3. 轻点 **Apply This Change**。

**成功的标志是**这一行显示 **On**。要撤销，轻点 **Remove Hooks**。

## 恢复对话

在 macOS 和 Linux 的 Host 上，可以在全部四种后端（Herdr TUI、Herdr Core、Tmux 和 Rex）中开一个新的 Agent 接着之前的对话继续。原生 Windows 上不支持恢复对话。

1. 在 **Agents** 中轻点 **+**，再轻点 **Resume**。
2. 在 **Resume Conversation** 中，从顶部选择 Host，然后搜索对话，或按程序筛选。
3. 轻点对话可以先阅读，再轻点底部的 **Resume in …**，按钮上写着它会在哪个 Workspace 中打开。

列表显示最近 30 天的对话。想把某个对话保留得更久，在 **Agents** 中按住它的 Agent 并选择 **Bookmark Conversation**，或在 **Resume Conversation** 中轻扫它所在的行并轻点 **Bookmark**。它会留在列表顶部的 **Bookmarked** 下，并且只保存在这台设备上。

## Host 离线时

Heeler 会在设备上保存最近的对话，即使连不上 Host 也能继续阅读。这些 Agent 会留在 **Agents** 中，并带有 **Saved** 标记。Host 重新连接后，工具输出和发送功能都会恢复。

在 macOS 和 Linux 的 Host 上（包括 Herdr Core、Tmux 和 Rex），Heeler 连接后还会在后台读取每个 Agent 的对话，因此你在这台设备上还没打开过的 Agent 也会保存对话。它只读取能确定 Agent 所处的对话，或你选择过的对话；OpenCode、Amp 和 Devin CLI 的对话只在其 Chat 打开时读取。在原生 Windows Host 上，Heeler 不会在后台读取对话。

最后核对于 2026-12-27，涵盖 Herdr TUI、Herdr Core、Tmux 与 Rex。
