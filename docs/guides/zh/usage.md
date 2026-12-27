<!-- Translated from docs/guides/usage.md at aab0c434a -->
# 查看 Usage 与 Usage Limits

在 iPhone 或 iPad 上查看 Claude Code、Codex 和 Antigravity CLI 的用量额度（Usage Limits），并用主屏和锁屏小组件查看账号额度与重置时间。

Usage 还会显示每台 Host 上的 Claude Code、Codex、Antigravity CLI、Oh My Pi 和 Pi 最近 30 天用了多少 token，以及按 API 标价折算的估算费用（Oh My Pi 或 Pi 的模型不在内置价目表中时，采用其会话记录中的费用）。估算费用不是你的订阅账单。

你需要在 iPhone 或 iPad 上安装 [Heeler](https://apps.apple.com/app/id6797263135)，并准备一台 macOS 或 Linux Host（原生 Windows 暂不支持 Usage，因为 Heeler 插件与 Host Helper 均不在 Windows 上运行）。[Herdr TUI](herdr-tui.md) Host 通过 Heeler 插件 0.7.0 或更新版本读取 Usage，[Herdr Core](herdr-core.md)、[Tmux](tmux.md) 或 [Rex](rex.md) Host 通过 [Host Helper](host-helper.md) 读取。Antigravity CLI 用量需要 Heeler 插件 0.10.0 或更新版本（或 Host Helper 0.5.8 及更新版本），其 Usage Limits 还要求 Host 上装有 `agy` 1.1.11 或更新版本。Oh My Pi 与 Pi 的 Token Usage 需要 Heeler 插件 0.14.0 或更新版本（或 Host Helper 0.5.24 及更新版本）。

## 配置 Host

Usage 在 Host 上读取：Herdr TUI 由 Heeler 插件读取，其他 macOS 与 Linux 后端由 Host Helper 读取。

| 后端 | 需要配置的内容 |
| --- | --- |
| Herdr TUI（macOS 或 Linux） | 用下面的命令在 Host 上安装或更新 [Heeler 插件](herdr-tui.md#heeler-插件)。 |
| Herdr Core、Tmux 或 Rex（macOS 或 Linux） | 在 Heeler 中从 Host 页面（**Plugin & Helper**）或该 Server 的页面安装 [Host Helper](host-helper.md#安装-helper)。 |
| 原生 Windows（任意后端） | 不支持。Heeler 插件和 Host Helper 均不在原生 Windows 上运行。 |

仅适用于 **Herdr TUI**，在 Host 上安装或更新 Heeler 插件：

**运行位置：Mac 或 Linux**

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

如果 Usage 提示先使用一次 Agent，说明插件或 Helper 还没见到后端运行。在 Herdr TUI 上，启动任意一个 Agent，或者重启 Herdr TUI。在其他后端上，确认 Herdr Core、Tmux 服务端或 Rex 正在运行。然后下拉刷新。

## 查看 Usage

轻点标签栏中的 **Usage**（在 iPad 上也可以从侧边栏顶部菜单选择 **Usage**）。

- 右上角（在 iPad 上位于侧边栏中）的 **All Hosts** 汇总所有 Host。选择某台 Host 则只看它的数字。
- 可以在 **Est. Cost** 与 **Tokens** 之间切换，也可以在 **Today**、**7 Days** 与 **30 Days** 之间切换。
- **Usage Limits** 显示每个程序用得最多的窗口及其重置时间。轻点 **Details** 查看所有窗口。Usage Limits 始终属于某台 Host 上登录的账号，所以从不相加。
- 按住图表，或轻点日历中的某一天，查看当天的数字。
- 下拉即可刷新。

<a href="../images/usage/usage-iphone.png"><img src="../images/usage/usage-iphone.png" width="300" alt="显示 30 天估算 API 费用、Usage Limits 和每日图表的 Usage 标签页"></a>

估算费用不是账单，它只是给这台 Host 的 Transcript 里还留着的 token 定价。

### 打开 Claude Code limits

Claude Code limits 默认关闭，需要逐台 Host 打开。在 **Settings > Usage** 中选择该 Host，然后打开 **Claude Code limits**。也可以轻点 **Usage Limits** 旁的 **Details**，再轻点 **Usage Settings** 进入。插件（在 Herdr Core、Tmux 或 Rex Host 上则是 [Host Helper](host-helper.md)）会向那台电脑上的 Claude Code 询问你的套餐额度；Heeler 从不经手你的登录信息。

## 关闭 Usage

如果不需要 Usage，在 **Settings** 中关闭 **Usage**。标签页和每台 Host 的 Usage 区块会消失，Heeler 不再从 Host 读取用量，Usage 小组件也会清空数字。随时可以重新打开。（注：在 iPhone 上同时开启 **Usage** 与 **GitHub** 标签页时，**Settings** 会移到 **Hosts** 页面右上角的齿轮按钮。）

## 添加用于用量限额的账号

如果一台 Host 上同时使用多个 Claude Code、Codex 或 Antigravity CLI 订阅，各自从自己的配置目录登录（例如 `CLAUDE_CONFIG_DIR=~/.claude-2` 或 `CODEX_HOME=~/.codex-2`），可在 **Settings > Agents & Accounts** 中将每个目录添加为 Account，让 Usage 与 Chat 将它们分开统计。在 Herdr TUI 上，Claude Code Account 需要 Heeler 插件 0.8.0+，Codex Account 需要 0.9.0+，Antigravity CLI Account 需要 0.10.0+。在 Herdr Core、Tmux 和 Rex 上，这三种 Account 在 Host Helper 0.5.8 或更新版本上都可用。在 Host 的 Accounts 页面轻点 **Add Accounts for Another Harness** 可添加 Codex 或 Antigravity CLI 目录。

每台 Host 一开始都有 **Default** Account，也就是后端启动 Claude Code 时它使用的目录，通常是 `~/.claude`。你添加的每个 Account 都有自己的 Token Usage，列在 Claude Code 下面。打开 **Claude Code limits** 后，它还有自己的 Usage Limits，并在 Usage Limits 小组件里单独占一行。

1. 在 Usage 中选择一台 Host。如果 Heeler 找到了疑似账户文件夹的目录，会出现 **Found 1 Account folder** 这样的提示，轻点它。否则前往 **Settings > Agents & Accounts**，选择该 Host，找到 **Claude Code** 分组。
2. 在列出的建议目录旁，轻点 **Add** 开始统计它，或轻点 **Ignore** 不再建议它。Heeler 建议的是正在运行的 Agent 使用的目录，或你主目录里的目录；在你添加之前，它们都不计入。
3. 要添加 Heeler 没有建议的目录，轻点 **Choose a Folder…**，在 Host 上选中它。这个目录里必须有 Claude Code 的登录信息或 Transcript，也就是一个 `.claude.json` 文件或一个 `projects` 文件夹。

新 Account 从下一次刷新开始计入。一台 Host 最多可以有四个 Claude Code Account（包括 Default）；满四个后，要先移除一个才能再添加。

轻点某个 Account 可以重命名。名称会显示在 Usage、Usage Limits 和小组件中，所以同一台 Host 上的 Account 不能重名。清空 Default Account 的名称，它就会重新叫 Default。

要移除你添加的 Account，在它上面向左轻扫或按住它，然后轻点 **Remove** 和 **Remove Account**。它的 Token Usage 和 Usage Limits 不再显示；目录和其中的登录信息仍留在 Host 上。Default Account 可以重命名，但不能移除。

如果后端本身带着 `CLAUDE_CONFIG_DIR` 运行（例如你启动 Herdr TUI、Herdr Core、Tmux 服务端或 Rex 时设置了它），那个目录就是 Default Account，`~/.claude` 不再计入其中。Heeler 会把 `~/.claude` 列为建议；如果你还在用它，就把它添加进来。

Account 保存在 Host 上，所以无论从哪台设备连接，看到的都是同一份列表。

## 添加小组件

1. 在主屏空白处按住，然后轻点 **编辑** > **添加小组件**。
2. 搜索 **Heeler**，选择小组件和尺寸：
   - **Usage**：今天、7 天或 30 天的估算费用或 token 数，可选 All Hosts 或某台 Host。
   - **Usage Limits**：某台 Host 的各个窗口及其重置时间。
3. 轻点 **添加小组件**，然后按住小组件并轻点 **编辑小组件**，选择 Host、显示内容或程序。**Automatic** 会显示最接近上限的程序。

Usage Limits 小组件会略过未安装、无法运行或已关闭 Usage Limits 的程序，除非你选中了该程序，或所有程序都会被略过。

两种小组件都有锁屏尺寸。按住锁屏，轻点 **自定** > **锁定屏幕**，再轻点小组件区域添加。

| 主屏 | 锁屏 |
| --- | --- |
| <a href="../images/usage/widgets-iphone.png"><img src="../images/usage/widgets-iphone.png" width="260" alt="主屏上小号和中号的 Usage 与 Usage Limits 小组件"></a> | <a href="../images/usage/widgets-lock-iphone.png"><img src="../images/usage/widgets-lock-iphone.png" width="260" alt="锁屏上的 Usage 与 Usage Limits 小组件"></a> |

轻点小组件，会在 Usage 中打开同样的数字。

## 小组件何时更新

- 打开 Heeler 时，如果某台 Host 的小组件数字已经超过 15 分钟，Heeler 会重新读取，不需要打开 Usage。
- Heeler 关闭时，iOS 会不定期让它在后台读取，最频繁每 30 分钟一次。在 **设置 > 通用 > 后台 App 刷新** 中打开。低电量模式，或在 App 切换器中划掉 Heeler，都会让后台读取停止，直到你再次打开 Heeler。后台读取只走 **Direct** 或 **Jump Host** 路由；只通过 Overlay Network 连接的 Host 会在你打开 Heeler 时更新。
