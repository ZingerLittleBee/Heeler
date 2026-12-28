<!-- Translated from docs/guides/windows-setup.md at 0059a4302 -->
# Windows 配置

在 Windows 11 上配置 OpenSSH，并将 Heeler 手动连接到原生 [Herdr TUI](herdr-tui.md)、[Herdr Core](herdr-core.md#原生-windows) 或 [Rex](rex.md)。

原生 Windows 主机需通过 SSH 手动添加（不支持扫码配对），Tmux 不支持原生 Windows（请在 WSL 中通过 SSH 运行）。

## 开始之前

- 推荐安装 [Heeler](https://apps.apple.com/app/id6797263135) 0.1.31+（0.1.31+ 在 Herdr Core 和 Rex 上新增 Codex、Antigravity CLI、OpenCode 和 Droid 的 Chat，在 Herdr TUI 上新增 OpenCode 和 Droid；0.1.25+ 为原生 Windows Herdr TUI 带来 Chat；0.1.24+ 支持原生 Windows Rex）。
- 具备管理员权限的 Windows 11，用于开启 OpenSSH Server 和配置防火墙规则。
- 请使用同一个 Windows 账户登录 SSH、运行后端、运行编程 Agent 和配置开机自启任务。
- 准备至少一个受支持的后端：**Herdr TUI** 0.9.3+、**Herdr Core**（Herdr 桌面端或独立版 `herdr-core.exe`）或 **Rex**（`rex.exe` 位于 `PATH` 中）。

## 1. 启用 SSH

**运行位置：Windows**

**以管理员身份**打开 PowerShell，如未安装 OpenSSH Server 则先安装，并设置为开机自启：

```powershell
Get-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
# 如果 State 为 NotPresent：
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0

Set-Service sshd -StartupType Automatic
Start-Service sshd
Get-Service sshd
```

服务状态应显示为 `Running`（参见 [Microsoft OpenSSH 安装指南](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_install_firstuse)）。

如果当前网络被标记为 `Public`（公用网络）并拦截了 22 端口，展开下方的防火墙脚本。

<details>
<summary>在 Windows 防火墙中为公用网络放行 SSH</summary>

在同一个管理员 PowerShell 窗口中查看网络配置文件和现有规则：

```powershell
Get-NetConnectionProfile
Get-NetFirewallRule -Name OpenSSH-Server-In-TCP -ErrorAction SilentlyContinue |
    Select-Object Name, Enabled, Profile
```

仅限 `Private` 的规则会在 `Public` 网络上拦截 SSH。添加一条允许本地子网在专用和公用网络下访问 TCP 22 端口的规则：

```powershell
if (-not (Get-NetFirewallRule -Name Heeler-SSH-LocalSubnet -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name Heeler-SSH-LocalSubnet `
        -DisplayName 'Heeler SSH (local subnet)' `
        -Direction Inbound -Action Allow -Protocol TCP -LocalPort 22 `
        -RemoteAddress LocalSubnet -Profile Private,Public
}
```

若通过本地子网以外的 VPN 或跳板机连接，请改为放行对应受信任的源地址（参见 [Microsoft 防火墙参考](https://learn.microsoft.com/en-us/powershell/module/netsecurity/new-netfirewallrule)）。

</details>

### 在 Windows 上配置 Device Key

适用于**所有** Windows 后端（Herdr TUI、Herdr Core 与 Rex）。在 Heeler 中选择 **设备密钥** 而非 Windows 密码时，Windows OpenSSH 会根据账户是否属于管理员组读取不同的授权密钥文件：

- **普通（非管理员）账户：** 将 Heeler 中的 **拷贝 authorized_keys 行** 追加到 `%USERPROFILE%\.ssh\authorized_keys`。
- **管理员账户：** Windows OpenSSH 默认忽略 `%USERPROFILE%\.ssh\authorized_keys`，改为读取 `%ProgramData%\ssh\administrators_authorized_keys`。请**以管理员身份**运行 PowerShell：

```powershell
$HeelerPublicKey = 'PASTE_AUTHORIZED_KEYS_LINE_HERE'
$HeelerKeysPath = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
Add-Content -LiteralPath $HeelerKeysPath -Value $HeelerPublicKey -Encoding ascii
icacls.exe $HeelerKeysPath /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F'
```

`icacls.exe` 将权限严格限制为仅 **Administrators** 与 **SYSTEM**，这是 `sshd` 接受该文件的必要条件（参见 [Microsoft 密钥管理指南](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_keymanagement)）。

## 2. 安装并启动后端

**运行位置：Windows**

Heeler 不会自动启动 Windows 后端，请在同一个 SSH 账户下提前启动：

- **Herdr TUI（0.9.3+）：** 在普通（非管理员）PowerShell 窗口中安装并验证：

  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "irm https://herdr.dev/install.ps1 | iex"
  ```

  打开新的 PowerShell 窗口，确认 `herdr --version`（0.9.3+）和 `herdr remote-api-bridge --check`（输出 `herdr-api-bridge-v1`），然后启动具名会话（可用 `herdr session list --json` 确认）：

  ```powershell
  herdr --session heeler-win-test
  ```

  如需通过任务计划程序开机自启，参见[开机自动启动 Herdr TUI](#开机自动启动-herdr-tui)。
- **Herdr Core（Herdr 桌面端）：** 从 [herdr.dev/download](https://herdr.dev/download/) 或 [herdr.dev/core](https://herdr.dev/core/) 安装（`%LOCALAPPDATA%\Programs\herdr-core\herdr-core.exe`），打开桌面端或在非管理员 PowerShell 窗口启动 `herdr-core`。详见[连接 Herdr Core 的原生 Windows 一节](herdr-core.md#原生-windows)。
- **Rex：** 从 [Rex 文档](https://www.superlogical.com/rex/docs/linux/installation)或 WinGet 安装（确保 `rex.exe` 在 `PATH` 中），然后启动 Rex 应用或运行 `rex server start`。详见[连接 Rex](rex.md)。
- **Tmux：** 原生 Windows 不支持，请在 WSL 中通过 SSH 运行并参见[连接 Tmux](tmux.md)。

## 3. 从 Heeler 连接

在 Windows 上查看用户名、IPv4 地址与 Ed25519 主机密钥指纹：

```powershell
whoami
ipconfig
ssh-keygen -lf "$env:ProgramData\ssh\ssh_host_ed25519_key.pub"
```

在 Heeler 中进入 **主机**，轻点 **+**（或 **手动添加**），填写以下信息：

| 字段 | 值 |
| --- | --- |
| 地址 | 手机可访问的 Windows IPv4、叠加网络或 VPN 地址 |
| 用户 | Windows 用户名（`whoami` 输出中计算机名后的部分） |
| 端口（在更多选项中） | `22`（除非改过端口） |
| 认证方式 | **密码**（Windows 账户密码，而非 Windows Hello PIN）或 **设备密钥** |

轻点 **连接**，核对指纹后轻点 **信任并继续**，勾选运行中的后端（**Herdr TUI · heeler-win-test**、**Herdr Core** 或 **Rex**）。如需连接 Windows 上的具名 **Herdr Core** 会话，添加并打开 Host 后轻点 **Add by Name…**，选择 **Herdr Core**，输入名称并轻点 **Turn On**。

**成功的标志是**连接检查通过，Host 行显示绿色 Server 标签，且控制台加载出终端和 Agent。

## 支持的功能与进一步检查

原生 Windows 上三种受支持的后端均通过 SSH `exec` 连接（不使用 `direct-streamlocal`），且均不支持 Heeler 插件或 Host Helper：

| 功能 | Herdr TUI（0.9.3+） | Herdr Core | Rex | Tmux |
| --- | --- | --- | --- | --- |
| **原生 Windows 支持** | 支持 | 支持 | 支持 | 不支持（请在 WSL 中通过 SSH 使用） |
| **实时 Agent 与终端** | 支持 | 支持 | 支持 | 不适用 |
| **Chat 支持的程序** | **8 个：** Claude Code、Codex、Grok Build、Pi、Oh My Pi、Antigravity CLI（SFTP，Heeler 0.1.25+）；OpenCode、Droid（Windows PowerShell，Heeler 0.1.31+） | **8 个：** Claude Code、Grok Build、Pi、Oh My Pi；Codex、Antigravity CLI、OpenCode、Droid（Heeler 0.1.31+） | **8 个：** Claude Code、Grok Build、Pi、Oh My Pi；Codex、Antigravity CLI、OpenCode、Droid（Heeler 0.1.31+） | 不适用 |
| **Files 文件浏览器** | 不支持 | 支持 | 支持 | 不适用 |
| **Worktrees** | 支持 | 不支持 | 不支持 | 不适用 |
| **Composer 上传（Add Image / Add File）** | 支持（SFTP 至 `AppData\Local\Temp`，图片 16 MiB / 文件 64 MiB） | 支持（`terminal.put`，图片和文件均为 8 MiB） | 支持（SFTP 至 `AppData\Local\Temp`，图片 16 MiB / 文件 64 MiB） | 不适用 |
| **Pi / Oh My Pi 的 Chat 扩展** | 通过 Herdr 集成 | 应用内 **Add Heeler's Extension…** 面板 | 应用内 **Add Heeler's Extension…** 面板 | 不适用 |
| **OpenCode 的 Chat 插件** | 通过 Herdr 集成 | 应用内 **Let Chat Follow OpenCode…** 面板（用 OpenCode 2.1 或更新版本从 **New Agent** 启动时不需要） | 应用内 **Let Chat Follow OpenCode…** 面板 | 不适用 |
| **语音输入** | 支持 | 支持 | 支持 | 不适用 |
| **扫码配对、插件 / Host Helper、通知、Live Activity、Usage、端口预览、Changes、Skills、Resume / Choose a Conversation** | Windows 上暂不提供 | Windows 上暂不提供 | Windows 上暂不提供 | 不适用 |

各后端日常使用与故障排查，参见[连接 Herdr TUI](herdr-tui.md)、[连接 Herdr Core 的原生 Windows 一节](herdr-core.md#原生-windows)和[连接 Rex](rex.md)。

## 开机自动启动 Herdr TUI

在 Windows 上使用 **Herdr TUI** 时，可通过任务计划程序在你的 SSH 账户下于开机时自动运行无头服务端 `herdr --session <name> server`，无需先登录桌面。

<details>
<summary>任务计划程序配置与重启验证步骤</summary>

在普通 PowerShell 窗口中查找 `herdr.exe` 完整路径和账户主目录：

```powershell
$HeelerHerdrExe = Join-Path $env:LOCALAPPDATA 'Programs\Herdr\bin\herdr.exe'
if (-not (Test-Path -LiteralPath $HeelerHerdrExe)) {
    $HeelerHerdrExe = (Get-Command herdr.exe).Source
}
$HeelerHerdrExe
$env:USERPROFILE
```

复制输出的实际路径（不要粘贴 PowerShell 表达式）。**以管理员身份打开任务计划程序**，选择 **创建任务** 并按以下配置：

| 标签页 | 设置 |
| --- | --- |
| 常规 | 名称：`Herdr Server`；运行账户设为 Heeler 使用的 Windows 账户。 |
| 常规 | 勾选 **不管用户是否登录都要运行**，取消勾选 **不存储密码**，保持 **使用最高权限运行** 未勾选。 |
| 触发器 | **启动时**（可选延迟 30 秒）。 |
| 操作 | **启动程序**。程序：上方输出的完整 `herdr.exe` 路径；参数：`--session heeler-win-test server`；起始于：上方输出的账户主目录。 |
| 条件 | 如需在电池供电时运行，取消勾选交流电源相关限制。 |
| 设置 | 取消勾选 **如果任务运行时间超过以下时间，停止任务**；若任务已在运行则选择 **请勿启动新实例**。 |

保存时输入该 Windows 账户的密码（密码变更后需重新保存；切勿使用 SYSTEM 账户）。详见 [Herdr CLI 参考](https://herdr.dev/docs/cli-reference/#server)以及 Microsoft 的[任务登录类型](https://learn.microsoft.com/en-us/windows/win32/taskschd/principal-logontype)与[默认 72 小时限制](https://learn.microsoft.com/en-us/windows/win32/taskschd/tasksettings-executiontimelimit)。从 Herdr 0.9.4 起，以管理员权限启动的服务端默认仅接受管理员终端，除非加上 `--allow-unelevated-clients` 或配置 `[server] allow_unelevated_clients = true`。

**验证已保存的计划任务：** 先用 `herdr session list --json` 确认并停止已有 `heeler-win-test` 会话，在任务计划程序中右键 **Herdr Server > 运行**，确认状态为 **正在运行**（上次运行结果 `0x41301` / `267009` 表示仍在运行，属正常），然后在 PowerShell 检查：

```powershell
Get-Service sshd | Select-Object Name, Status, StartType
herdr --session heeler-win-test status server --json
```

预期 `sshd` 为 `Running`/`Automatic`，Herdr 返回 `running: true` 和 `session: "heeler-win-test"`，随后从 Heeler 重连确认。

**重启后验证：** 重启 Windows，在登录桌面之前先从 Heeler 连接确认会话正常加载，登录后再重复上述检查。

</details>

最后核对于 2026-12-28，核对依据为原生 Windows 上的 Herdr TUI、Herdr Core 与 Rex。
