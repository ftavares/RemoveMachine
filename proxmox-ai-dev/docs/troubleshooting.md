# Troubleshooting and recovery

Use your actual CT ID in place of 123. Run host commands in the Proxmox Shell; run user commands over SSH as the development user.

## Installer status

A critical failure returns nonzero and retains the CT. Account setup can be skipped; incomplete authentication/pairing returns 2, and does not mean the environment is fully configured. Stage results are in the host's `/var/lib/ai-dev-installer/123/stages.tsv`. Configuration, public key, template and host/installer versions are alongside it. No login URL or token is intentionally recorded there.

```sh
# Host:
pct status 123
pct config 123
pct enter 123
/root/install-ai-dev-lxc.sh --resume 123
```

Resume requires a matching root-only state record, CT description marker, hostname and unprivileged configuration. It repeats the stages and refreshes managed configs. Back up custom configuration and stop development tasks first. It may update stable versions; it is a recovery operation rather than an incremental checkpoint/rollback system. A renamed or externally modified CT requires manual investigation.

If creation failed before a CT existed, resume refuses to adopt an arbitrary container. Inspect the Proxmox error, cluster resources, any partially allocated volumes and saved state manually. Move an obsolete state directory aside only after establishing that no corresponding CT/resources exist. Nothing is automatically destroyed or pruned.

## Storage, templates or networking

Confirm the selected storage is active on this node, permits `rootdir` or `vztmpl` as appropriate, and has enough free space. Thin-pool capacity is checked conservatively even when overprovisioning is possible. A cluster-available ID can still be claimed by another administrator between the check and creation; choose a new ID rather than overwrite anything.

The OS is installed from the latest official `ubuntu-24.04-standard_*_amd64` template. No matching template, missing network access or failed Proxmox validation stops creation. The host's package repositories and DNS are not repaired by this script.

For a guest DNS/route issue, inspect inside `pct enter`: `ip address`, `ip route`, `resolvectl status`, and `getent hosts github.com`. Correct the selected CT's networking or your existing infrastructure manually; do not change unrelated CTs.

## eth0 unmanaged with permission denied

Installer 1.0.0 applied a restrictive `umask` to Proxmox setup. An affected container can have `/etc` owned by root with mode `0700`, even though `/etc/systemd/network` and `eth0.network` have normal `0755`/`0644` modes. The `systemd-network` user cannot traverse `/etc`; networkd reports `Failed to parse configuration file: Permission denied`, and `eth0` remains down and unmanaged. Package downloads then fail to resolve hostnames.

Inspect the full path from the Proxmox host Shell:

```sh
pct exec 123 -- namei -l /etc/systemd/network/eth0.network
```

If it confirms this exact `/etc` mode problem, repair only that directory and restart the guest's network service:

```sh
pct exec 123 -- chmod 755 /etc && pct exec 123 -- systemctl restart systemd-networkd
```

Allow DHCP a moment, then check `pct exec 123 -- ip -br address`, `pct exec 123 -- ip route`, and `pct exec 123 -- getent ahostsv4 archive.ubuntu.com`. If the interface has an address and default route but DNS still fails, investigate the configured resolver separately.

Download installer 1.0.1 or later and use `--resume 123` rather than create another CT. It verifies the saved ownership marker, including Proxmox's percent-encoded description format, before any repair. For a saved 1.0.0 instance it repairs `/etc` only when its mode is exactly `0700`; it never recursively changes permissions. New creation runs Proxmox with a system-appropriate umask while retaining private installer state. The early network-readiness stage stops before APT if networking is still unavailable.

## TUN or Docker failure

