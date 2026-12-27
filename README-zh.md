<div align="center">

<img src="docs/images/logo.png" width="96" alt="Heeler logo" />

# Heeler

<a href="https://apps.apple.com/us/app/id6797263135"><img src="https://toolbox.marketingtools.apple.com/api/badges/download-on-the-app-store/black/zh-cn?size=250x83" alt="在 App Store 下载" height="40" /></a>
<a href="https://testflight.apple.com/join/aXSxRn4r"><img src="docs/images/testflight-badge-zh.svg" alt="在 TestFlight 下载" height="40" /></a>

**在 iPhone 和 iPad 上掌控你自己机器上运行的编程 Agent。**

支持 [Herdr TUI](https://herdr.dev/tui/)、[Herdr 桌面端](https://herdr.dev/download/)（[Herdr Core](https://herdr.dev/core/)）、Tmux 和 [Rex](https://www.superlogical.com/rex/docs/linux/installation)。

[![GitHub stars](https://img.shields.io/github/stars/ZingerLittleBee/Heeler?style=flat-square&color=E8B923&logo=github&logoColor=white)](https://github.com/ZingerLittleBee/Heeler/stargazers)
[![CI](https://img.shields.io/github/actions/workflow/status/ZingerLittleBee/Heeler/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/ZingerLittleBee/Heeler/actions/workflows/ci.yml)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-6F42C1?style=flat-square)](LICENSE)
[![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white&style=flat-square)](https://www.swift.org)
[![iOS](https://img.shields.io/badge/iOS-18%2B-000000?logo=apple&logoColor=white&style=flat-square)](https://developer.apple.com/ios/)

<a href="https://trendshift.io/repositories/151670?utm_source=repository-badge&amp;utm_medium=badge&amp;utm_campaign=badge-repository-151670" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/repositories/151670" alt="ZingerLittleBee%2FHeeler | Trendshift" width="250" height="55"/></a>

[English](./README.md) | 简体中文 | [繁體中文](./README-zh-TW.md) | [日本語](./README-ja.md)

</div>

---

Heeler 是 iPhone 和 iPad 上免费、独立、开源的 Agent 控制台，通过 SSH 连接运行在 **Herdr TUI、Herdr Core（Herdr 桌面端）、Tmux 或 Rex** 中的 Claude Code、Codex 及其他编程 Agent。Agent 继续在你自己的机器上运行，代码不经过我们的服务器。一眼看出哪个 Agent 在等你，用原生 Chat 或真实终端回复，Agent 进入 Blocked 或 Done 时收到加密通知。

**[官网](https://heelerapp.com)** · **[快速开始](#添加机器)** · **[文档](https://docs.heelerapp.com/zh)**（[扫码配对](https://docs.heelerapp.com/zh/pairing) · [Herdr TUI](https://docs.heelerapp.com/zh/herdr-tui) · [Herdr Core](https://docs.heelerapp.com/zh/herdr-core) · [Tmux](https://docs.heelerapp.com/zh/tmux) · [Rex](https://docs.heelerapp.com/zh/rex) · [Windows](https://docs.heelerapp.com/zh/windows-setup)）· [隐私](PRIVACY.md) · [更新日志](CHANGELOG.md)

## 截图

| Agent Console | Chat | 实时终端 |
| --- | --- | --- |
| <img src="docs/images/console-iphone.png" width="240" alt="iPhone 上跨 Host 列出 Agent 及其状态的 Agent Console" /> | <img src="docs/images/chat-iphone.png" width="240" alt="iPhone 上以原生消息显示 Agent 对话的 Chat" /> | <img src="docs/images/live-terminal-iphone.png" width="240" alt="iPhone 上使用 Direct Input 的 Agent 实时终端" /> |

| 实时活动 | Usage | 小组件 |
| --- | --- | --- |
| <img src="docs/images/live-activity-iphone.png" width="240" alt="iPhone 锁屏上实时跟踪 Agent 的实时活动" /> | <img src="docs/images/usage-iphone.png" width="240" alt="iPhone 上显示 30 天估算 API 费用、Usage Limits 和每日图表的 Usage 标签页" /> | <img src="docs/images/widgets-iphone.png" width="240" alt="iPhone 主屏上小号和中号的 Usage 与 Usage Limits 小组件" /> |

<details>
<summary>更多截图</summary>

| Keyboard | Changes | Terminals |
| --- | --- | --- |
| <img src="docs/images/agent-iphone.png" width="240" alt="iPhone 上使用 Direct Input、快捷键和完整 Terminal Keyboard 的 Agent 终端" /> | <img src="docs/images/changes-iphone.png" width="240" alt="iPhone 上列出 Checkout 已暂存和未暂存文件的 Changes" /> | <img src="docs/images/terminal-iphone.png" width="240" alt="iPhone 上按 Host 和工作区列出 shell 窗格的 Terminals 标签页" /> |

| Skills | Hosts | 锁屏小组件 |
| --- | --- | --- |
| <img src="docs/images/skills-iphone.png" width="240" alt="iPhone 上 Composer 的 Skills 建议" /> | <img src="docs/images/hosts-iphone.png" width="240" alt="iPhone 上的 Hosts 列表，每台机器显示它的服务器和延迟" /> | <img src="docs/images/widgets-lock-iphone.png" width="240" alt="iPhone 锁屏上的 Usage 与 Usage Limits 小组件" /> |

</details>

<a href="docs/ipad-screenshots.md"><img src="docs/images/windowed-ipad.png" width="760" alt="iPad 浮动窗口中的 Heeler" /></a>

[查看 iPad 截图](https://heelerapp.com/ipad)

## 功能

- **Console**：所有机器上的 Agent 汇成一个实时列表，Blocked 排最前，可按 Host 过滤。[Agents 与 Terminals 教程](https://docs.heelerapp.com/zh/agents-and-terminals)
- **Chat**：以原生消息阅读 Agent 的对话，用按钮回答 Blocked 的 Agent。macOS 和 Linux 上支持 Claude Code、Codex、Pi、Oh My Pi、Grok Build、OpenCode、Antigravity CLI、Droid、Amp 和 Devin CLI，原生 Windows 上支持的程序较少。[Chat 教程](https://docs.heelerapp.com/zh/chat)
- **实时终端**：libghostty 渲染的 Agent 真实终端，支持原生历史回看和选择；也可以在 Agent 的目录打开普通 shell。
- **通知与实时活动**：Agent 进入 Blocked 或 Done 时收到端到端加密的推送，锁屏和灵动岛上实时显示 Agent。中继读不到内容。[通知教程](https://docs.heelerapp.com/zh/notifications) · [隐私说明](PRIVACY.md)
- **Usage**：Claude Code、Codex 与 Antigravity CLI 的 Usage Limits 及重置时间，最多 30 天的 Token Usage 和估算 API 费用，以及主屏和锁屏小组件。[Usage 教程](https://docs.heelerapp.com/zh/usage)
- **Composer**：用完整的 iOS 键盘或语音起草（iOS 26+ 支持免 API key 的本机识别，也支持自带语音 API key），一次 Send 投递。工具键盘提供 Agent 控制键、Skills 和 Snippets，还可以经 SFTP 附上最大 16 MiB 的图片或最大 64 MiB 的文件（原生 Windows 上的 Herdr Core 上限为 8 MiB）。[Voice Input 教程](https://docs.heelerapp.com/zh/voice-input)
- **随处可连**：内置 Tailscale、ZeroTier、EasyTier 和 tailcat，手机无需安装 VPN 应用。不可直连的机器可以走跳板机，一台 Host 可以有多条路由。[Overlay Network](https://docs.heelerapp.com/zh/overlay-networks) · [跳板机](https://docs.heelerapp.com/zh/vps-jump-host-setup) · [多条路由](https://docs.heelerapp.com/zh/host-routes)
- **其他**：无需配置 SSH 的体验演示（Try Demo）、扫码配对、SSH 证书（**设置 > SSH 身份**）、可选的 **GitHub** 标签页（读取 Host 上 `gh` 的 PR 与 Issue）、Worktrees、查看已暂存和未暂存文件的 Changes、只读的 Files 文件浏览与 localhost Port Preview（macOS/Linux）、Agent 间的 Hand Off、30 个主题，以及支持 Magic Keyboard 快捷键、多窗口和拖放的 iPad 版。

## 安装

从 [App Store](https://apps.apple.com/us/app/id6797263135) 或 [TestFlight](https://testflight.apple.com/join/aXSxRn4r) 安装 Heeler。首次打开可直接轻点 **体验演示（Try Demo）**，无需先配置机器即可预览 Agent、Chat、终端与变更视图。

连接自己的机器前，请开启 SSH 并选择以下任一后端：

| 后端 | 适合场景 | 运行平台（Chat 支持数） | 通知与用量 | 教程 |
| --- | --- | --- | --- | --- |
| **[Herdr TUI](https://herdr.dev/tui/)** | 专为 Agent 打造的终端工作区，支持基于 Hook 的 Claude Code 直接提交回答（`Claude Code Answers` hook）、Detailed Alerts、Windows 上也支持 Worktrees（macOS/Linux 上四个后端均支持）、原生 Windows 上 7 款程序的 Chat，以及可选的内置插件扫码弹窗。 | macOS、Linux（10）；Windows 0.9.3+（7） | [Heeler 插件](plugin/README.md) | [Herdr TUI](https://docs.heelerapp.com/zh/herdr-tui) · [扫码配对](https://docs.heelerapp.com/zh/pairing) · [Windows 配置](https://docs.heelerapp.com/zh/windows-setup) |
| **[Herdr 桌面端 / Herdr Core](https://herdr.dev/download/)** | 正在使用 Herdr 桌面端，或在 Linux 上运行轻量独立二进制服务端（[herdr.dev/core](https://herdr.dev/core/)）。 | macOS、Linux（10）；Windows 原生（4） | [Host Helper](https://docs.heelerapp.com/zh/host-helper) | [Herdr Core](https://docs.heelerapp.com/zh/herdr-core) · [扫码配对](https://docs.heelerapp.com/zh/pairing) · [Host Helper](https://docs.heelerapp.com/zh/host-helper) · [Windows 配置](https://docs.heelerapp.com/zh/windows-setup) |
| **Tmux 3.3+** | 习惯在 macOS 或 Linux 上用 `tmux`，不想更换终端复用器（Windows 需经 WSL）。 | macOS、Linux（10） | [Host Helper](https://docs.heelerapp.com/zh/host-helper) | [Tmux](https://docs.heelerapp.com/zh/tmux) · [扫码配对](https://docs.heelerapp.com/zh/pairing) · [Host Helper](https://docs.heelerapp.com/zh/host-helper) |
| **[Rex](https://www.superlogical.com/rex/docs/linux/installation)** | 正在运行个人 Rex 服务端（`rex server install` / `rex server start`）。 | macOS、Linux（10）；Windows 原生（4） | [Host Helper](https://docs.heelerapp.com/zh/host-helper) | [Rex](https://docs.heelerapp.com/zh/rex) · [扫码配对](https://docs.heelerapp.com/zh/pairing) · [Host Helper](https://docs.heelerapp.com/zh/host-helper) · [Windows 配置](https://docs.heelerapp.com/zh/windows-setup) |

在 macOS 和 Linux 上，全部四个后端都支持通过 `npx -y heeler-pair@latest` 扫码配对（Herdr TUI 还提供内置插件弹窗），通知、实时活动与用量由 [Heeler 插件](plugin/README.md)（Herdr TUI）或共享的 [Host Helper](https://docs.heelerapp.com/zh/host-helper)（Herdr Core、Tmux、Rex）提供。原生 Windows 主机需手动添加。

## 添加机器

先开启机器上的 OpenSSH 服务器（macOS：**系统设置 > 通用 > 共享 > 远程登录**；Linux：`sudo apt install openssh-server && sudo systemctl enable --now ssh`；Windows：[Windows 配置](https://docs.heelerapp.com/zh/windows-setup#1-启用-ssh)）。

**扫码配对。** 在任意运行 Herdr TUI、Herdr 桌面端 / Herdr Core、Tmux 或 Rex 的 macOS 或 Linux 机器上（需要 Node 20+ 与 Heeler 0.1.21+；注意 Ubuntu 24.04 / Debian 12 的 `apt` 默认是 Node 18，请改用 NodeSource、`fnm` 或 `nvm` 安装 Node 20+）执行：

```bash
npx -y heeler-pair@latest
```

用应用扫描弹出的 Pairing Code，机器即被添加为 Host，地址、host key 指纹和 SSH 密钥一并就绪。如果你已在 Herdr TUI（0.7.5+）上安装了 Heeler 插件，也可以运行 `herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes` 与 `herdr plugin action invoke heeler.pair` 直接在 Herdr 内打开配对弹窗。[扫码配对教程](https://docs.heelerapp.com/zh/pairing)

**或者输入地址。** 适用于所有后端（包括 Windows）。在 **主机（Hosts）** 中轻点 **+**（列表为空时轻点 **手动添加**），输入地址和 SSH 用户，核对指纹后轻点 **信任并继续**，Heeler 会列出这台机器上运行的 Herdr TUI、Herdr Core、每个 Tmux 服务器和 Rex。一个 Host 可以同时带其中的多个。[Herdr TUI](https://docs.heelerapp.com/zh/herdr-tui) · [Herdr Core](https://docs.heelerapp.com/zh/herdr-core) · [Tmux](https://docs.heelerapp.com/zh/tmux) · [Rex](https://docs.heelerapp.com/zh/rex) · [Windows 配置](https://docs.heelerapp.com/zh/windows-setup)

**同一 Wi-Fi 还是外出远程连接？**

| 连接方式 | 手机需装 VPN？ | 需要账号或 VPS？ | 适用场景 | 教程 |
| --- | --- | --- | --- | --- |
| **同一局域网 / Wi-Fi** | 否 | 都不需要 | 在家或办公室最快首次连通 | [扫码配对](https://docs.heelerapp.com/zh/pairing) |
| **Tailscale** | 否（内置） | 免费账号 | 大多数人外出远程访问（推荐） | [Tailscale](https://docs.heelerapp.com/zh/tailscale) |
| **ZeroTier** | 否（内置） | 账号 | 已有 ZeroTier 网络 | [ZeroTier](https://docs.heelerapp.com/zh/zerotier) |
| **EasyTier** | 否（内置） | 无需账号（外网需 VPS 中继） | 免账号自建组网 | [EasyTier](https://docs.heelerapp.com/zh/easytier) |
| **tailcat** | 否（内置） | 都不需要 | 免账号单机隧道 | [tailcat](https://docs.heelerapp.com/zh/tailcat) |
| **Cloudflare Tunnel** | 是（或 VPS） | Cloudflare 账号 | 不开放端口、走 Cloudflare Zero Trust | [Cloudflare Tunnel](https://docs.heelerapp.com/zh/cloudflare-tunnel) |
| **VPS 跳板机** | 否 | Debian/Ubuntu VPS | 自托管反向 SSH 隧道 | [配置](https://docs.heelerapp.com/zh/vps-jump-host-setup) · [详解](https://docs.heelerapp.com/zh/vps-jump-host) |

给同一台 Host 配置[多条路由](https://docs.heelerapp.com/zh/host-routes)（例如局域网 + Tailscale），在家和外出都能自动切换。

## 连接原理

Heeler 只需要 SSH 访问和一个运行中的后端：不改服务器，连接本身也不需要额外安装软件包。

- **Herdr TUI**：macOS 和 Linux 上经 SSH `direct-streamlocal` 转发直连 `herdr.sock`，使用 Herdr 的 JSON API，终端运行在 SSH PTY 上；原生 Windows 上通过 SSH `exec`（`herdr remote-api-bridge`）连接。原生 Windows 上，Herdr TUI 的 Chat 支持 Claude Code、Codex、Grok Build、Pi、Oh My Pi、Antigravity CLI 和 Droid。
- **Herdr Core**：与 core 套接字之间的一条分帧链路（macOS 和 Linux 经 SSH `direct-streamlocal` 转发，原生 Windows 通过 `herdr-core connect` 连到命名管道）。原生 Windows 上，Herdr Core 的 Chat 支持 Claude Code、Grok Build、Pi 和 Oh My Pi。
- **Tmux**：通过 SSH `exec` 的控制模式按 Pane 接入（不走 Unix 套接字转发），与桌面客户端并存，Agent 状态由 Claude Code 钩子、Pi/Oh My Pi 扩展以及可选的 Host Helper 上报。
- **Rex**：与已在运行的 Rex 服务器之间有一条 WebSocket 链路（macOS/Linux 经 SSH `direct-streamlocal` 走 Unix 套接字，Windows 原生环境经 Rex 自带的 stdio 桥接连到命名管道），每个打开的终端另用一条通道。Heeler 绝不会启动 Rex 服务器。原生 Windows 上，Rex 的 Chat 支持 Claude Code、Grok Build、Pi 和 Oh My Pi。

OpenSSH 默认允许 `direct-streamlocal` Unix 套接字转发，但 [Fedora、RHEL 及其衍生版本上的 SELinux](https://docs.heelerapp.com/zh/selinux) 可能会拦截基于套接字的后端（Herdr TUI、Herdr Core 与 Rex；Tmux 不受影响）。

在 macOS 和 Linux Host 上，通知、实时活动和 Usage 由 [Heeler 插件](plugin/README.md)（Herdr TUI）或可选的 [Host Helper](https://docs.heelerapp.com/zh/host-helper)（Herdr Core、Tmux、Rex）提供。[更新插件与 Host Helper](https://docs.heelerapp.com/zh/updates)

私钥在设备上生成，不离开 Keychain。Host 的密钥由 Pairing Code 固定，或在首次连接时由你核对指纹后确认。

## 从其他应用打开 Agent

```text
heeler://agent?host=my-mac&session=work&pane=w1%3Ap1
```

`host` 是已保存 Host 的地址或名称（忽略大小写），`session` 指定后端的会话或套接字名称（可选：省略即使用默认会话或套接字；在 Rex 上省略，因为每台 Host 只有一个 Rex 服务端、没有顶层服务端会话或套接字选择器，且 Rex 会话 ID 已包含在 `pane` 的 `<session id>/<block id>` 中），`pane` 是窗格 ID（省略则打开 Console）。每个值都要做百分号编码，空格写成 `%20` 而不是 `+`。Tmux 窗格 ID（`%` 加数字）只在 Tmux Host 中查找，此时 `session` 是 Tmux 套接字名称。Rex 窗格 ID 写作 `<session id>/<block id>`，只在 Rex Host 中查找，链接省略 `session`。其他窗格 ID 先在 Herdr TUI Host 中查找，没有匹配的 Herdr TUI Host 时才在 Herdr Core Host 中查找，此时 `session` 是 Herdr TUI 或 Herdr Core 的会话名称。匹配不到已保存的 Host，或匹配到多个时，链接会打开 Console。

## 参与贡献

Heeler 使用 SwiftUI，面向 iOS 18+，SSH 由仓库内的 `Packages/HeelerSSH`（libssh2 和 OpenSSL）提供，终端渲染使用 [libghostty-spm](https://github.com/lakr233/libghostty-spm)。欢迎 Issue 和 PR，仓库结构、构建、测试和约定见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 状态

已在 [App Store](https://apps.apple.com/us/app/id6797263135) 上发布；部分国家和地区尚未上架，可以继续使用 [TestFlight](https://testflight.apple.com/join/aXSxRn4r)。以个人日常使用打磨为先，仍有粗糙之处，迭代较快。与 Herdr 和 Rex 项目均无隶属关系。
