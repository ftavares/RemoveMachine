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

## Neovim with LazyVim

As the development user:

```sh
nvim .
```

The installer uses LazyVim's official starter and bootstraps its initial plugins. In Neovim, run `:LazyHealth` and `:checkhealth` to inspect the actual environment. Use `:Lazy` to inspect/update plugins and `:LazyExtras` to enable optional language support; `:Mason` manages supported language tools. Press Space and wait for the keybinding menu instead of using the old minimal-config shortcuts. See [official LazyVim documentation](https://www.lazyvim.org/installation).

Customize `~/.config/nvim/lua/config/options.lua`, `keymaps.lua`, `autocmds.lua` and files under `lua/plugins/`. Keep `lazy-lock.json` with your configuration/backups so you can reproduce plugin revisions with `:Lazy restore`. Later installer resumes preserve these files and do not run the initial plugin sync again.

On the first migration, each existing config/data/state/cache path is moved into its own unique `PATH.ai-dev-backup.XXXXXXXX/original` location. To restore your old setup, close Neovim, move the current paths aside and restore the corresponding `original` paths from the backups printed during installation. Avoid mixing the old configuration with a new distribution's plugin data. Backups are not deleted automatically.

Neovim, compiler/build utilities, curl, Git, fd, ripgrep and the official tree-sitter CLI are installed in the LXC. Initial plugins have a 20-minute bootstrap timeout; individual Mason tools and parser downloads can finish independently and should be checked interactively. GitHub access is required for plugins and updates. An optional Nerd Font belongs in your Mac's terminal settings; a remote desktop is unnecessary. Lazygit is optional and is not installed automatically.

Clipboard behavior depends on your terminal's OSC 52 support and tmux passthrough settings; copy may require client permission, and reading the local clipboard is often unsupported. No remote desktop clipboard service or AI/provider extra is installed by this editor setup.

## Disk monitoring and manual cleanup

```sh
df -h
ncdu ~/projects
docker system df
git worktree list
```

Inspect before cleanup. `docker image prune` removes dangling images; `docker builder prune` removes eligible build cache after confirmation. Avoid volume pruning unless you have reviewed and backed up its data. Use `git worktree remove /reviewed/path` only after saving changes, then `git worktree prune --dry-run` to inspect stale metadata. T3's worktree management is the preferred UI. Nothing is automatically pruned by this installer.
