# Official-source verification

Research date: 2026-12-18. These are implementation findings, not an integration-test claim. No installer or infrastructure was executed. Documentation and repository `main`/`master` move; record installed versions and verify each installed CLI's help before relying on optional flags.

## T3 Code: supported baseline

Install the standalone CLI as the development user, with that user's HOME. The documented installer targets `~/.local/bin`; stable is the default, and `T3CODE_VERSION` can select a version. A provider can be configured later, but a thread needs an installed and authenticated provider. The standalone server avoids needing a desktop package. [T3 installation](https://t3.codes/docs/install).

```sh
curl -fsSL https://t3.codes/install.sh | sh
```

Download the installer to a temporary file first in production, fail if download fails, then execute it as the user. That is an engineering adaptation of the official installation path, not a separate installer source.

The supported service is `t3code.service`, installed with `t3 service install`. Configure `~/.t3/service.env` before installation/restart:

```dotenv
T3CODE_HOST=127.0.0.1
T3CODE_PORT=3773
```

Values are literal; shell expansion is unavailable. `PATH` cannot be set in this file. The documented service requires a working systemd user manager and lingering; service status diagnoses missing support. Use `t3 service status` and `t3 service restart` as the normal maintenance interface. Never launch it as root. [T3 background service](https://t3.codes/docs/background-service).

Enable lingering inside the LXC with `loginctl enable-linger dev`. Lingering starts the user's manager at boot and keeps it after logout; verify the manager and user bus exist before invoking user services from root provisioning. [systemd loginctl](https://www.freedesktop.org/software/systemd/man/latest/loginctl.html).

Do not replace the generated T3 unit's `ExecStart` with guessed binary paths. Its official implementation uses a managed launcher, restart handling and a default-target user unit. Apply an ordinary systemd drop-in for the predictable PATH, then reload the user manager. [T3 service implementation](https://raw.githubusercontent.com/pingdotgg/t3code/main/apps/server/src/cloud/bootService.ts), [systemd execution environment](https://www.freedesktop.org/software/systemd/man/latest/systemd.exec.html).

For the default user, a suitable explicit drop-in value is `Environment="PATH=/home/dev/bin:/home/dev/.local/bin:/home/dev/.local/share/mise/shims:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"`. This is a local design choice; substitute the validated username/home when generating it. Also configure shell startup PATH: T3 hydrates and refreshes its environment from login shells and merges it with its current PATH. [T3 shell environment implementation](https://raw.githubusercontent.com/pingdotgg/t3code/main/apps/server/src/os-jank.ts).

## T3 private HTTPS and pairing

Direct Tailscale access is supported independently of T3 Connect. MagicDNS and HTTPS certificates are prerequisites. The supported pairing command is `t3 pair --tailscale`, optionally with `--tailscale-serve-port 443`; the foreground alternative is `t3 serve --tailscale-serve`. Keep pairing output on the interactive terminal and out of logs. [T3 remote access](https://t3.codes/docs/remote-access).

The installer should keep service hosting and HTTPS publication separate: install the official localhost service, configure Tailscale Serve persistently on 443, then let the user generate a fresh pairing URL. The current CLI source supports `T3CODE_TAILSCALE_SERVE` and `T3CODE_TAILSCALE_SERVE_PORT`, but these environment keys are not needed for that design and are not fully described on the service documentation page. [T3 server environment options](https://raw.githubusercontent.com/pingdotgg/t3code/main/apps/server/src/cli/config.ts).

Pairing may configure Serve itself. Current source checks for another endpoint owner, defaults tokens to five minutes, and accepts `--ttl`, `--label`, `--scope`, `--base-dir`, `--tailscale` and `--tailscale-serve-port`. There is no verified `--base-url` option. It may print a certificate/readiness warning and still return successfully; therefore verify HTTPS separately, using `/.well-known/t3/environment`, and compare its environment identity with the localhost result. [T3 pairing implementation](https://raw.githubusercontent.com/pingdotgg/t3code/main/apps/server/src/cli/pair.ts).

When the T3 process manages Serve directly, its implementation can remove its root route on shutdown and repair missing mappings later. An externally managed persistent mapping avoids depending on that lifecycle. Always verify the actual running service, loopback binding, and HTTPS response after setup and a real reboot. [T3 Tailscale lifecycle implementation](https://raw.githubusercontent.com/pingdotgg/t3code/main/packages/tailscale/src/tailscale.ts).

Current T3 can lazily download Chromium when its built-in remote browser is first used. Avoid built-in browser tabs and `t3 browser setup`; local client browsers and external previews meet this project's workflow. This is a product capability to document, not a reason to install browser dependencies. [T3 remote browser behavior](https://t3.codes/docs/remote-access).

Optional hardening supported by current documentation: validate a policy with `t3 policy check`, place it at `/etc/t3code/policy.json`, and inspect it with `t3 policy show`. A policy can lock `settings.enableAgentBrowserAccess` to false and set `limits.connect` false while allowing remote clients. Agent browser access is narrower than disabling every manual browser surface. Unknown policy keys prevent startup, so validate against the installed stable release before deployment. [T3 managed policy](https://t3.codes/docs/managed-policy).

## Tailscale installation, permissions and Serve

Ubuntu Noble has official signed APT repository files at `https://pkgs.tailscale.com/stable/ubuntu/noble.noarmor.gpg` and `https://pkgs.tailscale.com/stable/ubuntu/noble.tailscale-keyring.list`. Follow those repository instructions inside the LXC only. [Tailscale stable packages](https://pkgs.tailscale.com/stable/).

Serve remains private to the tailnet and follows tailnet access controls. HTTPS enablement may require interactive consent; do not silently change tailnet-wide settings. The documentation notes that the enablement flow can also make Funnel available as a capability, so distinguish permission availability from an actual public Funnel endpoint. Never configure Funnel for this project. [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve).

Verified command forms, to be run only after ownership/conflict checks:

```sh
tailscale serve --bg --https=443 http://127.0.0.1:3773
tailscale serve --bg --https=3100 http://127.0.0.1:3000
tailscale serve status --json
tailscale serve --https=3100 --set-path=/ off
```

`--bg` survives reboot; the app backend still needs independent persistence. Always name `--set-path=/` when removing the helper's root route, preserve unrelated paths, and never use global `reset`. `get-config`/`set-config` are documented around Tailscale Services; avoid substituting them for ordinary node-level preview management. [Serve CLI reference](https://tailscale.com/docs/reference/tailscale-cli/serve).

Serve JSON has `TCP` port keys and `Web` keys of `FQDN:port`; web handlers are under `Handlers`, with `Proxy` indicating backend targets. `AllowFunnel` describes public ingress; `Foreground` can hold ephemeral configuration; `Services` can hold service-specific configuration. Treat unexpected schemas as an error instead of assuming a port is unused. [Official Serve configuration type](https://raw.githubusercontent.com/tailscale/tailscale/main/ipn/serve.go).

Implementation recommendation: accept JSON `null` as no configuration; fail on malformed JSON. Check top-level and foreground listeners for collisions, protect 443, and recheck the exact root proxy before deleting any owned preview. Store ownership separately; route presence alone does not establish ownership. A local file lock serializes this helper's own operations, but cannot stop another administrator changing Serve concurrently. These are conservative helper design choices, not a transactional guarantee from the CLI.

`tailscale set --operator=dev` grants broad local Tailscale management, including Serve and Funnel targets. Obtain explicit approval for it. Without approval, use a tightly validated root-owned helper through sudo for publication, and invoke ordinary `t3 pair --tailscale` only once the root-created mapping already resolves to the same environment; current pairing source returns early for an existing matching route. File, directory and Unix socket serving still require root even with an operator. [Tailscale operator permissions](https://tailscale.com/docs/reference/troubleshooting/linux/linux-operator-permission), [T3 pairing implementation](https://raw.githubusercontent.com/pingdotgg/t3code/main/apps/server/src/cli/pair.ts).

## Proxmox TUN and Docker prerequisites

Current Tailscale documentation gives these host commands:

```sh
pct set CTID --dev0 /dev/net/tun
pct set CTID --features keyctl=1,nesting=1
```

It documents older cgroup2 configuration as `lxc.cgroup2.devices.allow: c 10:200 rwm` plus a bind mount of `/dev/net/tun` to `dev/net/tun` with `bind,create=file`. A running container requires shutdown/start for device changes. [Tailscale unprivileged LXC guide](https://tailscale.com/docs/features/containers/lxc/lxc-unprivileged).

Current Proxmox source supports `devN` with a device path and optional mode/uid/gid. It explicitly describes keyctl as required for Docker and nesting as exposing host procfs/sysfs details. Do not infer that nesting makes Docker a strong boundary. [Proxmox LXC schema](https://raw.githubusercontent.com/proxmox/pve-container/master/src/PVE/LXC/Config.pm).

The exact first Proxmox package release introducing device passthrough was not established from the accessible primary sources. For PVE 8/9 support, inspect the installed command/schema rather than guessing from the major version. Prefer `dev0` when supported; if using the documented cgroup2 fallback, only alter the newly created owned CT's config while stopped. Verify `/dev/net/tun` inside the CT after start. Do not change privilege, AppArmor, global host configuration, or existing containers to recover from failure.

## mise, Node.js and pnpm

The official user installer is `curl -fsSL https://mise.run | sh`; its executable is `~/.local/bin/mise`. Shell activation is optional for scripts using `mise exec`. [mise getting started](https://mise.jdx.dev/getting-started.html).

Use `mise use --global --pin node@lts pnpm@latest` as the provisioning command, recording resolved versions. `node@lts` selects the current LTS line; mise can install pnpm as a separate tool without Corepack. Verify both with actual `--version` executions. [mise Node.js version selection](https://mise.jdx.dev/lang/node.html), [mise Node.js cookbook](https://mise.jdx.dev/mise-cookbook/nodejs.html).

The user shim directory is `~/.local/share/mise/shims`. Shims resolve tools using the current project's config and work in processes that do not source interactive startup files. Put shims on the explicit service PATH and user shell PATH. `command -v node` alone is insufficient because a shim can exist without a usable selected runtime. [mise shims](https://mise.jdx.dev/dev-tools/shims.html).

## GitHub authentication and host identity

Use the official APT repository at `https://cli.github.com/packages`, with a dedicated signed-by keyring. Its installation document publishes keyring fingerprints and SHA256/SHA512 checksums, permitting verification before adding the repository. [GitHub CLI Linux installation](https://github.com/cli/cli/blob/trunk/docs/install_linux.md).

Run the requested interactive login as dev with a real TTY:

```sh
gh auth login --hostname github.com --git-protocol ssh --web
```

SSH mode offers existing-key upload or new key generation. The OAuth token normally uses an OS credential store but can fall back to plaintext; `gh auth status` reports its location. Protect `~/.config/gh` and its credential files and avoid printing token content. [GitHub CLI login](https://cli.github.com/manual/gh_auth_login).

The official Ed25519 GitHub host fingerprint on the research date is `SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU`. Obtain host keys via GitHub's official HTTPS metadata endpoint or its published known_hosts entries, calculate the candidate's fingerprint with `ssh-keygen`, and compare before installing it. Do not trust network keyscan output on its own. [GitHub SSH fingerprints](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints).

The metadata endpoint `https://api.github.com/meta` supplies `ssh_keys` and `ssh_key_fingerprints`. Query it at installation time: GitHub warns that the documentation's response contains illustrative values. Keep existing known_hosts entries; a contradictory existing GitHub entry should require investigation rather than overwrite. [GitHub metadata API](https://docs.github.com/en/rest/meta/meta#get-github-meta-information).

GitHub's SSH test normally exits 1 after successful authentication. Require both that status and the expected authenticated username/message; a generic exit 1 is insufficient. `gh api user --jq .login` provides the authenticated account for comparison. Do not create or push a repository to test access. [GitHub SSH connection test](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/testing-your-ssh-connection).

## Remaining integration checks

Real PVE 8/9 container creation, unprivileged Docker startup, user-manager bootstrap, interactive OAuth, tailnet policy/HTTPS consent, actual client pairing and reboot persistence require the user's infrastructure and accounts. They were not tested by this research. Fail the relevant stage and leave the CT intact when a prerequisite fails; do not claim these external checks passed from unit tests or successful command parsing.
