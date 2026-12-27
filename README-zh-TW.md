<div align="center">

<img src="docs/images/logo.png" width="96" alt="Heeler 標誌" />

# Heeler

<a href="https://apps.apple.com/us/app/id6797263135"><img src="https://toolbox.marketingtools.apple.com/api/badges/download-on-the-app-store/black/zh-tw?size=250x83" alt="從 App Store 下載" height="40" /></a>
<a href="https://testflight.apple.com/join/aXSxRn4r"><img src="docs/images/testflight-badge.svg" alt="可在 TestFlight 取得" height="40" /></a>

**在 iPhone 和 iPad 上掌控你自己機器上執行的寫程式 Agent。**

支援 [Herdr TUI](https://herdr.dev/tui/)、[Herdr 桌面應用程式](https://herdr.dev/download/)（[Herdr Core](https://herdr.dev/core/)）、Tmux 與 [Rex](https://www.superlogical.com/rex/docs/linux/installation)。

[![GitHub stars](https://img.shields.io/github/stars/ZingerLittleBee/Heeler?style=flat-square&color=E8B923&logo=github&logoColor=white)](https://github.com/ZingerLittleBee/Heeler/stargazers)
[![CI](https://img.shields.io/github/actions/workflow/status/ZingerLittleBee/Heeler/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/ZingerLittleBee/Heeler/actions/workflows/ci.yml)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-6F42C1?style=flat-square)](LICENSE)
[![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white&style=flat-square)](https://www.swift.org)
[![iOS](https://img.shields.io/badge/iOS-18%2B-000000?logo=apple&logoColor=white&style=flat-square)](https://developer.apple.com/ios/)

<a href="https://trendshift.io/repositories/151670?utm_source=repository-badge&amp;utm_medium=badge&amp;utm_campaign=badge-repository-151670" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/repositories/151670" alt="ZingerLittleBee%2FHeeler | Trendshift" width="250" height="55"/></a>

[English](./README.md) | [简体中文](./README-zh.md) | 繁體中文 | [日本語](./README-ja.md)

</div>

---

Heeler 是 iPhone 和 iPad 上免費、獨立、開源的 Agent 主控台，透過 SSH 連線到執行於 **Herdr TUI、Herdr Core（Herdr 桌面應用程式）、Tmux 或 Rex** 的 Claude Code、Codex 及其他寫程式 Agent。Agent 繼續在你自己的機器上執行，程式碼不會經過我們的伺服器。你可以一眼看出哪個 Agent 在等你，用原生對話或真實終端機回覆，並在 Agent 受阻或完成時收到加密通知。

**[官方網站](https://heelerapp.com)** · **[快速開始](#新增機器)** · **[文件 (English)](https://docs.heelerapp.com)**（[掃碼配對](https://docs.heelerapp.com/pairing) · [Herdr TUI](https://docs.heelerapp.com/herdr-tui) · [Herdr Core](https://docs.heelerapp.com/herdr-core) · [Tmux](https://docs.heelerapp.com/tmux) · [Rex](https://docs.heelerapp.com/rex) · [Windows](https://docs.heelerapp.com/windows-setup) · [簡體中文文件](https://docs.heelerapp.com/zh)）· [隱私權](PRIVACY.md) · [更新日誌](CHANGELOG.md)

## 螢幕截圖

| Agent 主控台 | 對話 | 即時終端機 |
| --- | --- | --- |
| <img src="docs/images/console-iphone.png" width="240" alt="iPhone 上的 Agent 主控台，列出各主機上的 Agent 及其狀態" /> | <img src="docs/images/chat-iphone.png" width="240" alt="iPhone 上的對話檢視，以原生訊息呈現 Agent 的對話" /> | <img src="docs/images/live-terminal-iphone.png" width="240" alt="iPhone 上 Agent 的即時終端機，已啟用直接輸入" /> |

| 即時動態 | 用量 | 小工具 |
| --- | --- | --- |
| <img src="docs/images/live-activity-iphone.png" width="240" alt="iPhone 鎖定畫面上追蹤 Agent 的即時動態" /> | <img src="docs/images/usage-iphone.png" width="240" alt="iPhone 上的用量分頁，顯示 30 天的預估 API 費用、用量上限與每日圖表" /> | <img src="docs/images/widgets-iphone.png" width="240" alt="iPhone 主畫面上小尺寸與中尺寸的用量及用量上限小工具" /> |

<details>
<summary>更多螢幕截圖</summary>

| 鍵盤 | 變更 | 終端機 |
| --- | --- | --- |
| <img src="docs/images/agent-iphone.png" width="240" alt="iPhone 上的 Agent 直接輸入，附有捷徑與完整的終端機鍵盤" /> | <img src="docs/images/changes-iphone.png" width="240" alt="iPhone 上的變更頁面，列出 Checkout 已暫存與未暫存的檔案" /> | <img src="docs/images/terminal-iphone.png" width="240" alt="iPhone 上的終端機分頁，依主機與 Workspace 列出 Shell 窗格" /> |

| 技能 | 主機 | 鎖定畫面小工具 |
| --- | --- | --- |
| <img src="docs/images/skills-iphone.png" width="240" alt="iPhone 上輸入框的技能建議" /> | <img src="docs/images/hosts-iphone.png" width="240" alt="iPhone 上的主機分頁，每台機器顯示它的伺服器與延遲" /> | <img src="docs/images/widgets-lock-iphone.png" width="240" alt="iPhone 鎖定畫面上的用量及用量上限小工具" /> |

</details>

<a href="docs/ipad-screenshots.md"><img src="docs/images/windowed-ipad.png" width="760" alt="iPad 浮動視窗中的 Heeler" /></a>

[查看 iPad 螢幕截圖](https://heelerapp.com/ipad)

## 功能特色

- **主控台**：所有機器上的 Agent 集中在一份即時清單中，受阻者優先，可依主機篩選。[Agents 與 Terminals 指南 (English)](https://docs.heelerapp.com/agents-and-terminals)
- **對話**：以原生訊息閱讀 Agent 的對話，並用按鈕回應受阻的 Agent。macOS 與 Linux 上支援 Claude Code、Codex、Pi、Oh My Pi、Grok Build、OpenCode、Antigravity CLI、Droid、Amp 與 Devin CLI，原生 Windows 上支援的程式較少。[對話指南 (English)](https://docs.heelerapp.com/chat)
- **即時終端機**：以 libghostty 繪製 Agent 的真實終端機，支援原生捲動回溯與選取；也能在 Agent 所在的資料夾開啟一般 Shell。
- **通知與即時動態**：Agent 受阻或完成時收到端對端加密的推播，鎖定畫面與動態島即時顯示 Agent。中繼伺服器無法讀取內容。[通知指南 (English)](https://docs.heelerapp.com/notifications) · [隱私權說明](PRIVACY.md)
- **用量**：Claude Code、Codex 與 Antigravity CLI 的用量上限及重設時間、最多 30 天的 Token 用量與預估 API 費用，以及主畫面與鎖定畫面小工具。[用量指南 (English)](https://docs.heelerapp.com/usage)
- **輸入框**：用完整的 iOS 鍵盤或語音撰寫草稿（iOS 26+ 可用不需 API 金鑰的本機聽寫，也可以使用你自己的語音 API 金鑰），再一次傳送。工具鍵盤提供 Agent 控制鍵、技能與片語，還能透過 SFTP 附上最大 16 MiB 的圖片或最大 64 MiB 的檔案（原生 Windows 的 Herdr Core 上限為 8 MiB）。[語音輸入指南 (English)](https://docs.heelerapp.com/voice-input)
- **隨處連線**：內建 Tailscale、ZeroTier、EasyTier 與 tailcat，手機不必安裝 VPN App。無法直接連通的機器可透過跳板主機連線，一台主機可以有多條路由。[覆蓋網路](https://docs.heelerapp.com/overlay-networks) · [跳板主機](https://docs.heelerapp.com/vps-jump-host-setup) · [多條路由](https://docs.heelerapp.com/host-routes) (English)
- **其他**：設定 SSH 之前就能試用的 Try Demo 示範模式、QR 配對、SSH 憑證（**設定 > SSH 身分**）、選用的 **GitHub** 分頁（查看 `gh` 的 Pull Request 與 Issue）、工作樹、檢視已暫存與未暫存檔案的變更頁面、唯讀的 Files 檔案瀏覽與 localhost Port Preview（macOS/Linux）、Agent 之間的 Hand Off、30 種佈景主題，以及支援 Magic Keyboard 快速鍵、多視窗與拖放的 iPad 版。

## 安裝

從 [App Store](https://apps.apple.com/us/app/id6797263135) 或 [TestFlight](https://testflight.apple.com/join/aXSxRn4r) 安裝 Heeler。首次啟動時點一下 **Try Demo**，不需要任何機器就能瀏覽 Agent、對話、終端機與變更。

要連線到自己的機器，請啟用 SSH，並從下列後端中選擇一種：

| 後端 | 適用情境 | 執行平台（對話支援數） | 通知與用量 | 指南 (English) |
| --- | --- | --- | --- | --- |
| **[Herdr TUI](https://herdr.dev/tui/)** | 想要以 Agent 為優先的終端機工作區，支援基於 Hook 的 Claude Code 直接提交回覆（`Claude Code Answers` hook）、Detailed Alerts、Windows 上也支援 Worktrees（macOS/Linux 上四種後端皆支援）、原生 Windows 支援 7 款程式的對話，以及選用的內建外掛掃碼視窗。 | macOS、Linux（10）；Windows 0.9.3+（7） | [Heeler 外掛](plugin/README.md) | [Herdr TUI](https://docs.heelerapp.com/herdr-tui) · [掃碼配對](https://docs.heelerapp.com/pairing) · [Windows 設定](https://docs.heelerapp.com/windows-setup) |
| **[Herdr 桌面應用程式 / Herdr Core](https://herdr.dev/download/)** | 使用 Herdr 桌面應用程式，或想在 Linux 上執行獨立的靜態伺服器執行檔（[herdr.dev/core](https://herdr.dev/core/)）。 | macOS、Linux（10）；原生 Windows（4） | [Host Helper](https://docs.heelerapp.com/host-helper) | [Herdr Core](https://docs.heelerapp.com/herdr-core) · [掃碼配對](https://docs.heelerapp.com/pairing) · [Host Helper](https://docs.heelerapp.com/host-helper) · [Windows 設定](https://docs.heelerapp.com/windows-setup) |
| **Tmux 3.3 或更新版本** | 已經習慣在 macOS 或 Linux 上使用 `tmux`，不想更換終端機多工器（Windows 需透過 WSL）。 | macOS、Linux（10） | [Host Helper](https://docs.heelerapp.com/host-helper) | [Tmux](https://docs.heelerapp.com/tmux) · [掃碼配對](https://docs.heelerapp.com/pairing) · [Host Helper](https://docs.heelerapp.com/host-helper) |
| **[Rex](https://www.superlogical.com/rex/docs/linux/installation)** | 執行個人的 Rex 伺服器（`rex server install` / `rex server start`）。 | macOS、Linux（10）；原生 Windows（4） | [Host Helper](https://docs.heelerapp.com/host-helper) | [Rex](https://docs.heelerapp.com/rex) · [掃碼配對](https://docs.heelerapp.com/pairing) · [Host Helper](https://docs.heelerapp.com/host-helper) · [Windows 設定](https://docs.heelerapp.com/windows-setup) |

在 macOS 與 Linux 上，四種後端皆可用 `npx -y heeler-pair@latest` 掃碼配對（Herdr TUI 亦內建外掛配對視窗）；通知、即時動態與用量由 [Heeler 外掛](plugin/README.md)（Herdr TUI）或共用的 [Host Helper (English)](https://docs.heelerapp.com/host-helper)（Herdr Core、Tmux、Rex）提供。原生 Windows 主機需手動新增。

## 新增機器

請先開啟機器上的 OpenSSH 伺服器（macOS：**系統設定 > 一般 > 共享 > 遠端登入**；Linux：`sudo apt install openssh-server && sudo systemctl enable --now ssh`；Windows：[Windows 設定 (English)](https://docs.heelerapp.com/windows-setup#1-enable-ssh)）。

**掃描配對碼。** 在任意執行 Herdr TUI、Herdr 桌面應用程式 / Herdr Core、Tmux 或 Rex 的 macOS 或 Linux 機器上（需要 Node 20 或更新版本，以及 Heeler 0.1.21+；Ubuntu 24.04 / Debian 12 的 `apt` 提供的是 Node 18，請改用 NodeSource、`fnm` 或 `nvm` 安裝 Node 20 或更新版本）執行：

```bash
npx -y heeler-pair@latest
```

掃描它顯示的配對碼，這台機器就會新增為主機，位址、主機金鑰指紋與 SSH 金鑰一併就緒。如果你使用 Herdr TUI（0.7.5 或更新版本）並已安裝 Heeler 外掛，也可以執行 `herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes` 與 `herdr plugin action invoke heeler.pair`，直接在 Herdr 內開啟配對視窗。[配對指南 (English)](https://docs.heelerapp.com/pairing)

**或者輸入位址。** 適用於所有後端，包括 Windows。在**主機**分頁點一下 **+**（清單為空時點**手動新增**），輸入位址和 SSH 使用者，核對指紋後點**信任並繼續**，Heeler 會列出這台機器上執行的 Herdr TUI、Herdr Core、每個 Tmux 伺服器和 Rex。一台主機可以同時使用其中多個。[Herdr TUI](https://docs.heelerapp.com/herdr-tui) · [Herdr Core](https://docs.heelerapp.com/herdr-core) · [Tmux](https://docs.heelerapp.com/tmux) · [Rex](https://docs.heelerapp.com/rex) · [Windows 設定](https://docs.heelerapp.com/windows-setup) (English)

**在同一個 Wi-Fi，還是出門在外？**

| 連線方式 | 手機需要 VPN App？ | 需要帳號或 VPS？ | 最適合 | 指南 (English) |
| --- | --- | --- | --- | --- |
| **同一個區域網路 / Wi-Fi** | 不需要 | 都不需要 | 在家或辦公室最快上手 | [掃碼配對](https://docs.heelerapp.com/pairing) |
| **Tailscale** | 不需要（內建） | 免費帳號 | 大多數出門在外的人（推薦） | [Tailscale](https://docs.heelerapp.com/tailscale) |
| **ZeroTier** | 不需要（內建） | 帳號 | 已有 ZeroTier 網路 | [ZeroTier](https://docs.heelerapp.com/zerotier) |
| **EasyTier** | 不需要（內建） | 不需帳號（離開區域網路時需要 VPS 中繼） | 免帳號的網狀網路 | [EasyTier](https://docs.heelerapp.com/easytier) |
| **tailcat** | 不需要（內建） | 都不需要 | 免帳號的單機通道 | [tailcat](https://docs.heelerapp.com/tailcat) |
| **Cloudflare Tunnel** | 需要（或改用 VPS） | Cloudflare 帳號 | 透過 Cloudflare Zero Trust，不必開放任何連接埠 | [Cloudflare Tunnel](https://docs.heelerapp.com/cloudflare-tunnel) |
| **VPS 跳板主機** | 不需要 | Debian/Ubuntu VPS | 自架的反向 SSH 通道 | [設定](https://docs.heelerapp.com/vps-jump-host-setup) · [深入了解](https://docs.heelerapp.com/vps-jump-host) |

為主機設定[多條路由 (English)](https://docs.heelerapp.com/host-routes)（例如區域網路 + Tailscale），在家或在外都能順暢連上。

## 連線方式

Heeler 只需要 SSH 連線和一個執行中的後端：不需變更伺服器，連線本身也不需額外安裝套件。

- **Herdr TUI**：macOS 與 Linux 上透過 SSH `direct-streamlocal` 轉送連到 `herdr.sock`，使用 Herdr 的 JSON API，終端機則在 SSH PTY 上執行；原生 Windows 上透過 SSH `exec`（`herdr remote-api-bridge`）連線。原生 Windows 上，Herdr TUI 的對話支援 Claude Code、Codex、Grok Build、Pi、Oh My Pi、Antigravity CLI 與 Droid。
- **Herdr Core**：與 core 的 socket 之間使用一條分幀連線（macOS 與 Linux 透過 SSH `direct-streamlocal` 轉送，原生 Windows 透過 `herdr-core connect` 連到命名管線）。原生 Windows 上，Herdr Core 的對話支援 Claude Code、Grok Build、Pi 與 Oh My Pi。
- **Tmux**：透過 SSH `exec` 以控制模式逐窗格接入（不使用 Unix socket 轉送），與桌面用戶端並存，Agent 狀態由 Claude Code hooks、Pi/Oh My Pi 擴充功能與選用的 Host Helper 回報。
- **Rex**：與已在執行的 Rex 伺服器之間使用一條 WebSocket 連線（macOS/Linux 透過 SSH `direct-streamlocal` 連到 Unix socket，原生 Windows 透過 Rex 內建的 stdio 橋接連到命名管線），每個開啟的終端機另用一條通道。Heeler 絕不會啟動 Rex 伺服器。原生 Windows 上，Rex 的對話支援 Claude Code、Grok Build、Pi 與 Oh My Pi。

OpenSSH 預設允許 `direct-streamlocal` Unix socket 轉送，但 [Fedora、RHEL 及其衍生版本上的 SELinux (English)](https://docs.heelerapp.com/selinux) 可能會拒絕使用 socket 的後端（Herdr TUI、Herdr Core 與 Rex；Tmux 不受影響）。

在 macOS 與 Linux 主機上，通知、即時動態與用量由 [Heeler 外掛](plugin/README.md)（Herdr TUI）或選用的 [Host Helper (English)](https://docs.heelerapp.com/host-helper)（Herdr Core、Tmux、Rex）提供。[更新外掛與 Host Helper (English)](https://docs.heelerapp.com/updates)

私密金鑰在裝置上產生，只存放在鑰匙圈。主機金鑰由配對碼固定，或在首次連線時由你核對指紋後確認。

## 從其他應用程式開啟 Agent

```text
heeler://agent?host=my-mac&session=work&pane=w1%3Ap1
```

`host` 是已儲存主機的位址或名稱（不分大小寫），`session` 指定後端的工作階段或通訊端名稱（選填：省略即為預設工作階段或通訊端；在 Rex 上省略，因為每台主機只有一個 Rex 伺服器、沒有頂層伺服器工作階段或通訊端選擇器，且 Rex 工作階段 ID 已包含在 `pane` 的 `<session id>/<block id>` 中），`pane` 是窗格 ID（省略則開啟主控台）。每個值都要進行百分比編碼，空格寫成 `%20` 而不是 `+`。Tmux 窗格 ID（`%` 加數字）只在 Tmux 主機中尋找，此時 `session` 是 Tmux 通訊端名稱。Rex 窗格 ID 寫成 `<session id>/<block id>`，只在 Rex 主機中尋找，連結省略 `session`。其他窗格 ID 先在 Herdr TUI 主機中尋找，沒有符合的 Herdr TUI 主機時才在 Herdr Core 主機中尋找，此時 `session` 是 Herdr TUI 或 Herdr Core 的工作階段名稱。找不到符合的已儲存主機，或符合的不只一台時，連結會開啟主控台。

## 參與貢獻

Heeler 以 SwiftUI 開發，支援 iOS 18+；SSH 使用存放庫內的 `Packages/HeelerSSH`（libssh2 與 OpenSSL），終端機繪製使用 [libghostty-spm](https://github.com/lakr233/libghostty-spm)。歡迎提交 Issue 與 PR，專案結構、建置、測試與慣例請見 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 狀態

已在 [App Store](https://apps.apple.com/us/app/id6797263135) 上架。
尚未在所有國家或地區提供；在尚未上架的地區，仍可使用
[TestFlight](https://testflight.apple.com/join/aXSxRn4r) 版本。
本專案以自用為出發點，並在日常使用中逐步成形，因此可能還有不夠完善之處，
並會快速迭代。與 Herdr 及 Rex 專案均無任何隸屬關係。
