<!-- Translated from docs/guides/pairing.md at 5274294d4 -->
# 扫码配对 Host

扫描配对码，通过 SSH 将 iPhone 或 iPad 连接到 macOS 或 Linux Host。同一条命令即可配对 Heeler 支持的全部四种后端：[Herdr TUI](herdr-tui.md)、[Herdr Core](herdr-core.md)、[Tmux](tmux.md) 和 [Rex](rex.md)。

在机器上显示配对码（Pairing Code），再用 Heeler 扫描。Host 添加后，设备密钥（Device Key）和 SSH 主机密钥指纹都已配置好，无需填写任何表单。

## 开始之前

- 在 iPhone 或 iPad 上安装 [Heeler](https://apps.apple.com/app/id6797263135)（使用 `heeler-pair` 需 0.1.21 或更新版本）。
- 一台装有 [Node.js](https://nodejs.org/) 20 或更高版本的 Mac 或 Linux 机器。注意 Ubuntu 24.04 与 Debian 12 的 `sudo apt install nodejs` 默认安装 Node 18（版本过旧），请改用 [NodeSource](https://nodesource.com/)、`fnm`、`nvm` 或 Homebrew 安装 Node 20+。
- 机器上已安装或准备好任意受支持的后端：[Herdr TUI](herdr-tui.md)、[Herdr Core](herdr-core.md)（包括 Herdr 桌面端）、[Tmux](tmux.md) 或 [Rex](rex.md)。下方的 `npx -y heeler-pair@latest` 流程适用于全部四种后端；如果你已在 Herdr TUI 中使用 Heeler 插件，也可以[通过 Herdr TUI 插件扫码配对](#通过-herdr-tui-插件扫码配对)。
- **Windows** 主机不支持扫码配对，请按 [Windows 配置](windows-setup.md)手动添加。
- iPhone 或 iPad 与这台机器处于同一网络（例如同一个 Wi-Fi），或连接到同一个 VPN。配对不会使用 Heeler 中 **Settings > Overlay Networks** 里的网络；这些网络可以在配对完成后再添加，用于[外出时使用](#外出时使用)。
- 预留约两分钟：配对码只能使用一次，两分钟后失效。

## 1. 开启 SSH

**运行位置：Mac 或 Linux**

在 Mac 上，开启 **System Settings > General > Sharing > Remote Login**（系统设置 > 通用 > 共享 > 远程登录），并允许你的账户访问（参见 [Apple 官方指南](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac)）。请保持 Mac 处于唤醒状态。

在 Linux 上，安装并启动 OpenSSH 服务器。在 Debian 或 Ubuntu 上运行：

```sh
sudo apt install openssh-server
sudo systemctl enable --now ssh
```

如果开启了防火墙，请放行 SSH（端口 22）。

然后确认[开始之前](#开始之前)中要求的 Node.js 版本：

```sh
node --version
```

## 2. 显示配对码

**运行位置：Mac 或 Linux**

用 Heeler 将要登录的账户先启动你希望 Heeler 自动检测到的后端（Herdr TUI、Herdr 桌面端 / Herdr Core、Tmux 或 Rex）。未启动的 Server 也可以稍后在 Host 页面上开启。

打开一个至少 34 行高、63 列宽（建议约 40 × 90）的终端窗口以便完整显示二维码，并运行：

```sh
npx -y heeler-pair@latest
```

`npx` 会下载并运行这条命令，不会在机器上留下任何安装内容。

1. 界面会列出这台机器的网络地址。勾选 iPhone 或 iPad 能够访问到的每个地址，通常是机器的 Wi-Fi 或以太网地址：用方向键移动，按空格键勾选或取消勾选。每个勾选的地址都会成为该 Host 的一条路由，因此可以勾选多个。如果其中没有 iPhone 或 iPad 能访问到的地址（例如位于 NAT、Docker 或云服务器之后），请参见[通过端口映射配对](#通过端口映射配对)。
2. 按 Enter。界面会显示二维码及其失效时间。

扫码期间请保持终端打开，不要按任何键。除 `c` 以外的任何按键都会关闭界面并作废配对码。

## 3. 在 Heeler 中扫码

**运行位置：iPhone 或 iPad**

1. 打开 **主机（Hosts）**，轻点 **扫码配对（Scan to Pair）**（**+** 旁边的二维码按钮）。在带侧边栏的 iPad 上，从侧边栏底部打开 **主机**。

   <a href="../images/hosts/hosts-list.png"><img src="../images/hosts/hosts-list.png" width="300" alt="Hosts 标签页，右上角显示 + 旁边的 Scan to Pair 二维码按钮，下方显示一台已连接的 Host"></a>

2. 允许访问相机；如果 iOS 询问，也请允许访问本地网络中的设备。然后将相机对准二维码。
3. 配对会立即开始，Heeler 会逐项显示每个步骤的完成情况。无需核对指纹：配对码中已包含指纹。
4. 配对完成后，Heeler 会扫描这台机器并列出找到的所有 Server：**Herdr TUI**、**Herdr Core**、每个 **Tmux** 服务端和 **Rex**。保留想要的勾选项，需要的话给 Host 起个名字，然后轻点 **Add Host with 1 Server**（数字随勾选的数量变化）。

如果无法使用相机，请在显示二维码时按 `c`。在 Mac 上，这会复制配对码；把它传到 iPhone 或 iPad 上（例如通过通用剪贴板），然后在 **Scan to Pair** 中轻点 **Paste Pairing Code**。在 Linux 上，按 `c` 会在二维码下方打印配对码：把它发送到 iPhone 或 iPad（例如发到自己的备忘录或消息中），在设备上复制后按同样方式粘贴。

**接着运行于：Mac 或 Linux**

终端会显示 **Device paired** 以及刚刚添加的密钥。如果你刚才并没有配对设备，请按 `r` 撤销该密钥。按其他任意键关闭界面。

**成功的标志是**终端显示 **Device paired**，该 Host 出现在 **Hosts** 中，Agent 或终端能够正常加载。

## 配对之后

- 打开 **Agent（Agents）** 查看已连接 Host 上的编程 Agent，再打开某个 Agent 使用它的终端或 [Chat](chat.md)。
- **使用 Chat：** 你的后端需要什么，见[配置 Host](chat.md#配置-host)。在 Herdr TUI 上，在 Host 上运行 `herdr integration status`，对未显示 `current` 的程序安装集成（如 `herdr integration install claude`、`codex` 等）。在所有后端上，Codex 都要以 `codex --no-daemon` 启动（或在 shell 配置中添加 `alias codex='codex --no-daemon'`）。
- Host 会以你的用户名和这台机器的地址命名。如需重命名，请从 **主机（Hosts）** 中打开它并轻点 **编辑（Edit）**。
- Heeler 使用这台设备的 Device Key 登录。如需配对另一台 iPhone 或 iPad，请在那台设备上重复[步骤 2](#2-显示配对码)和[步骤 3](#3-在-heeler-中扫码)。
- 如果这台机器已经在 **Hosts** 中，且用户名和地址都相同，再次配对不会新增条目：最后一步会说明这一点，并在该 Host 上打开你勾选的 Server。地址不同时会新增一个条目，在不再需要的条目上向左轻扫并轻点 **Remove**。
- 再次配对还能修复提示 **The host key changed** 的 Host（例如机器重装之后），或丢失了这台设备密钥的 Host。主机密钥变了时最后一步会说明，完成后 Heeler 信任新配对码里的密钥并重新连接该 Host。
- 没有勾选的 Server，或之后才启动的 Server，可以在 Host 页面上用开关打开。
- 如需在 iPhone 或 iPad 上收到通知：为 **Herdr Core**、**Tmux** 或 **Rex** Server 安装 [Host Helper](host-helper.md)（Rex 需要 Host Helper 0.5.14 或更新版本），可在 Agent 等待处理（**Blocked**）、报错（**Error**）或任务完成（**Done**）时收到通知；为 **Herdr TUI** 安装 [Heeler 插件](herdr-tui.md#heeler-插件)（在 **Blocked** 和 **Done** 时通知）。然后前往 **Settings > Notifications**，打开 **Agent Notifications**，轻点 **Continue**，并在 iOS 询问时允许通知。你添加的每台 Host 都默认开启，可在 **Hosts** 下确认。[接收 Agent 通知与 Live Activity](notifications.md) 介绍了每种通知的含义，以及收不到通知时该检查什么。

## 通过 Herdr TUI 插件扫码配对

**运行位置：Mac 或 Linux**

如果你运行 [Herdr TUI](herdr-tui.md)（0.7.5 或更高版本），并且本来就打算安装 [Heeler 插件](herdr-tui.md#heeler-插件)以启用通知、Live Activity 和 Usage，也可以直接在 Herdr TUI 内显示配对码，而无需运行 `heeler-pair`：

1. 按[步骤 1](#1-开启-ssh) 开启 SSH 并确认 Node.js 20+。
2. 确认 `herdr --version` 输出 0.7.5 或更高版本，然后安装插件：

   ```sh
   herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
   ```

   Herdr 会下载并构建插件（需要 Node.js 20+ 与 `npm`）。日后有新版插件时，可在 Heeler 中更新或再次运行同一条命令，参见[更新 Heeler 插件与 Host Helper](updates.md)。
3. 以 Heeler 将要登录的账户启动 `herdr`（在 `herdr` 打开前直接运行调用命令会报错 `no Herdr server is running`），把终端窗口调大到至少 34 行高、63 列宽，并在任一窗格中运行：

   ```sh
   herdr plugin action invoke heeler.pair
   ```

4. 勾选可访问的地址，按 Enter，然后按[步骤 3](#3-在-heeler-中扫码) 扫描二维码。

## 外出时使用

配对得到的 Host 只包含你勾选的地址，因此只能在这些地址可达的网络中连接。如需通过蜂窝网络访问，请先配置 [Overlay Network](overlay-networks.md) 或 [Jump Host](vps-jump-host-setup.md)，再把通过它访问 Host 所用的地址添加为另一条路由，参见[通过多条路由访问 Host](host-routes.md#添加路由)。Heeler 会使用最先连通的那条路由。

## 通过端口映射配对

**运行位置：Mac 或 Linux**

默认情况下，配对界面只会列出这台机器自身网络接口上的地址。如果 iPhone 或 iPad 需要通过其他方式访问 Host（例如运行在通过 NAS 端口对外发布的 Docker 容器中、机器位于 NAT 之后，或网卡只有 `10.x` / `172.x` 内网地址的云服务器），请直接把可达的地址和 SSH 端口传给 `heeler-pair`：

```sh
npx -y heeler-pair@latest --port 2222 --address 192.168.1.10
```

该端口必须通向运行后端的那台机器上的 OpenSSH 服务器，因为配对码携带的是它在 `/etc/ssh` 下的主机密钥指纹。

如果改用 [Herdr TUI 插件](#通过-herdr-tui-插件扫码配对)配对（插件 0.6.2 或更新版本），则需要配置 `pair.json`：

1. 找到插件的配置目录：

   ```sh
   herdr plugin config-dir heeler
   ```

2. 在该目录中创建 `pair.json`，写入 iPhone 或 iPad 能访问到的地址（IP 或主机名）和 SSH 端口。例如容器发布在 NAS（192.168.1.10）的 2222 端口上：

   ```json
   {"ssh_port": 2222, "addresses": ["192.168.1.10", "nas.example.com"]}
   ```

3. 重新运行 `herdr plugin action invoke heeler.pair`。`pair.json` 中的地址会排在弹窗最前面并已勾选，机器自身的地址排在其后，默认不勾选。

如果弹窗提示无法使用 `pair.json`，请修正该文件，按 `q` 后重新运行命令。各字段的完整说明见[插件 README](../../../plugin/README.md#install)。

## 故障排查

下表中的配对界面，指的是终端中的 `heeler-pair`，或在通过 Herdr TUI 插件配对时的弹窗：两者显示的信息相同。

| 现象 | 处理方法 |
| --- | --- |
| 二维码底部显示不全，或显示 **This terminal is too small for the QR code** / **This terminal is too small for the Pairing Code** | 调大窗口或缩小终端字号。如果二维码没有自动出现，请按 `q` 并重新运行该命令。也可以直接复制配对码：Heeler 插件（0.14.0 或更新版本）会在 **This terminal is too small for the QR code** 下方打印出配对码；`heeler-pair` 0.1.0 会显示 **This terminal is too small for the Pairing Code**（按 `c` 复制）。把配对码传到 iPhone 或 iPad，在 **Scan to Pair** 中轻点 **Paste Pairing Code**。 |
| **No SSH host key found under /etc/ssh.** | 开启“远程登录”（Remote Login），或运行 `sudo ssh-keygen -A`，然后重新运行该命令。 |
| **No routable network address found.** | 将机器连接到 Wi-Fi、以太网或 VPN，然后重新运行该命令。 |
| 列表中没有 iPhone 或 iPad 能访问到的地址，例如只有 `172.17.x.x` 这样的容器地址 | Host 位于端口映射或 NAT 之后。按[通过端口映射配对](#通过端口映射配对)的说明，给 `heeler-pair` 传入 `--address` 和 `--port`（使用 Herdr TUI 插件时改为配置 `pair.json`），然后重新运行命令。 |
| **The Host did not answer at any of its addresses.** | 让 iPhone 或 iPad 与机器处于同一网络或 VPN，确认 iOS 的 **Settings > Privacy & Security > Local Network**（设置 > 隐私与安全性 > 本地网络）中已允许 Heeler，并确认已开启“远程登录”，然后轻点 **Try Again**。 |
| **This Pairing Code has expired.**、**The Host rejected this Pairing Code.** 或 **The Host has no pairing in progress for this code.** | 配对码只能使用一次，有效期两分钟，配对界面关闭后也会失效。按 Enter 生成新的配对码，或重新运行命令，然后轻点 **Scan Again**。 |
| **Enrollment did not complete, likely a network hiccup.** 或 **This device was enrolled, but the verifying reconnect did not get through.** | 轻点 **Try Again**。 |
| **Tailscale SSH answers port 22…** | 配对需要 OpenSSH，而 Tailscale SSH 会接管 Tailscale 地址上的 22 端口。取消勾选该地址并改用局域网地址配对，或在机器上关闭 Tailscale SSH。如果仍要通过 Tailscale 的其他 OpenSSH 端口配对，请给 `heeler-pair` 传入 `--port`（使用 Herdr TUI 插件时按[插件 README](../../../plugin/README.md#install) 的说明在 `pair.json` 中设置 `ssh_port`）。然后生成新的配对码并轻点 **Scan Again**。 |
| **The Host accepted this Pairing Code, but its pairing command ended without answering.** | 确认应答 22 端口的是机器自带的 OpenSSH 服务器（远程登录）。如果使用 Herdr TUI 插件，请重新运行插件安装命令。然后生成新的配对码并轻点 **Scan Again**。 |
| 提示更新 App 或配对命令 | 如果显示了 **Try Again**，请再试一次。否则请更新 Heeler，重新运行 `npx -y heeler-pair@latest`（在 Herdr TUI 插件中则重新安装插件），然后生成新的配对码并轻点 **Scan Again**。 |
| 终端显示 **no Herdr server is running**（仅限 Herdr TUI 插件） | 先启动 `herdr`，再在它的某个窗格中运行 `herdr plugin action invoke heeler.pair`（或直接在任意 shell 中改用 `npx -y heeler-pair@latest`）。 |
| **Camera Access Needed** 或 **Scanning Unavailable** | 轻点 **Open Settings** 并允许访问相机，或使用 **Paste Pairing Code**。 |

配对错误会显示在配对界面或 Heeler 中（使用 Herdr TUI 插件时不会写入 Herdr 的插件日志）。

最后核对于 2026-12-27，核对依据为 heeler-pair 与 Heeler 插件 0.16.0。
