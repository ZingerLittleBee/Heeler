<!-- Translated from docs/guides/add-a-host-manually.md at c6b404c5c -->
# 手动添加 Host

通过 SSH 手动将 Heeler 连接到 macOS、Linux 或 Windows 主机。在 macOS 或 Linux 上，你也可以跳过表单直接[扫码配对](pairing.md)；Windows 主机请先按 [Windows 配置](windows-setup.md#1-启用-ssh)开启 OpenSSH。

## 准备 Host

使用 Heeler 将要登录的系统账户在 Host 上完成以下步骤（Windows 主机请按 [Windows 配置](windows-setup.md#1-启用-ssh)操作）：

1. **安装并启动后端：** [Herdr TUI](herdr-tui.md#安装并启动-herdr-tui)、[Herdr Core](herdr-core.md#安装并启动-herdr-core)、[Tmux 3.3+](tmux.md#安装或升级-tmux) 或 [Rex](rex.md#安装并启动-rex)。
2. **开启 SSH：**
   - **macOS：** 开启 **系统设置 > 通用 > 共享 > 远程登录**，允许你的账户访问（参见 [Apple 官方指南](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac)），并保持 Mac 处于唤醒状态。
   - **Linux（Debian/Ubuntu）：** 运行 `sudo apt install openssh-server && sudo systemctl enable --now ssh`，并在防火墙放行 TCP 22 端口。
3. **记下用户名与 SSH 主机密钥指纹**，以便在 Heeler 中核对：

   ```sh
   id -un
   ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```

   如果 Heeler 显示的是其他密钥类型，请改为查看 `/etc/ssh/` 下对应类型的 `.pub` 文件。
4. **配置登录方式（推荐使用设备密钥）：** 在 Heeler 中进入 **主机**，轻点 **+**（列表为空时轻点 **手动添加**），保持选中 **设备密钥**，轻点 **拷贝 authorized_keys 行**，然后添加到 Host：

   ```sh
   mkdir -p ~/.ssh && chmod 700 ~/.ssh
   echo 'PASTE_THE_LINE_HERE' >> ~/.ssh/authorized_keys
   chmod 600 ~/.ssh/authorized_keys
   ```

   `700`/`600` 权限可避免被 OpenSSH `StrictModes` 拒绝。Windows 上请按[在 Windows 上配置 Device Key](windows-setup.md#在-windows-上配置-device-key) 操作。你也可以使用 **RSA 密钥**（**拷贝 RSA 公钥**）、**密码**，或在 **设置 > SSH 身份** 中添加 **SSH 证书**配置。

## 1. 连接

1. 在 **主机** 中轻点 **+**（列表为空时轻点 **手动添加**）。
2. 输入 Host 的 **地址** 与 SSH **用户**。如需自定义端口、[Jump Host](vps-jump-host-setup.md) 或[叠加网络](overlay-networks.md)，请打开 **更多选项**。
3. 选择 **设备密钥**、**RSA 密钥** 或 **密码**，然后轻点 **连接**。
4. 核对 SSH 主机密钥指纹无误后，轻点 **信任并继续**。

| 连接 | 信任主机 |
| --- | --- |
| <a href="../images/hosts/add-host-connect.png"><img src="../images/hosts/add-host-connect.png" width="260" alt="New Host 面板的 Connect 步骤，包含 Address、User、More Options 和 Connect 按钮"></a> | <a href="../images/hosts/add-host-trust.png"><img src="../images/hosts/add-host-trust.png" width="260" alt="New Host 面板的 Trust 步骤，显示 Trust this Host?、密钥指纹、Copy the Command That Prints It 和 Trust and Continue"></a> |

<details>
<summary>登录时遇到双因素验证或 Duo 提示</summary>

如果 Host 在密钥或密码之后还要求第二步验证（例如 Duo 推送或一次性验证码），Heeler 会在 **Sign In** 面板中显示提问：输入回答并轻点 **Continue**。

如果回答在输入时不被隐藏（例如输入 `1` 选择 Duo 推送），可打开 **Remember Answer** 让 Heeler 下次自动提交；随时可在 Host 页面轻点 **Forget Sign-In Answer** 清除。

</details>

## 2. 选择 Server

Heeler 会在不启动任何服务的情况下检测一次，列出机器上找到的所有 Server（**Herdr TUI**、**Herdr Core**、各 **Tmux** socket 以及 **Rex**）：

<a href="../images/hosts/add-host-servers.png"><img src="../images/hosts/add-host-servers.png" width="300" alt="New Host 面板的 Servers 步骤，列出已勾选的 Herdr TUI、Herdr Core 和 Tmux，以及未运行的 Rex，可选的 Name 字段以及 Add Host with 3 Servers 按钮"></a>

1. 保持勾选需要的 Server。同一台机器上的多个后端都归属于这一个 Host。
2. 按需为 Host 命名，然后轻点添加按钮。如果某个后端尚未启动，也可先添加 Host，启动后端后打开该 Host，轻点 **Scan Again** 并开启开关。

Host 页面上每个 Server 都有独立开关。轻点已开启的 Server 可查看检查项和 **Plugin & Helper**；连接地址在 **Routes** 下管理（参见[通过多条路由访问 Host](host-routes.md)）。

如需在启动前预先添加具名会话（**Herdr TUI** `--session`、**Herdr Core** `HC_SESSION` 或 **Tmux** `-L <name>`），请打开该 Host，轻点 **Add by Name…**，选择类型并输入名称后轻点 **Turn On**。（Rex 每台 Host 只有一个 Server，不会出现在 **Add by Name…** 中。）

| Host 页面 | Add by Name |
| --- | --- |
| <a href="../images/hosts/host-page.png"><img src="../images/hosts/host-page.png" width="260" alt="Studio Mac 的 Host 页面，显示正在运行且开关均已开启的 Herdr TUI、Herdr Core 和 Tmux，未运行的 Rex，以及 Scan Again、Add by Name…、标出在用路由的 Routes 和 Plugin & Helper"></a> | <a href="../images/hosts/add-by-name.png"><img src="../images/hosts/add-by-name.png" width="260" alt="Add by Name 面板，包含 Kind 选择器、名称输入框和 Turn On"></a> |

**成功的标志是** Host 行显示绿色的 Server 标签，且 Agent 和终端正常加载（参见[浏览 Agents 与 Terminals](agents-and-terminals.md)）。

<a href="../images/hosts/hosts-list.png"><img src="../images/hosts/hosts-list.png" width="300" alt="Hosts 标签页显示已连接的 Studio Mac，带有 Herdr TUI、Herdr Core 和 Tmux 的绿色标签"></a>

最后核对于 2026-12-27，涵盖 Herdr TUI、Herdr Core、Tmux 与 Rex。
