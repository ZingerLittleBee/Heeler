<!-- Translated from docs/guides/selinux.md at f2dc44852 -->
# Fedora 或 RHEL 主机上的 SELinux

在 Fedora、RHEL、CentOS Stream、AlmaLinux 和 Rocky Linux 上，SELinux 可能会阻止 SSH 的 `direct-streamlocal` 转发打开后端的 Unix socket。此时即使后端正在运行，Heeler 也会报告无法打开 socket。本指南说明如何确认这一拒绝并放行。

| 后端 | Unix socket 路径 | SELinux 影响 |
| --- | --- | --- |
| [Herdr TUI](herdr-tui.md) | `~/.config/herdr/herdr.sock`（或 `~/.config/herdr/sessions/<name>/herdr.sock`） | 受影响（`config_home_t`，已验证） |
| [Herdr Core](herdr-core.md) | `/run/user/<uid>/herdr-core/*.sock` | 可能受影响；请使用 `audit2allow` 根据你的审计日志生成规则 |
| [Rex](rex.md) | `/run/user/<uid>/rex/server.sock` 或 `~/.local/state/rex/run/server.sock` | 可能受影响；请使用 `audit2allow` 根据你的审计日志生成规则 |
| [Tmux](tmux.md) | 无（使用 SSH `exec`） | 不受影响 |

## 现象

在 **Herdr TUI** Server 的页面上，**Preflight** 会在 **Herdr server running** 处失败，并显示：

> Could not open the Herdr socket at /home/&lt;user&gt;/.config/herdr/herdr.sock.
> Start Herdr on the Host, or enable SSH stream-local forwarding and run the
> checks again.

该提示列出了两个原因，但它们都不是这里的问题：Herdr TUI 正在运行，而且 OpenSSH 默认就允许 stream-local forwarding。在 **Herdr Core** 或 **Rex** 上，当 **Preflight** 或连接尝试打开后端的 Unix socket 时，也会出现类似的拒绝。

## 确认是 SELinux

确认 SELinux 处于 enforcing 模式，并且后端的 socket 正在监听：

```bash
getenforce
ss -xl | grep -E 'herdr\.sock|herdr-core|rex'
```

在 **Herdr TUI** 上，还可以用 `herdr status` 确认服务正在运行。`getenforce` 会输出 `Enforcing`，socket 会显示为 `LISTEN`。然后查看最近针对 `sshd` 访问 Unix socket 的 SELinux 拒绝记录：

```bash
sudo ausearch -m AVC -ts recent
# 或在系统日志中搜索 socket 拒绝记录：
journalctl --since "10 min ago" | grep -iE 'avc.*(sock_file|unix_stream_socket|herdr\.sock|server\.sock)'
```

在运行 **Herdr TUI** 的 Fedora 44 上，匹配的记录类似下面这样：

```text
avc: denied { write } for comm="sshd-session" name="herdr.sock"
  scontext=system_u:system_r:sshd_session_t:s0
  tcontext=unconfined_u:object_r:config_home_t:s0 tclass=sock_file
sshd-session: error: connect to /home/<user>/.config/herdr/herdr.sock port -2 failed: Permission denied
```

