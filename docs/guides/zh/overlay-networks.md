<!-- Translated from docs/guides/overlay-networks.md at aab0c434a -->
# 通过 Overlay Network 连接 Heeler

当无法直接连接到 Host（运行 Herdr TUI、Herdr Core、Tmux 或 Rex 的 macOS、Linux 或 Windows 机器，例如在蜂窝网络下）时，可以使用 Tailscale、ZeroTier、EasyTier 或 tailcat 建立连接。

你需要使用包含 **设置 > 叠加网络（Settings > Overlay Networks）** 的 Heeler 版本。

Heeler 会直接加入 Overlay Network，因此手机上无需安装 Tailscale、ZeroTier、EasyTier 或 tailcat 应用，也无需配置系统 VPN。Host 上需要安装对应服务商的客户端、开启 SSH 服务，并运行你选择的后端（Herdr TUI、Herdr Core、Tmux 或 Rex）。连接后仍按常规方式通过 SSH 登录 Host。

## 选择方案

先完成下方的“准备 Host”，然后按所选服务商的指南操作。到了添加 Host 的步骤时，指南会引导你回到本页的[从 Heeler 连接](#从-heeler-连接)。

| 指南 | 前置条件 | 局域网外连接 |
| --- | --- | --- |
| [Tailscale](tailscale.md) | Tailscale 账号，以及 Host 上的 Tailscale 客户端 | 支持 |
| [不在 Mac 上配置 VPN 运行 Tailscale（进阶）](tailscale.md#不在-mac-上配置-vpn-运行-tailscale进阶) | Tailscale 账号与 Homebrew | 支持 |
| [ZeroTier](zerotier.md) | ZeroTier Central 账号，以及 Host 上的 ZeroTier One | 支持 |
| [EasyTier](easytier.md) | 无需账号；在 Host 上运行 EasyTier | 需要自建中继（如小型 VPS）或具备公网入口的 Host（[配置方法](easytier.md#在局域网外连接-mac)） |
| [tailcat](tailcat.md) | 无需账号；在 Host 终端中运行 `tailcat serve`。只能连接这一台机器 | 支持 |

如果你是初次配置，建议从 Tailscale 开始。各服务商分步指南以 macOS 命令为主；Linux 或 Windows 主机请先按对应服务商官方文档安装客户端，再按相同的 Heeler 步骤操作。Windows 主机还需完成 [Windows 配置](windows-setup.md)。

以上方式都是让 Heeler 自己加入网络。如果不想使用 Overlay Network，也可以选择 [Cloudflare Tunnel](cloudflare-tunnel.md)（无需开放端口，通过 Cloudflare 客户端或 VPS 中转）或 [Jump Host 跳板机](vps-jump-host-setup.md)（通过自己控制的 Debian/Ubuntu VPS 建立反向 SSH 隧道，无需第三方账号）。

## Heeler 配置界面截图

前往 **Settings > Overlay Networks > Add Network**。不同服务商对应不同的配置表单（EasyTier 提供两种模式）。轻点图片可查看大图。

| Tailscale | ZeroTier |
| --- | --- |
| <a href="../images/overlay-networks/tailscale-form.png"><img src="../images/overlay-networks/tailscale-form.png" width="260" alt="Tailscale 表单，包含 Name、Device name 和 Advanced 行"></a> | <a href="../images/overlay-networks/zerotier-form.png"><img src="../images/overlay-networks/zerotier-form.png" width="260" alt="ZeroTier 表单，包含 Name、Network ID 和 Advanced 行"></a> |
| **Advanced** 留空，轻点 **Continue to Sign In**。[Tailscale 配置步骤](tailscale.md#3-从-heeler-加入同一个-tailnet) | 输入 Network ID，轻点 **Add and Connect**。[ZeroTier 配置步骤](zerotier.md#3-heeler-与-central加入网络并授权应用) |

| EasyTier Network | EasyTier Config Server |
| --- | --- |
| <a href="../images/overlay-networks/easytier-manual-form.png"><img src="../images/overlay-networks/easytier-manual-form.png" width="260" alt="EasyTier Network 表单，包含网络名称、密钥和对端地址"></a> | <a href="../images/overlay-networks/easytier-config-server-form.png"><img src="../images/overlay-networks/easytier-config-server-form.png" width="260" alt="EasyTier Config Server 表单，包含服务器地址和本机 Machine ID"></a> |
| 输入 Mac 的网络名称和密钥，并添加对端地址。[Network 模式配置](easytier.md#3-在-heeler-中添加网络) | 输入服务器地址，然后为该 Machine ID 分配网络。[Config Server 模式配置](easytier.md#2-注册-heeler-设备) |

| tailcat |
| --- |
| <a href="../images/overlay-networks/tailcat-form.png"><img src="../images/overlay-networks/tailcat-form.png" width="260" alt="tailcat 表单，包含 Name 和空白的 Address 输入框"></a> |
| 粘贴 `tailcat serve` 打印的地址，轻点 **Add and Connect**。[tailcat 配置步骤](tailcat.md#3-heeler添加隧道) |

图中所示数值仅为示例。

## 准备 Host

请在 Heeler 将要连接的机器上，使用 Heeler 登录所用的系统账户执行以下步骤。（Windows 主机请改用 [Windows 配置](windows-setup.md#1-启用-ssh)。）

1. **安装并启动你的后端：**
   - **Herdr TUI：** 参见[安装并启动 Herdr TUI](herdr-tui.md#安装并启动-herdr-tui)。
   - **Herdr Core / Herdr 桌面端：** 按[安装并启动 Herdr Core](herdr-core.md#安装并启动-herdr-core)操作。
   - **Tmux（3.3+）：** 按[安装或升级 Tmux](tmux.md#安装或升级-tmux)操作并启动 `tmux`。
   - **Rex：** 按[安装并启动 Rex](rex.md#安装并启动-rex)操作。
2. **开启 SSH：**
   - **macOS：** 开启 **系统设置 > 通用 > 共享 > 远程登录**，并允许你的账户访问（参见 [Apple 官方指南](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac)）。请保持 Mac 处于唤醒状态。
   - **Linux（Debian/Ubuntu）：** 安装并启动 OpenSSH（`sudo apt install openssh-server && sudo systemctl enable --now ssh`），并在防火墙放行 TCP 22 端口。
3. **记下用户名与 SSH 主机密钥指纹**，以便稍后在 Heeler 中核对：

   ```sh
   id -un
   ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```

   如果 Heeler 显示的是其他密钥类型，请改为查看 `/etc/ssh/` 下对应类型的 `.pub` 文件。
4. **选择 Heeler 的登录方式。** 推荐使用 **设备密钥（Device Key）**：前往 Heeler > **主机（Hosts）**，轻点 **+**（列表为空时轻点 **手动添加**），保持选中 **设备密钥**，轻点 **拷贝 authorized_keys 行**，然后轻点 **取消**。将该行内容传到 Host 上并运行：

   ```sh
   mkdir -p ~/.ssh
   chmod 700 ~/.ssh
   echo 'PASTE_THE_LINE_HERE' >> ~/.ssh/authorized_keys
   chmod 600 ~/.ssh/authorized_keys
   ```

   设置 `700`/`600` 权限可以避免在共享用户组的 Linux 账户下被 OpenSSH `StrictModes` 拒绝。若使用 **RSA 密钥（RSA Key）**，请用 **拷贝 RSA 公钥** 执行相同操作；若使用 **密码（Password）**，则输入系统账户密码；若使用 **SSH 证书**，可在 **设置 > SSH Identity** 添加证书配置并在 **设备密钥** 下选择。通过[扫码配对](pairing.md)添加的密钥同样可用。

在 macOS 和 Linux 上，Herdr TUI、Herdr Core 和 Rex 通过 SSH `direct-streamlocal` 连接各自的 Unix 套接字（因此请保持允许 stream-local 转发，且不要在 `authorized_keys` 中添加 `no-port-forwarding`），而 Tmux 使用 SSH `exec`。原生 Windows 后端（Herdr TUI、Herdr Core 和 Rex）同样使用 SSH `exec` 而非 `direct-streamlocal`；详见 [Windows 配置](windows-setup.md)。

## 从 Heeler 连接

当 Mac 与 Heeler 已加入同一个 Overlay Network 后，从服务商指南回到这里继续操作。

1. 打开 **Hosts** 并轻点 **+**。轻点 **More Options**，将 **Network** 设为你保存的 Overlay Network，填写 **Address** 和 **Port**，然后返回。对于 Tailscale、EasyTier 和 tailcat，也可以直接在 Settings 中打开对应网络，轻点 Mac 旁的 **Add**，系统会自动填入地址和网络。（**Direct** 表示不使用 Overlay Network 直连。）
2. 按下表填写 **User** 和登录方式，然后轻点 **Connect**。
3. 仅在显示的指纹与 Mac 上的指纹一致时轻点 **Trust and Continue**。
4. 保持勾选你想要的 Server，按需为 Host 命名，然后添加它。如果之后无法连接，请打开该 Host，轻点对应的 Server，按其检查项指出的问题排查后轻点 **Run Checks Again**。

| Connect | Servers |
| --- | --- |
| <a href="../images/hosts/add-host-connect.png"><img src="../images/hosts/add-host-connect.png" width="260" alt="New Host 面板的 Connect 步骤，包含 Address、User、More Options 和 Connect 按钮"></a> | <a href="../images/hosts/add-host-servers.png"><img src="../images/hosts/add-host-servers.png" width="260" alt="New Host 面板的 Servers 步骤，列出已勾选的 Herdr TUI、Herdr Core 和 Tmux，以及未运行的 Rex，可选的 Name 字段以及 Add Host with 3 Servers 按钮"></a> |

| 字段 | 值 |
| --- | --- |
| Address | Mac 在该 Overlay Network 中的 IP 地址（不带端口号或 `/24` 等后缀） |
| User | 你的 Mac 用户名（来自 `id -un`） |
| Network（在 More Options 中） | 你保存的 Overlay Network |
| Port（在 More Options 中） | `22`（除非具体指南另有说明） |
| Jump Host（在 More Options 中） | 留空 |
| Authentication | 你在上面选择的登录方式 |
| Name（最后一步） | 标识这台 Mac 的任意名称 |

在 **More Options** 中填写地址时，Tailscale 支持 **Choose from Tailnet…**（保持选中 **IP Address**），EasyTier 支持 **Choose from Network…**。对于 ZeroTier，请从 ZeroTier Central 复制 Mac 的 IP 地址。对于 tailcat 隧道，选择隧道后 Heeler 会自动填入地址；它是一个以 `.tailcat` 结尾的名字，不是 IP 地址。

## 验证连接

<a href="../images/overlay-networks/networks-connected.png"><img src="../images/overlay-networks/networks-connected.png" width="300" alt="Overlay Networks 列表，三个网络均显示已连接且开关已开启"></a>

这里的 **Connected** 表示 Heeler 已加入网络，不代表 Host 正在使用它。请继续按下方步骤验证 Host 路由。网络名称已匿名化；你只需配置所选网络，不必同时添加三个。轻点图片可放大查看。

1. 在 **Settings > Overlay Networks** 中，该网络显示为 **Connected**。
2. 从 **Hosts** 打开目标 Host，查看 **Routes** 下标记为 **In Use** 的路由，确认它使用的是本次要测试的 Overlay Network。如果其他路由胜出，这次连接不能证明目标 Overlay 路由可用。参见[查看当前使用的路由](host-routes.md#查看当前使用的路由)。
3. Host 各项检查全部通过，会话中的 Agent 或终端正常加载。
4. 打开一个 **New Terminal**，运行 `pwd` 能输出 Mac 上的目录。测试时请新建终端，不要在正在运行的 Agent 终端里测试。
5. 关闭手机 Wi-Fi，在蜂窝网络下重复上述测试，并再次检查 **In Use**。其他可用路由（例如跳板机或另一个 Overlay Network）仍可能胜出。
6. 切出 Heeler 超过 20 秒后再返回，确认 Host 和终端能够自动重连，并再次检查 **In Use**，确认重连使用的路由。（切到后台期间 Heeler 会断开 Overlay Network 连接，它不是常驻后台的系统 VPN。）

## 故障排查

| 现象 | 处理方法 |
| --- | --- |
| Settings 中没有 **Overlay Networks** | 更新 Heeler；当前版本尚未包含此功能。 |
| **Not signed in**、**Needs sign-in** 或 **Signed out**（Tailscale） | 轻点 **Sign In** 并在浏览器中完成登录。 |
| **Waiting for approval**（Tailscale） | 在 Tailscale 管理控制台中批准该设备。 |
| **Waiting for authorization**（ZeroTier） | 在 ZeroTier Central 中授权 Heeler 设备。 |
| **Waiting for a network**（EasyTier Config Server） | 在 EasyTier 控制台中为 Heeler 的 Machine ID 分配网络。 |
| 网络已连接，但 SSH 超时 | 检查路由的 Network、地址和端口；确认 Mac 未休眠且已开启“远程登录”。 |
| SSH 登录失败 | 检查用户名、“远程登录”访问权限，以及所用的密钥或密码。 |
| SSH 正常，但后端检查失败 | 打开该 Server 页面查看未通过的具体检查项；通常是该账户下未安装或未启动所选后端（Herdr TUI、Herdr Core、Tmux 或 Rex）、命令不在 `PATH` 中，或开启了错误的 Server。 |
| 手动关闭网络开关后又自动开启 | 有 Host 路由正在使用该网络。如需保持关闭，请修改对应路由的 **Network** 或移除该 Host。 |

最后核对于 2026-12-07（macOS 与 Linux）。
