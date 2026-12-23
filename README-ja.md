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

Heeler は、iPhone と iPad で無料で使える、独立したオープンソースのエージェントコンソールであり、Claude Code、Codex などのコーディング Agent のための **Herdr モバイルクライアント**です。Agent はご自身のマシン上の Herdr TUI、Herdr デスクトップアプリ（Herdr Core）、Tmux、または Rex でそのまま動き続け、Heeler は SSH で直接接続するため、コードが私たちのサーバーを通ることはありません。どの Agent が対応を待っているかをひと目で確認し、ネイティブの Chat または実際のターミナルで応答でき、Agent が Blocked または Done になると暗号化された通知が届きます。

**[ウェブサイト](https://heelerapp.com)** · **[クイックスタート](#マシンの追加)** · **[ドキュメント (English)](https://docs.heelerapp.com)**（[ペアリング](https://docs.heelerapp.com/pairing) · [Tmux](https://docs.heelerapp.com/tmux) · [Windows](https://docs.heelerapp.com/windows-setup)）· [プライバシー](PRIVACY.md) · [変更履歴](CHANGELOG.md)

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

- **Console**：すべてのマシン上の Agent を 1 つのリストにまとめ、Blocked を先頭にリアルタイムで表示します。Host で絞り込めます。
- **Chat**：Agent の会話をネイティブのメッセージとして読み、Blocked の Agent にはボタンで回答できます。macOS と Linux では Claude Code、Codex、Pi、Oh My Pi、Grok Build、OpenCode、Antigravity CLI、Droid、Amp、Devin CLI に対応し、ネイティブの Windows では対応するプログラムが少なくなります。[Chat ガイド (English)](https://docs.heelerapp.com/chat)
- **ライブターミナル**：libghostty で描画される Agent の実際のターミナルで、ネイティブのスクロールバックと選択に対応します。Agent のディレクトリで通常のシェルを開くこともできます。
- **通知とライブアクティビティ**：Agent が Blocked または Done になるとエンドツーエンド暗号化されたプッシュ通知が届き、ロック画面と Dynamic Island に Agent が表示されます。リレーが内容を読むことはできません。[プライバシー](PRIVACY.md)
- **Usage**：Claude Code、Codex、Antigravity CLI の Usage Limits とリセット時刻、最大 30 日分の Token Usage と推定 API コスト、ホーム画面とロック画面のウィジェットを利用できます。[Usage ガイド (English)](https://docs.heelerapp.com/usage)
- **Composer**：iOS の完全なキーボードまたは音声（iOS 26+ では API キー不要のデバイス上の音声入力、またはご自身の音声 API キー）で下書きし、一度の Send で送信します。ツールキーボードには Agent の制御キー、Skills、Snippets があり、写真や 64 MiB までのファイルも添付できます。[Voice Input ガイド (English)](https://docs.heelerapp.com/voice-input)
- **どこからでも接続**：Tailscale、ZeroTier、EasyTier、tailcat をアプリに内蔵しているため、スマートフォンに VPN アプリを入れる必要はありません。直接到達できないマシンには Jump Host を使え、1 つの Host に複数のルートを設定できます。[Overlay Network](https://docs.heelerapp.com/overlay-networks) · [Jump Host](https://docs.heelerapp.com/vps-jump-host-setup) · [複数のルート](https://docs.heelerapp.com/host-routes) (English)
- **そのほか**：SSH を設定する前に試せる Try Demo モード、QR ペアリング、SSH 証明書（**Settings > SSH Identity**）、`gh` のプルリクエストと Issue を表示するオプションの **GitHub** タブ、Worktrees、ステージ済みと未ステージのファイルを確認できる Changes、読み取り専用の Files ブラウザと localhost の Port Preview（macOS/Linux）、Agent 間の Hand Off、30 種類のテーマ、Magic Keyboard のショートカット、マルチウィンドウ、ドラッグ＆ドロップに対応した iPad 版があります。

## インストール

[App Store](https://apps.apple.com/us/app/id6797263135) または [TestFlight](https://testflight.apple.com/join/aXSxRn4r) から Heeler をインストールしてください。初回起動時に **Try Demo** をタップすると、マシンがなくても Agent、Chat、Terminals、Changes を試せます。

ご自身のマシンに接続するには、SSH を有効にし、次のバックエンドからいずれかを選んでください。

| バックエンド | こんな場合に | 対応環境 | ガイド (English) |
| --- | --- | --- | --- |
| **[Herdr TUI](https://herdr.dev/tui/)** | Heeler プラグインによる QR ペアリング、通知、Usage を標準で備えた、Agent 優先のターミナルワークスペースを使いたい場合。 | macOS、Linux、Windows（0.9.3 以降） | [Herdr TUI](https://docs.heelerapp.com/herdr-tui) · [スキャンでペアリング](https://docs.heelerapp.com/pairing) · [Windows のセットアップ](https://docs.heelerapp.com/windows-setup) |
| **[Herdr デスクトップアプリ / Herdr Core](https://herdr.dev/download/)** | Herdr デスクトップアプリを使っている場合、または Linux で単体の静的なサーバーバイナリを使いたい場合（[herdr.dev/core](https://herdr.dev/core/)）。 | macOS、Linux、ネイティブの Windows | [Herdr Core に接続する](https://docs.heelerapp.com/herdr-core) |
| **Tmux 3.3 以降** | macOS または Linux ですでに `tmux` を常用していて、マルチプレクサを乗り換えたくない場合。 | macOS、Linux | [Tmux に接続する](https://docs.heelerapp.com/tmux) |
| **[Rex](https://www.superlogical.com/rex/docs/linux/installation)** | 個人用の Rex サーバーを動かしている場合（`rex server install` / `rex server start`）。 | macOS、Linux、ネイティブの Windows | [Rex に接続する](https://docs.heelerapp.com/rex) |

## マシンの追加

まずマシンの OpenSSH サーバーを有効にしてください（macOS：**システム設定 > 一般 > 共有 > リモートログイン**、Linux：`sudo apt install openssh-server && sudo systemctl enable --now ssh`、Windows：[Windows のセットアップ (English)](https://docs.heelerapp.com/windows-setup#1-enable-ssh)）。

**Pairing Code をスキャンする。** Herdr TUI を実行している macOS または Linux のマシン上で（Herdr 0.7.5 以降、Node 20 以降。先に `herdr` を開いておきます）、次を実行します。

```bash
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
herdr plugin action invoke heeler.pair
```

表示された Pairing Code をスキャンすると、そのマシンが Host として追加され、アドレス、ホスト鍵のフィンガープリント、SSH 鍵の登録まで完了します。Herdr TUI がないマシン（Herdr デスクトップアプリ / Herdr Core、Tmux、Rex を実行しているマシンなど）では、`npx -y heeler-pair@latest` で同じ Pairing Code を表示できます（Node 20 以降、Heeler 0.1.21+ が必要です。Ubuntu 24.04 / Debian 12 の `apt` で入るのは Node 18 なので、NodeSource、`fnm`、`nvm` のいずれかで Node 20 以降をインストールしてください）。[ペアリングガイド (English)](https://docs.heelerapp.com/pairing)

**またはアドレスを入力する。** Windows を含むすべてのバックエンドで使えます。**Hosts** で **+**（空のときは **Add Manually**）をタップし、アドレスと SSH ユーザーを入力して、**Trust and Continue** でフィンガープリントを確認すると、Heeler がそのマシンで実行中の Herdr TUI、Herdr Core、各 Tmux サーバー、Rex を一覧表示します。1 つの Host でこれらを複数同時に使えます。[Herdr Core に接続する](https://docs.heelerapp.com/herdr-core) · [Tmux に接続する](https://docs.heelerapp.com/tmux) · [Rex に接続する](https://docs.heelerapp.com/rex) · [Windows のセットアップ](https://docs.heelerapp.com/windows-setup) (English)

**同じ Wi-Fi から、それとも外出先から？**

| ネットワークの方式 | スマートフォンに VPN アプリ？ | アカウント / VPS？ | 向いている用途 | ガイド (English) |
| --- | --- | --- | --- | --- |
| **同じ LAN / Wi-Fi** | 不要 | どちらも不要 | 自宅やオフィスで最も手早く始める | [ペアリング](https://docs.heelerapp.com/pairing) |
| **Tailscale** | 不要（内蔵） | 無料アカウント | 外出先から使うほとんどの方（おすすめ） | [Tailscale](https://docs.heelerapp.com/tailscale) |
| **ZeroTier** | 不要（内蔵） | アカウント | 既存の ZeroTier ネットワーク | [ZeroTier](https://docs.heelerapp.com/zerotier) |
| **EasyTier** | 不要（内蔵） | アカウント不要（LAN の外では VPS リレーが必要） | アカウント不要のメッシュ | [EasyTier](https://docs.heelerapp.com/easytier) |
| **tailcat** | 不要（内蔵） | どちらも不要 | アカウント不要の、マシン 1 台向けトンネル | [tailcat](https://docs.heelerapp.com/tailcat) |
| **Cloudflare Tunnel** | 必要（または VPS） | Cloudflare アカウント | Cloudflare Zero Trust でポートを一切開けない | [Cloudflare Tunnel](https://docs.heelerapp.com/cloudflare-tunnel) |
| **VPS Jump Host** | 不要 | Debian/Ubuntu の VPS | セルフホストのリバース SSH トンネル | [Jump Host](https://docs.heelerapp.com/vps-jump-host-setup) |

Host に[複数のルート (English)](https://docs.heelerapp.com/host-routes)（たとえば LAN + Tailscale）を設定しておくと、自宅でも外出先でもそのまま使えます。

## 接続のしくみ

Heeler に必要なのは SSH でのアクセスと動作中のバックエンドだけです。サーバー側の変更も、接続のための追加パッケージも必要ありません。

- **Herdr TUI**：stream-local フォワーディングで `herdr.sock` に接続して Herdr の JSON API を使い、ターミナルは SSH PTY 上で動作します。このフォワーディングは OpenSSH のデフォルトで許可されていますが、[Fedora または RHEL の SELinux (English)](https://docs.heelerapp.com/selinux) が拒否する場合があります。
- **Herdr Core**：core のソケットとの間に 1 本のフレーム化されたリンクを使います。
- **Tmux**：制御モードでペインごとに接続し、デスクトップクライアントと共存します。Agent のステータスは Claude Code のフック、Pi/Oh My Pi の拡張機能、およびオプションの Host Helper が報告します。
- **Rex**：すでに動作している Rex サーバーとの間に 1 本の WebSocket リンクを使い（macOS/Linux では Unix ソケット経由、ネイティブの Windows では Rex の stdio ブリッジ経由）、開いているターミナルごとにチャネルを 1 本追加します。Heeler が Rex サーバーを起動することはありません。ネイティブの Windows では、Rex の Chat は Claude Code、Grok Build、Pi、Oh My Pi に対応しています。

macOS と Linux の Host では、通知、ライブアクティビティ、Usage を [Heeler プラグイン](plugin/README.md)（Herdr TUI）またはオプションの Host Helper（Herdr Core、Tmux、Rex）が提供します。[プラグインと Host Helper を更新する (English)](https://docs.heelerapp.com/updates)

秘密鍵はデバイス上で生成され、Keychain から出ることはありません。Host の鍵は Pairing Code で固定されるか、初回接続時にフィンガープリントを確認して信頼します。

## 別のアプリから Agent を開く

```text
heeler://agent?host=my-mac&session=work&pane=w1%3Ap1
```

`host` は保存済みの Host のアドレスまたは名前（大文字と小文字は区別しません）、`session` は Herdr のセッション（省略するとデフォルトのセッション）、`pane` はペイン ID（省略すると Console が開きます）です。各値はパーセントエンコードし、スペースは `+` ではなく `%20` にしてください。Tmux のペイン ID（`%` と数字）は Tmux の Host から探し、このとき `session` はソケット名です。Rex のペイン ID は `<session id>/<block id>` と書き、Rex の Host から探します。Rex Host にはセッションがないため、`session` は省略します。それ以外のペイン ID は Herdr TUI の Host から探し、一致する Herdr TUI Host がない場合に限り Herdr Core の Host から探します。このとき `session` は Herdr Core のセッションです。一致する保存済みの Host がない場合や、複数の Host が一致する場合は、Console が開きます。

## コントリビュート

Heeler は SwiftUI で作られ、iOS 18+ に対応しています。SSH にはリポジトリ内の `Packages/HeelerSSH`（libssh2 と OpenSSL）、ターミナルの描画には [libghostty-spm](https://github.com/lakr233/libghostty-spm) を使っています。Issue と PR を歓迎します。構成、ビルド、テスト、規約については [CONTRIBUTING.md](CONTRIBUTING.md) をご覧ください。

## ステータス

[App Store](https://apps.apple.com/us/app/id6797263135) で公開されています。まだすべての国や地域で入手できるわけではありません。入手できない地域では、[TestFlight](https://testflight.apple.com/join/aXSxRn4r) のビルドを引き続き利用できます。まず個人で使うために作られ、日々の利用を通じて形づくられてきたため、粗削りな部分や頻繁な変更があることをご承知おきください。Herdr プロジェクトとは提携していません。
