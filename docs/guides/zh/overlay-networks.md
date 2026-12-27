<!-- Translated from docs/guides/overlay-networks.md at bf43cef5b -->
# 通过 Overlay Network 连接 Heeler

当无法直接连接到 Host（例如在蜂窝网络下）时，可以使用 Tailscale、ZeroTier、EasyTier 或 tailcat 建立连接。

你需要使用包含 **设置 > 叠加网络（Settings > Overlay Networks）** 的 Heeler 版本。

Heeler 会直接加入 Overlay Network，因此手机上无需安装 Tailscale、ZeroTier、EasyTier 或 tailcat 应用，也无需配置系统 VPN。Host 上需要安装对应服务商的客户端、开启 SSH 服务，并运行你选择的后端。连接后仍按常规方式通过 SSH 登录 Host。

## 选择方案

先完成“准备 Host”，然后按所选服务商的指南操作。到了添加 Host 的步骤时，指南会引导你回到本页的[从 Heeler 连接](#从-heeler-连接)。

| 指南 | 前置条件 | 局域网外连接 |
| --- | --- | --- |
| [Tailscale](tailscale.md) | Tailscale 账号，以及 Host 上的 Tailscale 客户端 | 支持 |
| [不在 Mac 上配置 VPN 运行 Tailscale](tailscale-without-mac-vpn.md) | Tailscale 账号与 Homebrew | 支持 |
| [ZeroTier](zerotier.md) | ZeroTier Central 账号，以及 Host 上的 ZeroTier One | 支持 |
| [EasyTier](easytier.md) | 无需账号；在 Host 上运行 EasyTier | 需要自建中继（如小型 VPS）或具备公网入口的 Host（[配置方法](easytier.md#在局域网外连接-mac)） |
| [tailcat](tailcat.md) | 无需账号；在 Host 终端中运行 `tailcat serve`。只能连接这一台机器 | 支持 |

如果你是初次配置，建议从 Tailscale 开始。各服务商分步指南以 macOS 命令为主；Linux 或 Windows 主机请先按对应服务商官方文档安装客户端，再按相同的 Heeler 步骤操作。Windows 主机还需完成 [Windows 配置](windows-setup.md)。

如果不想使用 Overlay Network，也可以选择 [Cloudflare Tunnel](cloudflare-tunnel.md)（无需开放端口，通过 Cloudflare 客户端或 VPS 中转）或 [Jump Host 跳板机](vps-jump-host-setup.md)（通过自己控制的 Debian/Ubuntu VPS 建立反向 SSH 隧道，无需第三方账号）。

## 准备 Host

在按服务商指南配置前，请先完成[准备 Host](add-a-host-manually.md#准备-host)，启动后端、开启 SSH、记下指纹，并通过 **拷贝 authorized_keys 行** 授权 Heeler 的 **设备密钥**（或在 **设置 > SSH 身份** 中配置证书）。Windows 主机请改用 [Windows 配置](windows-setup.md#1-启用-ssh)。

## 从 Heeler 连接

当 Host 与 Heeler 已加入同一个 Overlay Network 后，从服务商指南回到这里继续操作。

1. 打开 **Hosts** 并轻点 **+**。轻点 **More Options**，将 **Network** 设为你保存的 Overlay Network，填写 **Address** 和 **Port**，然后返回。对于 Tailscale、EasyTier 和 tailcat，也可以直接在 **Settings > Overlay Networks** 中打开对应网络，轻点目标主机旁的 **Add** 自动填入网络和地址。
2. 填写 **User** 和登录方式（详见[手动添加 Host](add-a-host-manually.md)），然后轻点 **Connect**。
3. 仅在显示的指纹与 Host 上的指纹一致时轻点 **Trust and Continue**。
4. 保持勾选你想要的 Server，按需为 Host 命名，然后添加它。如果之后无法连接，请打开该 Host，轻点对应的 Server，按其检查项指出的问题排查后轻点 **Run Checks Again**。

| 字段 | 值 |
| --- | --- |
| Network（在 More Options 中） | 你保存的 Overlay Network（**Direct** 表示不使用 Overlay Network） |
| Address | Host 在该网络中的 IP 地址，不带端口或 `/24` 后缀（tailcat 会自动填入以 `.tailcat` 结尾的名称） |
| Port（在 More Options 中） | `22`（除非具体指南另有说明） |
| Jump Host（在 More Options 中） | 留空 |
| User 与登录方式 | 你的 Host 用户名（来自 `id -un`）和所选登录方式 |

在 **More Options** 中填写地址时，Tailscale 支持 **Choose from Tailnet…**（保持选中 **IP Address**），EasyTier 支持 **Choose from Network…**。对于 ZeroTier，请从 ZeroTier Central 复制 Host 的受管 IP。对于 tailcat 隧道，选择隧道后 Heeler 会自动填入 `.tailcat` 地址。

## 验证连接

<a href="../images/overlay-networks/networks-connected.png"><img src="../images/overlay-networks/networks-connected.png" width="300" alt="Overlay Networks 列表，三个网络均显示已连接且开关已开启"></a>

这里的 **Connected** 表示 Heeler 已加入网络，不代表 Host 正在使用它。请继续按下方步骤验证 Host 路由。网络名称已匿名化；你只需配置所选网络，不必同时添加三个。轻点图片可放大查看。

1. 在 **Settings > Overlay Networks** 中，该网络显示为 **Connected**。
2. 从 **Hosts** 打开目标 Host，查看 **Routes** 下标记为 **In Use** 的路由，确认它使用的是本次要测试的 Overlay Network。如果其他路由胜出，这次连接不能证明目标 Overlay 路由可用。参见[查看当前使用的路由](host-routes.md#查看当前使用的路由)。
3. Host 各项检查全部通过，会话中的 Agent 或终端正常加载。
4. 打开一个 **New Terminal**，运行 `pwd` 能输出 Host 上的目录。测试时请新建终端，不要在正在运行的 Agent 终端里测试。
5. 关闭手机 Wi-Fi，在蜂窝网络下重复上述测试，并再次检查 **In Use**。其他可用路由（例如跳板机或另一个 Overlay Network）仍可能胜出。
6. 切出 Heeler 超过 20 秒后再返回，确认 Host 和终端能够自动重连，并再次检查 **In Use**，确认重连使用的路由。（切到后台期间 Heeler 会断开 Overlay Network 连接，它不是常驻后台的系统 VPN。）

## 故障排查

如果连接失败，请查看以下常见的 Overlay Network 登录、授权、SSH 与路由排查项。

<details>
<summary>展开 Overlay Network 故障排查</summary>

| 现象 | 处理方法 |
| --- | --- |
| Settings 中没有 **Overlay Networks** | 更新 Heeler；当前版本尚未包含此功能。 |
| **Not signed in**、**Needs sign-in** 或 **Signed out**（Tailscale） | 轻点 **Sign In** 并在浏览器中完成登录。 |
| **Waiting for approval**（Tailscale） | 在 Tailscale 管理控制台中批准该设备。 |
| **Waiting for authorization**（ZeroTier） | 在 ZeroTier Central 中授权 Heeler 设备。 |
| **Waiting for a network**（EasyTier Config Server） | 在 EasyTier 控制台中为 Heeler 的 Machine ID 分配网络。 |
| 网络已连接，但 SSH 超时 | 检查路由的 Network、地址和端口；确认 Host 未休眠且已开启 SSH。 |
| SSH 登录失败 | 检查用户名、“远程登录”访问权限，以及所用的密钥或密码。 |
| SSH 正常，但后端检查失败 | 打开该 Server 页面查看未通过的具体检查项；通常是该账户下未安装或未启动所选后端（Herdr TUI、Herdr Core、Tmux 或 Rex）、命令不在 `PATH` 中，或开启了错误的 Server。 |
| 手动关闭网络开关后又自动开启 | 有 Host 路由正在使用该网络。如需保持关闭，请修改对应路由的 **Network** 或移除该 Host。 |

</details>

最后核对于 2026-12-07（macOS 与 Linux）。
