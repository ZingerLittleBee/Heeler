# SELinux on a Fedora or RHEL Host

On Fedora, RHEL, CentOS Stream, AlmaLinux, and Rocky Linux, SELinux can block SSH
`direct-streamlocal` forwarding from opening a backend's Unix socket. Heeler then
reports that it cannot open the socket even though the backend is running. This
guide shows how to confirm the denial and allow it.

| Backend | Unix socket path | SELinux impact |
| --- | --- | --- |
| [Herdr TUI](herdr-tui.md) | `~/.config/herdr/herdr.sock` (or `~/.config/herdr/sessions/<name>/herdr.sock`) | Affected (`config_home_t`, verified) |
| [Herdr Core](herdr-core.md) | `/run/user/<uid>/herdr-core/*.sock` | May be affected; generate a rule from your audit log with `audit2allow` |
| [Rex](rex.md) | `/run/user/<uid>/rex/server.sock` or `~/.local/state/rex/run/server.sock` | May be affected; generate a rule from your audit log with `audit2allow` |
| [Tmux](tmux.md) | None (uses SSH `exec`) | Unaffected |

## Symptom

On a **Herdr TUI** Server's page, **Preflight** fails at **Herdr server running** with:

> Could not open the Herdr socket at /home/&lt;user&gt;/.config/herdr/herdr.sock.
> Start Herdr on the Host, or enable SSH stream-local forwarding and run the
> checks again.

The hint names two causes that are not the problem here: Herdr TUI is running, and
the OpenSSH default already allows stream-local forwarding. On **Herdr Core** or
**Rex**, a similar refusal appears when **Preflight** or a connection tries to open
the backend's Unix socket.

## Confirm it is SELinux

Check that SELinux is enforcing and that the backend's socket is listening:

```bash
getenforce
ss -xl | grep -E 'herdr\.sock|herdr-core|rex'
```

On **Herdr TUI**, `herdr status` also confirms the server is running. `getenforce`
prints `Enforcing`, and the socket shows as `LISTEN`. Then inspect recent SELinux
denials for `sshd` Unix socket access:

```bash
sudo ausearch -m AVC -ts recent
# Or search the journal for socket denials:
journalctl --since "10 min ago" | grep -iE 'avc.*(sock_file|unix_stream_socket|herdr\.sock|server\.sock)'
```

On Fedora 44 with **Herdr TUI**, a matching entry looks like this:

```text
avc: denied { write } for comm="sshd-session" name="herdr.sock"
  scontext=system_u:system_r:sshd_session_t:s0
  tcontext=unconfined_u:object_r:config_home_t:s0 tclass=sock_file
sshd-session: error: connect to /home/<user>/.config/herdr/herdr.sock port -2 failed: Permission denied
```

For Herdr TUI under `~/.config`, the target is `config_home_t` and the class is
`sock_file` on every distribution (Herdr Core and Rex sockets under `/run/user` or
`~/.local/state` carry different target types). The source domain in `scontext`
varies by distribution too: Fedora and RHEL 10 report `sshd_session_t`, while RHEL
9 and its rebuilds ship an older policy that does not define that type. Do not copy
a domain out of this guide; let the denial in your own log name it, and see
[Allow it](#allow-it).

## Why this happens

Heeler does not run a shell command to reach Herdr TUI, Herdr Core, or Rex on
Linux. It asks SSH for a **direct-streamlocal** channel, so `sshd` itself calls
`connect()` on the backend's Unix socket: `~/.config/herdr/herdr.sock` (or
`~/.config/herdr/sessions/<name>/herdr.sock`) for Herdr TUI,
`/run/user/<uid>/herdr-core/*.sock` for Herdr Core, or
`/run/user/<uid>/rex/server.sock` (or `~/.local/state/rex/run/server.sock`) for Rex.

That sshd worker can only connect to sockets its SELinux domain is allowed to
write. For example, files under `~/.config` are labelled `config_home_t`, and the
targeted policy grants the SSH session no write access to those sockets. Connecting
to a Unix socket needs `write` on the socket file (and, depending on policy,
`unix_stream_socket` `connectto`), so the kernel denies it.

This is not a file-permission problem. The socket is owned by the same account
the SSH session signs in as, which is why the login and every other SSH request
succeed and only the socket open fails.

## Allow it

The reliable fix is to let `audit2allow` turn the denial in your own audit log
into a policy module. It reads both the source domain and the target socket type
out of your AVC log, so the same commands work for Herdr TUI, Herdr Core, and Rex
across Fedora, RHEL 9, RHEL 10, and their rebuilds.

```bash
sudo dnf install policycoreutils-python-utils
sudo ausearch -m AVC -ts recent | sudo audit2allow -M heeler_sshd_streamlocal
sudo semodule -i heeler_sshd_streamlocal.pp
```

Run the connection checks in Heeler again afterwards.

### Fedora and RHEL 10 only: write the Herdr TUI module by hand

If you use **Herdr TUI** and would rather not install
`policycoreutils-python-utils`, you can write its `config_home_t` module explicitly.
This example applies only to Herdr TUI's `~/.config/herdr` socket (Herdr Core and
Rex use different socket labels, so use `audit2allow` above for them). It also names
`sshd_session_t`, which exists in Fedora and RHEL 10 but not in RHEL 9 or its
rebuilds, where it fails to install with `type sshd_session_t is not defined`.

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

Neither module disables SELinux or grants shell access: the SSH session still
needs the same account and file permissions.

## Verify

```bash
sudo semodule -l | grep -E 'heeler_sshd_streamlocal|herdr_sshd_streamlocal'
journalctl --since "2 min ago" | grep -iE 'avc.*(sock_file|unix_stream_socket|herdr\.sock|server\.sock)'
```

The first command prints the module. After you retry the checks, the second
prints nothing; denials from before the install stay in older journal entries.

## Undo

Remove the module you installed (`heeler_sshd_streamlocal` from `audit2allow`, or
`herdr_sshd_streamlocal` from the hand-written Herdr TUI module):

```bash
sudo semodule -r heeler_sshd_streamlocal
```

Connections made after the removal are denied again. Existing panes are not
affected.

## Scope

- The hand-written Herdr TUI rule covers `config_home_t`, the label SELinux gives
  to `~/.config`. A Herdr TUI socket moved elsewhere, or a Herdr Core or Rex socket,
  needs a rule generated from its own AVC denial with `audit2allow`.
- [Tmux](tmux.md) uses SSH `exec` with no Unix socket forwarding and is unaffected.
- macOS Hosts, Windows Hosts, and Linux Hosts without SELinux (Debian, Ubuntu with
  AppArmor, or Fedora with SELinux disabled) need no change. `getenforce` printing
  `Disabled` or `Permissive` means this guide does not apply.
- The module survives reboots and backend updates. Reinstall it after a
  distribution upgrade only if the denial returns.
