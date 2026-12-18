# LazyVim provisioning sources

Verified 2026-12-18 against official documentation, upstream source, and live GitHub release assets. Research only; no container or host changes were performed.

## Official bootstrap and ownership

The documented installation is `git clone https://github.com/LazyVim/starter ~/.config/nvim`, remove the newly cloned `.git` directory, then start Neovim. The official starter is therefore permitted by this project's official-sources rule. Its `lua/config/lazy.lua` bootstraps `folke/lazy.nvim` from the `stable` branch, imports `lazyvim.plugins`, then user `plugins`. Do not substitute another starter. [LazyVim installation](https://www.lazyvim.org/installation), [starter bootstrap](https://github.com/LazyVim/starter/blob/main/lua/config/lazy.lua).

Recommended installer policy (project design, rather than an upstream guarantee): create the starter as the development user only when no configuration exists. When replacing the previously generated minimal configuration, preserve it in a unique backup first. Preserve unknown configurations and symlinks. Remove `.git` only from the fresh clone. Save the cloned commit in root-owned installer state before removing `.git`. A successful-bootstrap marker should be written only after dependency checks and plugin installation succeed. Subsequent provisioning should preserve edited files and the generated lockfile and skip plugin sync after success. A failed initial bootstrap may be retried against its existing managed clone without cloning over it.

## Dependencies and Tree-sitter

