# Proxmox AI development workstation

A single interactive Bash script creates an unprivileged Ubuntu 24.04 LXC and provisions a persistent development workstation. Your Mac and phone remain clients; use their own browsers to visit private Tailscale HTTPS endpoints.

## Start here

Read `main()` at the top of `install-ai-dev-lxc.sh`. The numbered sections below it follow the execution order:

1. Configuration and confirmation.
2. LXC creation and Ubuntu installation from a template.
3. Network readiness, Ubuntu setup and development user.
4. Incoming SSH access.
5. Git and GitHub integration.
6. mise, Node.js LTS and pnpm.
7. Neovim with LazyVim.
8. tmux and project sessions.
9. Docker and Compose.
10. Tailscale installation and login.
11. Private website previews.
12. T3 Code, its background service, HTTPS and pairing.
13. Installed versions and final status.

Shared validation and recovery functions live at the bottom. Functions ending in `_script` contain literal scripts executed **inside the LXC**. The installer copies its generated scripts itself; you only transfer one file.

An LXC has no ISO installation step: `pct create` extracts the selected Ubuntu template into its root filesystem. OS setup follows creation.

## Requirements

- Proxmox VE 8 or 9 on amd64, cgroup v2, cluster quorum and a working existing bridge.
- Run as root in an interactive Proxmox host terminal. Host tools `pct`, `pvesh`, `pvesm`, `pveam`, `pveversion`, `python3`, `ssh-keygen`, `flock` and `sha256sum` must already exist.
- Host `/dev/net/tun` must exist. The installer detects device-passthrough support and otherwise uses the documented cgroup v2 configuration on its own stopped CT.
- Enough free storage for the selected disk plus 1 GiB headroom and 2 GiB of template space; combined when using one pool.
- Working outbound DNS/HTTPS and Ubuntu/Docker/Tailscale/GitHub/T3/mise downloads; Docker image registry access for hello-world.
- Your Mac's **public** SSH key, a GitHub account if you choose login, and Tailscale on your clients. Tailnet MagicDNS and HTTPS must be enabled for Serve. Tailnet policy must allow the intended clients and ports.

Docker in an unprivileged LXC depends on the host kernel, storage and confinement configuration. This implementation has not been installed on a real PVE host. A failure retains the CT and does not relax confinement. The first deployment and reboot need manual validation.

## Quick start

### Run from the Proxmox web interface

Open your Proxmox web interface, select the **host node** in the left sidebar, then click **Shell**. Run the installer there as `root`, outside any existing VM or container.

Download only the installer script directly from GitHub into `/root/`. **No clone is needed.** The following command runs it only after the download succeeds:

```sh
curl -fsSL https://raw.githubusercontent.com/ftavares/RemoveMachine/master/proxmox-ai-dev/install-ai-dev-lxc.sh -o /root/install-ai-dev-lxc.sh && bash /root/install-ai-dev-lxc.sh
```

If the script is already downloaded and you want to preview settings before running it, use:

```sh
chmod 700 /root/install-ai-dev-lxc.sh
bash /root/install-ai-dev-lxc.sh --dry-run
bash /root/install-ai-dev-lxc.sh
```

The first invocation previews the configuration without making changes. The second asks for the settings and confirmation, then creates and provisions the LXC. Keep this Shell open for GitHub/Tailscale login and T3 pairing prompts. Installation changes begin only after confirmation.

Alternatively, use the Mac copy commands below. You do not need to copy the documentation or clone the entire repository on Proxmox. If a private repository cannot be downloaded anonymously, use that copy method instead of putting credentials in the URL.

### Copy from your Mac and connect over SSH

On your Mac, from this project directory:

```sh
cat ~/.ssh/id_ed25519.pub
scp proxmox-ai-dev/install-ai-dev-lxc.sh root@PROXMOX_HOST:/root/
ssh -t root@PROXMOX_HOST
```

In the resulting Proxmox host SSH session, run the same commands as in the web Shell:

```sh
chmod 700 /root/install-ai-dev-lxc.sh
/root/install-ai-dev-lxc.sh --dry-run
/root/install-ai-dev-lxc.sh
```

Review storage, bridge and resource prompts; explicitly confirm before creation. Paste the public key when requested. Approve Docker group access only if you accept its root-equivalent privileges. GitHub device login, Tailscale login/DNS consent and T3 pairing are interactive choices. Avoid terminal recording and do not pipe installation through `tee`.

### Resume an interrupted installation

In the Proxmox host Shell, use the CT ID printed during installation:

```sh
bash /root/install-ai-dev-lxc.sh --resume 123
```

Resume checks that the CT belongs to this installer and retains it if another stage fails. It repeats provisioning and refreshes managed configuration; see the recovery notes below before resuming an existing workstation.

