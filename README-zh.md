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
- **Chat**：以原生消息阅读 Agent 的对话，用按钮回答 Blocked 的 Agent，支持 10 款编程 Agent。[Chat 教程](https://docs.heelerapp.com/zh/chat) · [支持的 Agent](https://docs.heelerapp.com/zh/chat-agents)
- **实时终端**：libghostty 渲染的 Agent 真实终端，支持原生历史回看和选择；也可以在 Agent 的目录打开普通 shell。
- **通知与实时活动**：Agent 进入 Blocked 或 Done 时收到端到端加密的推送，锁屏和灵动岛上实时显示 Agent。中继读不到内容。[通知教程](https://docs.heelerapp.com/zh/notifications) · [隐私说明](PRIVACY.md)
- **Usage**：Claude Code、Codex 与 Antigravity CLI 的 Usage Limits 及重置时间，最多 30 天的 Token Usage 和估算 API 费用，以及主屏和锁屏小组件。[Usage 教程](https://docs.heelerapp.com/zh/usage)
- **Composer**：用完整的 iOS 键盘或语音起草（iOS 26+ 支持免 API key 的本机识别，也支持自带语音 API key），一次 Send 投递。工具键盘提供 Agent 控制键、Skills、Snippets，以及经 SFTP 发送图片和文件附件。[Voice Input 教程](https://docs.heelerapp.com/zh/voice-input)
- **随处可连**：内置 Tailscale、ZeroTier、EasyTier 和 tailcat，手机无需安装 VPN 应用。不可直连的机器可以走跳板机，一台 Host 可以有多条路由。[Overlay Network](https://docs.heelerapp.com/zh/overlay-networks) · [跳板机](https://docs.heelerapp.com/zh/vps-jump-host-setup) · [多条路由](https://docs.heelerapp.com/zh/host-routes)
- **其他**：无需配置 SSH 的体验演示（Try Demo）、扫码配对、SSH 证书（**设置 > SSH 身份**）、可选的 **GitHub** 标签页（读取 Host 上 `gh` 的 PR 与 Issue）、Worktrees、查看已暂存和未暂存文件的 Changes、只读的 Files 文件浏览与 localhost Port Preview（macOS/Linux）、Agent 间的 Hand Off、30 个主题，以及支持 Magic Keyboard 快捷键、多窗口和拖放的 iPad 版。

## 安装

从 [App Store](https://apps.apple.com/us/app/id6797263135) 或 [TestFlight](https://testflight.apple.com/join/aXSxRn4r) 安装 Heeler。首次打开可直接轻点 **体验演示（Try Demo）**，无需先配置机器即可预览 Agent、Chat、终端与变更视图。

连接自己的机器前，请开启 SSH 并选择以下任一后端：

| 后端 | 适合场景 | 运行平台 |
| --- | --- | --- |
| **[Herdr TUI](https://docs.heelerapp.com/zh/herdr-tui)** | 想要专为 Agent 打造的终端工作区，支持 Detailed Alerts 与 Heeler 插件 | macOS、Linux、Windows |
| **[Herdr Core](https://docs.heelerapp.com/zh/herdr-core)** | 正在使用 Herdr 桌面端，或想运行轻量独立无界面服务端 | macOS、Linux、Windows |
| **[Tmux 3.3+](https://docs.heelerapp.com/zh/tmux)** | 已经习惯在 `tmux` 中工作，不想更换复用器 | macOS、Linux |
| **[Rex](https://docs.heelerapp.com/zh/rex)** | 正在运行个人 Rex 服务端 | macOS、Linux、Windows |

通知、实时活动与用量由 Herdr TUI 上的 [Heeler 插件](plugin/README.md) 或 Herdr Core、Tmux、Rex 共享的 [Host Helper](https://docs.heelerapp.com/zh/host-helper) 提供。Windows 用户请看 [Windows 配置](https://docs.heelerapp.com/zh/windows-setup)。

## 添加机器

先开启机器上的 OpenSSH 服务器（macOS：**系统设置 > 通用 > 共享 > 远程登录**；Linux：`sudo apt install openssh-server && sudo systemctl enable --now ssh`；Windows：[Windows 配置](https://docs.heelerapp.com/zh/windows-setup#1-启用-ssh)）。

**扫码配对。** 在运行 Herdr TUI、Herdr Core、Tmux 或 Rex 的 Mac 或 Linux 机器上执行：

```bash
npx -y heeler-pair@latest
```

在 Heeler 中扫描二维码即可添加 Host，地址、host key 指纹和 SSH 密钥一并就绪。[扫码配对教程](https://docs.heelerapp.com/zh/pairing)

**或者手动添加。** 适用于所有后端，包括 Windows：[手动添加 Host](https://docs.heelerapp.com/zh/add-a-host-manually) · [Herdr TUI](https://docs.heelerapp.com/zh/herdr-tui) · [Herdr Core](https://docs.heelerapp.com/zh/herdr-core) · [Tmux](https://docs.heelerapp.com/zh/tmux) · [Rex](https://docs.heelerapp.com/zh/rex) · [Windows 配置](https://docs.heelerapp.com/zh/windows-setup)

**同一 Wi-Fi 还是外出远程连接？** 同一局域网可直接连接。外出时可使用内置的[异地组网](https://docs.heelerapp.com/zh/overlay-networks)（Tailscale、ZeroTier、EasyTier、tailcat，手机无需装 VPN）、[Cloudflare Tunnel](https://docs.heelerapp.com/zh/cloudflare-tunnel) 或自托管 [VPS 跳板机](https://docs.heelerapp.com/zh/vps-jump-host-setup)，并可通过[多条路由](https://docs.heelerapp.com/zh/host-routes)自动切换。

## 连接原理

Heeler 通过 SSH 直接连接到运行中的后端，不需要改动服务端，连接本身也不需要安装额外软件包。私钥在设备上生成并保存在 iOS Keychain 中，每台 Host 的主机密钥都会由扫码配对固定，或在首次连接时核对指纹后确认。

## 参与贡献

Heeler 使用 SwiftUI，面向 iOS 18+，SSH 由仓库内的 `Packages/HeelerSSH`（libssh2 和 OpenSSL）提供，终端渲染使用 [libghostty-spm](https://github.com/lakr233/libghostty-spm)。欢迎 Issue 和 PR，仓库结构、构建、测试、传输架构与约定见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 状态

已在 [App Store](https://apps.apple.com/us/app/id6797263135) 上发布；部分国家和地区尚未上架，可以继续使用 [TestFlight](https://testflight.apple.com/join/aXSxRn4r)。以个人日常使用打磨为先，仍有粗糙之处，迭代较快。与 Herdr 和 Rex 项目均无隶属关系。
