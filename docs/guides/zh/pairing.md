<!-- Translated from docs/guides/pairing.md at c6b404c5c -->
# 扫码配对 Host

扫描一个二维码，即可通过 SSH 将 iPhone 或 iPad 连接到 macOS 或 Linux Host。`heeler-pair` 会自动写入设备密钥、校验 SSH 主机密钥指纹，并检测 [Herdr TUI](herdr-tui.md)、[Herdr Core](herdr-core.md)、[Tmux](tmux.md) 和 [Rex](rex.md)。

你需要与 Host 处于同一 Wi-Fi 或 VPN 下的 Heeler 0.1.21+，以及 Host 上的 [Node.js](https://nodejs.org/) 20 或更新版本。注意 Ubuntu 24.04 与 Debian 12 的 `sudo apt install nodejs` 默认安装 Node 18（版本过旧），请改用 [NodeSource](https://nodesource.com/)、`fnm`、`nvm` 或 Homebrew 安装 Node 20+。Windows 主机不支持扫码配对，请参见 [Windows 配置](windows-setup.md)。

## 1. 开启 SSH

**运行位置：Mac 或 Linux**

- **macOS：** 开启 **系统设置 > 通用 > 共享 > 远程登录**，允许你的账户访问（参见 [Apple 官方指南](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac)），并保持 Mac 处于唤醒状态。
- **Linux（Debian/Ubuntu）：** 安装并启动 OpenSSH，并在防火墙放行 22 端口：

  ```sh
  sudo apt install openssh-server
  sudo systemctl enable --now ssh
  ```

确认 Node.js 为 20 或更新版本：

```sh
node --version
```

## 2. 显示配对码

**运行位置：Mac 或 Linux**

用 SSH 登录账户先启动希望 Heeler 检测到的后端（未启动的 Server 也可稍后在 Host 页面开启）。在至少 34 行高、63 列宽（建议约 40 × 90）的终端窗口中运行：

```sh
npx -y heeler-pair@latest
```

`npx` 会下载并运行该命令，不会在机器上留下安装文件。

1. 用方向键和空格键勾选 iPhone 或 iPad 能访问到的地址（通常是 Wi-Fi 或以太网地址）。如果位于 NAT、Docker 或云服务器之后，参见[端口映射与重新配对](#端口映射与重新配对)。
2. 按 Enter 显示二维码（单次有效，两分钟后失效）。扫码期间保持终端打开，按除 `c` 外的任意键都会取消配对码。

## 3. 在 Heeler 中扫码

**运行位置：iPhone 或 iPad**

1. 打开 **主机** 并轻点 **扫码配对**（**+** 旁的二维码按钮；带侧边栏的 iPad 从侧边栏底部进入 **主机**）。

   <a href="../images/hosts/hosts-list.png"><img src="../images/hosts/hosts-list.png" width="300" alt="Hosts 标签页，右上角显示 + 旁边的 Scan to Pair 二维码按钮，下方显示一台已连接的 Host"></a>

2. 按提示允许访问相机和本地网络，然后扫描二维码。若无法使用相机，可在终端按 `c`（Mac 会自动复制，Linux 会打印出来），再在 **扫码配对** 中轻点 **Paste Pairing Code** 粘贴。
3. 配对完成后，Heeler 会列出检测到的所有 Server（**Herdr TUI**、**Herdr Core**、各 **Tmux** socket 与 **Rex**）。保留需要的勾选项，按需命名后轻点添加按钮。

**接着运行于：Mac 或 Linux**

终端会显示 **Device paired** 及刚添加的密钥。如果刚才并非你本人操作，按 `r` 撤销；按其他任意键关闭。

**成功的标志是**终端显示 **Device paired**，Host 出现在 **主机** 列表中，且 Agent 或终端正常加载。

## 配对之后

- **使用 Agent 与 Chat：** 打开 **Agents** 使用实时终端与 [Chat](chat.md)；各程序配置（如 `codex --no-daemon` 或 Herdr TUI 集成）见 [Chat Agent 说明](chat-agents.md)。
- **外出时使用：** 配对仅写入局域网或 VPN 地址。如需通过蜂窝网络访问，请配置 [Overlay Network](overlay-networks.md) 或 [Jump Host](vps-jump-host-setup.md) 并添加为[另一条路由](host-routes.md#添加路由)；随时可在 Host 页面重命名或开关 Server。
- **开启通知与 Usage：** 为 Herdr Core、Tmux 或 Rex 安装 [Host Helper](host-helper.md)，或为 Herdr TUI 安装 [Heeler 插件](herdr-tui.md#heeler-插件)，然后按[通知指南](notifications.md)开启通知。

## 通过 Herdr TUI 插件扫码配对

如果你已运行 [Herdr TUI](herdr-tui.md)（0.7.5+）且打算安装 [Heeler 插件](herdr-tui.md#heeler-插件)以使用通知、Live Activity 和 Usage，也可以直接在 Herdr TUI 中显示配对码，无需运行 `heeler-pair`。

<details>
<summary>查看通过 Herdr TUI 插件扫码配对的步骤</summary>

**运行位置：Mac 或 Linux**

1. 按[步骤 1](#1-开启-ssh) 开启 SSH 并确认 Node.js 20+（以及 `npm`）。
2. 确认 `herdr --version` 为 0.7.5 或更高版本，然后安装插件：

   ```sh
   herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
   ```

   日后有新版插件时，可在 Heeler 中更新或再次运行同一条命令，参见[更新指南](updates.md)。
3. 以 SSH 登录账户启动 `herdr`（未打开 `herdr` 时直接调用会报错 `no Herdr server is running`），将窗口调至至少 34 × 63，在任一窗格中运行：

   ```sh
   herdr plugin action invoke heeler.pair
   ```

4. 勾选可达地址，按 Enter，并按[步骤 3](#3-在-heeler-中扫码) 扫码。

</details>

## 端口映射与重新配对

Host 位于 NAT、Docker 或云服务器之后时，可通过 `--address` 和 `--port`（或插件的 `pair.json`）指定入口；再次运行配对也可添加第二台设备或修复变更的 SSH 主机密钥。

<details>
<summary>通过端口映射、NAT 或 Docker 配对（`--port`、`--address`、`pair.json`）</summary>

**运行位置：Mac 或 Linux**

直接将可达地址与 SSH 端口传给 `heeler-pair`：

```sh
npx -y heeler-pair@latest --port 2222 --address 192.168.1.10
```

该端口必须通向运行后端的机器上的 OpenSSH 服务器，因为配对码携带的是 `/etc/ssh` 下的主机密钥指纹。

如果使用 [Herdr TUI 插件](#通过-herdr-tui-插件扫码配对)（插件 0.6.2+），请在 `herdr plugin config-dir heeler` 输出的目录中创建 `pair.json`：

```json
{"ssh_port": 2222, "addresses": ["192.168.1.10", "nas.example.com"]}
```

重新运行 `herdr plugin action invoke heeler.pair` 后，`pair.json` 中的地址会排在最前并默认勾选。如果弹窗报错无法使用 `pair.json`，修正后按 `q` 重试。字段详情见[插件 README](../../../plugin/README.md#install)。

</details>

<details>
<summary>重新配对、添加多台设备与修复主机密钥变更</summary>

- **配对另一台 iPhone 或 iPad：** 在新设备上重复[步骤 2](#2-显示配对码)与[步骤 3](#3-在-heeler-中扫码)即可写入该设备的密钥。
- **Host 已在列表中：** 用户名和地址相同时再次配对不会新增重复条目，只会开启新勾选的 Server；地址不同时会新增条目，向左轻扫旧条目即可 **Remove**。
- **主机密钥变更或密钥丢失：** 再次配对可修复提示 **The host key changed**（如重装系统后）或丢失本机密钥的 Host；最后一步会说明密钥已变更，完成后自动信任新密钥并重连。

</details>

## 故障排查

排查 `heeler-pair`、Herdr TUI 插件弹窗或 Heeler 扫码时的常见报错（包括终端窗口过小、Tailscale SSH 占用 22 端口、配对码过期和本地网络权限）。

<details>
<summary>配对报错与处理方法</summary>

| 现象 | 处理方法 |
| --- | --- |
| 二维码被截断，或显示 **This terminal is too small for the QR code** / **This terminal is too small for the Pairing Code** | 调大窗口或缩小终端字号，按 `q` 后重试。也可直接复制配对码：Heeler 插件（0.14.0+）会在 **This terminal is too small for the QR code** 下方直接打印配对码；`heeler-pair` 0.1.0 会显示 **This terminal is too small for the Pairing Code**（按 `c` 复制）。将其传到 iPhone 或 iPad，在 **扫码配对** 中轻点 **Paste Pairing Code**。 |
| **No SSH host key found under /etc/ssh.** | 开启“远程登录”，或运行 `sudo ssh-keygen -A` 后重试。 |
| **No routable network address found.** | 将机器连接到 Wi-Fi、以太网或 VPN 后重试。 |
| 仅列出类似 `172.17.x.x` 的容器内网地址 | 给 `heeler-pair` 传入 `--address` 和 `--port`（使用插件时配置 `pair.json`）后重试。 |
| **The Host did not answer at any of its addresses.** | 确保手机与机器在同一网络或 VPN，在 iOS **设置 > 隐私与安全性 > 本地网络** 中允许 Heeler，并确认已开启“远程登录”，然后轻点 **Try Again**。 |
| **This Pairing Code has expired.**、**The Host rejected this Pairing Code.** 或 **The Host has no pairing in progress for this code.** | 配对码单次有效且两分钟后失效，关闭界面也会作废。按 Enter 生成新码（或重跑命令），然后轻点 **Scan Again**。 |
| **Enrollment did not complete, likely a network hiccup.** 或 **This device was enrolled, but the verifying reconnect did not get through.** | 轻点 **Try Again**。 |
| **Tailscale SSH answers port 22…** | 配对需要 OpenSSH。取消勾选 Tailscale 地址并改用局域网地址配对，或关闭 Tailscale SSH；如需通过其他 OpenSSH 端口配对，请传入 `--port`（插件在 `pair.json` 中设置 `ssh_port`，详见[插件 README](../../../plugin/README.md#install)），然后重新生成配对码并轻点 **Scan Again**。 |
| **The Host accepted this Pairing Code, but its pairing command ended without answering.** | 确认 22 端口由系统自带 OpenSSH（远程登录）应答；若使用插件请重新运行插件安装命令，然后重新生成配对码并轻点 **Scan Again**。 |
| 提示更新 App 或配对命令 | 如有 **Try Again** 先重试一次；否则更新 Heeler、重跑 `npx -y heeler-pair@latest`（或重装插件），再重新扫码。 |
| **no Herdr server is running**（仅限 Herdr TUI 插件） | 先启动 `herdr`，再在其窗格中运行 `herdr plugin action invoke heeler.pair`（或在任意 shell 中改用 `npx -y heeler-pair@latest`）。 |
| **Camera Access Needed** 或 **Scanning Unavailable** | 轻点 **Open Settings** 允许相机权限，或使用 **Paste Pairing Code**。 |

配对错误会直接显示在配对界面或 Heeler 中（不会写入 Herdr 插件日志）。

</details>

最后核对于 2026-12-27，核对依据为 heeler-pair 与 Heeler 插件 0.16.0。
