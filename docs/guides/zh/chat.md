<!-- Translated from docs/guides/chat.md at 7d8fe70b9 -->
# 在 Chat 中使用 Agent

在 iPhone 或 iPad 上以原生消息界面阅读编程 Agent 对话并通过 SSH 回复。macOS 和 Linux 上的四种后端均支持 10 款 Agent（Windows 支持其中一部分），配置见 [Chat 支持的 Agent](chat-agents.md) 与 [Windows 配置](windows-setup.md)。

无论使用哪种后端，都请用 `codex --no-daemon` 启动 Codex（或在 shell 中添加别名），以便 Chat 追踪会话。

## 打开 Chat

1. 在 **Agents** 中打开一个 Agent。
2. 轻点右上角的 **Show Chat**（对话气泡图标）；再次轻点（**Show Agent Terminal**）可切回实时终端。

Heeler 会记住你的视图偏好，之后打开的 Agent 会默认进入 Chat，且切换时输入框里的草稿不会丢失。如果看不到 **Show Chat**，或出现 **Waiting for Conversation**、**Can't Tell the Conversation**，请参见 [Chat 疑难排解](chat-troubleshooting.md)。

## 阅读对话

- 你的消息在右侧，Agent 的回复、推理和工具调用在左侧。
- 回合结束后，中间步骤会折叠在 **Worked for …** 下方；轻点即可展开，轻点工具卡片可查看输出或文件改动。
- 你运行的斜杠命令（如 `/context`）会在下方展示输出；以 `…` 截断的内容可轻点展开或收起。
- 按住消息可复制整条内容，轻点代码块右上角图标可复制代码。
- 轻点文件路径可预览文件，轻点文件夹路径会进入 **Files**，轻点图片或图片路径可缩放查看。
- 顶部下拉加载更早消息，右下角箭头一键跳回最新消息；字体和字号可在 **Settings > Appearance** 调整。

## 发送与停止

在 **Message Agent** 中输入并轻点 **Send**。Chat 会把文字输入到 Agent 终端并按下 Enter，不会重复发送同一条消息。