对于 `~/.config` 下的 Herdr TUI socket，所有发行版上的目标类型都是 `config_home_t`，类别都是 `sock_file`（位于 `/run/user` 或 `~/.local/state` 下的 Herdr Core 和 Rex socket 具有不同的目标类型）。`scontext` 中的源域也因发行版而异：Fedora 和 RHEL 10 报告 `sshd_session_t`，而 RHEL 9 及其衍生版本使用的是更早的策略，并未定义该类型。请不要照搬本指南里的域，而应以你日志中实际出现的拒绝为准，参见[放行](#放行)。

## 原因

在 Linux 上，Heeler 不会通过执行 shell 命令来访问 Herdr TUI、Herdr Core 或 Rex，而是请求 SSH 建立 **direct-streamlocal** 通道，因此由 `sshd` 自身对后端的 Unix socket 调用 `connect()`：Herdr TUI 使用 `~/.config/herdr/herdr.sock`（命名会话为 `~/.config/herdr/sessions/<name>/herdr.sock`），Herdr Core 使用 `/run/user/<uid>/herdr-core/*.sock`，Rex 使用 `/run/user/<uid>/rex/server.sock`（或 `~/.local/state/rex/run/server.sock`）。

该 sshd 工作进程只能连接其 SELinux 域被允许写入的 socket。例如，`~/.config` 下的文件标记为 `config_home_t`，而 targeted 策略没有授予 SSH 会话对这类 socket 的写入权限。连接 Unix socket 需要对 socket 文件具有 `write` 权限（根据策略，可能还需要 `unix_stream_socket` 的 `connectto` 权限），因此内核拒绝了该操作。

这不是文件权限问题。socket 的所有者与 SSH 会话登录的账户相同，因此登录和其他所有 SSH 请求都能成功，只有打开 socket 这一步失败。

## 放行

最可靠的做法是让 `audit2allow` 根据你自己审计日志中的拒绝记录生成策略模块。它会直接从 AVC 日志中读取源域和目标 socket 类型，因此同一组命令适用于 Fedora、RHEL 9、RHEL 10 及其衍生版本上的 Herdr TUI、Herdr Core 和 Rex。

```bash
sudo dnf install policycoreutils-python-utils
sudo ausearch -m AVC -ts recent | sudo audit2allow -M heeler_sshd_streamlocal
sudo semodule -i heeler_sshd_streamlocal.pp
```

执行完成后，在 Heeler 中重新运行连接检查。

### 仅适用于 Fedora 和 RHEL 10：手动编写 Herdr TUI 模块

如果你使用的是 **Herdr TUI**，并且不想安装 `policycoreutils-python-utils`，也可以显式编写其 `config_home_t` 模块。下面的示例仅适用于 `~/.config/herdr` 下的 Herdr TUI socket（Herdr Core 和 Rex 使用不同的 socket 标签，请改用上面的 `audit2allow` 方式）。此外，该示例使用了 `sshd_session_t`，该类型存在于 Fedora 和 RHEL 10，但在 RHEL 9 及其衍生版本中不存在，安装时会报错 `type sshd_session_t is not defined`。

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

这两种模块都不会禁用 SELinux，也不会授予 shell 访问权限：SSH 会话仍然需要相同的账户和文件权限。

## 验证

```bash
sudo semodule -l | grep -E 'heeler_sshd_streamlocal|herdr_sshd_streamlocal'
journalctl --since "2 min ago" | grep -iE 'avc.*(sock_file|unix_stream_socket|herdr\.sock|server\.sock)'
```

第一条命令会输出该模块。重新运行检查后，第二条命令不应输出任何内容；安装之前的拒绝记录仍会保留在更早的日志中。

## 撤销

移除你安装的模块（由 `audit2allow` 生成的 `heeler_sshd_streamlocal`，或手动编写 Herdr TUI 模块生成的 `herdr_sshd_streamlocal`）：

```bash
sudo semodule -r heeler_sshd_streamlocal
```

移除模块后，新的连接会再次被拒绝。已打开的 pane 不受影响。

## 适用范围

- 手动编写的 Herdr TUI 规则仅覆盖 `config_home_t`，即 SELinux 赋予 `~/.config` 的标签。如果把 Herdr TUI 的 socket 移到其他位置，或者使用 Herdr Core 或 Rex，请使用 `audit2allow` 根据对应的 AVC 拒绝记录生成规则。
- [Tmux](tmux.md) 使用 SSH `exec`，不涉及 Unix socket 转发，因此不受影响。
- macOS Host、Windows Host，以及未启用 SELinux 的 Linux Host（Debian、使用 AppArmor 的 Ubuntu，或禁用了 SELinux 的 Fedora）无需任何更改。如果 `getenforce` 输出 `Disabled` 或 `Permissive`，则本指南不适用。
- 该模块在重启和后端更新后仍然有效。只有在系统大版本升级后再次出现该拒绝时，才需要重新安装。
