<div align="center">

<img src="docs/images/logo.png" width="96" alt="Heeler のロゴ" />

# Heeler

<a href="https://apps.apple.com/us/app/id6797263135"><img src="https://toolbox.marketingtools.apple.com/api/badges/download-on-the-app-store/black/ja-jp?size=250x83" alt="App Store でダウンロード" height="40" /></a>
<a href="https://testflight.apple.com/join/aXSxRn4r"><img src="docs/images/testflight-badge.svg" alt="TestFlight で入手可能" height="40" /></a>

**ご自身のマシンで動くコーディングエージェントのための、iPhone と iPad のコンソールです。**

[Herdr TUI](https://herdr.dev/tui/)、[Herdr デスクトップアプリ](https://herdr.dev/download/)（[Herdr Core](https://herdr.dev/core/)）、Tmux、[Rex](https://www.superlogical.com/rex/docs/linux/installation) に対応しています。

[![GitHub stars](https://img.shields.io/github/stars/ZingerLittleBee/Heeler?style=flat-square&color=E8B923&logo=github&logoColor=white)](https://github.com/ZingerLittleBee/Heeler/stargazers)
[![CI](https://img.shields.io/github/actions/workflow/status/ZingerLittleBee/Heeler/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/ZingerLittleBee/Heeler/actions/workflows/ci.yml)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-6F42C1?style=flat-square)](LICENSE)
[![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white&style=flat-square)](https://www.swift.org)
[![iOS](https://img.shields.io/badge/iOS-18%2B-000000?logo=apple&logoColor=white&style=flat-square)](https://developer.apple.com/ios/)

<a href="https://trendshift.io/repositories/151670?utm_source=repository-badge&amp;utm_medium=badge&amp;utm_campaign=badge-repository-151670" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/repositories/151670" alt="ZingerLittleBee%2FHeeler | Trendshift" width="250" height="55"/></a>

[English](./README.md) | [简体中文](./README-zh.md) | [繁體中文](./README-zh-TW.md) | 日本語

</div>

---

Heeler は、iPhone と iPad で無料で使える、独立したオープンソースのコンソールです。ご自身のマシン上の **Herdr TUI、Herdr Core（Herdr デスクトップアプリ）、Tmux、または Rex** で動く Claude Code、Codex などのコーディング Agent に SSH で直接接続するため、コードが私たちのサーバーを通ることはありません。どの Agent が対応を待っているかをひと目で確認し、ネイティブの Chat または実際のターミナルで応答でき、Agent が Blocked または Done になると暗号化された通知が届きます。

**[ウェブサイト](https://heelerapp.com)** · **[クイックスタート](#マシンの追加)** · **[ドキュメント (English)](https://docs.heelerapp.com)**（[ペアリング](https://docs.heelerapp.com/pairing) · [Herdr TUI](https://docs.heelerapp.com/herdr-tui) · [Herdr Core](https://docs.heelerapp.com/herdr-core) · [Tmux](https://docs.heelerapp.com/tmux) · [Rex](https://docs.heelerapp.com/rex) · [Windows](https://docs.heelerapp.com/windows-setup)）· [プライバシー](PRIVACY.md) · [変更履歴](CHANGELOG.md)

## スクリーンショット

| Agent Console | Chat | ライブターミナル |
| --- | --- | --- |
| <img src="docs/images/console-iphone.png" width="240" alt="iPhone で Host をまたいで Agent とそのステータスを一覧表示する Agent Console" /> | <img src="docs/images/chat-iphone.png" width="240" alt="iPhone で Agent の会話をネイティブのメッセージとして表示する Chat" /> | <img src="docs/images/live-terminal-iphone.png" width="240" alt="iPhone で Direct Input を使う Agent のライブターミナル" /> |

| ライブアクティビティ | Usage | ウィジェット |
| --- | --- | --- |
| <img src="docs/images/live-activity-iphone.png" width="240" alt="iPhone のロック画面で Agent を追跡するライブアクティビティ" /> | <img src="docs/images/usage-iphone.png" width="240" alt="iPhone で 30 日分の推定 API コスト、Usage Limits、日別のグラフを表示する Usage タブ" /> | <img src="docs/images/widgets-iphone.png" width="240" alt="iPhone のホーム画面に置いた小サイズと中サイズの Usage と Usage Limits のウィジェット" /> |

<details>
<summary>その他のスクリーンショット</summary>

| キーボード | Changes | Terminals |
| --- | --- | --- |
| <img src="docs/images/agent-iphone.png" width="240" alt="iPhone でショートカットと完全な Terminal Keyboard を備えた Agent の Direct Input" /> | <img src="docs/images/changes-iphone.png" width="240" alt="iPhone で Checkout のステージ済みと未ステージのファイルを一覧表示する Changes" /> | <img src="docs/images/terminal-iphone.png" width="240" alt="iPhone で Host と Workspace ごとにシェルのペインを一覧表示する Terminals タブ" /> |

| Skills | Hosts | ロック画面のウィジェット |
| --- | --- | --- |
| <img src="docs/images/skills-iphone.png" width="240" alt="iPhone での Composer の Skills の候補" /> | <img src="docs/images/hosts-iphone.png" width="240" alt="iPhone で各マシンのサーバーとレイテンシを表示する Hosts タブ" /> | <img src="docs/images/widgets-lock-iphone.png" width="240" alt="iPhone のロック画面に置いた Usage と Usage Limits のアクセサリウィジェット" /> |

</details>

<a href="docs/ipad-screenshots.md"><img src="docs/images/windowed-ipad.png" width="760" alt="iPad のフローティングウィンドウで動作する Heeler" /></a>

[iPad のスクリーンショットを見る](https://heelerapp.com/ipad)

## 機能

- **Console**：すべてのマシン上の Agent を 1 つのリストにまとめ、Blocked を先頭にリアルタイムで表示します。Host で絞り込めます。[Agents と Terminals ガイド (English)](https://docs.heelerapp.com/agents-and-terminals)
- **Chat**：Agent の会話をネイティブのメッセージとして読み、Blocked の Agent にはボタンで回答できます。10 種類のコーディング Agent に対応しています。[Chat ガイド](https://docs.heelerapp.com/chat) · [対応 Agent](https://docs.heelerapp.com/chat-agents) (English)
- **ライブターミナル**：libghostty で描画される Agent の実際のターミナルで、ネイティブのスクロールバックと選択に対応します。Agent のディレクトリで通常のシェルを開くこともできます。
- **通知とライブアクティビティ**：Agent が Blocked または Done になるとエンドツーエンド暗号化されたプッシュ通知が届き、ロック画面と Dynamic Island に Agent が表示されます。リレーが内容を読むことはできません。[通知ガイド (English)](https://docs.heelerapp.com/notifications) · [プライバシー](PRIVACY.md)
- **Usage**：Claude Code、Codex、Antigravity CLI の Usage Limits とリセット時刻、最大 30 日分の Token Usage と推定 API コスト、ホーム画面とロック画面のウィジェットを利用できます。[Usage ガイド (English)](https://docs.heelerapp.com/usage)
- **Composer**：iOS の完全なキーボードまたは音声（iOS 26+ では API キー不要のデバイス上の音声入力、またはご自身の音声 API キー）で下書きし、一度の Send で送信します。ツールキーボードには Agent の制御キー、Skills、Snippets があり、SFTP 経由で画像やファイルを添付できます。[Voice Input ガイド (English)](https://docs.heelerapp.com/voice-input)
- **どこからでも接続**：Tailscale、ZeroTier、EasyTier、tailcat をアプリに内蔵しているため、スマートフォンに VPN アプリを入れる必要はありません。直接到達できないマシンには Jump Host を使え、1 つの Host に複数のルートを設定できます。[Overlay Network](https://docs.heelerapp.com/overlay-networks) · [Jump Host](https://docs.heelerapp.com/vps-jump-host-setup) · [複数のルート](https://docs.heelerapp.com/host-routes) (English)
- **そのほか**：SSH を設定する前に試せる Try Demo モード、QR ペアリング、SSH 証明書（**Settings > SSH Identity**）、`gh` のプルリクエストと Issue を表示するオプションの **GitHub** タブ、Worktrees、ステージ済みと未ステージのファイルを確認できる Changes、読み取り専用の Files ブラウザと localhost の Port Preview（macOS/Linux）、Agent 間の Hand Off、30 種類のテーマ、Magic Keyboard のショートカット、マルチウィンドウ、ドラッグ＆ドロップに対応した iPad 版があります。

## インストール

[App Store](https://apps.apple.com/us/app/id6797263135) または [TestFlight](https://testflight.apple.com/join/aXSxRn4r) から Heeler をインストールしてください。初回起動時に **Try Demo** をタップすると、マシンがなくても Agent、Chat、Terminals、Changes を試せます。

ご自身のマシンに接続するには、SSH を有効にし、次のバックエンドからいずれかを選んでください。

| バックエンド | こんな場合に | 対応環境 |
| --- | --- | --- |
| **[Herdr TUI](https://docs.heelerapp.com/herdr-tui)** | Detailed Alerts と Heeler プラグインを備えた Agent 優先のターミナルワークスペースを使いたい場合 | macOS、Linux、Windows |
| **[Herdr Core](https://docs.heelerapp.com/herdr-core)** | Herdr デスクトップアプリを使っている場合、または単体のヘッドレスサーバーを動かしたい場合 | macOS、Linux、Windows |
| **[Tmux 3.3+](https://docs.heelerapp.com/tmux)** | すでに `tmux` を常用していて、そのまま使い続けたい場合 | macOS、Linux |
| **[Rex](https://docs.heelerapp.com/rex)** | 個人用の Rex サーバーを動かしている場合 | macOS、Linux、Windows |

通知、ライブアクティビティ、Usage は Herdr TUI の [Heeler プラグイン](plugin/README.md)、または Herdr Core・Tmux・Rex で共有される [Host Helper (English)](https://docs.heelerapp.com/host-helper) から提供されます。Windows をお使いの場合は [Windows のセットアップ (English)](https://docs.heelerapp.com/windows-setup) をご覧ください。

## マシンの追加

まずマシンの OpenSSH サーバーを有効にしてください（macOS：**システム設定 > 一般 > 共有 > リモートログイン**、Linux：`sudo apt install openssh-server && sudo systemctl enable --now ssh`、Windows：[Windows のセットアップ (English)](https://docs.heelerapp.com/windows-setup#1-enable-ssh)）。

**QR コードでペアリングする。** Herdr TUI、Herdr Core、Tmux、または Rex を実行している Mac・Linux マシンで次を実行します。

```bash
npx -y heeler-pair@latest
```

Heeler で QR コードをスキャンすると、アドレス、ホスト鍵のフィンガープリント、SSH 鍵がまとめて登録されます。[ペアリングガイド (English)](https://docs.heelerapp.com/pairing)

**または手動で追加する。** Windows を含むすべてのバックエンドで使えます：[手動で Host を追加](https://docs.heelerapp.com/add-a-host-manually) · [Herdr TUI](https://docs.heelerapp.com/herdr-tui) · [Herdr Core](https://docs.heelerapp.com/herdr-core) · [Tmux](https://docs.heelerapp.com/tmux) · [Rex](https://docs.heelerapp.com/rex) · [Windows のセットアップ](https://docs.heelerapp.com/windows-setup) (English)

**同じ Wi-Fi から、それとも外出先から？** 同じ LAN 内ならそのまま接続できます。外出先からは内蔵の [Overlay Network](https://docs.heelerapp.com/overlay-networks)（Tailscale、ZeroTier、EasyTier、tailcat。スマートフォンに VPN アプリ不要）、[Cloudflare Tunnel](https://docs.heelerapp.com/cloudflare-tunnel)、またはセルフホストの [VPS Jump Host](https://docs.heelerapp.com/vps-jump-host-setup) を使い、[複数のルート](https://docs.heelerapp.com/host-routes)で組み合わせられます (English)。

## 接続のしくみ

Heeler は動作中のバックエンドへ SSH で直接接続するため、サーバー側の変更も接続用の追加パッケージも不要です。秘密鍵はデバイス上で生成されて iOS の Keychain から外に出ず、各 Host の鍵はペアリングコードで固定するか初回接続時にフィンガープリントで確認します。

## コントリビュート

Heeler は SwiftUI で作られ、iOS 18+ に対応しています。SSH にはリポジトリ内の `Packages/HeelerSSH`（libssh2 と OpenSSL）、ターミナルの描画には [libghostty-spm](https://github.com/lakr233/libghostty-spm) を使っています。Issue と PR を歓迎します。構成、ビルド、テスト、転送アーキテクチャ、規約については [CONTRIBUTING.md](CONTRIBUTING.md) をご覧ください。

## ステータス

[App Store](https://apps.apple.com/us/app/id6797263135) で公開されています。まだすべての国や地域で入手できるわけではありません。入手できない地域では、[TestFlight](https://testflight.apple.com/join/aXSxRn4r) のビルドを引き続き利用できます。まず個人で使うために作られ、日々の利用を通じて形づくられてきたため、粗削りな部分や頻繁な変更があることをご承知おきください。Herdr および Rex プロジェクトとは提携していません。
