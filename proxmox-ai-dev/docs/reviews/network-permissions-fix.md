# Network startup and resume fix: 1.0.1

The reported container had `eth0` down/unmanaged and networkd reported a configuration read permission error. Full-path inspection identified root-owned `/etc` at `0700`; its network directory and file were already `0755`/`0644`. Reading the interface configuration as `systemd-network` failed. This confirms a parent-directory traversal failure, not an invalid DNS-server address.

The original installer applied `umask 077` around Proxmox setup as well as private state. Proxmox's setup uses directory creation helpers that honor the process mask. The fix scopes Proxmox creation/startup/template operations to `022`, uses `022` for guest system provisioning, and retains `077` for host state, development-user commands and version manifests. Public Neovim/T3/Docker directories have explicit modes. [Proxmox setup helpers](https://raw.githubusercontent.com/proxmox/pve-container/master/src/PVE/LXC/Setup/Base.pm).

Resume now decodes the `pct config` description once before comparing the exact ownership marker, rejects mismatched/duplicate fields, and keeps the original hostname and unprivileged checks. Only a confirmed owned 1.0.0 resume with `/etc` exactly `0700` receives the targeted `0755` repair and guest network restart. There is no recursive chmod, resolver replacement, AppArmor change, privileged conversion or CT recreation.

Before packages, a bounded network stage checks eth0 IPv4 configuration, its default route and Ubuntu hostname resolution. All APT index updates use `--error-on=any` so a transient resolution failure cannot appear successful. [APT option reference](https://manpages.debian.org/bookworm/apt/apt-get.8.en.html).

## Verification performed

Temporary local fixtures exercised the actual creation function with mocked Proxmox commands and Perl `File::Path` directory creation. The pristine version produced `/etc=0700`; the fixed version produced `/etc=0755`. Host state stayed `0600` in both cases. This reproduces the mask boundary, not a full Proxmox/template extraction.

Additional temporary fixtures confirmed the guest system mask is `022`, development-user execution is `077`, and the user mask does not leak into the surrounding system stage. Plain/percent-encoded ownership markers pass; foreign, privileged, renamed and duplicate-marker cases fail. Network readiness passes with address/route/DNS and fails before packages when the route is missing. The targeted repair is limited to saved 1.0.0/0700 cases. No test files are added to the repository, per the user's preference.

Bash syntax and ShellCheck 0.12.0 passed for the installer and all twelve generated guest stages. SC2329 is disabled only in their shared header because not every stage calls every shared helper. No actual host/container changes were executed by the agent. The user executed the targeted repair and reported eth0 UP with an IPv4 address and successful Ubuntu hostname resolution. End-to-end provisioning and account/service validation remain separate deployment checks.
