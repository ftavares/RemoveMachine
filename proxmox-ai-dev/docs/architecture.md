# Architecture

```text
MacBook / phone (SSH client and local web browser)
             |
       authorized tailnet
             |
Ubuntu 24.04 unprivileged LXC on Proxmox
  OpenSSH :22              -> dev account + Mac public key
  tailscaled               -> persistent private Serve routes
    HTTPS :443             -> 127.0.0.1:3773 T3 Code
    HTTPS :3100            -> 127.0.0.1:3000 Project A
    HTTPS :3101            -> 127.0.0.1:3001 Project B
  dev user manager         -> official t3code.service + lingering
  dev projects             -> native processes or Docker Compose
```

The architectural reference is Mattias Geniar's persistent remote workstation: compute and projects remain on the server while clients reconnect over a private network. This adaptation uses LXC, omits databases and remote browsers, and keeps the client browser local. [Reference architecture](https://ma.ttias.be/remote-coding-environment-vps/).

## Installer layout

`main()` names every step. Numbered sections contain that step's implementation; support functions follow all install sections. The host generates a separate root-owned script for each guest stage using a shared header, copies it with `pct push`, and invokes it with argument arrays. User input is never evaluated as shell text.

The Ubuntu root filesystem is installed when Proxmox creates the container from its template. The next section installs base packages, creates the user, sets timezone and configures PATH. SSH, Git/GitHub, runtimes, Neovim, tmux, Docker, Tailscale, previews and T3 each have independent stages. The host does not install packages or modify its package repositories/networking.

Proxmox creation/startup and guest system provisioning use `umask 022` so system directories remain traversable by service users. Host installer state and user-tool execution retain `umask 077`. An early network stage waits for the guest's IPv4 address, default route and Ubuntu DNS resolution before APT runs; index updates fail on transient errors as well as permanent errors.

## Files and ownership

| Location | Purpose |
|---|---|
| Host `/var/lib/ai-dev-installer/CTID/` | Root-only config, public key, ownership marker, template/version records and stage results |
| CT description | Installer ownership marker, checked on resume |
| Guest `/root/ai-dev-installer/` | Generated scripts, installer hashes and installed versions |
| `/home/dev/projects/` | Repositories and applications |
| `/home/dev/bin/` | Project-session helper and fd link |
| `/home/dev/.local/bin/` | Official user-installed mise/T3 executables |
| `/home/dev/.local/share/mise/shims/` | Node/pnpm resolution in interactive and service processes |
| `/home/dev/.config/nvim/` | Official LazyVim starter, user configuration and plugin lockfile |
| `/home/dev/.tmux.conf` | Terminal session settings |
| `/home/dev/.ssh/` | Incoming authorized key; independent outgoing GitHub key |
| `/home/dev/.t3/` | T3 state and service environment |
| `/etc/t3code/policy.json` | Root-managed T3 policy |
| `/usr/local/libexec/ai-dev-preview` | Restricted root helper |
| `/var/lib/ai-dev-preview/` | Root-owned preview ownership records and lock |

Custom usernames replace `dev` throughout generated paths. The PATH includes user bins and mise shims; zsh startup, bash startup, the user manager and the T3 unit receive explicit configuration. Raw `env -i bash -c ...` has no user initialization; supply the documented PATH or use `mise exec` in such deliberately empty environments.

All development-user execution paths, including interactive account login, explicitly change to that user's home with `env -C`. Setting HOME alone does not change the current directory: `runuser -u` otherwise preserves the caller's directory, which may be inaccessible `/root`.

## Persistence and limitations

T3 uses its official user service and normal pairing/authentication. Lingering starts the manager after reboot. Its PATH lives in a systemd drop-in because `~/.t3/service.env` does not accept PATH. [T3 background service](https://t3.codes/docs/background-service).

Serve is configured with `--bg`. Applications must be kept running separately. T3's native worktrees provide parallel project isolation; the installer adds no orchestration system. [Serve CLI](https://tailscale.com/docs/reference/tailscale-cli/serve).

Default DNS acceptance is disabled. The guest gets one marked `/etc/hosts` entry for its own tailnet name so HTTPS self-checks and T3 pairing can resolve locally. Other names continue through the existing resolver. Refresh that entry after changing tailnet identity or hostname.

Storage, cluster-ID and bridge checks reduce errors but cannot reserve capacity or IDs against other cluster administrators. Proxmox's create operation is the final arbiter. Preview locking serializes the helper; external administrator Serve changes are not transactional. Conflicting/changed routes are rejected conservatively.

Latest stable tools are resolved when installing; the resolved runtime versions and package inventory are recorded. This is reproducible provisioning with a manifest, not a byte-identical locked image. There is no real-host or account integration validation in this development environment.

The Neovim stage records the official LazyVim starter commit, initial plugin lockfile and tree-sitter release in root-owned installer state. The first migration backs up the old editor paths; a successful bootstrap marker prevents subsequent installer runs from syncing or overwriting the user's edited configuration. The initial plugin set is resolved at provisioning time, with the resulting lockfile retained for reproducibility.
