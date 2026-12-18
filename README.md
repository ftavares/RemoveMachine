# Proxmox AI development workstation

Create an unprivileged Ubuntu 24.04 LXC with SSH, Git/GitHub, Node.js, Neovim, tmux, Docker, Tailscale previews and T3 Code.

## Run directly from GitHub on Proxmox

In the Proxmox web interface, select your **host node → Shell**. Run as `root` on the host, outside an existing VM or container. You only download the installer script; **no Git clone is needed**.

```sh
curl --fail --location \
  https://raw.githubusercontent.com/ftavares/RemoveMachine/master/proxmox-ai-dev/install-ai-dev-lxc.sh \
  --output /root/install-ai-dev-lxc.sh &&
bash /root/install-ai-dev-lxc.sh
```

The installer asks for configuration, your Mac's SSH public key and explicit confirmation before creating the LXC. Keep the Shell open for optional account authentication and pairing.

The command above uses `master` after the installer PR is merged. To run the current feature branch before merging:

```sh
curl --fail --location \
  https://raw.githubusercontent.com/ftavares/RemoveMachine/feature/proxmox-ai-dev/proxmox-ai-dev/install-ai-dev-lxc.sh \
  --output /root/install-ai-dev-lxc.sh &&
bash /root/install-ai-dev-lxc.sh
```

To preview settings without changes, after downloading:

```sh
bash /root/install-ai-dev-lxc.sh --dry-run
```

To resume an installer-owned container after investigating an interrupted installation, replace `123` with its CT ID:

```sh
bash /root/install-ai-dev-lxc.sh --resume 123
```

See the [full installation guide](proxmox-ai-dev/README.md) for prerequisites, defaults, access commands, examples and recovery limitations. This installer has not been run against real Proxmox infrastructure during development.
