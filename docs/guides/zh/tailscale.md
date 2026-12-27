<!-- Translated from docs/guides/tailscale.md at aab0c434a -->
# 通过 Tailscale 连接 Heeler

Heeler 内置 Tailscale 节点，可自行加入你的 tailnet，因此 iPhone 或 iPad 上无需安装 Tailscale 应用，也不会占用 iOS 系统 VPN 通道。

## 开始之前

- 在 iPhone 或 iPad 上安装 [Heeler](https://apps.apple.com/app/id6797263135)（包含 **设置 > 叠加网络（Settings > Overlay Networks）** 的版本）。
- 一个可以添加设备的 Tailscale 账号。
- 如果不想在 Mac 上安装系统 VPN 配置，请按[不在 Mac 上配置 VPN 运行 Tailscale](tailscale-without-mac-vpn.md)操作，代替第 2 步。

## 1. 准备 Host

先完成[准备 Host](add-a-host-manually.md#准备-host)（macOS、Linux 或 Windows）。无需开启 Tailscale SSH。

## 2. 在 Host 上安装 Tailscale

**Linux** 或 **Windows** 请从 [tailscale.com/download](https://tailscale.com/download) 安装 Tailscale，运行 `sudo tailscale up`（或在 Windows 应用中登录）并记下机器的 Tailscale IP。**macOS** 步骤如下：

1. 从 [Install Tailscale on macOS](https://tailscale.com/docs/install/mac) 下载 **Standalone** 版本应用并打开。
2. 按提示允许添加 VPN 配置。在 macOS 15 及更高版本上，还需前往 **System Settings > General > Login Items & Extensions > Network Extensions** 开启 **Tailscale Network Extension**。旧版 macOS 请参考 [Tailscale 系统扩展说明](https://tailscale.com/docs/concepts/macos-sysext)。
3. 从菜单栏图标登录账号；如果 tailnet 开启了设备审批，请批准这台 Mac。
4. 在管理控制台的 [Machines](https://login.tailscale.com/admin/machines) 页面记下 Mac 的 Tailscale IP。

## 3. 从 Heeler 加入同一个 tailnet

1. 前往 **Settings > Overlay Networks > Add Network**，选择 **Tailscale**。
2. 填写表单：

   | 字段 | 值 |
   | --- | --- |
   | Name | 任意名称，例如 `Home tailnet` |
   | Device name | Heeler 在 tailnet 中显示的名称（默认 `heeler`） |
   | Advanced | 留空即可使用浏览器登录 |

   <a href="../images/overlay-networks/tailscale-form.png"><img src="../images/overlay-networks/tailscale-form.png" width="300" alt="Tailscale 表单，包含 Name、Device name 和 Advanced 行"></a>

3. 轻点 **Continue to Sign In**，使用与 Mac 相同的账号登录。
4. 返回 Heeler，应用会自动建立连接，网络状态显示为 **Connected**。

如果看到 **Waiting for approval**，请轻点 **Open Admin Console** 并批准 Heeler。如果提前退出了浏览器，可轻点 **Sign In with Browser** 重新登录。

如果想跳过浏览器登录，可以在 **Advanced** 下输入 Auth Key，或在网络详情页轻点 **Use an Auth Key Instead**。如果使用 Headscale，请将其 HTTPS 地址填入 **Coordination server**。

如果你修改过 tailnet 的访问控制规则（ACL / Grants），请确保允许 Heeler 访问 Mac 的 22 端口。

## 4. 将 Mac 添加为 Host

按以下配置添加 Host（详细说明见[从 Heeler 连接](overlay-networks.md#从-heeler-连接)）：

1. 在网络详情页直接轻点 Mac 旁的 **Add** 自动填入其地址；或者前往 **Hosts**，轻点 **+**，再轻点 **More Options**，将 **Network** 设为刚才创建的 Tailscale 网络，然后轻点 **Choose from Tailnet…**（保持 **Fill In** 为 **IP Address**）并选择你的 Mac。
2. 端口保持为 `22`，**Jump Host** 留空；若打开过 **More Options**，请返回。
3. 填入你的 Mac 用户名（`User`）和所选登录方式，然后轻点 **Connect**。
4. 核对指纹与 Mac 一致再轻点信任，然后保持勾选你想要的 Server 并添加 Host。

<a href="../images/overlay-networks/tailscale-machines.png"><img src="../images/overlay-networks/tailscale-machines.png" width="300" alt="已连接的 tailnet，上方显示 This device，下方 Machines 列表中服务器旁为 Add，已保存的 Mac 旁为 Host"></a>

请使用 **Machines** 列表中 Mac 的地址，不要使用 **This device** 下的手机地址。图中 Mac 已添加为 Host，因此按钮显示 **Host**；另一台尚未添加的机器仍显示 **Add**。名称与地址已匿名化，轻点图片可放大查看。

## 5. 验证连接是否正常

完成[验证连接](overlay-networks.md#验证连接)，包括在蜂窝网络下测试。使用期间请保持 Mac 处于唤醒状态并已登录 Tailscale。

## 故障排查

如果 **Choose from Tailnet…** 中找不到 Mac、SSH 超时或登录失败，请查看下方排查项。

<details>
<summary>展开 Tailscale 故障排查</summary>

| 问题 | 解决方法 |
| --- | --- |
| **Choose from Tailnet…** 里找不到 Mac | 确认两端登录的是同一个 tailnet 且均已获批，或直接在 **Address** 中手动输入 Mac 的 Tailscale IP。 |
| SSH 连接超时 | 确认 Mac 未休眠且在线，并检查访问规则是否允许访问 22 端口。 |
| SSH 登录失败 | 请使用 Mac 系统的密钥或账户密码，不要填 Tailscale 账号密码。 |
| SSH 正常但后端检查失败 | 按[准备 Host](add-a-host-manually.md#准备-host)重新检查你的后端（Herdr TUI、Herdr Core、Tmux 或 Rex）状态。 |
| 显示 **Not signed in** 或 **Signed out** | 在网络列表行上轻点 **Sign In**，或点进该网络后轻点 **Sign In with Browser**。 |

</details>

## 退出登录或移除 Heeler

在网络详情页右上角 **…** 菜单中轻点 **Sign Out**，只会退出 Heeler 本身，不会影响 Mac。退出后关联的 Host 会保持断开，直到你再次登录。

如需彻底撤销 Heeler 的访问权限，请在 Tailscale 管理控制台的 **Machines** 页面删除该设备，并在 **Keys** 页面吊销使用过的 Auth Key。

核对依据为 Tailscale 官方文档（2026-10-09）。
