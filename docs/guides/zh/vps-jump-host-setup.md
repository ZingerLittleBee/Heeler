<!-- Translated from docs/guides/vps-jump-host-setup.md at bf43cef5b -->
# 通过 VPS 配置远程访问

当你的 Host 位于 NAT 之后、Heeler 无法直接连接时，请按本指南配置反向隧道访问。下方命令以 macOS（使用 `launchd`）为例；Linux 主机请用 OpenSSH 和 `systemd` 服务替代步骤 1 与步骤 12。Windows 主机请参见 [Windows 配置](windows-setup.md)。

配置完成后的连接路径如下：

```text
iPhone -> VPS public SSH port -> VPS 127.0.0.1:2222 -> Mac SSH port 22
```

VPS 仅对外暴露常规的 SSH 服务端口；`2222` 端口始终绑定在 VPS 的本地回环接口（Loopback）上，绝不会在公网防火墙中开放。

关于架构原理、威胁边界、密钥轮换以及完整的迁移操作手册，请参阅 [VPS Jump Host 与反向隧道部署参考](vps-jump-host.md)。

## 开始之前

你需要：

- 一台安装了 Heeler 的 iPhone 或 iPad；
- 一台已准备好 SSH 与后端的 Mac 或 Linux Host：参见[准备 Host](add-a-host-manually.md#准备-host)；
- 一台处于维护周期内的 Debian 或 Ubuntu VPS、管理员权限以及应急恢复通道（例如云厂商网页控制台）；
- VPS 的公网 IP 地址与 SSH 服务端口（通常为 `22`）。

在受限账户全部通过验证之前，请不要关闭当前的 VPS 管理员会话。

先确定以下占位符的实际值，并在运行任何命令前替换：

| 占位符 | 示例 | 含义 |
|---|---|---|
| `VPS_PUBLIC_IP` | `203.0.113.10` | VPS 公网地址 |
| `VPS_SSH_PORT` | `22` | VPS 公网 SSH 端口 |
| `VPS_NAME` | `work-vps` | 本地简短别名 |
| `MAC_USER` | `alice` | macOS 登录账户名 |
| `TUNNEL_PORT` | `2222` | VPS 上映射给这台 Mac 的本地回环端口 |

如果多台 Mac 共用同一台 VPS，请为每台 Mac 分配不同的 `TUNNEL_PORT`。

## 步骤 1：在 Mac 上开启远程登录

**运行位置：macOS**

打开 **System Settings > General > Sharing > Remote Login**，开启远程登录并仅允许 Heeler 使用的 Mac 账户访问。本方案不需要完全磁盘访问权限（Full Disk Access）。

确认本机 SSH 监听正常：

```bash
nc -z 127.0.0.1 22 && echo 'Mac SSH is reachable'
```

预期：

```text
Mac SSH is reachable
```

请确认此命令成功后再继续下一步。

## 步骤 2：创建专用隧道密钥

**运行位置：macOS**

该密钥专用于保持反向隧道常驻，切勿复用于管理员登录或交互式登录。

```bash
ssh-keygen \
  -t ed25519 \
  -a 100 \
  -N '' \
  -f ~/.ssh/VPS_NAME-tunnel \
  -C VPS_NAME-tunnel
```

查看公钥内容与指纹：

```bash
cat ~/.ssh/VPS_NAME-tunnel.pub
ssh-keygen -lf ~/.ssh/VPS_NAME-tunnel.pub
```

复制 `.pub` 公钥行（`ssh-ed25519 ...`）。切勿复制或上传不带 `.pub` 后缀的私钥文件。

## 步骤 3：复制 Heeler 的 Device Key

**运行位置：iOS**

在 Heeler 中打开 **Hosts** 并轻点 **+**，在 **Authentication** 下保持选中 **Device Key**（设备密钥），轻点 **Copy authorized_keys Line** 复制公钥行。格式形如：

```text
ssh-ed25519 AAAA... heeler
```

私钥保存在 iOS 钥匙串中。将该公钥行记为 `DEVICE_PUBLIC_KEY`，稍后需要同时授权在 VPS 的 Jump 账户和 Mac 登录账户上。

## 步骤 4：在 Mac 上授权 Device Key

**运行位置：macOS**

将 `DEVICE_PUBLIC_KEY` 替换为从 Heeler 复制的完整公钥行：

```bash
DEVICE_KEY='DEVICE_PUBLIC_KEY'
DEVICE_ENTRY="no-agent-forwarding,no-X11-forwarding,no-user-rc $DEVICE_KEY"

mkdir -p ~/.ssh
chmod 700 ~/.ssh
grep -qxF "$DEVICE_ENTRY" ~/.ssh/authorized_keys 2>/dev/null \
  || printf '%s\n' "$DEVICE_ENTRY" >> ~/.ssh/authorized_keys
chmod 600 ~/.ssh/authorized_keys
```

> [!IMPORTANT]
> 切勿在此处添加 `no-port-forwarding`。OpenSSH 会将该限制同时作用于 TCP 与 Unix 域套接字转发，导致即使 SSH 登录成功，Herdr TUI、Herdr Core 和 Rex 也会无法连接套接字。

检查点：

```bash
grep -F "$DEVICE_KEY" ~/.ssh/authorized_keys
```

该命令应当输出一行匹配的授权公钥。

## 步骤 5：在 VPS 上创建受限账户

**运行位置：VPS**

```bash
id -u herdr-tunnel >/dev/null 2>&1 \
  || sudo adduser --disabled-password --gecos '' herdr-tunnel

id -u herdr-jump >/dev/null 2>&1 \
  || sudo adduser --disabled-password --gecos '' herdr-jump

sudo install -d -m 700 -o herdr-tunnel -g herdr-tunnel /home/herdr-tunnel/.ssh
sudo install -d -m 700 -o herdr-jump -g herdr-jump /home/herdr-jump/.ssh
```

如果任一账户已存在，请用 `getent passwd herdr-tunnel herdr-jump` 检查其状态，不要盲目重建。

## 步骤 6：在 VPS 上安装受限公钥

**运行位置：VPS**

追加 Mac 的隧道公钥（将 `TUNNEL_PUBLIC_KEY` 替换为 `~/.ssh/VPS_NAME-tunnel.pub` 的完整内容；若使用其他端口请修改 `2222`）：

```bash
TUNNEL_PORT='2222'
TUNNEL_KEY='TUNNEL_PUBLIC_KEY'
TUNNEL_ENTRY="restrict,port-forwarding,permitlisten=\"127.0.0.1:${TUNNEL_PORT}\" $TUNNEL_KEY"

sudo grep -qxF "$TUNNEL_ENTRY" /home/herdr-tunnel/.ssh/authorized_keys 2>/dev/null \
  || printf '%s\n' "$TUNNEL_ENTRY" \
  | sudo tee -a /home/herdr-tunnel/.ssh/authorized_keys >/dev/null
```

接着追加 Heeler 的 Device Key（替换 `DEVICE_PUBLIC_KEY`，按需修改 `2222`）：

```bash
TUNNEL_PORT='2222'
DEVICE_KEY='DEVICE_PUBLIC_KEY'
DEVICE_ENTRY="restrict,port-forwarding,permitopen=\"127.0.0.1:${TUNNEL_PORT}\" $DEVICE_KEY"

sudo grep -qxF "$DEVICE_ENTRY" /home/herdr-jump/.ssh/authorized_keys 2>/dev/null \
  || printf '%s\n' "$DEVICE_ENTRY" \
  | sudo tee -a /home/herdr-jump/.ssh/authorized_keys >/dev/null
```

如果同一个 Device Key 需要连接这台 VPS 上的多台 Mac，请在 `/home/herdr-jump/.ssh/authorized_keys` 中该公钥行上列出所有 Mac 的端口（例如 `restrict,port-forwarding,permitopen="127.0.0.1:2222",permitopen="127.0.0.1:2223" DEVICE_PUBLIC_KEY`）。

设置属主与权限，并检查两个文件的内容：

```bash
sudo chown -R herdr-tunnel:herdr-tunnel /home/herdr-tunnel/.ssh
sudo chmod 700 /home/herdr-tunnel/.ssh
sudo chmod 600 /home/herdr-tunnel/.ssh/authorized_keys

sudo chown -R herdr-jump:herdr-jump /home/herdr-jump/.ssh
sudo chmod 700 /home/herdr-jump/.ssh
sudo chmod 600 /home/herdr-jump/.ssh/authorized_keys

sudo cat /home/herdr-tunnel/.ssh/authorized_keys
sudo cat /home/herdr-jump/.ssh/authorized_keys
```

确认隧道公钥行包含 `permitlisten="127.0.0.1:TUNNEL_PORT"`，Device Key 行包含 `permitopen="127.0.0.1:TUNNEL_PORT"`，且两个文件中均不包含私钥。

## 步骤 7：在 OpenSSH 中限制两个 VPS 账户

**运行位置：VPS**

确认主 SSH 配置文件启用了 `sshd_config.d` 目录包含：

```bash
grep -nE '^[[:space:]]*Include[[:space:]]+.*/sshd_config\.d/' /etc/ssh/sshd_config
```

如果没有匹配行，请先停下来查阅当前 VPS 发行版如何加载 `sshd_config` 片段配置。

创建 `/etc/ssh/sshd_config.d/60-herdr-forwarding.conf`：

```bash
sudoedit /etc/ssh/sshd_config.d/60-herdr-forwarding.conf
```

写入以下内容，并将两处 `TUNNEL_PORT` 替换为实际端口号：

```sshconfig
# Restrict the persistent reverse-tunnel account.
Match User herdr-tunnel
    AuthenticationMethods publickey
    PubkeyAuthentication yes
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AllowTcpForwarding remote
    AllowStreamLocalForwarding no
    PermitListen 127.0.0.1:TUNNEL_PORT
    PermitOpen none
    GatewayPorts no
    PermitTTY no
    PermitTunnel no
    PermitUserRC no
    X11Forwarding no
    AllowAgentForwarding no
    MaxSessions 0

# Restrict the external Jump Host account.
Match User herdr-jump
    AuthenticationMethods publickey
    PubkeyAuthentication yes
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AllowTcpForwarding local
    AllowStreamLocalForwarding no
    PermitListen none
    PermitOpen 127.0.0.1:TUNNEL_PORT
    GatewayPorts no
    PermitTTY no
    PermitTunnel no
    PermitUserRC no
    X11Forwarding no
    AllowAgentForwarding no
    MaxSessions 0

Match all
```

如果多台 Mac 共用这台 VPS，请在 `PermitListen` 和 `PermitOpen` 中用空格分隔列出所有 Mac 的回环端口（例如 `PermitListen 127.0.0.1:2222 127.0.0.1:2223` 与 `PermitOpen 127.0.0.1:2222 127.0.0.1:2223`）。每条公钥的 `authorized_keys` 限制仍会将其锁定在各自的端口上。

校验语法、核对生效限制并重载服务：

```bash
sudo /usr/sbin/sshd -t

sudo /usr/sbin/sshd -T -C user=herdr-tunnel,host=localhost,addr=127.0.0.1 \
  | grep -E 'allowtcpforwarding|permitlisten|permitopen|gatewayports|maxsessions'

sudo /usr/sbin/sshd -T -C user=herdr-jump,host=localhost,addr=127.0.0.1 \
  | grep -E 'allowtcpforwarding|permitlisten|permitopen|gatewayports|maxsessions'

sudo systemctl reload ssh
```

如果 `sshd -t` 报任何错误，切勿重载服务。部分发行版的服务名为 `sshd`。关闭当前管理员连接前，请先新开第二个管理员连接确认可正常登录。

## 步骤 8：配置 VPS 防火墙

**运行位置：VPS 云控制台与 VPS**

仅对 `VPS_SSH_PORT` 放行入站 TCP 流量，切勿为 `TUNNEL_PORT` 创建公网放行规则。

查看主机防火墙状态，不要盲目启用或覆盖现有规则：

```bash
sudo ufw status verbose
sudo nft list ruleset
```

所需结果为：

```text
Public: VPS_SSH_PORT
Private loopback only: TUNNEL_PORT
```

如果 VPS 上已承载其他服务，请保留其原有的放行规则。

## 步骤 9：核验并信任 VPS 主机密钥

**先运行于：VPS**

```bash
sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

通过云厂商控制台或受信任的管理员会话记下 SHA-256 指纹。

**接着运行于：macOS**

获取 VPS 主机密钥并打印其指纹：

```bash
KEY="$(ssh-keyscan -T 10 -t ed25519 -p VPS_SSH_PORT VPS_PUBLIC_IP 2>/dev/null)"
printf '%s\n' "$KEY" | ssh-keygen -lf -
```

两边的指纹必须完全一致。单独运行 `ssh-keyscan` 只能发现公钥，不能代替身份核验。如果指纹不一致，请立即停止。

确认完全匹配后，将已核验的主机密钥写入 `~/.ssh/known_hosts`（步骤 10 启用了 `StrictHostKeyChecking yes` 与 `BatchMode yes`，不写入将无法连接）：

```bash
mkdir -p ~/.ssh && chmod 700 ~/.ssh
printf '%s\n' "$KEY" >> ~/.ssh/known_hosts
chmod 600 ~/.ssh/known_hosts
```

## 步骤 10：在 Mac 上添加 SSH 隧道别名

**运行位置：macOS**

将以下配置块添加到 `~/.ssh/config`，并替换所有占位符：

```sshconfig
Host VPS_NAME-tunnel
  HostName VPS_PUBLIC_IP
  User herdr-tunnel
  Port VPS_SSH_PORT
  IdentityFile ~/.ssh/VPS_NAME-tunnel
  IdentitiesOnly yes
  BatchMode yes
  ExitOnForwardFailure yes
  ServerAliveInterval 30
  ServerAliveCountMax 3
  StrictHostKeyChecking yes
```

检查解析后的配置值：

```bash
ssh -G VPS_NAME-tunnel \
  | grep -E '^(hostname|user|port|identityfile|stricthostkeychecking) '
```

确认每一项都指向新的 VPS 地址与专用隧道密钥。

## 步骤 11：手动测试反向隧道

**运行位置：macOS**

```bash
ssh -NT \
  -R 127.0.0.1:TUNNEL_PORT:127.0.0.1:22 \
  VPS_NAME-tunnel
```

保持该命令处于运行状态。

**在另一会话中运行于：VPS**

```bash
sudo ss -ltnp | grep ':TUNNEL_PORT'
```

本地地址列应显示：

```text
127.0.0.1:TUNNEL_PORT
```

不应显示：

```text
0.0.0.0:TUNNEL_PORT
[::]:TUNNEL_PORT
```

通过此检查点后，在 Mac 终端按 **Control-C** 停止手动测试隧道。

## 步骤 12：安装常驻 macOS LaunchAgent

**运行位置：macOS**

创建 `~/Library/LaunchAgents/dev.herdr.VPS_NAME-reverse-ssh.plist`，并替换其中的 `MAC_USER`、`VPS_NAME` 和 `TUNNEL_PORT`：

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>dev.herdr.VPS_NAME-reverse-ssh</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/ssh</string>
        <string>-NT</string>
        <string>-R</string>
        <string>127.0.0.1:TUNNEL_PORT:127.0.0.1:22</string>
        <string>VPS_NAME-tunnel</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>ProcessType</key>
    <string>Background</string>
    <key>StandardOutPath</key>
    <string>/Users/MAC_USER/Library/Logs/VPS_NAME-reverse-ssh.log</string>
    <key>StandardErrorPath</key>
    <string>/Users/MAC_USER/Library/Logs/VPS_NAME-reverse-ssh.error.log</string>
</dict>
</plist>
```

校验、加载并检查服务状态与错误日志：

```bash
PLIST=~/Library/LaunchAgents/dev.herdr.VPS_NAME-reverse-ssh.plist
LABEL=dev.herdr.VPS_NAME-reverse-ssh

plutil -lint "$PLIST"
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl kickstart -k "gui/$(id -u)/$LABEL"
launchctl print "gui/$(id -u)/$LABEL"
tail -n 50 ~/Library/Logs/VPS_NAME-reverse-ssh.error.log
```

预期状态：

```text
state = running
```

正常情况下错误日志应为空。该用户级 LaunchAgent 在用户登录后启动（不会在 FileVault 登录前界面运行）。

## 步骤 13：在 Heeler 中添加 Host

**运行位置：iOS**

在 **Hosts** 中轻点 **+**，轻点 **More Options** 填写隧道与 Jump Host 字段，返回后填写第一步的其余内容：

| 字段 | 值 |
|---|---|
| User | `MAC_USER` |
| Address | `127.0.0.1` |
| Port（在 More Options 中） | `TUNNEL_PORT` |
| Jump Host address（在 More Options 中） | `VPS_PUBLIC_IP` |
| Jump Host port（在 More Options 中） | `VPS_SSH_PORT` |
| Jump Host user（在 More Options 中） | `herdr-jump` |
| Authentication | `Device Key` |

在 **More Options** 下，只有填写了 **Jump Host address** 后，Jump Host port 与 Jump Host user 字段才会显示。如果将 **Jump Host user** 留空，Heeler 会复用 Host user，从而被 VPS 拒绝。

轻点 **Connect**。Heeler 会先后分两次独立询问主机密钥确认：先是 VPS Jump Host 的密钥，再是通过反向隧道连上的 Mac 密钥。请分别对照对应系统核对指纹后再轻点 **Trust and Continue**。

在最后一步，保持勾选你要用的 Server（**Herdr TUI**、**Herdr Core**、**Tmux** 或 **Rex**；具名会话会显示为 **Herdr TUI · name** 或 **Herdr Core · name**），按需为 Host 命名并添加。打开该 Host 并轻点某个 Server 确认 **Preflight** 预检通过，确认 Agent 或终端正常加载，并在 **New Terminal** 中运行 `pwd` 验证。

如需将这条 Jump Host 路由与家庭局域网地址或 Overlay Network 组合使用，让 Heeler 自动选择最先连通的路径，参见[通过多条路由访问 Host](host-routes.md)。

## 步骤 14：验证自动重连恢复

**运行位置：macOS**

查找并仅终止受管的隧道进程：

```bash
ps -axo pid=,command= | grep '[s]sh .*VPS_NAME-tunnel'
kill TUNNEL_PROCESS_PID
```

等待几秒后检查 LaunchAgent 状态：

```bash
launchctl print "gui/$(id -u)/dev.herdr.VPS_NAME-reverse-ssh"
```

输出应显示新的 PID 以及 `state = running`。在 Heeler 中，在对应 Server 页面轻点 **Preflight** 旁的 **Run Checks Again**，并确认 Agent 或终端正常加载或 **New Terminal** 可正常工作。

## 步骤 15：加固 Mac 认证配置

**运行位置：macOS（仅在确认 Device Key 可正常连接后执行）**

VPS 的 `root` 用户以及持有获批 Jump Host 密钥的客户端都能通过回环隧道访问 Mac SSH。先在不输入密码的情况下检查当前开放的认证方式：

```bash
ssh \
  -o BatchMode=yes \
  -o PubkeyAuthentication=no \
  -o PreferredAuthentications=none \
  MAC_USER@127.0.0.1 true
```

如果报错信息中列出了 `password` 或 `keyboard-interactive`，建议将 Mac 的 SSH 服务配置改为：

```sshconfig
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
```

请仅在人守在 Mac 旁、且已确认 Device Key 登录正常并备有独立恢复途径时执行此操作，重启“远程登录”前先校验 SSH 配置语法。

## 最终验收清单

正式投入使用前，请核对各项安全边界、LaunchAgent 自动恢复及 Heeler 预检状态。

<details>
<summary>展开验收清单</summary>

- [ ] Mac 已为目标账户开启“远程登录”。
- [ ] Mac 反向隧道使用专用密钥。
- [ ] iOS Device Key 已在 VPS 与 Mac 两端同时获得授权。
- [ ] VPS 使用相互独立的隧道账户与 Jump 账户，且均拒绝 Shell、密码、PTY 及无关转发。
- [ ] 云厂商防火墙仅对外开放 VPS 的 SSH 服务端口。
- [ ] VPS 监听地址严格为 `127.0.0.1:TUNNEL_PORT`。
- [ ] 已分别独立核对 VPS 与 Mac 的主机密钥指纹，且已将 VPS 主机密钥写入 `~/.ssh/known_hosts`。
- [ ] LaunchAgent 状态显示为 `state = running`，且杀掉隧道进程后会自动拉起新 PID。
- [ ] Heeler 预检通过、Agent 或终端正常加载，且可通过 Jump Host 打开 **New Terminal**。

</details>

## 故障排查

如遇 Device Key 被拒、`remote port forwarding failed`、回环监听缺失或主机密钥变更，请按连接边界逐项排查。

<details>
<summary>展开 VPS 跳板机故障排查</summary>

| 现象 | 可能出问题的边界 | 检查项 |
|---|---|---|
| Jump Host 拒绝 Device Key | iOS -> VPS | 检查 `/home/herdr-jump/.ssh/authorized_keys` 中的公钥行 |
| Mac 上报 `Host key verification failed` | Mac -> VPS 隧道 | 核对 VPS 指纹并将已核验的公钥写入 `~/.ssh/known_hosts`（步骤 9） |
| `remote port forwarding failed` | Mac -> VPS 隧道 | 检查是否已有占用该端口的监听进程、`PermitListen`（多 Mac 时是否包含全部端口）及隧道账户公钥 |
| VPS 上看不到 `TUNNEL_PORT` 监听 | Mac -> VPS 隧道 | 检查 LaunchAgent 运行状态与 `VPS_NAME-reverse-ssh.error.log` |
| VPS 显示 `0.0.0.0:TUNNEL_PORT` | VPS 安全策略 | 立即停止隧道；恢复 `GatewayPorts no` 并显式绑定到回环地址 |
| Mac 提示输入密码 | VPS -> Mac | Mac 上未添加该 Device Key，或填错了 Mac 用户名 |
| Mac 主机密钥发生变化 | 内层 SSH 信任 | 先在 Mac 本机核对主机密钥指纹，再决定是否接受 |
| VPS 主机密钥发生变化 | 外层 SSH 信任 | 先通过云厂商控制台核对指纹，再决定是否接受 |
| 应用能连上 Host 但连不上后端 | Host 应用层 | 查看该 Server 未通过的预检项，确认后端已启动，并检查 Mac 的 `authorized_keys` 中未误加 `no-port-forwarding` |

</details>

## 自动化配置更多桌面客户端

如需为其他 Mac 分配独立可吊销密钥来通过该隧道访问，可使用仓库中的两个辅助脚本（`scripts/configure-vps-ssh-client.sh` 与 `scripts/manage-vps-ssh-client.sh`）。

<details>
<summary>展开多 Mac 桌面客户端自动化脚本</summary>

该流程保持双端审批：新客户端在本机生成私钥，管理员在被暴露的目标 Mac 上仅注册该客户端的公钥。

**管理员一次性前置条件（在被暴露的 Mac 上运行）**

确保这台 Mac 能通过 SSH 连接到已完成主机密钥核验的 VPS 管理员目标（如 `vps-admin` 或 `admin@VPS_PUBLIC_IP`），且远端账户为 `root` 或具备免密 `sudo` 权限。

**配置新的 Mac 客户端（在新客户端 Mac 的本仓库检出目录中运行）**

```bash
scripts/configure-vps-ssh-client.sh \
  --profile VPS_NAME \
  --vps-host VPS_PUBLIC_IP \
  --vps-port VPS_SSH_PORT \
  --target-user MAC_USER \
  --jump-user herdr-jump \
  --tunnel-port TUNNEL_PORT
```

该脚本会创建 `~/.ssh/VPS_NAME-client`（提示设置口令；仅无人值守客户端才使用 `--no-passphrase`）、写入受管的 `VPS_NAME-jump` 与 `VPS_NAME-mac` 别名、校验 SSH 配置、打印公钥指纹并仅复制公钥到剪贴板。通过受信任渠道将公钥发给管理员，批准前先核对指纹。

**一次性批准该客户端（在被暴露的 Mac 的本仓库检出目录中运行）**

通过通用剪贴板传输公钥时：

```bash
pbpaste | scripts/manage-vps-ssh-client.sh add \
  --vps-admin VPS_ADMIN_SSH_DESTINATION \
  --jump-user herdr-jump \
  --tunnel-port TUNNEL_PORT
```

或从 `.pub` 文件导入：

```bash
scripts/manage-vps-ssh-client.sh add \
  --vps-admin VPS_ADMIN_SSH_DESTINATION \
  --jump-user herdr-jump \
  --tunnel-port TUNNEL_PORT \
  --public-key-file NEW_CLIENT_PUBLIC_KEY_FILE
```

脚本会先更新 VPS Jump 账户中的仅转发受限条目，再更新目标 Mac 上的受限条目，同时保留无关公钥并设置正确权限。

**连接并验证（在新客户端 Mac 上运行）**

```bash
ssh VPS_NAME-mac
```

首次连接时请分别核对 VPS 与目标 Mac 的主机密钥指纹再接受。

**吊销单个客户端（在被暴露的 Mac 上运行）**

在删除客户端私钥前先保留或导出旧公钥：

```bash
scripts/manage-vps-ssh-client.sh revoke \
  --vps-admin VPS_ADMIN_SSH_DESTINATION \
  --jump-user herdr-jump \
  --tunnel-port TUNNEL_PORT \
  --public-key-file OLD_CLIENT_PUBLIC_KEY_FILE
```

</details>

## 添加另一台 VPS

请始终并行搭建新 VPS 路径而不要覆盖现有配置；完整的分阶段切换与回滚流程请参阅[添加或迁移到新 VPS](vps-jump-host.md#添加或迁移到新-vps)。

<details>
<summary>展开快速切换摘要</summary>

1. 为新 VPS 生成一把全新的隧道密钥。
2. 在新 VPS 上配置受限账户，并核验保存其主机密钥。
3. 将现有的 Device Key 公钥行添加到新 VPS 的 Jump 账户。
4. 在 Mac 上创建新的 SSH 别名与第二个 LaunchAgent。
5. 验证新的回环监听端口与自动重连恢复。
6. 在 Heeler 中打开该 Host 的路由（或新增一条路由），仅修改 Jump Host 相关字段并轻点 **Save**。
7. 测试 **Preflight** 预检，确认 Agent 或终端正常加载并打开一个 **New Terminal**。
8. 确认新路径工作正常后，再停止并移除旧路径。

</details>
