<!-- Translated from docs/guides/vps-jump-host.md at b5abad6e8 -->
# VPS Jump Host 与反向隧道部署参考

通过受限 SSH Jump Host（跳板机）连接位于 NAT 之后的 Mac 或 Linux Host 时所用的架构参考、信任边界、安全策略、密钥轮换与 VPS 迁移手册。

注意，这不是公网端口映射：由 Mac 主动向 VPS 建立出站反向 SSH 隧道，转发端口始终仅绑定在 VPS 的本地回环接口（`127.0.0.1:2222`）上。

如需按设备整理的复制粘贴分步安装命令（`ssh-keygen`、`adduser`、`60-herdr-forwarding.conf`、`known_hosts`、`launchd` 及 Heeler 表单字段），请先阅读[通过 VPS 配置远程访问](vps-jump-host-setup.md)。Windows Host 请参见 [Windows 配置](windows-setup.md)。

## 架构概览

整个方案包含三端系统与三类相互独立的 SSH 身份凭证：

```text
                                     persistent outbound SSH
                              +-----------------------------------+
                              |                                   |
                              v                                   |
+------------------+    +-----------------------------+    +------------------+
| iOS              |    | VPS                         |    | macOS            |
| Heeler           |    | public TCP 22               |    | Remote Login     |
|                  |    |                             |    | TCP 22           |
| Device Key       +--->| restricted Jump account     |    |                  |
| in Keychain      |    | direct-tcpip only           |    | launchd          |
|                  |    |          |                  |    | reverse SSH      |
| verifies both    |    |          v                  |    |                  |
| host keys        |    | 127.0.0.1:2222 only         +--->| 127.0.0.1:22     |
+------------------+    +-----------------------------+    +--------+---------+
                                                                    |
                                                                    v
                                            Herdr TUI, Herdr Core, Tmux, or Rex
```

常驻路由由 Mac 主动建立：

```text
VPS 127.0.0.1:2222 -> reverse SSH channel -> Mac 127.0.0.1:22
```

当 iOS 发起连接时，会先后进行两次独立的 SSH 握手：

1. Heeler 使用自己的 Device Key 向 VPS Jump Host 完成认证。
2. Jump Host 仅打开到 `127.0.0.1:2222` 的转发通道。
3. Heeler 通过该转发字节流与 Mac 进行第二次 SSH 握手。
4. 通过 Mac 认证后，Heeler 访问所选后端（Herdr TUI、Herdr Core、Tmux 或 Rex）。

外层 SSH 连接与 Mac 到 VPS 的隧道均在 VPS 上终结，而隧道内承载的是另一条端到端加密的 SSH 会话。只要 Heeler 正确校验了 Mac 的主机密钥，VPS 最多只能观察到连接元数据或中断流量，无法被动读取内层 iOS 到 Mac 的会话内容。

## 公网与私有端口

| 位置 | 监听地址 | 可达范围 | 用途 |
|---|---:|---|---|
| VPS | `0.0.0.0:22` 和/或 `[::]:22` | 公网（受防火墙策略控制） | VPS SSH 服务 |
| VPS | `127.0.0.1:2222` | 仅限 VPS 本地回环 | 反向转发的 Mac SSH |
| Mac | `127.0.0.1:22`（隧道目标） | 通过反向隧道访问 | macOS 远程登录 |

开启“远程登录”后，Mac 的 SSH 守护进程通常也会在局域网接口上监听；本方案仅控制经由 VPS 的路径。VPS 的云安全组与主机防火墙只需放行 SSH 服务端口，切勿为 `2222` 添加公网放行规则。

## 身份凭证与信任边界

不同角色必须使用各自独立的密钥：

| 身份凭证 | 存储位置 | 授权位置 | 权限范围 |
|---|---|---|---|
| VPS 管理员密钥 | 管理员设备 | VPS 管理员账户 | 仅用于 VPS 系统管理 |
| 隧道密钥 | Mac 文件系统 | VPS 受限隧道账户 | 仅用于创建一个反向监听端口 |
| Device Key | iOS 钥匙串 | VPS Jump 账户与 Mac 登录账户 | 访问指定的转发端点，并向 Mac 进行身份认证 |

请勿进行以下操作：

