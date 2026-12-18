# Daily use

Use the hostname and username printed at installation. Examples assume `dev` and `ai-dev.YOUR-TAILNET.ts.net`.

## SSH, projects and T3 worktrees

```sh
# On the Mac:
ssh dev@ai-dev.YOUR-TAILNET.ts.net

# In the LXC:
cd ~/projects
gh repo clone OWNER/REPOSITORY
cd REPOSITORY
project-session .
t3 service status
t3 pair --tailscale
```

Open the fresh pairing URL in your Mac or phone browser while connected to Tailscale. In T3, add the existing project directory, configure and authenticate a provider, then create a thread using T3's worktree option for isolated parallel work. Use the native project/worktree UI; do not clone an orchestration framework. Git commits and pushes use the LXC's GitHub SSH key.

Keep pairing URLs out of chat logs, screenshots and command transcripts. If the link expires, run `t3 pair --tailscale` again. The installer publishes the matching HTTPS mapping before pairing so ordinary dev access can reuse it without a broad Tailscale operator grant. [T3 remote access](https://t3.codes/docs/remote-access).

## T3 in tmux with its Tailscale IP

Use this manual mode when you want T3 in tmux and an IP-based URL. Run the commands **inside the LXC as the development user** (`dev` in these examples). Your Mac or phone must be connected to the same tailnet and allowed to reach the LXC on TCP port 3773.

First confirm the **LXC's** Tailscale IPv4 address:

```sh
tailscale ip -4
```

Use that `100.x.y.z` address for remote tailnet access. The LXC's `192.168.x.x` LAN address requires access to that LAN. T3 must listen on the address you use: binding only to the LAN address does not accept connections to its Tailscale address.

Stop and disable the automatic user service. The environment exports also support a development-user shell entered through `su`, where the user-bus environment may be missing:

```sh
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
systemctl --user disable --now t3code.service
```

If T3 is already running in a `t3` tmux session, attach with `tmux attach -t t3` and press **Ctrl-c** to stop it. A session started with T3 as its only command closes when T3 exits. Then create the new session:

```sh
tmux new-session -s t3 'T3_TAILNET_IP=$(tailscale ip -4) && test -n "$T3_TAILNET_IP" && exec t3 serve --host "$T3_TAILNET_IP" --port 3773'
```

This discovers the LXC's current Tailscale IP and binds T3 to that interface. It does not require a DNS hostname. Once T3 is running, press **Ctrl-b**, release it, then press **d** to detach; T3 continues running.

Back at the development user's LXC shell, generate a fresh direct pairing link:

```sh
t3 pair
```

Open the generated IP-based pairing URL in your Mac or phone's browser. Keep its token private. For this mode use `t3 pair` without the Tailscale HTTPS option. The normal address is `http://100.x.y.z:3773/`, with your actual LXC Tailscale IP. The existing HTTPS Serve route to `127.0.0.1:3773` is a separate access mode and will not reach a backend listening only on its Tailscale IP. [T3 binding options](https://t3.codes/docs/cli), [direct private-network pairing](https://t3.codes/docs/remote-access).

To return to the session:

```sh
tmux attach -t t3
```

Press **Ctrl-c** inside the attached session to stop T3. tmux survives SSH disconnections but does not restart after an LXC reboot. The installer normally configures the systemd service; stop manual T3 before rerunning provisioning, then reapply these steps if you want manual tmux operation again.

If the URL is unreachable, run this **inside the LXC**:

```sh
ss -ltnp 'sport = :3773'
```

Its local listening address should be the LXC's Tailscale IP. Then run this in a **local Mac Terminal window**, replacing `100.x.y.z` with that IP:

```sh
curl --noproxy '*' --connect-timeout 5 --max-time 10 -sS -o /dev/null -w 'HTTP %{http_code}\n' http://100.x.y.z:3773/
```

An HTTP response confirms reachability from the Mac. A successful curl inside the LXC confirms only local reachability. If the listener is correct but the Mac cannot connect, check both devices' Tailscale connectivity and the tailnet access rules for TCP 3773.

## Preview commands

```sh
preview start 3000          # Local HTTP :3000 -> private HTTPS :3100
preview start 3001 3101
preview start 3002 3102
preview list
preview url 3101
preview stop 3101
```

Both ports must be 1024–65535, without leading zeroes. HTTPS 443 is reserved for T3. The helper checks that HTTP responds on `127.0.0.1` before publishing. HTTP error responses still establish reachability; application correctness remains your responsibility.

Start native applications on `127.0.0.1`; Docker applications listen on `0.0.0.0` internally and publish as `127.0.0.1:HOST:CONTAINER`. Native Node.js and Compose examples appear in the README. Do not use host networking, direct-routing options or wildcard publication unless you explicitly intend broader exposure.

The helper records its own endpoints and verifies exact routes before changing them. It refuses unmanaged endpoints, extra handlers, public ingress on the selected port, unknown schemas and complex foreground/service configurations. An existing route cannot be adopted just because it points at the desired app. An administrator must inspect conflicts. Do not run Serve `reset` to fix one preview.

Serve configuration persists; the app process does not automatically restart with it. `preview stop` removes the route only. Configure a user service or Compose restart policy when an app should survive reboot.

## Vite and SvelteKit

For an existing Vite/SvelteKit project, configure the **specific** tailnet hostname. A current Vite example:

```ts
// Merge into your existing vite.config.ts; preserve framework plugins.
server: {
  host: '127.0.0.1',
  port: 3000,
  strictPort: true,
  allowedHosts: ['ai-dev.YOUR-TAILNET.ts.net'],
  ws: {
    protocol: 'wss',
    host: 'ai-dev.YOUR-TAILNET.ts.net',
    clientPort: 3100
  }
}
```

Run `pnpm dev --host 127.0.0.1 --port 3000 --strictPort`, then `preview start 3000 3100`. Current Vite uses `server.ws`; versions that predate it use the equivalent `server.hmr` WebSocket options. Match your project's version. Serve proxies WebSockets; inspect the browser's network panel if HMR fails. Do not set `allowedHosts: true` or globally permit CORS. [Vite server options](https://vite.dev/config/server-options).

For SvelteKit, retain its Vite plugin and verify form submissions/auth redirects through the HTTPS origin. For a canonical production origin, current SvelteKit documents `paths.origin`; older adapter releases may use `ORIGIN`. Match the installed version and validate its forwarded-header trust settings. Avoid disabling CSRF/origin checks to make a preview work. [SvelteKit Node adapter](https://svelte.dev/docs/kit/adapter-node#Environment-variables-PROTOCOL_HEADER-HOST_HEADER-and-PORT_HEADER).

## Keep a native app running after reboot

As dev, create `~/.config/systemd/user/hello.service`, adjusting the project and command:

```ini
[Unit]
Description=Hello development server

[Service]
WorkingDirectory=/home/dev/projects/hello
Environment=PATH=/home/dev/bin:/home/dev/.local/bin:/home/dev/.local/share/mise/shims:/usr/local/bin:/usr/bin:/bin
ExecStart=/home/dev/.local/share/mise/shims/node /home/dev/projects/hello/server.mjs
Restart=on-failure
UMask=0077

[Install]
WantedBy=default.target
```

```sh
systemctl --user daemon-reload
systemctl --user enable --now hello.service
journalctl --user -u hello.service
preview start 3000 3100
```

Lingering is already enabled for T3. App logs may contain application secrets; set logging policy appropriately for your application.

## tmux

`project-session /path/to/project` opens or reattaches a session. Its name includes a sanitized directory name and a path hash; paths with spaces are quoted. Inside an existing tmux session it switches clients instead of nesting tmux.

Use `Ctrl-b d` to detach, `Ctrl-b |` for side-by-side panes, `Ctrl-b -` for stacked panes, and `Ctrl-b r` to reload configuration. Windows start at 1; mouse support and 100,000 lines of history are enabled. tmux survives an SSH disconnect, not a reboot.

## Neovim

```sh
nvim .
# Optional language servers, as dev:
pnpm add --global typescript typescript-language-server pyright
```

Restart Neovim after adding language servers. Built-in LSP provides `gd`, `K`, and Space-r-n; Ctrl-x Ctrl-o invokes completion. Space-f opens the fzf file picker, Space-g-s opens Git status, Space-g-d opens Git diff. Relative numbers, search defaults and persistent undo are enabled without a plugin distribution.

Space-y in visual mode uses the available clipboard provider. Remote clipboard behavior depends on your terminal's OSC 52 support and tmux passthrough settings; copy may require client permission, and reading the local clipboard is often unsupported. No remote desktop clipboard service is installed.

## Disk monitoring and manual cleanup

```sh
df -h
ncdu ~/projects
docker system df
git worktree list
```

Inspect before cleanup. `docker image prune` removes dangling images; `docker builder prune` removes eligible build cache after confirmation. Avoid volume pruning unless you have reviewed and backed up its data. Use `git worktree remove /reviewed/path` only after saving changes, then `git worktree prune --dry-run` to inspect stale metadata. T3's worktree management is the preferred UI. Nothing is automatically pruned by this installer.
