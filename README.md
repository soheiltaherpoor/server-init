# server-init

One interactive script for the first setup of a Debian or Ubuntu server. Tick what you want, answer the questions, then it applies everything at once.

> **Status:** tested with simulated system commands, plus a real `sshd` on Ubuntu 24.04 for the SSH jail. It has **not** yet run end to end on a real Debian 13 server. Try it on a throwaway VM first, and keep console access.

## Run

As root, on a fresh server (`sudo` is not needed: the script installs it first if it is missing):

```bash
wget https://raw.githubusercontent.com/soheiltaherpoor/server-init/main/server-init.sh
bash server-init.sh
```

Download first, then run. Piping into `bash` does not work: the menus need a terminal.

Before closing your session, open a second SSH session to check that you can still log in. Then reboot.

## What it can do

Repositories and mirrors, upgrade and packages, hostname, static network and DNS, timezone and NTP, aliases and prompt, vim and tmux, login banner, admin user, SSH hardening with a jailed user, UFW, NAT, Docker and Compose, fail2ban, kernel tuning, journal limit, automatic updates, GRUB `mitigations=off`, and new identity for cloned VMs.

## What a default run changes

Read this before pressing Enter through the menus.

- Installs `sudo` if it is missing.
- Adds the official main repository if none is configured (common after a DVD install).
- Upgrades all packages and installs the ticked ones.
- **SSH:** key only (no passwords), root by key only, X11 and agent forwarding **on**.
- Creates a jailed account `mrnobody` (SFTP only). Empty the name to skip it.
- **UFW:** denies incoming except SSH, forwards `172.16.0.0/12` and `192.168.0.0/16`.
- **NAT on:** hosts in those ranges that can reach the server can use it as a gateway.
- fail2ban, sysctl tuning, 500M journal limit, automatic security updates.
- Shell aliases, coloured prompt, login banner with system info.

The optional admin user task grants `sudo` without password by default.

## Optional files next to the script

| File | Purpose |
|------|---------|
| `motd.txt` | multi-line login banner |
| `ssh-extra/` or `ssh-extra.tar.gz` | SSH CA key, principals, revoked keys, `authorized_keys` |

`ssh-extra` grants access to the server. The script asks before using it. Never commit it.

```text
ssh-extra/
  etc/ssh/ca.pub
  etc/ssh/revoked_keys
  etc/ssh/auth_principals/<user>
  root/.ssh/authorized_keys
  home/<user>/.ssh/authorized_keys
```

## Docker registry mirrors

Empty by default. A mirror serves the images you run, so add only mirrors you trust, space separated, for example `https://mirror.example.com`.

## Good to know

- Changed files are backed up as `<file>.bak-<time>`. The log is `/var/log/server-init.log`.
- The static network task replaces the whole network configuration and applies on reboot. It installs a `change-ip` command for later changes.
- Removing the jailed user's name on a rerun drops the restrictions but keeps the account. Delete it with `userdel -r`.

## Other distributions (experimental)

`multi-distro-server-init.sh` is a separate script for Debian, Ubuntu, Rocky, AlmaLinux, RHEL, CentOS Stream, Fedora, openSUSE and Arch. It has only been tested in simulation on the non-Debian ones: use a throwaway VM with console access. Alpine and other systems without systemd are not supported.

```bash
wget https://raw.githubusercontent.com/soheiltaherpoor/server-init/main/multi-distro-server-init.sh
bash multi-distro-server-init.sh
```

Differences outside Debian and Ubuntu:

- Repository management is not available.
- RHEL family: EPEL (and CRB) is enabled when packages, UFW or fail2ban are selected.
- UFW replaces `firewalld`. If UFW is not packaged, `firewalld` is left as it is.
- Static network needs NetworkManager; the step is hidden otherwise.
- Automatic updates and the GRUB option are hidden on openSUSE and Arch. CentOS Stream applies all updates, not only security ones.
- Arch does a full system upgrade before installing anything. After a kernel upgrade, reboot and run the script again.
- openSUSE and Arch use the distribution's Docker packages.

## License

MIT
