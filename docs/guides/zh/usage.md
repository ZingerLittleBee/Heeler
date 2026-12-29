<!-- Translated from docs/guides/usage.md at 7d8fe70b9 -->
# 查看 Usage 与 Usage Limits

在 iPhone 或 iPad 上查看 macOS 和 Linux Host 的 Claude Code、Codex、Antigravity CLI 用量额度（Usage Limits）与重置时间、最近 30 天 Token 用量及估算 API 费用，并添加到主屏和锁屏小组件。原生 Windows 暂不支持。

## 配置 Host

Usage 由每台 macOS 或 Linux Host 上的 Heeler 插件（Herdr TUI）或共享的 [Host Helper](host-helper.md)（Herdr Core、Tmux、Rex）读取。若使用 Antigravity CLI、Oh My Pi、Pi 或多账号等功能时提示需要更新，请[更新插件或 Host Helper](updates.md)（查看 Antigravity CLI 额度还需保持 Host 上的 `agy` 为较新版本）。

| 后端 | 配置方式 |
| --- | --- |
| Herdr TUI（macOS 或 Linux） | 在 **Herdr TUI** Server 页面安装 [Heeler 插件](herdr-tui.md#heeler-插件)（**Heeler Plugin > Install Plugin**）。 |
| Herdr Core、Tmux 或 Rex（macOS 或 Linux） | 在 Heeler 的 Host 页面（**Plugin & Helper**）或对应 Server 页面安装 [Host Helper](host-helper.md#安装-helper)。 |

也可以手动安装或更新 Heeler 插件：

**运行位置：Mac 或 Linux**

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

如果 Usage 提示先使用一次 Agent，请启动任意 Agent 或重启 Herdr TUI（其他后端请确认 Herdr Core、Tmux 或 Rex 正在运行），然后下拉刷新。

## 查看 Usage

轻点标签栏中的 **Usage**（iPad 上位于侧边栏顶部菜单）。

- 可在 **All Hosts** 与单台 Host、**Est. Cost** 与 **Tokens**，以及 **Today**、**7 Days**、**30 Days** 之间切换。
- **Usage Limits** 显示各程序最接近上限的窗口及重置时间（轻点 **Details** 查看全部窗口）。额度归属单台 Host 上的登录账号，不跨 Host 累加。
- Token 用量涵盖 Claude Code、Codex、Antigravity CLI、Oh My Pi 与 Pi，按 API 标价估算（未收录的 Pi / Oh My Pi 模型采用会话记录中的费用）；估算费用并非实际订阅账单。
- 按住图表或轻点日历中的某天可查看当日明细，下拉即可刷新。

<a href="../images/usage/usage-iphone.png"><img src="../images/usage/usage-iphone.png" width="300" alt="显示 30 天估算 API 费用、Usage Limits 和每日图表的 Usage 标签页"></a>

### 打开 Claude Code limits

Claude Code 额度默认关闭，需逐台 Host 开启。前往 **Settings > Usage**（或 **Usage Limits > Details > Usage Settings**），选择 Host 并打开 **Claude Code limits**。插件或 Host Helper 会直接向本机 Claude Code 查询套餐额度，Heeler 不经手你的登录凭据。

如需隐藏标签页并停止读取用量，可在 **Settings** 中关闭 **Usage**（在 iPhone 上同时启用 **Usage** 与 **GitHub** 标签页时，**Settings** 会移至 **Hosts** 页面右上角的齿轮按钮）。

## 添加小组件

1. 长按主屏空白处，轻点 **编辑** > **添加小组件**，搜索 **Heeler**。
2. 选择 **Usage**（今天、7 天或 30 天的估算费用或 Token）或 **Usage Limits**（单台 Host 的额度窗口与重置时间）。
3. 轻点 **添加小组件**，再长按小组件选择 **编辑小组件**，指定 Host、指标或程序（**Automatic** 会展示最接近上限的程序）。

两款小组件均支持锁屏尺寸（长按锁屏，**自定** > **锁定屏幕**）。轻点小组件可直接跳转至 Usage 对应页面。未启用或不可用的程序默认不出现在 Usage Limits 小组件中，除非手动指定。

| 主屏 | 锁屏 |
| --- | --- |
| <a href="../images/usage/widgets-iphone.png"><img src="../images/usage/widgets-iphone.png" width="260" alt="主屏上小号和中号的 Usage 与 Usage Limits 小组件"></a> | <a href="../images/usage/widgets-lock-iphone.png"><img src="../images/usage/widgets-lock-iphone.png" width="260" alt="锁屏上的 Usage 与 Usage Limits 小组件"></a> |

<details>
<summary>小组件何时更新</summary>

- 打开 Heeler 时，只要某台 Host 的小组件数据超过 15 分钟未更新，Heeler 就会自动刷新，无需切到 Usage 标签页。
- Heeler 在后台关闭时，开启系统 **设置 > 通用 > 后台 App 刷新** 后，iOS 会按系统调度不定期刷新（最频繁每 30 分钟一次）；开启低电量模式或在多任务中划掉 Heeler 会暂停后台刷新，直至再次打开应用。
- 后台刷新仅通过 **Direct** 或 **Jump Host** 路由连接；仅走 Overlay Network 的 Host 会在打开 Heeler 时刷新。

</details>

## 添加用于用量限额的账号

如果一台 Host 上同时使用多个 Claude Code、Codex 或 Antigravity CLI 订阅（各自使用独立配置目录，例如 `CLAUDE_CONFIG_DIR=~/.claude-2` 或 `CODEX_HOME=~/.codex-2`），可在 **Settings > Agents & Accounts** 中将每个目录添加为 Account，让 Usage 与 Chat 分开统计。如提示版本过旧，请更新 Heeler 插件或 Host Helper。

<details>
<summary>管理多个 Account 与自定义配置目录</summary>

每台 Host 默认自带 **Default** Account（通常为 `~/.claude`）。新增的每个 Account 都会单独统计 Token Usage；开启 **Claude Code limits** 后，也会拥有独立的 Usage Limits 和小组件行。如需添加 Codex 或 Antigravity CLI 目录，请在 Host 的 Accounts 页面轻点 **Add Accounts for Another Harness**。

1. 在 Usage 中选择单台 Host，轻点出现的 **Found … Account folder** 提示条；或前往 **Settings > Agents & Accounts**，选择该 Host 并打开 **Claude Code** 分组。
2. 对建议目录轻点 **Add** 开始统计，或轻点 **Ignore** 隐藏建议。
3. 如需手动选择，轻点 **Choose a Folder…**，挑选包含 `.claude.json` 或 `projects` 目录的文件夹。

- **数量与重命名：** 每台 Host 最多支持 4 个 Claude Code Account（含 Default）。轻点即可重命名（清空 Default 名称可恢复为 **Default**）。左滑或长按可 **Remove** 已添加的 Account，不会删除 Host 上的文件。
- **后端带 `CLAUDE_CONFIG_DIR` 启动时：** 该目录会自动成为 **Default**，如果你仍在使用 `~/.claude`，Heeler 会将其作为建议目录列出供添加。
- **多设备同步：** Account 列表保存在 Host 上，所有连接的设备都会看到相同配置。

</details>
