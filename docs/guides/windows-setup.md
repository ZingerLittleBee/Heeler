# Windows setup

Set up OpenSSH on Windows 11 and connect Heeler manually to native [Herdr TUI](herdr-tui.md), [Herdr Core](herdr-core.md#native-windows), or [Rex](rex.md).

Native Windows Hosts are added over SSH (QR pairing is unavailable), and Tmux is not supported on native Windows (run Tmux inside WSL over SSH instead).

## Before you start

- [Heeler](https://apps.apple.com/app/id6797263135) 0.1.31+ recommended (0.1.31+ adds Codex, Antigravity CLI, OpenCode, and Droid to Chat on Herdr Core and Rex, and OpenCode and Droid on Herdr TUI; 0.1.25+ adds Chat on native Windows Herdr TUI; 0.1.24+ adds native Windows Rex).
- Windows 11 with administrator access to enable OpenSSH Server and firewall rules.
- Use the same Windows account for SSH login, your backend, coding agents, and any startup task.
- One supported backend: **Herdr TUI** 0.9.3+, **Herdr Core** (Herdr Desktop or standalone `herdr-core.exe`), or **Rex** (`rex.exe` on `PATH`).

## 1. Enable SSH

**Run on: Windows**

Open PowerShell **as Administrator**, install OpenSSH Server if missing, and enable automatic startup:

```powershell
Get-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
# If State is NotPresent:
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0

Set-Service sshd -StartupType Automatic
Start-Service sshd
Get-Service sshd
```

Expect `sshd` to show `Running` ([Microsoft's OpenSSH guide](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_install_firstuse)).

If your network is marked `Public` and blocks port 22, expand the firewall script below.

<details>
<summary>Allow SSH on Public networks through Windows Firewall</summary>

In the same administrator PowerShell window, inspect the network profile and existing rule:

```powershell
Get-NetConnectionProfile
Get-NetFirewallRule -Name OpenSSH-Server-In-TCP -ErrorAction SilentlyContinue |
    Select-Object Name, Enabled, Profile
```

A rule limited to `Private` blocks SSH on a `Public` network. Allow TCP 22 from the local subnet on both Private and Public profiles:

```powershell
if (-not (Get-NetFirewallRule -Name Heeler-SSH-LocalSubnet -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name Heeler-SSH-LocalSubnet `
        -DisplayName 'Heeler SSH (local subnet)' `
        -Direction Inbound -Action Allow -Protocol TCP -LocalPort 22 `
        -RemoteAddress LocalSubnet -Profile Private,Public
}
```

For a VPN or Jump Host outside the local subnet, allow its trusted source addresses instead ([Microsoft's firewall reference](https://learn.microsoft.com/en-us/powershell/module/netsecurity/new-netfirewallrule)).

</details>

### Set up Device Key on Windows

Applies to **all** Windows backends (Herdr TUI, Herdr Core, and Rex). If you choose **Device Key** in Heeler instead of a Windows password, Windows OpenSSH uses a different file for administrator accounts:

- **Standard (non-administrator) account:** append Heeler's **Copy authorized_keys Line** to `%USERPROFILE%\.ssh\authorized_keys`.
- **Administrator account:** Windows OpenSSH ignores `%USERPROFILE%\.ssh\authorized_keys` and reads `%ProgramData%\ssh\administrators_authorized_keys` instead. Run in PowerShell **as Administrator**:

```powershell
$HeelerPublicKey = 'PASTE_AUTHORIZED_KEYS_LINE_HERE'
$HeelerKeysPath = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
Add-Content -LiteralPath $HeelerKeysPath -Value $HeelerPublicKey -Encoding ascii
icacls.exe $HeelerKeysPath /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F'
```

`icacls.exe` restricts access strictly to **Administrators** and **SYSTEM**, which `sshd` requires ([Microsoft's key-management guide](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_keymanagement)).

## 2. Install and start your backend

**Run on: Windows**

Heeler never starts a Windows backend automatically; start your backend under the same SSH account.

- **Herdr TUI (0.9.3+):** In a normal (non-administrator) PowerShell window, install and verify:

  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "irm https://herdr.dev/install.ps1 | iex"
  ```

  In a new PowerShell window, confirm `herdr --version` (0.9.3+) and `herdr remote-api-bridge --check` (`herdr-api-bridge-v1`), then start a named session (and check with `herdr session list --json`):

  ```powershell
  herdr --session heeler-win-test
  ```

  See [Start Herdr TUI automatically at boot](#start-herdr-tui-automatically-at-boot) to run it via Task Scheduler.
- **Herdr Core (Herdr Desktop):** Install from [herdr.dev/download](https://herdr.dev/download/) or [herdr.dev/core](https://herdr.dev/core/) (`%LOCALAPPDATA%\Programs\herdr-core\herdr-core.exe`). Open the desktop app or start `herdr-core` in a non-administrator PowerShell window. See [Native Windows in Connect Herdr Core](herdr-core.md#native-windows).
- **Rex:** Install from the [Rex docs](https://www.superlogical.com/rex/docs/linux/installation) or WinGet (`rex.exe` on `PATH`), then open the Rex app or run `rex server start`. See [Connect Rex](rex.md).
- **Tmux:** Not supported on native Windows; run Tmux inside WSL over SSH and follow [Connect Tmux](tmux.md).

## 3. Connect from Heeler

On Windows, check your username, IPv4 address, and Ed25519 host-key fingerprint:

```powershell
whoami
ipconfig
ssh-keygen -lf "$env:ProgramData\ssh\ssh_host_ed25519_key.pub"
```

In Heeler, open **Hosts**, tap **+** (or **Add Manually**), choose **SSH**, and fill in:

| Field | Value |
| --- | --- |
| Address | The Windows IPv4, overlay network, or VPN address |
| User | The Windows username (after the computer name in `whoami`) |
| Port (in More Options) | `22` (unless changed) |
| Authentication | `Password` (Windows account password, not Windows Hello PIN) or `Device Key` |

Tap **Connect**, verify the fingerprint before tapping **Trust and Continue**, and keep your running backend(s) checked (**Herdr TUI · heeler-win-test**, **Herdr Core**, or **Rex**). For a named **Herdr Core** session, add the Host, open it, tap **Add by Name…**, choose **Herdr Core**, type the name, and tap **Turn On**.

**It worked if** the connection checks pass, the Host's row shows a green Server tag, and Console shows its Terminals and Agents.

## Supported features and further checks

On native Windows, all three backends connect over SSH `exec` (no `direct-streamlocal` Unix socket forwarding), and none run the Heeler plugin or Host Helper:

| Feature | Herdr TUI (0.9.3+) | Herdr Core | Rex | Tmux |
| --- | --- | --- | --- | --- |
| **Native Windows support** | Yes | Yes | Yes | No (use WSL over SSH) |
| **Live Agents & Terminals** | Yes | Yes | Yes | N/A |
| **Chat programs** | **8:** Claude Code, Codex, Grok Build, Pi, Oh My Pi, Antigravity CLI (SFTP, Heeler 0.1.25+); OpenCode, Droid (Windows PowerShell, Heeler 0.1.31+) | **8:** Claude Code, Grok Build, Pi, Oh My Pi; Codex, Antigravity CLI, OpenCode, Droid (Heeler 0.1.31+) | **8:** Claude Code, Grok Build, Pi, Oh My Pi; Codex, Antigravity CLI, OpenCode, Droid (Heeler 0.1.31+) | N/A |
| **Files browser** | No | Yes | Yes | N/A |
| **Worktrees** | Yes | No | No | N/A |
| **Composer uploads (Add Image / Add File)** | Yes (SFTP to `AppData\Local\Temp`, 16 MiB images / 64 MiB files) | Yes (`terminal.put`, 8 MiB images and files) | Yes (SFTP to `AppData\Local\Temp`, 16 MiB images / 64 MiB files) | N/A |
| **Pi / Oh My Pi Chat extension** | Via Herdr integration | In-app **Add Heeler's Extension…** sheet | In-app **Add Heeler's Extension…** sheet | N/A |
| **OpenCode Chat plugin** | Via Herdr integration | In-app **Let Chat Follow OpenCode…** sheet (not needed when started from **New Agent** with OpenCode 2.1 or later) | In-app **Let Chat Follow OpenCode…** sheet | N/A |
| **Voice Input** | Yes | Yes | Yes | N/A |
| **QR pairing, Plugin / Host Helper, Notifications, Live Activity, Usage, Port Preview, Changes, Skills, Resume / Choose a Conversation** | Not available on Windows | Not available on Windows | Not available on Windows | N/A |

For backend-specific usage and troubleshooting, see [Connect Herdr TUI](herdr-tui.md), [Native Windows in Connect Herdr Core](herdr-core.md#native-windows), and [Connect Rex](rex.md).

## Start Herdr TUI automatically at boot

For **Herdr TUI** on Windows, create a Task Scheduler task running `herdr --session <name> server` at startup under your SSH account so the headless server starts before desktop login.

<details>
<summary>Task Scheduler settings and reboot verification steps</summary>

Find the full `herdr.exe` path and your account's home directory in a normal PowerShell window:

```powershell
$HeelerHerdrExe = Join-Path $env:LOCALAPPDATA 'Programs\Herdr\bin\herdr.exe'
if (-not (Test-Path -LiteralPath $HeelerHerdrExe)) {
    $HeelerHerdrExe = (Get-Command herdr.exe).Source
}
$HeelerHerdrExe
$env:USERPROFILE
```

Copy the printed paths (not the PowerShell expressions). Open **Task Scheduler as Administrator**, select **Create Task**, and configure:

| Tab | Setting |
| --- | --- |
| General | Name: `Herdr Server`. Run as the Windows account used by Heeler. |
| General | Select **Run whether user is logged on or not**. Clear **Do not store password**. Leave **Run with highest privileges** cleared. |
| Triggers | **At startup**, optionally delayed by 30 seconds. |
| Actions | **Start a program**. Program: full `herdr.exe` path printed above. Arguments: `--session heeler-win-test server`. Start in: home directory printed above. |
| Conditions | Clear AC-power-only and stop-on-battery options if the server should run on battery. |
| Settings | Clear **Stop the task if it runs longer than**. Choose **Do not start a new instance** if already running. |

Enter your Windows account password when saving (re-save if the password changes; never run under SYSTEM). See [Herdr's CLI reference](https://herdr.dev/docs/cli-reference/#server) and Microsoft's [task login types](https://learn.microsoft.com/en-us/windows/win32/taskschd/principal-logontype) and [72-hour execution limit](https://learn.microsoft.com/en-us/windows/win32/taskschd/tasksettings-executiontimelimit). From Herdr 0.9.4, an elevated server accepts only administrator terminals unless started with `--allow-unelevated-clients` or `[server] allow_unelevated_clients = true`.

**Verify the saved task:** Stop any running `heeler-win-test` session first (`herdr session list --json`), right-click **Herdr Server > Run** in Task Scheduler, confirm **Running** (`Last Run Result` `0x41301` / `267009` is normal for a running server), and check in PowerShell:

```powershell
Get-Service sshd | Select-Object Name, Status, StartType
herdr --session heeler-win-test status server --json
```

Expect `sshd` `Running`/`Automatic` and `running: true`, `session: "heeler-win-test"`, then reconnect from Heeler.

**Verify after a reboot:** Restart Windows and connect from Heeler before logging in to the Windows desktop, then log in and repeat the checks above.

</details>

Last checked on 2026-12-28 against native Windows Herdr TUI, Herdr Core, and Rex.
