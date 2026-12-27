<!-- Translated from docs/guides/selinux.md at a15070056 -->
# Fedora 或 RHEL 主机上的 SELinux

在启用 SELinux enforcing 模式的 Fedora、RHEL、CentOS Stream、AlmaLinux 和 Rocky Linux 上放行 SSH `direct-streamlocal` socket 转发。

处于 enforcing 模式的 SELinux 可能会阻止 Heeler 打开 **Herdr TUI**、**Herdr Core** 或 **Rex** 的 Unix socket（**[Tmux](tmux.md)** 使用 SSH `exec`，不受影响），即使后端正在运行。

## 确认并放行

先确认 SELinux 为 `Enforcing` 且后端 socket 正在 `LISTEN`：

```bash
getenforce
ss -xl | grep -E 'herdr\.sock|herdr-core|rex'
```

查看最近的 AVC 拒绝日志（`sudo ausearch -m AVC -ts recent`），然后用 `audit2allow` 直接按你本机的审计日志生成并安装策略模块。这组命令同时适用于 Fedora、RHEL 9、RHEL 10 及其衍生版上的 Herdr TUI（`config_home_t`）、Herdr Core 和 Rex：

```bash
sudo dnf install policycoreutils-python-utils
sudo ausearch -m AVC -ts recent | sudo audit2allow -M heeler_sshd_streamlocal
sudo semodule -i heeler_sshd_streamlocal.pp
```

完成后在 Heeler 中轻点 **Run Checks Again**。该模块不会禁用 SELinux 或放宽文件权限，且在重启与后端更新后持续生效。

## 验证与撤销

确认模块已加载，且重试检查后不再产生新的 AVC socket 拒绝记录：

```bash
sudo semodule -l | grep -E 'heeler_sshd_streamlocal|herdr_sshd_streamlocal'
journalctl --since "2 min ago" | grep -iE 'avc.*(sock_file|unix_stream_socket|herdr\.sock|server\.sock)'
```

日后如需移除该模块（如果使用的是下方手动编写的模块，请改用 `herdr_sshd_streamlocal`）：

```bash
sudo semodule -r heeler_sshd_streamlocal
```

已有窗格不受影响，新的 socket 连接会再次被拒绝。

## 原理说明与手动模块

了解 SELinux 阻止 `sshd-session`（`sshd_session_t`）连接 `config_home_t` 或运行时 socket 的原因、各后端 socket 路径、AVC 日志示例，以及适用于 Fedora / RHEL 10 上 Herdr TUI 的手动 `.te` 策略模块。

<details>
<summary>原因、各后端 socket 路径与 AVC 拒绝示例</summary>

在 Linux 上，Heeler 通过 SSH `direct-streamlocal` 通道访问 Herdr TUI、Herdr Core 和 Rex，由 `sshd` 自身对 Unix socket 调用 `connect()`。即使 socket 归同一 SSH 账户所有，SELinux targeted 策略也会拒绝 `sshd` 工作域对用户目录 socket（例如 `~/.config` 下的 `config_home_t`）的 `write` 访问。

| 后端 | Unix socket 路径 | SELinux 影响 |
| --- | --- | --- |
| [Herdr TUI](herdr-tui.md) | `~/.config/herdr/herdr.sock`（或 `~/.config/herdr/sessions/<name>/herdr.sock`） | 受影响（`config_home_t`，已验证） |
| [Herdr Core](herdr-core.md) | `/run/user/<uid>/herdr-core/*.sock` | 可能受影响；使用 `audit2allow` |
| [Rex](rex.md) | `/run/user/<uid>/rex/server.sock` 或 `~/.local/state/rex/run/server.sock` | 可能受影响；使用 `audit2allow` |
| [Tmux](tmux.md) | 无（使用 SSH `exec`） | 不受影响 |

Fedora 44 上 Herdr TUI 的典型 AVC 拒绝记录（`journalctl --since "10 min ago" | grep -iE 'avc.*(sock_file|unix_stream_socket|herdr\.sock|server\.sock)'`）：

```text
avc: denied { write } for comm="sshd-session" name="herdr.sock"
  scontext=system_u:system_r:sshd_session_t:s0
  tcontext=unconfined_u:object_r:config_home_t:s0 tclass=sock_file
sshd-session: error: connect to /home/<user>/.config/herdr/herdr.sock port -2 failed: Permission denied
```

macOS、Windows、Debian/Ubuntu（AppArmor）以及 `getenforce` 输出 `Disabled` 或 `Permissive` 的主机无需任何改动。

</details>

<details>
<summary>仅适用于 Fedora 与 RHEL 10：手动编写 Herdr TUI 的 .te 模块</summary>

仅适用于 Fedora 与 RHEL 10 上位于 `~/.config/herdr`（`config_home_t`）的 Herdr TUI socket，这些系统定义了 `sshd_session_t`（RHEL 9 及其衍生版没有该类型，Herdr Core 与 Rex 也使用不同标签，请改用上方 `audit2allow`）：

```bash
sudo dnf install checkpolicy policycoreutils

cat > herdr-sshd-selinux.te <<'EOF'
module herdr_sshd_streamlocal 1.0;

require {
    type sshd_session_t;
    type config_home_t;
    class sock_file write;
}

# Let an SSH session connect to Herdr TUI's Unix socket under ~/.config/herdr.
allow sshd_session_t config_home_t:sock_file write;
EOF

checkmodule -M -m -o herdr-sshd-selinux.mod herdr-sshd-selinux.te
semodule_package -o herdr-sshd-selinux.pp -m herdr-sshd-selinux.mod
sudo semodule -i herdr-sshd-selinux.pp
```

</details>
