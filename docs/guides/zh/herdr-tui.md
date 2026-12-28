<!-- Translated from docs/guides/herdr-tui.md at d5cf30e7e -->
# 连接 Herdr TUI

通过 SSH 将 Heeler 连接到 macOS、Linux（Herdr 0.7.5+）或原生 Windows（Herdr 0.9.3+）上的 Herdr TUI（`herdr`）。

一台 Host 可同时运行 Herdr TUI 与 [Herdr Core](herdr-core.md)、[Tmux](tmux.md) 和 [Rex](rex.md)，各自作为独立 Server（概览及与官方 Herdr 应用的对比见 [Herdr on iPhone and iPad](https://heelerapp.com/herdr)）。

## 安装并启动 Herdr TUI

从 [herdr.dev/tui](https://herdr.dev/tui/) 安装 Herdr TUI（`herdr.dev` 首页指向 Herdr 桌面端），然后用 Heeler 登录的账户启动：

```sh
herdr
```

可用 `herdr --version` 查看版本。用 `herdr --session work` 启动的具名会话拥有独立工作区，在 Heeler 中列为单独的 Server。Windows 用户请按 [Windows 配置](windows-setup.md)操作（其中也涵盖开机自动启动）。

## 连接

连接前先启动 `herdr`：

- **macOS 或 Linux（最快）：** 用 `npx -y heeler-pair@latest` [扫码配对](pairing.md)，或[通过 Herdr TUI 插件扫码配对](pairing.md#通过-herdr-tui-插件扫码配对)。
- **手动添加（或 Windows）：** 按[手动添加 Host](add-a-host-manually.md)（Windows 参见 [Windows 配置](windows-setup.md#1-启用-ssh)）操作。
- **具名会话：** 运行中的会话会显示为 **Herdr TUI · name**。如需提前添加尚未启动的会话，打开该 Host，轻点 **Add by Name…**，选择 **Herdr TUI**，输入名称并轻点 **Turn On**。

**成功的标志是** Host 所在行显示绿色 **Herdr TUI** 标签，且 Agent 和终端在[浏览 Agents 与 Terminals](agents-and-terminals.md) 中正常加载。

## 无法连接时

打开该 Host 并轻点 **Herdr TUI**。**Preflight** 会依次运行五项检查，在第一项失败处停下。每次修复后轻点 **Run Checks Again**。

| 失败的检查 | 操作方法 |
| --- | --- |
| **SSH connection** | Heeler 连不上 Host 或登录失败。按提示修正：地址、端口，或者密钥、密码。 |
| **remote environment** | Heeler 无法从该账户的登录 shell 中读取到可用的绝对路径主目录。请修复 Host 上的 shell 启动报错或检查该账户的主目录配置，然后轻点 **Run Checks Again**。 |
| **Herdr installed**，并提示 **No Herdr socket at …** | Herdr 未安装、从未以该账户运行过，或运行在其他会话名称下。安装并启动 Herdr，或用 **Add by Name…** 添加具名会话。 |
| **Herdr server running**，并提示 **Could not open the Herdr socket at …** | 在 Host 上启动 `herdr`。如果它已在运行，请在 `sshd_config` 中设置 `AllowStreamLocalForwarding yes` 并重载 `sshd`。在 Fedora、RHEL 及其衍生版上，参见 [Fedora 或 RHEL 主机上的 SELinux](selinux.md)。 |
| **protocol compatible** | 更新 Host 上的 Herdr。 |

## Herdr TUI 专属特性

- **Take Over：** 与 Herdr Core、Tmux 和 Rex 不同，Herdr TUI 终端同一时间只允许一个活跃查看者。打开 Agent 实时终端时会自动接管且不弹窗，离开后立即断开附着，不影响桌面端继续使用；而从 **Terminals** 打开的 shell 终端在被其他客户端占用时会提示 **Take Over**。
- **状态上报：** Herdr TUI 上报 **Working**、**Idle**、**Blocked**、**Done** 与 **Unknown**（没有 **Error** 状态）。打开 Agent 会在 Herdr TUI 服务端清除 **Done**；若显示 **Unknown**，请在 Host 上检查 `herdr integration status`。
- **Worktrees 与原生 Windows：** **New Agent** 中的 **Start in a new worktree** 同时支持 macOS、Linux 和原生 Windows。**Files**、**Changes**、**Skills** 与 **Resume** 仅支持 macOS 和 Linux（Composer 的 SFTP 上传支持全部三个平台，图片上限 16 MiB、文件上限 64 MiB）。详见 [Windows 配置](windows-setup.md#支持的功能与进一步检查)。
- **布局、操作与慢速连接：** Workspace、Tab 与 Pane 与 Herdr TUI 一一对应，支持重命名、移动到工作区、关闭标签页及 **Copy Pane ID**；安装 [Heeler 插件](#heeler-插件) 0.4.0+ 后还可同步侧边栏布局偏好。连接检查遇到慢速链路时，Agent 标题会显示 **Connection slow…** 并暂停输入，直到收到应答或重连。

## 让辅助 Workspace 跟随负责人分组

Herdr 不会记录是哪个 Workspace 启动了另一个。启动辅助 Workspace 的一方（负责人 Agent、某个工具自带的配置，或你自己的脚本）只要指明负责人，Heeler 就会在 [**By Group**](agents-and-terminals.md#按分组浏览) 的侧栏和 Agents 列表里，把这个辅助 Workspace 放进负责人所在的分组。

在辅助 Workspace 上设置 `heeler_lead` 令牌即可指明负责人，值为负责人的 id：在 Herdr 上是 Workspace id，即 `herdr workspace list` 显示的那个 id（在 [Tmux](tmux.md) 和 [Rex](rex.md) 上是会话 id）：

```sh
herdr workspace report-metadata <helper workspace id> --source <name> --token "heeler_lead=<lead workspace id>"
```

`<name>` 可以是任意名称，用来标识设置令牌的一方。Heeler 只读取这个令牌，不会设置或修改，也不会安装任何 hook；令牌只决定卡片放在哪里，不会让任何东西对 Workspace 执行操作。

- **辅助 Workspace 放在哪里：** 如果你已把负责人放进自己的某个分组，辅助 Workspace 就加入该分组；否则负责人和它的辅助 Workspace 共用一个以负责人命名的自动分组。辅助 Workspace 的辅助 Workspace 与它的负责人同组。
- **你的分组优先：** 你放进分组的 Workspace 会一直留在那里，不论令牌写了什么。自动分组每次刷新都会重新计算，且从不作为分组保存，因此不能重命名、移动或删除。指明了负责人的 Workspace 无法从负责人的分组中移出；把它拖进你自己的分组，就能让它留在别处。
- **不会分组的情况：** 令牌指向不在该 Host 上的 Workspace 时会被忽略。如果某个仓库的 worktree 指向了两个不同的负责人，或负责人之间形成环，该 Workspace 保持原位；环中若有一个负责人在你的某个分组里，环即被打破，它的辅助 Workspace 会跟着进入该分组。负责人只在令牌所在的 Host 上查找，因此不同 Host 上的 Workspace 永远不会合并。

## Heeler 插件

Heeler 插件运行在 macOS 和 Linux 的 Herdr TUI 内部。不装它也能正常连接、使用终端和 Chat；安装后增加：

- [Agent 通知与 Live Activity](notifications.md)（关闭 Heeler 也能收到），并支持仅限 Herdr TUI 的 **Detailed Alerts**（附带标签页与目录详情）。
- [Usage](usage.md)（Token Usage、Usage Limits 及小组件）。
- Chat 中的 [Claude Code 回答](#claude-code-回答)（插件 0.16.0+）。
- 可选的[从 Herdr TUI 扫码配对](pairing.md#通过-herdr-tui-插件扫码配对)与侧边栏布局同步（插件 0.4.0+）。

在 Host 上安装（构建需要 Node.js 20+ 与 `npm`；Ubuntu/Debian 安装 Node 20+ 见[扫码配对](pairing.md)）：

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

也可以在 Heeler 中直接安装：打开 Host 页面，进入 **Plugin & Helper**（或 **Herdr TUI > Heeler Plugin > Install Plugin**）。

**成功的标志是** **Heeler Plugin** 行显示版本号。有新版时可从同一行或 **Updates** 卡片更新，参见[更新指南](updates.md)。

插件不支持原生 Windows（该行会显示 **Not supported on Windows**）。[Herdr Core](herdr-core.md)、[Tmux](tmux.md) 和 [Rex](rex.md) Host 改用共享的 [Host Helper](host-helper.md)。

## Claude Code 回答

仅在 **Herdr TUI** Host 上（需 [Heeler 插件](#heeler-插件) 0.16.0+），Chat 可通过 hook 将你的回答直接交给 Claude Code，而无需向终端发送按键。在 **Herdr Core**、**Tmux** 和 **Rex** Host 上，回答 **Blocked** 卡片会直接发送终端按键（Tmux 另有的 [Claude Code hooks](tmux.md#claude-code-hooks) 只上报状态，不处理 Chat 作答）。

1. 在 **主机** 中打开该 Host，再进入它的 **Herdr TUI** Server。
2. 在 **Claude Code Answers** 下轻点 **Add Hooks**，查看将写入 Claude Code `settings.json` 的内容。
3. 轻点 **Apply This Change**。

**成功的标志是**该行显示 **On**。如需撤销，轻点 **Remove Hooks**。

## Chat

**运行位置：Mac、Linux 或 Windows**

在 Herdr TUI 上，Chat 通过 Herdr 为各程序提供的集成（integration）跟随每个 Agent。先在 Host 上检查状态：

```sh
herdr integration status
```

如果某程序未显示 `current`，安装其集成后重启该 Agent（按需把 `claude` 换成 `codex`、`pi`、`omp`、`grok`、`opencode`、`antigravity-cli` 或 `droid`）：

```sh
herdr integration install claude
```

- **支持的程序与各 Agent 配置：** macOS 和 Linux 支持全部 10 个程序；详见 [Chat](chat.md) 与 [Chat Agent 说明](chat-agents.md)（包含 `codex --no-daemon`、Amp 插件以及 [OpenCode 自定义启动器](chat-agents.md#opencode)）。
- **原生 Windows：** 6 个程序（Claude Code、Codex、Grok Build、Pi、Oh My Pi 与 Antigravity CLI）可通过 SFTP 使用 Chat（Heeler 0.1.25+），OpenCode 与 Droid 通过 Windows PowerShell 使用 Chat（Heeler 0.1.31+）；Amp 与 Devin CLI 在终端中打开。参见 [Windows 配置](windows-setup.md#支持的功能与进一步检查)。

**成功的标志是**打开 Agent 后显示 **Show Chat** 与对话内容。若显示 **Waiting for Conversation**，参见 [Chat 疑难排解](chat-troubleshooting.md#waiting-for-conversation)。

最后核对于 2026-12-27，核对依据为 Herdr 0.9.5 与 Heeler 插件 0.16.0。