Installer 1.0.1 repairs the known `/etc` permission problem when resuming an installer-owned 1.0.0 container whose `/etc` is `0700`. It changes that directory to `0755` and restarts the guest network service. Before installing packages, it waits for the guest IPv4 address, default route and Ubuntu hostname resolution. See [network-permission recovery](docs/troubleshooting.md#eth0-unmanaged-with-permission-denied) for manual repair instructions.

`--dry-run` works offline without root and makes no changes. It previews supplied/default settings; it cannot establish host capacity or select an available CT ID offline. Use `--help` for flags, for example:

```sh
/root/install-ai-dev-lxc.sh --timezone Europe/Lisbon --storage local-zfs
/root/install-ai-dev-lxc.sh --ip 192.168.1.60/24 --gateway 192.168.1.1
```

## Defaults

| Setting | Value |
|---|---|
| CT type / OS | Unprivileged LXC / Ubuntu 24.04 |
| CT ID / hostname | Next cluster-available ID / `ai-dev` |
| CPU / RAM / swap | 2 cores / 8192 MB / 2048 MB |
| Disk / storage / templates | 60 GB / `local-lvm` / `local` |
| Bridge / IP | `vmbr0` / DHCP; optional static IPv4 |
| Boot / timezone / user | Enabled / `Europe/London` / `dev` |
| T3 backend / private HTTPS | `127.0.0.1:3773` / 443 |
| Preview HTTPS | 3100 by default; 1024–65535 allowed |
| General sudo / Docker group / Tailscale operator | No / explicit approval / no |
| Tailscale DNS management | No by default |

## Access after installation

Replace `ai-dev.YOUR-TAILNET.ts.net` with the hostname printed by the installer. Both client and LXC must belong to an authorized tailnet.

```sh
# On your Mac; a printed 100.x.y.z address works too.
ssh dev@ai-dev.YOUR-TAILNET.ts.net

# Inside the LXC, as dev.
gh auth status --hostname github.com
ssh -T git@github.com
cd ~/projects
gh repo clone OWNER/REPOSITORY
# Equivalent: git clone git@github.com:OWNER/REPOSITORY.git

t3 service status
t3 pair --tailscale
```

Open the one-time pairing URL in your **local** browser. T3 is served at `https://ai-dev.YOUR-TAILNET.ts.net/`. No coding provider is installed: install and authenticate a provider later before starting an agent. The managed T3 policy disables agent browser access and T3 Connect; avoid built-in remote browser tabs, which may download browser software on demand.

If GitHub login was skipped, finish as dev:

```sh
gh auth login --hostname github.com --git-protocol ssh --web
gh auth status --hostname github.com
ssh -T git@github.com
```

GitHub's successful SSH test exits 1; require its actual success message and the expected account. Configure your real identity with `git config --global user.name 'YOUR NAME'` and `git config --global user.email 'YOUR VERIFIED OR NOREPLY EMAIL'`.

## Native Node.js preview

Inside the LXC, as dev:

```sh
mkdir -p ~/projects/hello
cd ~/projects/hello
cat > server.mjs <<'JS'
import { createServer } from 'node:http';
createServer((_req, res) => res.end('Hello from the LXC\n'))
  .listen(3000, '127.0.0.1');
JS
project-session .
node server.mjs
# Open another SSH/tmux window:
preview start 3000 3100
preview url 3100
preview list
# Later:
preview stop 3100
```

Visit the printed `https://…:3100/` in your local browser. Stopping a preview removes its route, leaving the app process running. See [usage](docs/usage.md) for worktrees, Vite, SvelteKit and persistence.

## LazyVim

The Neovim stage installs the official [LazyVim starter](https://www.lazyvim.org/installation), a compatible stable Neovim with LuaJIT, and the official tree-sitter CLI. Close running Neovim sessions before the first migration. Existing Neovim configuration, data, state and cache are moved into unique sibling `*.ai-dev-backup.XXXXXXXX/original` locations on the first switch. The installer prints the actual paths and leaves those backups in place.

Initial plugin installation runs as the development user. Subsequent resumes keep your edited configuration and `lazy-lock.json`, and skip the installer plugin sync. Open `nvim` and run `:LazyHealth` after installation; some language tools/parsers initialize independently. A Nerd Font is optional and should be configured in the terminal on your Mac. No LazyVim AI extras are enabled by the installer. See [editor usage](docs/usage.md#neovim-with-lazyvim) for configuration and updates.

## Docker Compose preview

In the same project, create `compose.yaml`:

```yaml
services:
  web:
    image: node:lts-slim
    working_dir: /app
    volumes:
      - .:/app:ro
    command: [node, docker-server.mjs]
    ports:
      - '127.0.0.1:3001:3000'
    restart: unless-stopped
```

Create `docker-server.mjs` using the native example but listen on `0.0.0.0` **inside Docker**. Run `docker compose up -d` if you approved Docker membership, then `preview start 3001 3101`. Otherwise use the host's administrative workflow in [security](docs/security.md). Explicit localhost publication remains required in project configuration. Docker daemon defaults also favor loopback for bridge networks. [Docker port publishing](https://docs.docker.com/engine/network/port-publishing/).

## Recovery, backups and updates

A critical failure exits nonzero and leaves the CT intact. Skipped/failed authentication or pairing exits 2 with an incomplete summary. Inspect before resuming:

```sh
# Proxmox host; use your actual CT ID.
pct enter 123
/root/install-ai-dev-lxc.sh --resume 123
```

Resume requires the original root-only host state and matching CT ownership marker. It repeats provisioning, refreshes managed configs and can install newer stable tools. Back up custom configs first; do not use resume as a daily update command.

Use Proxmox backup jobs to back up the complete CT. Keep the host's `/var/lib/ai-dev-installer/CTID/` separately for resume ownership. Backups contain GitHub/Tailscale/T3 credentials: encrypt and restrict them. Test restores on an isolated network to avoid duplicate Tailscale identities.

T3, Docker and tailscaled start at boot; Serve routes persist. App processes need separate restart configuration. tmux survives SSH loss, **not** a reboot. Update Ubuntu/APT tools administratively; update T3 as dev with `t3 update`, and runtimes with `mise use --global --pin node@lts pnpm@latest`. Recheck service PATH and pairings after updates. Versions are recorded inside `/root/ai-dev-installer/versions.txt`; see [troubleshooting](docs/troubleshooting.md).

Read [architecture](docs/architecture.md), [usage](docs/usage.md), [security](docs/security.md), and [verified official sources](docs/reviews/official-sources.md). Test files are omitted as requested; validation includes shell syntax/static analysis and temporary local fixtures, without agent execution against infrastructure.
