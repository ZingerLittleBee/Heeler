# Windows setup

Set up OpenSSH on Windows 11 and connect Heeler manually to native [Herdr TUI](herdr-tui.md), [Herdr Core](herdr-core.md#native-windows), or [Rex](rex.md) for live Agents, terminals, and Chat. Native Windows Hosts are added over SSH (QR pairing is not available), and Tmux is not supported on native Windows (run Tmux inside WSL over SSH instead).

> [!NOTE]
> Complete [step 1](#1-enable-ssh) (including [Set up Device Key on Windows](#set-up-device-key-on-windows) if you use key sign-in), then follow the subsection for your backend in [step 2](#2-install-and-start-your-backend) and [step 3](#3-connect-from-heeler). See the [Windows backend capability matrix](#supported-features-and-further-checks) below to compare what each backend supports on Windows.

## Before you start

- [Heeler](https://apps.apple.com/app/id6797263135) 0.1.25 or newer recommended on your iPhone or iPad (0.1.25+ adds 7-program Chat on native Windows Herdr TUI; 0.1.24+ adds native Windows Rex).
- Windows 11 with administrator access to enable OpenSSH Server and firewall rules.
- Use the same Windows account for SSH login, your backend, coding agents, and any startup task.
- One of the supported Windows backends: **Herdr TUI** 0.9.3 or newer, **Herdr Core** (Herdr Desktop or standalone `herdr-core.exe`), or **Rex** (`rex.exe` on `PATH`).

## 1. Enable SSH

**Run on: Windows**

Open PowerShell **as Administrator** and check whether OpenSSH Server is installed:

```powershell
Get-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
```

If its state is `NotPresent`, install it:

```powershell
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
```

Start SSH now and enable automatic startup after a reboot:

```powershell
Set-Service sshd -StartupType Automatic
Start-Service sshd
Get-Service sshd
```

The service should show `Running`. See [Microsoft's OpenSSH installation guide](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_install_firstuse).

### Allow SSH through the firewall

In the same administrator window, inspect the current network profile and the rule installed by OpenSSH:

```powershell
Get-NetConnectionProfile
Get-NetFirewallRule -Name OpenSSH-Server-In-TCP -ErrorAction SilentlyContinue |
    Select-Object Name, Enabled, Profile
```

A rule limited to `Private` does not permit SSH on a network marked `Public`. If SSH is blocked on your local network, add an inbound rule for TCP 22 from the local subnet:

```powershell
if (-not (Get-NetFirewallRule -Name Heeler-SSH-LocalSubnet -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name Heeler-SSH-LocalSubnet `
        -DisplayName 'Heeler SSH (local subnet)' `
        -Direction Inbound -Action Allow -Protocol TCP -LocalPort 22 `
        -RemoteAddress LocalSubnet -Profile Private,Public
}
```

This rule covers local-subnet connections on Private and Public networks. Review other SSH allow rules if you want all SSH access limited to that scope. For a VPN or Jump Host outside the local subnet, allow its trusted source addresses instead. See [Microsoft's firewall rule reference](https://learn.microsoft.com/en-us/powershell/module/netsecurity/new-netfirewallrule).

### Set up Device Key on Windows

Applies to **all** Windows backends (Herdr TUI, Herdr Core, and Rex). If you choose **Device Key** in Heeler instead of a Windows password, Windows OpenSSH reads a **different** authorized-keys file depending on whether your Windows account is in the **Administrators** group:

- **Standard (non-administrator) account:** append the public-key line from Heeler (**Copy authorized_keys Line**) to `%USERPROFILE%\.ssh\authorized_keys`.
- **Administrator account:** Windows OpenSSH ignores `%USERPROFILE%\.ssh\authorized_keys` by default and reads `%ProgramData%\ssh\administrators_authorized_keys` instead. Run the following in PowerShell **as Administrator**, replacing the placeholder with the full line copied from Heeler:

```powershell
$HeelerPublicKey = 'PASTE_AUTHORIZED_KEYS_LINE_HERE'
$HeelerKeysPath = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
Add-Content -LiteralPath $HeelerKeysPath -Value $HeelerPublicKey -Encoding ascii
icacls.exe $HeelerKeysPath /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F'
```

The `icacls.exe` command restricts permissions strictly to **Administrators** and **SYSTEM**, which `sshd` requires before accepting the file. See [Microsoft's key-management guide](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_keymanagement) for details.

## 2. Install and start your backend

**Run on: Windows**

Heeler never starts a Windows backend automatically; install and start the backend you want under the same Windows account you will use for SSH. You can run more than one on the same machine, and each appears as its own Server on that Host in Heeler.

### Herdr TUI

Open a normal (non-administrator) PowerShell window as your SSH account and install Herdr TUI with its official Windows installer:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "irm https://herdr.dev/install.ps1 | iex"
```

Open a new PowerShell window so it picks up the updated `PATH`, then check:

```powershell
herdr --version
herdr remote-api-bridge --check
```

Expect Herdr 0.9.3 or newer and the bridge marker `herdr-api-bridge-v1`. See [Herdr's native Windows guide](https://herdr.dev/docs/windows-beta/).

Start a named session (the examples below use `heeler-win-test`; replace it consistently if you choose another name) in a normal native Windows terminal, not one opened as Administrator:

```powershell
herdr --session heeler-win-test
```

This initializes a Workspace and shell pane. Start your coding agent inside that session from its project directory; you can detach the client and the session keeps running. In another PowerShell window, confirm the session is running:

```powershell
herdr session list --json
```

To start this session automatically at boot, see [Start Herdr TUI automatically at boot](#start-herdr-tui-automatically-at-boot).

### Herdr Core (Herdr Desktop)

Install the Herdr desktop app from [herdr.dev/download](https://herdr.dev/download/) or standalone Herdr Core from [herdr.dev/core](https://herdr.dev/core/).

- Heeler looks for `%LOCALAPPDATA%\Programs\herdr-core\herdr-core.exe` and connects over SSH through `herdr-core connect` to its Windows named pipe.
- Open the Herdr desktop app, or start `herdr-core` in a non-administrator PowerShell window in your desktop session using the command shown on the Server's page.
- See [Native Windows in Connect Herdr Core](herdr-core.md#native-windows) for Herdr Core specifics (including PowerShell profile behavior and named sessions).

### Rex

Install Rex from the [Rex documentation](https://www.superlogical.com/rex/docs/linux/installation) or via WinGet, making sure `rex.exe` is on your SSH account's `PATH` (WinGet adds it automatically).

- Start the Rex app or run `rex server start` under your login account before connecting.
- Heeler reaches Rex's Windows named pipe through Rex's own stdio bridge (`rex __internal dial-stdio --autostart=false`), which never starts a server.
- See [Connect Rex](rex.md) for Rex terminal sizing, Chat, and Pi / Oh My Pi extension setup.

### Tmux

Tmux is not supported on native Windows. To use Tmux on a Windows machine, run Tmux inside WSL with an SSH server reachable from your iPhone or iPad, and follow [Connect Tmux](tmux.md).

## 3. Connect from Heeler

On Windows, find your account name and reachable network address:

```powershell
whoami
ipconfig
```

For a local account, use the username shown after the computer name in `whoami`. Use the IPv4 address of the active network adapter (or your overlay network / VPN address).

In Heeler, open **Hosts**, tap **+** (or **Add Manually** when empty), and fill in the first step:

| Field | Value |
| --- | --- |
| Address | The Windows address reachable from your phone |
| User | The Windows account running your backend |
| Port (in More Options) | `22`, unless you configured a different SSH port |
| Authentication | `Password` or `Device Key` |
| Password (if using Password) | The Windows account password, rather than its Windows Hello PIN |

If you pick **Device Key**, copy the key line into the authorized-keys file from [Set up Device Key on Windows](#set-up-device-key-on-windows) before tapping **Connect**.

Tap **Connect**. Before tapping **Trust and Continue**, compare Heeler's SSH host key fingerprint with the matching public host key on Windows. For Ed25519:

```powershell
ssh-keygen -lf "$env:ProgramData\ssh\ssh_host_ed25519_key.pub"
```

On the **Servers** step, keep the running backend(s) you want checked (**Herdr TUI · heeler-win-test**, **Herdr Core**, or **Rex**) and add the Host. For a named **Herdr Core** session on Windows, add the Host, open it, tap **Add by Name…**, choose **Herdr Core**, type the session name, and tap **Turn On**.

**It worked if** the connection checks pass, the Host's row shows a green tag for your backend, and Console shows its Terminals and Agents.

You can also sanity-check SSH from another device:

```sh
ssh <username>@<windows-address> "herdr --version"        # Herdr TUI
ssh <username>@<windows-address> "rex --version"          # Rex
```

## Supported features and further checks

On native Windows, all three supported backends connect over SSH `exec` (no `direct-streamlocal` Unix socket forwarding), and none can run the Heeler plugin or Host Helper. The table below compares what each backend supports on native Windows:

| Feature | Herdr TUI (0.9.3+) | Herdr Core | Rex | Tmux |
| --- | --- | --- | --- | --- |
| **Native Windows support** | Yes | Yes | Yes | No (use WSL over SSH) |
| **Live Agents & Terminals** | Yes | Yes | Yes | N/A |
| **Chat programs** | **7:** Claude Code, Codex, Grok Build, Pi, Oh My Pi, Antigravity CLI, Droid (reads conversation files over SFTP, Heeler 0.1.25+) | **4:** Claude Code, Grok Build, Pi, Oh My Pi | **4:** Claude Code, Grok Build, Pi, Oh My Pi | N/A |
| **Files browser** | No | Yes | Yes | N/A |
| **Worktrees** | Yes | No | No | N/A |
| **Composer uploads (Add Image / Add File)** | Yes (SFTP to `AppData\Local\Temp`, up to 16 MiB images / 64 MiB files) | Yes (`terminal.put`, up to 8 MiB images and files) | Yes (SFTP to `AppData\Local\Temp`, up to 16 MiB images / 64 MiB files) | N/A |
| **Pi / Oh My Pi Chat extension** | Via Herdr integration | In-app **Add Heeler's Extension…** sheet | In-app **Add Heeler's Extension…** sheet | N/A |
| **Voice Input** | Yes | Yes | Yes | N/A |
| **QR pairing, Plugin / Host Helper, Notifications, Live Activity, Usage, Port Preview, Changes, Skills, Resume / Choose a Conversation** | Not available on Windows | Not available on Windows | Not available on Windows | N/A |

Keep your backend running before connecting; Heeler never starts a Windows backend automatically. For backend-specific usage and troubleshooting, see [Connect Herdr TUI](herdr-tui.md), [Native Windows in Connect Herdr Core](herdr-core.md#native-windows), and [Connect Rex](rex.md).

## Start Herdr TUI automatically at boot

If you use **Herdr TUI** on Windows, you can use Task Scheduler to run its headless server under the same Windows account as SSH:

```powershell
herdr --session heeler-win-test server
```

The `server` command is intended for supervised or service-style setups. See [Herdr's CLI reference](https://herdr.dev/docs/cli-reference/#server).

Find the full executable path and the account's home directory in a normal PowerShell window:

```powershell
$HeelerHerdrExe = Join-Path $env:LOCALAPPDATA 'Programs\Herdr\bin\herdr.exe'
if (-not (Test-Path -LiteralPath $HeelerHerdrExe)) {
    $HeelerHerdrExe = (Get-Command herdr.exe).Source
}
$HeelerHerdrExe
$env:USERPROFILE
```

Use the stable path if it exists. Otherwise, use the path returned by `Get-Command` and update the task after upgrading Herdr. Copy the paths printed above into Task Scheduler, rather than the PowerShell expressions.

Open **Task Scheduler as Administrator**, select **Create Task**, and use:

| Tab | Setting |
| --- | --- |
| General | Name: `Herdr Server`. Run as the Windows account used by Heeler. |
| General | Select **Run whether user is logged on or not**. Clear **Do not store password**. Leave **Run with highest privileges** cleared. |
| Triggers | **At startup**, optionally delayed by 30 seconds. |
| Actions | **Start a program**. Program: the full `herdr.exe` path printed above. |
| Actions | Arguments: `--session heeler-win-test server`. Start in: the home directory printed above. |
| Conditions | Clear the AC-power-only and stop-on-battery options if the server should run on battery. |
| Settings | Clear **Stop the task if it runs longer than**. Choose **Do not start a new instance** when it is already running. |

Enter the Windows account password in the Windows dialog when saving. This allows the task to run before desktop login with that account's profile and network access. If the account password changes, save the task again with the new password. Running under SYSTEM would use a different account and configuration directory. Microsoft documents the [task login types](https://learn.microsoft.com/en-us/windows/win32/taskschd/principal-logontype) and the [default 72-hour execution limit](https://learn.microsoft.com/en-us/windows/win32/taskschd/tasksettings-executiontimelimit).

From Herdr 0.9.4, an elevated server, one started with highest privileges or from a terminal opened as Administrator, accepts only administrator terminals. To let normal terminals in, start it with `--allow-unelevated-clients` or set `[server] allow_unelevated_clients = true` in Herdr's config.

### Verify the saved task

First check `herdr session list --json`. If `heeler-win-test` is already running, wait until its agents can be stopped, then stop that session before testing the task. Herdr rejects a second server for the same session.

In Task Scheduler, right-click **Herdr Server** and select **Run**. Confirm that its status is **Running**, then run these checks in PowerShell under the SSH account:

```powershell
Get-Service sshd | Select-Object Name, Status, StartType
herdr --session heeler-win-test status server --json
```

Expect `sshd` to show `Running` and `Automatic`. The Herdr response should contain `running: true` and `session: "heeler-win-test"`.

The task stays **Running** while serving the session. A **Last Run Result** of `0x41301` (`267009`) means it is still running; this is normal for a long-running server. See [Microsoft's task status codes](https://learn.microsoft.com/en-us/windows/win32/taskschd/task-scheduler-error-and-success-constants).

Reconnect from Heeler and confirm that the named session loads.

### Verify after a reboot

Restart Windows when your agents can be stopped. Before logging in to the Windows desktop, connect from Heeler and check that the named session loads. After logging in, repeat the service and API checks above and confirm that the task is **Running**. A successful manual run does not verify startup after a reboot.

Last checked on 2026-12-27 against native Windows Herdr TUI, Herdr Core, and Rex.
