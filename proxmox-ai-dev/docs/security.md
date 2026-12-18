# Security and credentials

## Host and container boundary

The host runs only Proxmox control commands, template downloads, checks and installer-state writes. Only the owned CT receives package repositories, users and development tools. The CT remains unprivileged, with Docker-required nesting/keyctl and TUN access. AppArmor is preserved. Docker failures stop provisioning; they never trigger a privileged conversion.

LXC and nested Docker share the host kernel. Treat this workstation as trusted development infrastructure rather than strong isolation for hostile code. Docker group membership is root-equivalent inside the LXC and is granted only after explicit approval. Nesting exposes additional kernel interfaces; use a separate VM if your workload requires a stronger boundary. [Proxmox LXC configuration](https://raw.githubusercontent.com/proxmox/pve-container/master/src/PVE/LXC/Config.pm).

## Administration and SSH recovery

The development user's password starts locked and it is not added to the general sudo group. SSH password/keyboard-interactive authentication and root SSH login are disabled after effective configuration checks. The only default passwordless sudo permission runs the root-owned restricted preview helper.

Use the Proxmox host Shell for administration:

```sh
pct enter 123
# Now root inside the guest:
docker compose -f /home/dev/projects/hello/compose.yaml up -d
```

Only run Docker/project files you trust: Compose itself can grant root access. To deliberately enable password-protected general sudo, set the development user's password and add it to sudo from `pct enter`; this is a manual administrator decision. Direct guest-console login may require setting a console password; the Proxmox host's `pct enter` recovery path does not depend on guest SSH.

The Mac public key in `authorized_keys` permits incoming connections. The separate LXC GitHub key permits outgoing Git operations. Never copy the Mac's private key into the workstation.

## GitHub trust and stored credentials

The installer downloads GitHub host keys through the official HTTPS metadata API, calculates the Ed25519 fingerprint and compares it with the expected official fingerprint. It configures strict host checking using a dedicated known-hosts file. A rotation fails closed and requires reviewing the current official source. [GitHub SSH fingerprints](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints).

GitHub CLI runs as dev in a real PTY, with a clean environment and its correct HOME. It handles device login and any key generation/upload; existing private keys are not overwritten by installer code. Its plaintext fallback credentials are normally in `~/.config/gh/hosts.yml`; the directory is restricted to 700 and files to 600. `gh auth status` identifies the actual store. The T3 service and providers run as the same user, so treat all of them as able to access that user's credentials. [GitHub authentication](https://cli.github.com/manual/gh_auth_login).

A passphrased SSH key needs an unlocked ssh-agent for unattended SSH operations. Do not remove the passphrase to fix a service. One option is a dedicated systemd user ssh-agent with a socket under `/run/user/$(id -u)/`, and a matching `SSH_AUTH_SOCK` environment value in the T3 unit drop-in. Load the key with `ssh-add` interactively after each reboot; restart T3 after changing its environment. Anyone who controls the dev account can use an unlocked agent. The installer marks batch SSH verification incomplete until usable authentication exists.

## Private network and previews

There is no Tailscale operator grant. `preview` invokes a root-owned helper through one narrow sudo rule. That helper validates argument counts and ports, accepts only localhost HTTP targets, owns its state in a root-only directory and checks exact Serve routes before removal. It changes to a trusted working directory and uses isolated Python to prevent importing code from a project directory.

Tailscale operator access would allow broader daemon management, including Serve and Funnel settings. This installer never grants it, configures Funnel or changes tailnet policy. Review access rules for SSH, T3 HTTPS 443, and selected preview ports in your tailnet admin console. HTTPS certificate names can appear in public certificate-transparency logs even when the service is private. [Serve access and prerequisites](https://tailscale.com/docs/features/tailscale-serve).

SSH initially listens on the guest's available interfaces, including LAN. To restrict it, first confirm a separate working Tailscale SSH connection and retain Proxmox host access. Apply a reviewed **guest-only INPUT** rule allowing established connections and TCP 22 on `tailscale0`, then reject new SSH on `eth0`; account for IPv4 and IPv6. Do not flush chains, change FORWARD policy or alter Docker-managed chains. Tailnet policy should also limit port 22. The installer leaves firewall changes to the administrator to avoid lockout.

Docker defaults to loopback publication for default/new bridge networks; Compose examples also specify `127.0.0.1`. Explicit addresses, older existing networks and host networking can override defaults. Inspect project networking before running it. Logs are bounded at three 10 MB files per container by default; a project can override logging settings. [Docker publishing](https://docs.docker.com/engine/network/port-publishing/).

## T3 and secret handling

T3 retains pairing/authentication and runs as dev on loopback. Its official service receives a predictable PATH and restrictive umask. A root-managed policy locks agent browser access off and disables T3 Connect. It does not prohibit every manual browser feature; avoid built-in browser tabs and `t3 browser setup` to keep browser software absent. [T3 managed policy](https://t3.codes/docs/managed-policy).

Authentication and pairing output goes to the interactive terminal without installer log capture. Host stage logs contain stage names/results only. Do not wrap installation in terminal recording or publish screenshots of login/pairing prompts. Normal application/service logs and account state still exist; protect the entire guest and encrypted backups accordingly.

Official APT packages use signed repositories. GitHub CLI's repository keyring is checked against an explicit published SHA256; Neovim archives are checked against their GitHub release digest. Official mise/T3 installers are downloaded via HTTPS, executed as dev and hashed for audit. Those saved hashes record what ran; they are not an independent signature verification. Review upstream changes before reinstalling.