- 将 VPS 管理员私钥复制到 iOS 设备上；
- 直接拿 VPS 的 `root` 账户当作 Jump Host；
- 将隧道密钥复用于交互式登录；
- 将任何私钥写入 `authorized_keys`、文档、Shell 历史记录或 Issue；
- 为了省去首次连接确认而关闭主机密钥校验。

Heeler 会分别独立校验 Jump Host 和 Host 的主机密钥。在应用内点击信任之前，请先通过 VPS 云控制台或其他可信管理渠道核对新 VPS 的主机密钥指纹。

## VPS 上的安全策略

VPS 使用两个无特权专用账户（`herdr-tunnel` 与 `herdr-jump`）：

- `herdr-tunnel`：接收来自 Mac 的自动连接，仅允许远程端口转发（Remote Forwarding）。
- `herdr-jump`：接收 Device Key 连接，仅允许向已授权 Mac 的本地回环端口（例如 `127.0.0.1:2222`）进行本地端口转发（Local Forwarding）。

两个账户均禁用密码登录、键盘交互登录、Shell 会话、命令执行、SFTP、PTY 分配、Agent 转发、X11 转发、Unix 套接字转发、用户 SSH 启动脚本以及 TUN/TAP 隧道。

- **`MaxSessions 0`**：根据 OpenSSH 官方文档，它会阻止一切 Shell、登录与子系统会话，同时仍然允许 TCP 端口转发。
- **纵深防御**：限制同时施加在 `/etc/ssh/sshd_config.d/60-herdr-forwarding.conf`（账户级）与每条 `authorized_keys`（密钥级）上，避免因某条公钥漏写限制选项而变成普通 Shell 登录。
- **`authorized_keys` 中的 `restrict` 与 `port-forwarding`**：`restrict` 默认禁用包括端口转发在内的全部权限；紧跟其后的 `port-forwarding` 重新开启转发，再由 `permitlisten="127.0.0.1:PORT"` 或 `permitopen="127.0.0.1:PORT"` 将转发范围收敛到指定端点。
- **`60-herdr-forwarding.conf` 末尾的 `Match all`**：用于结束第二个 `Match User` 条件块，防止主配置 `sshd_config` 后续出现的全局指令被误归入 `herdr-jump` 块。
- **多台 Mac 共用同一台 VPS**：为每台 Mac 分配独立的回环端口；在 `60-herdr-forwarding.conf` 的 `PermitListen` 和 `PermitOpen` 中用空格分隔列出所有活跃端口，同时每条公钥在 `authorized_keys` 中依然仅锁定到各自对应的端口。

## macOS 认证加固

虽然反向隧道避免了将 Mac 直接暴露到公网，但 VPS 的 `root` 用户和任何持有获批 Jump Host 密钥的客户端都能访问回环隧道端点。如果 Mac 仍允许密码或键盘交互认证，这些主体就可以尝试猜测 Mac 密码。

在确认 Device Key 登录正常且备有独立恢复途径后，建议将 Mac“远程登录”设为仅允许公钥认证：

```sshconfig
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
```

在 Mac 的 `~/.ssh/authorized_keys` 中，为 Device Key 添加 `no-agent-forwarding,no-X11-forwarding,no-user-rc` 前缀，且切勿添加 `no-port-forwarding`（它也会禁用 Herdr TUI、Herdr Core 和 Rex 所需的 Unix 域套接字转发）。由于 Device Key 授予了 Mac 的命令执行、SFTP 与 PTY 权限，一旦 iOS 设备丢失，必须同时从 VPS Jump 账户和 Mac 中吊销其公钥。

## 故障表现与行为

| 故障场景 | 表现结果 |
|---|---|
| iOS 离线或应用关闭 | Mac 到 VPS 的常驻隧道继续保持连接 |
| Mac 休眠、关机或断网 | VPS 上的回环监听端口消失；macOS 恢复后由 `launchd` 自动重连 |
| VPS 重启 | iOS 与隧道连接同时断开；VPS SSH 服务恢复后由 `launchd` 自动重连 |
| 隧道密钥被拒 | 不会在 VPS 上创建反向监听端口 |
| Jump 账户拒绝 Device Key | iOS 无法打开第一跳连接 |
| Mac 拒绝 Device Key | Jump Host 连接成功，但内层 Mac 认证失败 |
| VPS 主机密钥变更 | 立即停止，先通过 VPS 控制台核对指纹再决定是否信任 |
| Mac 主机密钥变更 | 立即停止，先在 Mac 本机核对指纹再决定是否信任 |