On the host inspect `/dev/net/tun`, `pveversion`, `pct help set --verbose` and the owned CT config. The installer prefers `--dev0 /dev/net/tun` when supported, otherwise applies the documented cgroup v2 allow/mount entries while the CT is stopped. If TUN is unavailable, stop that CT manually, fix only its supported TUN configuration, then resume. [Tailscale unprivileged LXC guidance](https://tailscale.com/docs/features/containers/lxc/lxc-unprivileged).

For Docker, use `pct enter`, then:

```sh
systemctl status docker --no-pager
journalctl -u docker --no-pager -n 100
dockerd --validate --config-file=/etc/docker/daemon.json
docker info
docker compose version
```

The original failing command's error appears in the installer terminal. Inspect kernel/storage/AppArmor compatibility and vendor updates. Keep the LXC unprivileged and retain confinement. If supported host configuration cannot run Docker reliably, use a VM instead. The installer does not attempt insecure workarounds. After granting Docker membership, start a fresh SSH session for group changes.

## GitHub device flow or SSH

As dev:

```sh
gh auth login --hostname github.com --git-protocol ssh --web
gh auth status --hostname github.com
ssh -T git@github.com
```

Complete the device login on your Mac. The SSH test must identify the expected GitHub account; its success exits 1. A network/auth error with status 1 is still a failure. A passphrased key may work interactively while batch verification fails; load your user's ssh-agent and configure its socket for services. See the security document.

If login succeeds but the installer stops with `find: Failed to change directory: /root: Permission denied`, authentication succeeded and the follow-up permission cleanup failed. Versions before 1.0.2 left development-user commands in the root user's working directory. Download installer 1.0.2 or later and resume the owned CT. Its user-command helpers use `env -C` to enter the development user's home before executing tools; no permission change to `/root` is needed. The existing GitHub login and SSH key remain in place.

If GitHub's official repository keyring or SSH host fingerprint changes, verify the new value against the official sources before updating the script. Do not disable key checking or replace a pinned digest merely to bypass an error. The installer does not test repository creation or pushes.

## Tailscale HTTPS or pairing

```sh
# Inside pct enter, as root:
tailscale status
tailscale ip -4
tailscale serve status
# As dev:
t3 service status
t3 pair --tailscale
```

Enable MagicDNS/HTTPS through the Tailscale admin interface if required. Approve interactive consent yourself. Review tailnet access rules for TCP 443 and each preview port. `--accept-dns=false` is the default; the guest receives only a hosts-file mapping for its own tailnet hostname. Refresh the marked mapping after a hostname/tailnet-address change.

If login was skipped, `tailscale up --accept-dns=false` inside `pct enter` finishes authentication. The simplest way to complete missing HTTPS/hosts/pairing setup is to resume the owned CT after reviewing the repeat-provisioning behavior. For manual setup, inspect `tailscale serve status --json` first; only configure an unused 443 with `tailscale serve --bg --https=443 http://127.0.0.1:3773`. Do not overwrite a conflicting route.

A generated pairing link does not prove remote connectivity. Verify T3's HTTPS `/.well-known/t3/environment`, then pair from an authorized client. The installer compares its environment ID with the localhost endpoint. It does not count CLI exit status alone as HTTPS success.

## T3 user service or runtime PATH

As dev:

```sh
t3 service status
systemctl --user status t3code.service
journalctl --user -u t3code.service -n 100
command -v node pnpm t3
node --version
pnpm --version
mise ls
```

Root can inspect `loginctl show-user dev -p Linger` from `pct enter`. A working user manager/bus and lingering are required. The service uses `~/.t3/service.env` for its host/port, and `~/.config/systemd/user/t3code.service.d/ai-dev.conf` for PATH. Do not place PATH in service.env. Reload with `systemctl --user daemon-reload` and `t3 service restart` after changing the unit.

If policy validation fails, inspect `t3 policy check /etc/t3code/policy.json` and the installed version's official policy documentation. Do not replace the service with guessed flags. Provider errors are expected until you install/authenticate a provider; the installer intentionally does not install one.

## Preview conflicts and reboot checks

The preview helper refuses unknown/unmanaged routes and changed handler sets. Inspect `tailscale serve status --json` and root-owned `/var/lib/ai-dev-preview/` state; do not delete state or reset all routes as a shortcut. Foreground or service-level configuration is rejected conservatively. The helper lock does not coordinate with separate administrator CLI sessions, so avoid concurrent Serve edits.

After a planned CT reboot, verify SSH, `tailscaled`, Docker, the T3 user service, T3 HTTPS and two simultaneous previews from your Mac. Start each backend application again unless it has its own restart service. Validate a real GitHub clone/push in your own chosen project after login; the installer intentionally does not create a throwaway repository.

## LazyVim bootstrap or migration

If the Neovim stage fails while downloading plugins, the CT and editor backups remain intact. Correct connectivity/tool errors and resume the owned CT. A managed starter without a successful-bootstrap marker retries the initial plugin setup rather than cloning over the configuration. A completed LazyVim installation is preserved on later resumes.

The initial synchronous plugin step checks lazy.nvim task errors, missing plugin downloads and startup errors, then exits nonzero on failure. It has a 20-minute timeout. These checks use the current lazy.nvim task API; an upstream API change can require updating the installer. They do not prove that asynchronous Mason downloads or parser builds have completed. Open `nvim` and use `:LazyHealth`, `:checkhealth`, `:Lazy` and `:Mason` for interactive diagnosis. Optional language extras can be enabled through `:LazyExtras`.

Confirm `nvim --version` provides Neovim 0.11.2+ with LuaJIT, `tree-sitter --version` is at least 0.26.1, and `cc --version` works. The tree-sitter CLI is downloaded from its official release and checked against the release digest before extraction. Keep your terminal's optional Nerd Font on the client. Locate old editor files in the unique `.ai-dev-backup.XXXXXXXX/original` paths printed during migration; no old config/data is automatically deleted.

## Updates and backups

Back up the CT and the host ownership state, encrypt credential-containing backups and test recovery. Pause T3/project work for consistent application state when needed. Restores must account for saved Tailscale machine identity; do not run a restored clone simultaneously on the same tailnet without reviewing identity.

Apply OS/APT updates administratively. `t3 update` maintains its supported service; `mise use --global --pin node@lts pnpm@latest` updates pinned runtimes. Latest Neovim is resolved by the installer from official release metadata; update deliberately and retain a working version until validated. Installer hashes, tool versions and source notes aid audits but do not freeze moving upstream release channels.