- **工作中发送与停止：** 只要 Agent 终端里的输入框为空，即使 Agent 正在工作，Chat 也会立即发出消息供其排队或调整方向。草稿为空时，**Send** 会变成 **Stop**，轻点即可中断当前回合。
- **命令与 Shell 模式：** 输入 `/` 可选择 `/compact` 或 Agent 技能；轻点 **Command Mode**（**!**）可直接运行 shell 命令，无需手打 `!`（支持 Claude Code、Codex、Antigravity CLI、Pi、Oh My Pi、Grok Build 和 OpenCode）。
- **图片与文件：** 轻点 **+** 可选择 **Add Image**、**Take Photo**（最多连拍 10 张，不存入系统相册）、**Paste Image** 或 **Add File**。Heeler 会把文件上传到 Host 并把路径填入草稿，大小限制见[附件与上传限制](chat-agents.md#附件与上传限制)。
- **模型与推理强度：** 在 Claude Code、Codex 和 Antigravity CLI 中，轻点顶部标题即可切换 **Model** 或 **Effort**；Pi 和 Oh My Pi 需在 **Settings > Composer Buttons** 开启对应按钮（[详见说明](chat-agents.md#pi-与-oh-my-pi)）。工作期间的更改会在空闲后生效。
- **工具栏按钮与暂缓发送：** 收起的输入框只显示 **+** 和麦克风，轻点即可展开，也可在 **Settings > Composer Buttons** 调整按钮显示。Chat 暂缓发送某条消息（例如以 `!` 开头）时，可轻点 **Send Anyway** 照常发送，或轻点 **Open in Terminal** 到终端处理。

> [!TIP]
> iPad 连接外接键盘时，按 **Return** 发送，按 **Shift-Return** 换行。

## 回答处于 Blocked 状态的 Agent

当 Agent 请求权限或提问时，输入框会切换为交互卡片。点击选项按钮会立即生效（等同于在终端按键），且无法撤销。多题表单可用 **Back** 和 **Next** 翻页，直到轻点 **Submit Answers** 才会提交。

在安装了 Heeler 插件的 **Herdr TUI** Host 上，可以开启 [Claude Code 回答](herdr-tui.md#claude-code-回答)，通过 hook 直接向 Claude Code 提交答案，而不模拟终端按键。遇到 Codex 询问 "Implement this plan?"、需要在 Grok Build 或 OpenCode 中输入自定义回答，或卡片仅显示按键时，请切回终端处理。

### 回答之后

Agent 条最左边、输入框下方的按钮，用来选择回答卡片之后要做什么。默认是 **Stay on this screen**，留在刚回答的 Agent 上。选 **Go to the next Agent that needs you** 时，回答后稍等片刻会打开下一个需要你的 Agent。轻点按钮即可切换，也可以在 **Settings > Appearance > Chat** 的 **After I answer** 中设置。切换时会短暂显示一个标签。

下一个 Agent 按固定顺序选取：先是置顶的 Agent，再按 Agents 列表的常规顺序。Go 会打开已连接 Host 上处于 Blocked 或 Error 状态的 Agent，并应用 Host 筛选。打开紧随其后的 **Go to finished Agents too**（默认关闭，仅当 After I answer 设为 Go 时生效），还会包含处于 Done 状态的 Agent；这三种状态正是应用内横幅会出现的状态。顺序会循环，但不会回到你刚回答的那个 Agent。含多个问题的表单在最后一步的 **Submit Answers** 之后才会切换。拒绝、按 Esc 和在终端中回答都不会切换。跳转后，标签会显示 Agent 的名称，状态不是 Blocked 时也会一并显示。没有其他 Agent 在等待时你会留在原处，标签也会这样说明。

## 更多用法

### 顺带提问（Side Chat）

在不打断当前回合的情况下向 Agent 提问（支持已有首条消息的 Antigravity CLI、Grok Build 和 Oh My Pi）：

1. 轻点左下角的 **Side Chat**（双对话气泡图标）。
2. 输入并发送问题（同样支持语音和 **+** 附件）。
3. 在弹出面板中查看回答，可轻点 **Full Screen** 全屏阅读或下拉收起。请直接在 **Side Chat** 提问，不要在主输入框输入 `/btw`。

### 发给另一个 Agent（Send To）

无需离开当前 Chat，即可向同一台 Host 上的另一个 Agent 发消息。直接输入投递适用于所有支持 Chat 输入的后端（含原生 Windows），而 Claude Code 的原生 **Message from @…** 投递（依赖 `python3`）仅支持 macOS 和 Linux。

1. 轻点输入框，再轻点 **Send To**（弯箭头）选择目标 Agent。
2. 发送后下一条消息会自动回到当前 Agent；如果 Claude Code 将消息扣下等待审批，请在 5 分钟内轻点 **Open terminal** 到终端确认。
3. 在消息中输入 `@` 可插入其他 Agent 的名称与目标 ID，但不会给对方发消息。

### 把工作交给另一个 Agent

当某个 Agent 卡住或额度耗尽时，可将对话转交给同一台 Host 上的其他 Agent（需要 Host 支持文件上传）：

1. 在 **Agents** 中长按该 Agent（或打开顶部的 **More** 菜单），轻点 **Hand Off**。
2. 选择 **Take Over**（接手继续）或 **Second Opinion**（复核评审），再选定目标 Agent 或在同目录 **New Agent…**。
3. Heeler 会把对话记录（不含工具输出）写入 Host 文件，并预填到目标 Agent 的输入框中，确认或修改后再轻点 **Send**。

### 恢复对话

在 macOS 和 Linux 的四种后端上，均可从最近 30 天的记录中新建 Agent 继续之前的对话（原生 Windows 暂不支持）：

1. 在 **Agents** 中轻点 **+**，然后选择 **Resume**。
2. 选择 Host，按名称搜索或按程序筛选，轻点预览后点击底部的 **Resume in …**。
3. 如需在本机长期保留某条对话，可在 **Agents** 中长按选择 **Bookmark Conversation**，或在 **Resume Conversation** 中左滑点击 **Bookmark**。

### Host 离线时

Heeler 会在本机缓存最近的对话，离线时也能继续阅读（对应 Agent 会在 **Agents** 列表中带有 **Saved** 标记）。重新连上 Host 后，工具输出与发送功能会自动恢复。

在 macOS 和 Linux Host 上，Heeler 连接后还会在后台读取能够确认会话的对话，即便你还没在本机打开过也能保留离线副本（OpenCode、Amp 和 Devin CLI 仅在打开 Chat 时读取；原生 Windows 不支持后台读取）。

最后核对于 2026-12-27，涵盖 Herdr TUI、Herdr Core、Tmux 与 Rex。