## 添加或迁移到新 VPS

请将新 VPS 视为全新的安全边界，不要直接在原路径上覆盖修改。

### 阶段 1：并行准备新 VPS

1. 更新操作系统补丁并安装受维护的 OpenSSH 服务端。
2. 通过云厂商控制台确认新 VPS 的主机密钥指纹：

   ```bash
   sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```

3. 在云防火墙中仅放行 VPS 的 SSH 端口，切勿开放反向转发端口。
4. 创建全新的受限隧道账户与 Jump 账户（`herdr-tunnel` 与 `herdr-jump`）。
5. 在 Mac 上为新 VPS 生成一把新的隧道密钥，不要复用旧 VPS 的隧道密钥。
6. 在新的 Jump 账户上授权现有的 Heeler Device Key（其私钥从未离开 iOS）。
7. 写入 `/etc/ssh/sshd_config.d/60-herdr-forwarding.conf`，使用 `sshd -t` 与 `sshd -T` 校验后重载 SSH 服务。

在此阶段，旧 VPS 及其隧道保持原样运行。

### 阶段 2：在 Mac 上并行搭建新路径

先对照云厂商控制台核验新 VPS 的主机密钥指纹，并将已核验的公钥写入 `~/.ssh/known_hosts`（参见[配置指南步骤 9](vps-jump-host-setup.md#步骤-9核验并信任-vps-主机密钥)）。然后在 `~/.ssh/config` 中新增一组别名，不要修改旧别名：

```sshconfig
Host new-vps-tunnel
  HostName NEW_VPS_PUBLIC_IP
  User herdr-tunnel
  Port NEW_VPS_SSH_PORT
  IdentityFile ~/.ssh/new-vps-tunnel
  IdentitiesOnly yes
  BatchMode yes
  ExitOnForwardFailure yes
  ServerAliveInterval 30
  ServerAliveCountMax 3
  StrictHostKeyChecking yes

Host new-vps-jump
  HostName NEW_VPS_PUBLIC_IP
  User herdr-jump
  Port NEW_VPS_SSH_PORT
  IdentityFile ~/.ssh/new-client
  IdentitiesOnly yes
  BatchMode yes
  StrictHostKeyChecking yes

Host new-mac
  HostName 127.0.0.1
  User MAC_USER
  Port 2222
  IdentityFile ~/.ssh/new-client
  IdentitiesOnly yes
  ProxyJump new-vps-jump
  HostKeyAlias new-mac-via-vps
  StrictHostKeyChecking yes
```

（`new-client` 是可选的桌面端验证密钥，需同时授权在新 Jump 账户与 Mac 上；Heeler 自身使用独立的 Device Key。）

创建第二个 LaunchAgent，配置不同的 `Label`、`new-vps-tunnel` 别名以及独立的日志文件。两台不同 VPS 上可以使用相同的回环端口号（如 `2222`）；如果新路径与另一台 Mac 共用同一台 VPS，请分配不同的端口号。

启动新隧道并从桌面客户端验证：

```bash
ssh new-mac
```

在新 VPS 上运行：

```bash
sudo ss -ltnp | grep ':2222'
```

确认本地地址列严格为 `127.0.0.1:2222`（绝非 `0.0.0.0:2222` 或 `[::]:2222`），然后手动终止一次新隧道进程，证明新的 LaunchAgent 能够自动重连。

### 阶段 3：切换 Heeler

在 Heeler 中打开该 Host 并轻点 **Edit**，点进 **Routes** 下的路由（或新增一条路由），仅修改 Jump Host 相关字段：

| 字段 | 值 |
|---|---|
| Jump Host address（在 Route 中） | `NEW_VPS_PUBLIC_IP` |
| Jump Host port（在 Route 中） | `NEW_VPS_SSH_PORT` |
| Jump Host user（在 Route 中） | 新的受限 Jump 账户 |

路由目标与 Host 用户保持不变：

| 字段 | 值 |
|---|---|
| Address（在 Route 中） | `127.0.0.1` |
| Port（在 Route 中） | `2222` |
| User | `MAC_USER` |

保存路由（如新增路由则轻点 **Save**）并在 **Edit Host** 页面轻点 **Save**。出现提示时核对并确认新 VPS 的指纹，打开该 Server 的页面完成 **Preflight** 预检，确认 Agent 或终端正常加载，并在 **New Terminal** 中运行 `pwd` 验证。

### 阶段 4：下线旧 VPS

仅在新路径通过命令行与应用端双重验证后，按顺序执行：

1. 停止并卸载旧的 LaunchAgent。
2. 确认新的 LaunchAgent 依然运行正常。
3. 从 Mac 上移除旧的 SSH 别名以及旧 VPS 的 `known_hosts` 记录。
4. 从旧 VPS 的 Jump 账户中移除 Device Key。
5. 移除旧 VPS 上的隧道公钥与受限账户。
6. 关闭旧 VPS 的防火墙规则或直接销毁旧 VPS。

条件允许时可保留短暂的回滚观察期，但不要让两台公网 Jump Host 长期无人维护地并存。

如果在切换期间遇到 `remote port forwarding failed for listen port 2222`，请先排查是哪个隧道进程占用了端口，不要盲目放宽安全策略：这通常是因为两个隧道进程在同一台 VPS 上争用同一个监听端口，切勿通过开启 `GatewayPorts yes` 或开放非受限端口来“解决”。

## 密钥吊销与轮换

### iOS 设备丢失或更换

从以下所有位置移除该设备对应的公钥行：

- 每台在用 VPS 上的 `/home/herdr-jump/.ssh/authorized_keys`；
- 每台可达 Mac 上的 `~/.ssh/authorized_keys`。

在新设备上生成新的 Device Key 并单独注册授权。

### 隧道密钥泄露

1. 在 Mac 上生成新的专用隧道密钥。
2. 替换对应 VPS 隧道账户中的旧公钥。
3. 更新 Mac 上的 SSH 别名与 LaunchAgent。
4. 验证自动重连正常后，删除旧私钥。

单独持有隧道密钥无法打开 VPS Shell，也无法通过 Mac 的身份认证。

### VPS 被攻陷

请使用全新的主机密钥和全新的隧道密钥重建一台干净的 VPS，并将旧 VPS 的主机密钥、受限账户、日志及防火墙策略全部视为不可信。只要攻击者没有拿到 iOS 私钥或其他 Mac 凭证，Mac 上的 Device Key 无需轮换。

## 验证清单

按下列检查项核验整套部署的主机密钥、防火墙、账户限制与自动恢复策略。

<details>
<summary>展开部署验证清单</summary>

- [ ] 已通过带外可信渠道核对 VPS SSH 主机密钥指纹。
- [ ] VPS 公网防火墙仅暴露目标 SSH 服务端口。
- [ ] 隧道账户与 Jump 账户均拒绝密码认证且设置了 `MaxSessions 0`。
- [ ] 隧道账户仅允许向 `127.0.0.1:2222`（或分配的回环端口）进行远程端口转发。
- [ ] Jump 账户仅允许向 `127.0.0.1:2222`（或分配的回环端口）进行本地端口转发。
- [ ] VPS 上 `ss` 输出为 `127.0.0.1:2222`，绝非 `0.0.0.0:2222`。
- [ ] Mac 到 VPS 的隧道由 `launchd` 托管，且杀掉隧道进程后能自动生成新 PID 并恢复连接。
- [ ] Heeler 分别校验了 VPS 与 Mac 的主机密钥，且 Device Key 在两跳上均已完成授权。
- [ ] Heeler 预检通过、Agent 或终端正常加载，且可通过 Jump Host 打开 **New Terminal**。

</details>

## 参考资料

- [OpenSSH `sshd_config`](https://man.openbsd.org/sshd_config)
- [OpenSSH `authorized_keys` 选项](https://man.openbsd.org/sshd#AUTHORIZED_KEYS_FILE_FORMAT)
- [Apple：允许远程电脑访问你的 Mac](https://support.apple.com/guide/mac-help/mchlp1066/mac)
