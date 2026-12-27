# SELinux on a Fedora or RHEL Host

Allow SSH `direct-streamlocal` socket forwarding under enforcing SELinux on Fedora, RHEL, CentOS Stream, AlmaLinux, and Rocky Linux.

Enforcing SELinux can block Heeler from opening the Unix socket for **Herdr TUI**, **Herdr Core**, or **Rex** (**[Tmux](tmux.md)** uses SSH `exec` and is unaffected), even while the backend is running.

## Confirm and allow

Check that SELinux is `Enforcing` and the backend socket is `LISTEN`:

```bash
getenforce
ss -xl | grep -E 'herdr\.sock|herdr-core|rex'
```

Inspect recent AVC denials (`sudo ausearch -m AVC -ts recent`), then let `audit2allow` build and install a policy module from your own audit log. This works for Herdr TUI (`config_home_t`), Herdr Core, and Rex across Fedora, RHEL 9, RHEL 10, and their rebuilds:

```bash
sudo dnf install policycoreutils-python-utils
sudo ausearch -m AVC -ts recent | sudo audit2allow -M heeler_sshd_streamlocal
sudo semodule -i heeler_sshd_streamlocal.pp
```

Run **Run Checks Again** in Heeler afterwards. The module survives reboots and backend updates without disabling SELinux or weakening file permissions.

## Verify and undo

Verify that the module is loaded and no new AVC socket denials appear after retrying checks:

```bash
sudo semodule -l | grep -E 'heeler_sshd_streamlocal|herdr_sshd_streamlocal'
journalctl --since "2 min ago" | grep -iE 'avc.*(sock_file|unix_stream_socket|herdr\.sock|server\.sock)'
```

To remove the module later (use `herdr_sshd_streamlocal` if you installed the hand-written module below):

```bash
sudo semodule -r heeler_sshd_streamlocal
```

Existing panes keep running; new socket connections are denied again.

## Background and manual module

Why SELinux blocks `sshd-session` (`sshd_session_t`) from connecting to `config_home_t` or runtime sockets, per-backend socket paths, sample AVC output, and an optional hand-written `.te` module for Herdr TUI on Fedora and RHEL 10.

<details>
<summary>Why this happens, backend socket table, and sample AVC denial</summary>

Heeler reaches Linux Herdr TUI, Herdr Core, and Rex through an SSH `direct-streamlocal` channel, so `sshd` itself calls `connect()` on the Unix socket. Even though your SSH account owns the socket, SELinux targeted policy denies `sshd`'s worker domain `write` access on user socket labels (such as `config_home_t` under `~/.config`).

| Backend | Unix socket path | SELinux impact |
| --- | --- | --- |
| [Herdr TUI](herdr-tui.md) | `~/.config/herdr/herdr.sock` (or `~/.config/herdr/sessions/<name>/herdr.sock`) | Affected (`config_home_t`, verified) |
| [Herdr Core](herdr-core.md) | `/run/user/<uid>/herdr-core/*.sock` | May be affected; use `audit2allow` |
| [Rex](rex.md) | `/run/user/<uid>/rex/server.sock` or `~/.local/state/rex/run/server.sock` | May be affected; use `audit2allow` |
| [Tmux](tmux.md) | None (uses SSH `exec`) | Unaffected |

Sample AVC denial on Fedora 44 with Herdr TUI (`journalctl --since "10 min ago" | grep -iE 'avc.*(sock_file|unix_stream_socket|herdr\.sock|server\.sock)'`):

```text
avc: denied { write } for comm="sshd-session" name="herdr.sock"
  scontext=system_u:system_r:sshd_session_t:s0
  tcontext=unconfined_u:object_r:config_home_t:s0 tclass=sock_file
sshd-session: error: connect to /home/<user>/.config/herdr/herdr.sock port -2 failed: Permission denied
```

macOS, Windows, Debian/Ubuntu (AppArmor), and Hosts where `getenforce` prints `Disabled` or `Permissive` need no change.

</details>

<details>
<summary>Fedora and RHEL 10 only: write the Herdr TUI .te module by hand</summary>

Applies only to Herdr TUI under `~/.config/herdr` (`config_home_t`) on Fedora and RHEL 10, where `sshd_session_t` exists (on RHEL 9 and rebuilds, `sshd_session_t` is undefined; use `audit2allow` above instead, which also handles Herdr Core and Rex):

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