LazyVim requires Neovim >=0.11.2 with LuaJIT and Git >=2.19; a C compiler is required for parser builds. The current Tree-sitter integration checks for the CLI, C compiler, `tar`, and `curl`, and tries Mason installation if the CLI is missing. [LazyVim requirements](https://github.com/LazyVim/LazyVim#%EF%B8%8F-requirements), [Tree-sitter dependency checks](https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/util/treesitter.lua).

Current `nvim-treesitter` requires CLI >=0.26.1 and explicitly says to install it **not through npm**. This also applies to the Tree-sitter commit LazyVim selects for Neovim <0.12. Use an official release binary; the CLI project documents prebuilt releases and `cargo install --locked tree-sitter-cli` as installation paths. Node is needed to generate grammars; a C/C++ toolchain is needed to run/test parsers. [Current requirements](https://github.com/nvim-treesitter/nvim-treesitter#requirements), [LazyVim-selected Tree-sitter requirements](https://github.com/nvim-treesitter/nvim-treesitter/blob/7caec274fd19c12b55902a5b795100d21531391f/README.md#requirements), [CLI installation](https://github.com/tree-sitter/tree-sitter/blob/master/crates/cli/README.md#installation).

Live `GET https://api.github.com/repos/tree-sitter/tree-sitter/releases/latest` returned `v0.27.3` with these assets and their non-null `digest` fields. Both assets were fetched into memory and their SHA-256 and ZIP membership checked; each ZIP contains exactly the single executable `tree-sitter`. [Official release](https://github.com/tree-sitter/tree-sitter/releases/tag/v0.27.3), [release API](https://api.github.com/repos/tree-sitter/tree-sitter/releases/latest).

| Container architecture | Asset | SHA-256 |
| --- | --- | --- |
| amd64 / x86_64 | `tree-sitter-cli-linux-x64.zip` | `89ec9033f64b5880b46a15b3cc00c4683ac08f649315b79c88c43a3c65a374d2` |
| arm64 / aarch64 | `tree-sitter-cli-linux-arm64.zip` | `9dae6d93f89b8b436dc117e87b5cc45fbbb425b2188c24b0e70df369eebecc3b` |

Use `browser_download_url` for the matching asset, require a `sha256:` digest, download to a temporary directory, verify before extracting, extract only `tree-sitter`, install root-owned mode 0755 at `/usr/local/bin/tree-sitter`, and run `tree-sitter --version`. Fail on unknown architectures or absent digests. Both ZIP and legacy gzip assets are published; ZIP construction uses `zip -j`, matching the verified flat executable path. The Linux binaries target GNU libc and build on Ubuntu 24.04; validate execution on the target OS before recording success. [Release packaging](https://github.com/tree-sitter/tree-sitter/blob/v0.27.3/.github/workflows/release.yml#L58), [build targets](https://github.com/tree-sitter/tree-sitter/blob/v0.27.3/.github/workflows/build.yml#L34).

## Headless installation, lockfile, and failure detection

The exact documented unattended command is:

```sh
nvim --headless '+Lazy! sync' +qa
```

The bang waits for completion. `sync` runs install, clean, and update; it updates plugin revisions. `install` installs missing plugins, and `restore` uses the lockfile. Therefore run initial sync only for a newly managed installation, and leave future updates to the user. [lazy.nvim usage](https://lazy.folke.io/usage).

The current official starter contains neither `lazy-lock.json` nor `lazyvim.json`. Do not assume it ships frozen plugin revisions. Lazy creates/updates the lockfile locally; upstream recommends committing it and using `:Lazy restore` to reproduce installed versions elsewhere. Preserve it across provisioning reruns. Pinning the starter commit alone does not pin the initial resolved plugin set. [Starter repository](https://github.com/LazyVim/starter), [lockfile documentation](https://lazy.folke.io/usage/lockfile).

Source inspection shows that waiting alone does not propagate failed tasks into the Neovim process exit status. A failed task is stored on `plugin._.tasks`, with `task:has_errors()`. In headless mode, the default `headless.process=true` routes process output directly and skips the normal subprocess error log path; set `require("lazy.core.config").options.headless.process=false` before the explicit synchronous installation. Then inspect stored tasks, missing plugin installations, and `vim.v.errmsg`; exit with `:cquit 1` for failure. These inspection fields are internal APIs and should be tested when updating lazy.nvim. [Task execution/error state](https://github.com/folke/lazy.nvim/blob/main/lua/lazy/manage/task/init.lua), [manager sync implementation](https://github.com/folke/lazy.nvim/blob/main/lua/lazy/manage/init.lua), [runner completion](https://github.com/folke/lazy.nvim/blob/main/lua/lazy/manage/runner.lua).

Illustrative bootstrap Lua to execute after normal starter initialization (and within a shell timeout):

```lua
local ok, err = xpcall(function()
  local cfg = require("lazy.core.config")
  assert(cfg.plugins.LazyVim, "LazyVim specification was not loaded")
  cfg.options.headless.process = false
  require("lazy").sync({ wait = true, show = false })
  local errors = {}
  for name, plugin in pairs(cfg.plugins) do
    if plugin.url and not plugin._.installed then
      errors[#errors + 1] = name .. ": missing installation"
    end
    for _, task in ipairs(plugin._.tasks or {}) do
      if task:has_errors() then
        errors[#errors + 1] = name .. ": " .. task:output(vim.log.levels.ERROR)
      end
    end
  end
  if vim.v.errmsg ~= "" then errors[#errors + 1] = vim.v.errmsg end
  assert(#errors == 0, table.concat(errors, "\n"))
end, debug.traceback)
if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
else
  vim.cmd("qa")
end
```

This detects lazy task errors, not completion of every independently asynchronous Mason/parser operation. Do not describe plugin-sync success as proof that all language tools and parser builds completed. Tree-sitter's API documents explicitly waiting for parser installation; separate tool verification is needed if provisioning promises those tools are ready. [Tree-sitter synchronous installation](https://github.com/nvim-treesitter/nvim-treesitter#setup).

## Provider/browser/database installation boundary

Current core LSP defaults configure Lua language server and ensure Mason packages `stylua` and `shfmt`. Configured supported LSP servers feed Mason's `ensure_installed`; this is not installation of every package in the registry. Current default extra groups are picker, completion, and explorer; no AI extra is selected by default. Thus a fresh unchanged official starter does not request Claude Code, Codex CLI, browsers, or database servers through these paths. This is an inference from the inspected current specifications, not a permanent promise about floating upstream releases. [Core LSP/Mason specifications](https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/plugins/lsp/init.lua), [default extras](https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/init.lua#L401).

Do not add AI, database, or browser-related extras in this installer. The optional Sidekick AI extra explicitly adds the Copilot LSP configuration, which can enter automatic Mason installation. Optional language extras can add tools and build hooks too; the Markdown extra includes a preview installation hook. An existing user-edited configuration can contain arbitrary installer hooks, so provisioning should not execute sync against unknown configurations. [Sidekick extra](https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/plugins/extras/ai/sidekick.lua), [Markdown extra](https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/plugins/extras/lang/markdown.lua).
