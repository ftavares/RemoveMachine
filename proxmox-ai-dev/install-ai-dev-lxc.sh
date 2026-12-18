#!/usr/bin/env bash
# Proxmox AI development workstation — copy this one file to your PVE host.
# Run as root: ./install-ai-dev-lxc.sh
# Preview only: ./install-ai-dev-lxc.sh --dry-run
#
# Read main() for the sequence, then the matching numbered sections below.
# *_script functions contain literal Bash that runs INSIDE the LXC.
# Host functions create/control only the selected, installer-owned container.
# Ubuntu is installed by extracting its template during `pct create`; there is
# no separate ISO installation or guest kernel in an LXC.
set -Eeuo pipefail
umask 077
VERSION=1.1.0

# =============================================================================
# Installation sequence
# =============================================================================

main() {
  parse_args "$@"

  if ((DRY_RUN)); then
    [[ -z $RESUME ]] || fail '--dry-run cannot load root-only resume state'
    show_config
    printf 'DRY RUN: no files, downloads, container commands or system changes.\n'
    printf 'Host inventory, SSH key, CT ID and capacity are checked during installation.\n'
    return
  fi

  preflight
  exec 8>/run/lock/ai-dev-installer.lock
  flock -n 8 || fail 'Another installer is running'

  WORK=$(mktemp -d)
  trap 'rm -rf -- "$WORK"' EXIT

  if [[ -n $RESUME ]]; then
    STATE=/var/lib/ai-dev-installer/$RESUME
    load_config
    show_config
    confirm "Resume owned CT $CTID? Managed configuration will be refreshed" || fail 'Cancelled'
  else
    configure_new_container
    trap on_error ERR
    create_lxc_with_ubuntu
  fi

  trap on_error ERR
  start_lxc
  prepare_guest_directory
  repair_legacy_etc_permissions

  INCOMPLETE=0
  DNSNAME=''
  TSIP=''

  # Each step below has its own section in this file, in the same order.
  run_stage network         network_ready_script
  run_stage ubuntu-setup     ubuntu_setup_script
  run_stage ssh             ssh_setup_script
  run_stage git-github      git_github_script
  github_setup
  run_stage runtimes        runtimes_script
  run_stage neovim          neovim_script
  run_stage tmux            tmux_script
  run_stage docker          docker_script
  run_stage tailscale      tailscale_script
  tailscale_setup
  run_stage previews        previews_script
  run_stage t3              t3_script

  if [[ -n $DNSNAME ]]; then
    publish_t3_https
  else
    record t3-https skipped
    record t3-pairing skipped
    INCOMPLETE=1
  fi

  run_stage versions versions_script
  finish_installation
}

# =============================================================================
# 01. Configuration, SSH public key and confirmation
# =============================================================================
# Runs on the Proxmox host. No container is created until you confirm.

parse_args() {
  # Defaults. Every value can be overridden interactively or by a CLI flag.
  CTID=auto
  HOSTNAME=ai-dev
  CORES=2
  MEMORY=8192
  SWAP=2048
  DISK=60
  STORAGE=local-lvm
  TEMPLATE_STORAGE=local
  BRIDGE=vmbr0
  IP=dhcp
  GATEWAY=''
  TIMEZONE=Europe/London
  DEVUSER=dev
  ONBOOT=1
  KEYFILE=''
  DRY_RUN=0
  RESUME=''
  while (($#)); do
    case $1 in
      --help|-h) usage; exit 0 ;;
      --dry-run) DRY_RUN=1; shift; continue ;;
      --ctid|--hostname|--cores|--memory|--swap|--disk|--storage|--template-storage|--bridge|--ip|--gateway|--timezone|--user|--onboot|--ssh-key-file|--resume)
        (($# >= 2)) && [[ $2 != --* ]] || fail "Missing value for $1" ;;
      *) fail "Unknown argument: $1" ;;
    esac
    case $1 in
      --ctid) CTID=$2 ;;
      --hostname) HOSTNAME=$2 ;;
      --cores) CORES=$2 ;;
      --memory) MEMORY=$2 ;;
      --swap) SWAP=$2 ;;
      --disk) DISK=$2 ;;
      --storage) STORAGE=$2 ;;
      --template-storage) TEMPLATE_STORAGE=$2 ;;
      --bridge) BRIDGE=$2 ;;
      --ip) IP=$2 ;;
      --gateway) GATEWAY=$2 ;;
      --timezone) TIMEZONE=$2 ;;
      --user) DEVUSER=$2 ;;
      --onboot) ONBOOT=$2 ;;
      --ssh-key-file) KEYFILE=$2 ;;
      --resume) RESUME=$2; CTID=$2 ;;
    esac
    shift 2
  done
  validate_config
}

configure_new_container() {
  [[ $CTID != auto ]] || CTID=$(pvesh get /cluster/nextid --output-format json | python3 -I -c 'import json,sys; print(json.load(sys.stdin))')
  ask 'CT ID' "$CTID" CTID
  ask 'Hostname' "$HOSTNAME" HOSTNAME
  ask 'CPU cores' "$CORES" CORES
  ask 'Memory MB' "$MEMORY" MEMORY
  ask 'Swap MB' "$SWAP" SWAP
  ask 'Disk GB' "$DISK" DISK
  ask 'Disk storage' "$STORAGE" STORAGE
  ask 'Template storage' "$TEMPLATE_STORAGE" TEMPLATE_STORAGE
  ask 'Network bridge' "$BRIDGE" BRIDGE
  ask 'IP: dhcp or IPv4/CIDR' "$IP" IP
  if [[ $IP != dhcp ]]; then
    ask 'IPv4 gateway' "$GATEWAY" GATEWAY
  else
    GATEWAY=''
  fi
  ask 'Timezone' "$TIMEZONE" TIMEZONE
  ask 'Development username' "$DEVUSER" DEVUSER
  ask 'Start at boot (0 or 1)' "$ONBOOT" ONBOOT
  validate_config
  verify_resources
  verify_ct_free
  STATE=/var/lib/ai-dev-installer/$CTID
  [[ ! -e $STATE ]] || fail "Previous state exists at $STATE; inspect it and use --resume $CTID for an owned CT"
  show_config
  printf 'The development user has no general sudo access. Use pct enter for administration.\nIncoming Mac SSH key and outgoing GitHub key are separate.\n'
  DOCKER_GROUP=no
  if confirm 'Docker group grants root-equivalent control of the LXC. Explicitly grant this to the development user?'; then
    DOCKER_GROUP=yes
  fi
  confirm 'Create this LXC and provision it now?' || fail 'Cancelled without creating a container'
  printf 'On your Mac: cat ~/.ssh/id_ed25519.pub\nPaste only the public key, or provide its path on this Proxmox host.\n'
  ask 'Public-key file path (leave empty to paste)' "$KEYFILE" KEYFILE
  if [[ -n $KEYFILE ]]; then
    [[ -f $KEYFILE ]] || fail 'Public-key file does not exist'
    cp -- "$KEYFILE" "$WORK/incoming.pub"
  else
    read -r -p 'SSH public key: ' PUBLIC_KEY </dev/tty
    printf '%s\n' "$PUBLIC_KEY" > "$WORK/incoming.pub"
  fi
  validate_key "$WORK/incoming.pub"
  install -d -m 700 "$STATE"
  cp -- "$WORK/incoming.pub" "$STATE/incoming.pub"
  MARKER="ai-dev-installer:$(cat /proc/sys/kernel/random/uuid)"
  save_config
  pveversion > "$STATE/host-version.txt"
  printf '%s\n' "$VERSION" > "$STATE/installer-version.txt"
}

# =============================================================================
# 02. Create the LXC and install Ubuntu 24.04
# =============================================================================
# Proxmox installs the OS from an official Ubuntu template as part of creation.
# The container stays unprivileged. Configure TUN before its first startup.

create_lxc_with_ubuntu() {
  CURRENT_STAGE=create
  system_command pveam update
  local template template_path network
  template=$(pveam available --section system | awk '$2 ~ /^ubuntu-24\.04-standard_.*_amd64\.tar\.(zst|gz)$/ {print $2}' | sort -V | tail -n 1)
  [[ -n $template ]] || fail 'No official Ubuntu 24.04 amd64 template found'
  template_path="$TEMPLATE_STORAGE:vztmpl/$template"
  printf '%s\n' "$template_path" > "$STATE/template.txt"
  local existing_templates
  existing_templates=$(pveam list "$TEMPLATE_STORAGE" | awk '{print $1}')
  if ! grep -qxF "$template_path" <<< "$existing_templates"; then
    system_command pveam download "$TEMPLATE_STORAGE" "$template"
  fi
  verify_ct_free
  network="name=eth0,bridge=$BRIDGE,ip=$IP"
  [[ -z $GATEWAY ]] || network+=",gw=$GATEWAY"
  record create started
  # This is the actual container creation AND Ubuntu filesystem installation.
  system_command pct create "$CTID" "$template_path" \
    --hostname "$HOSTNAME" \
    --unprivileged 1 \
    --features nesting=1,keyctl=1 \
    --cores "$CORES" \
    --memory "$MEMORY" \
    --swap "$SWAP" \
    --rootfs "$STORAGE:$DISK" \
    --net0 "$network" \
    --onboot "$ONBOOT" \
    --description "$MARKER"
  record create completed
}

start_lxc() {
  CURRENT_STAGE=tun
  local config tun_help
  config=$(pct config "$CTID")
  tun_help=$(pct help set --verbose 2>&1)
  if ! grep -qE '^dev[0-9]+:.*(/dev/net/tun)' <<< "$config" && ! grep -qF 'dev/net/tun' <<< "$config"; then
    [[ $(pct status "$CTID") == 'status: stopped' ]] || fail 'TUN changes require this owned CT to be stopped; stop it manually then resume'
    if grep -q -- '--dev\[n\]\|--dev<n>\|--dev0' <<< "$tun_help"; then
      if grep -q '^dev0:' <<< "$config"; then
        fail 'dev0 already maps another device; configure TUN in a free device slot manually, then resume'
      fi
      system_command pct set "$CTID" --dev0 /dev/net/tun
    else
      # Official cgroup2 fallback, only in the freshly owned and stopped CT.
      printf '\nlxc.cgroup2.devices.allow: c 10:200 rwm\nlxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file\n' >> "/etc/pve/lxc/$CTID.conf"
    fi
  fi
  [[ $(pct status "$CTID") == 'status: running' ]] || system_command pct start "$CTID"
  pct exec "$CTID" --keep-env 0 -- test -c /dev/net/tun
  record tun completed
}

# =============================================================================
# 03. Ubuntu setup and development user
# =============================================================================
# Runs inside the LXC: base packages, timezone, home directories and shell PATH.

repair_legacy_etc_permissions() {
  # Only repair the exact known 1.0.0 regression, after ownership verification
  # and resume confirmation. Never apply recursive permission changes.
  [[ -n $RESUME && -f $STATE/installer-version.txt ]] || return 0
  [[ $(cat "$STATE/installer-version.txt") == 1.0.0 ]] || return 0

  CURRENT_STAGE=legacy-permissions
  local mode
  mode=$(pct exec "$CTID" --keep-env 0 -- stat -c '%a' /etc)
  [[ $mode == 700 ]] || return 0

  printf 'Repairing installer 1.0.0 permissions: /etc 0700 -> 0755 in CT %s\n' "$CTID"
  pct exec "$CTID" --keep-env 0 -- test ! -L /etc
  pct exec "$CTID" --keep-env 0 -- chmod 755 /etc
  pct exec "$CTID" --keep-env 0 -- systemctl restart systemd-networkd
  record legacy-permissions completed
}

network_ready_script() {
  cat <<'NETWORK_READY_STAGE'
# No package installation or DNS changes: wait for the configured network.
printf 'Waiting up to 90 seconds for eth0, an IPv4 route and Ubuntu DNS...\n'
deadline=$((SECONDS + 90))
next_report=$((SECONDS + 15))
while ((SECONDS < deadline)); do
  address=$(ip -o -4 address show dev eth0 scope global 2>/dev/null || true)
  route=$(ip -4 route show default dev eth0 2>/dev/null || true)
  if [[ $address == *' inet '* && -n $route ]] &&
     timeout 3 getent ahostsv4 archive.ubuntu.com >/dev/null; then
    printf 'Container IPv4 networking and DNS are ready.\n'
    exit 0
  fi
  if ((SECONDS >= next_report)); then
    printf 'Still waiting for eth0 address, default route and DNS...\n'
    next_report=$((SECONDS + 15))
  fi
  sleep 2
done

printf 'Network is not ready; package installation has not started.\n' >&2
ip -br address >&2
ip -4 route >&2
cat /etc/resolv.conf >&2
networkctl status eth0 --no-pager >&2 || true
journalctl -b -u systemd-networkd --no-pager -n 20 >&2 || true
exit 1
NETWORK_READY_STAGE
}

ubuntu_setup_script() {
  cat <<'UBUNTU_SETUP_STAGE'
# shellcheck disable=SC1091
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 24.04 ]] || { echo 'Ubuntu 24.04 required' >&2; exit 1; }
apt-get update --error-on=any
apt-get install -y --no-install-recommends \
  ca-certificates curl wget gnupg sudo zsh \
  jq ripgrep fd-find fzf tree htop btop ncdu \
  build-essential zip unzip python3 python3-venv \
  tzdata dbus-user-session xz-utils util-linux iproute2
timedatectl set-timezone "$timezone"
if ! id "$dev" >/dev/null 2>&1; then
  useradd --create-home --shell /bin/zsh "$dev"
fi
[[ $(getent passwd "$dev" | cut -d: -f6) == "$home" && $(id -u "$dev") != 0 ]]
# A locked password prevents accidental password-based sudo access. Console root stays available.
as_user install -d -m 755 \
  "$home/projects" \
  "$home/bin" \
  "$home/.local/bin" \
  "$home/.config/environment.d"
printf 'export PATH="%s"\n' "$user_path" | user_write "$home/.config/ai-dev-env.sh" 644
# .zshenv covers non-interactive zsh; .profile/BASH_ENV cover bash launches.
for file in .zshenv .profile .bashrc; do
  if ! as_user grep -qF '.config/ai-dev-env.sh' "$home/$file" 2>/dev/null; then
    # Literal HOME expansion belongs to the user's shell startup.
    # shellcheck disable=SC2016
    printf '\n. "$HOME/.config/ai-dev-env.sh"\n' | as_user sh -c 'cat >> "$1"' _ "$home/$file"
  fi
done
printf 'PATH=%s\nBASH_ENV=%s/.config/ai-dev-env.sh\n' "$user_path" "$home" | user_write "$home/.config/environment.d/60-ai-dev.conf" 644
UBUNTU_SETUP_STAGE
}

# =============================================================================
# 04. Incoming SSH access
# =============================================================================
# Install OpenSSH, authorize the Mac public key and validate key-only SSH access.

ssh_setup_script() {
  cat <<'SSH_SETUP_STAGE'
apt-get install -y openssh-server
as_user install -d -m 700 "$home/.ssh"
incoming=$(cat /root/ai-dev-installer/incoming.pub)
if ! as_user grep -qxF -- "$incoming" "$home/.ssh/authorized_keys" 2>/dev/null; then
  printf '%s\n' "$incoming" | as_user sh -c 'cat >> "$HOME/.ssh/authorized_keys"'
fi
as_user chmod 600 "$home/.ssh/authorized_keys"
mkdir -p /run/sshd
cat > /etc/ssh/sshd_config.d/00-ai-dev.conf <<'SSH'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
PubkeyAuthentication yes
SSH
/usr/sbin/sshd -t
effective=$(/usr/sbin/sshd -T -C "user=$dev,host=localhost,addr=127.0.0.1")
for setting in 'passwordauthentication no' 'kbdinteractiveauthentication no' 'permitrootlogin no' 'pubkeyauthentication yes'; do
  grep -qxF "$setting" <<< "$effective"
done
systemctl enable ssh
systemctl restart ssh
SSH_SETUP_STAGE
}

# =============================================================================
# 05. Git and GitHub integration
# =============================================================================
# Official gh APT repository, verified GitHub SSH host key, optional device login.
# The LXC GitHub key is separate from the incoming Mac public key.

git_github_script() {
  cat <<'GIT_GITHUB_STAGE'
install -d -m 755 /etc/apt/keyrings
download https://cli.github.com/packages/githubcli-archive-keyring.gpg /etc/apt/keyrings/githubcli-archive-keyring.gpg
# Fail closed if the published official keyring changes; review upstream before updating.
printf '%s  %s\n' 6084d5d7bd8e288441e0e94fc6275570895da18e6751f70f057485dc2d1a811b /etc/apt/keyrings/githubcli-archive-keyring.gpg | sha256sum -c -
chmod 644 /etc/apt/keyrings/githubcli-archive-keyring.gpg
arch=$(dpkg --print-architecture)
printf 'deb [arch=%s signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main\n' "$arch" > /etc/apt/sources.list.d/github-cli.list
apt-get update --error-on=any
apt-get install -y git gh
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
download https://api.github.com/meta "$work/meta.json"
key=$(jq -er '.ssh_keys[] | select(startswith("ssh-ed25519 "))' "$work/meta.json")
printf '%s\n' "$key" > "$work/key.pub"
fp=$(ssh-keygen -lf "$work/key.pub" -E sha256 | awk '{print $2}')
expected=$(jq -er '.ssh_key_fingerprints.SHA256_ED25519' "$work/meta.json")
[[ $fp == "SHA256:$expected" && $fp == SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU ]]
# Dedicated host-key file avoids modifying the user's own known_hosts on resume.
printf 'github.com %s\n' "$key" | user_write "$home/.ssh/github_known_hosts" 600
user_write "$home/.ssh/ai-dev-github.conf" 600 <<'GHSSH'
Host github.com
  HostName github.com
  User git
  StrictHostKeyChecking yes
  UserKnownHostsFile ~/.ssh/github_known_hosts
GHSSH
# Include must precede any catch-all user Host settings.
if ! as_user grep -qF 'Include ~/.ssh/ai-dev-github.conf' "$home/.ssh/config" 2>/dev/null; then
  { printf 'Include ~/.ssh/ai-dev-github.conf\n'; as_user cat "$home/.ssh/config" 2>/dev/null || true; } > "$work/config"
  user_write "$home/.ssh/config" 600 < "$work/config"
fi
as_user gh config set git_protocol ssh --host github.com
GIT_GITHUB_STAGE
}
github_ssh_succeeded() {
  [[ $1 == 1 && $2 == "Hi $3! You've successfully authenticated, but GitHub does not provide shell access." ]]
}

github_setup() {
  CURRENT_STAGE=github-auth
  if ! confirm 'Authenticate GitHub now? Complete the device flow on your Mac'; then
    record github-auth skipped; INCOMPLETE=1; return
  fi
  write_interactive gh auth login --hostname github.com --git-protocol ssh --web
  local login_rc=0
  ct_user_tty || login_rc=$?
  # Harden plaintext fallback even if login was interrupted.
  ct_user /bin/bash -c 'if [[ -d $1 ]]; then chmod 700 "$1"; find "$1" -type f -exec chmod 600 {} +; fi' _ "/home/$DEVUSER/.config/gh"
  if ((login_rc != 0)) || ! ct_user gh auth status --hostname github.com; then
    record github-auth failed; INCOMPLETE=1; return
  fi
  local login output rc=0
  login=$(ct_user gh api user --jq .login) || { record github-auth failed; INCOMPLETE=1; return; }
  [[ $login =~ ^[A-Za-z0-9-]+$ ]] || { record github-auth failed; INCOMPLETE=1; return; }
  # This test may need an interactive passphrase; output contains identity, never a token.
  output=$(ct_user ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=15 git@github.com 2>&1) || rc=$?
  printf '%s\n' "$output"
  if ! github_ssh_succeeded "$rc" "$output" "$login"; then
    printf 'SSH verification incomplete. For passphrased keys, load a user ssh-agent and retry manually.\n'
    record github-auth failed; INCOMPLETE=1; return
  fi
  record github-auth completed
  if confirm "Configure Git identity for $login?"; then
    local name email noreply
    ask 'Git user.name' "$login" name
    # Numeric ID and login are actual account metadata; not an invented email.
    noreply=$(ct_user gh api user --jq '"\(.id)+\(.login)@users.noreply.github.com"')
    ask 'Git user.email (GitHub noreply or your custom address)' "$noreply" email
    [[ -n $name && $name != *$'\n'* && $email =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] || fail 'Invalid Git identity'
    ct_user git config --global user.name "$name"
    ct_user git config --global user.email "$email"
  fi
}

# =============================================================================
# 06. mise, Node.js LTS, pnpm and command-line runtimes
# =============================================================================
# Install as the development user, pin resolved runtime versions and use shims.

runtimes_script() {
  cat <<'RUNTIMES_STAGE'
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
download https://mise.run "$work/mise.sh"
sha256sum "$work/mise.sh" > /root/ai-dev-installer/mise-installer.sha256
user_write "$home/.local/mise-install.sh" 600 < "$work/mise.sh"
as_user sh "$home/.local/mise-install.sh"
as_user mise use --global --pin node@lts pnpm@latest
as_user mise reshim
as_user node --version
as_user pnpm --version
as_user ln -sfn /usr/bin/fdfind "$home/bin/fd"
RUNTIMES_STAGE
}

# =============================================================================
# 07. Neovim with LazyVim
# =============================================================================
# Latest stable official Neovim and tree-sitter CLI, with verified archives.
# Use the official LazyVim starter; back up the old setup on the first switch.
# Preserve the installed LazyVim configuration and lockfile on later resumes.

neovim_script() {
  cat <<'NEOVIM_STAGE'
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
download https://api.github.com/repos/neovim/neovim/releases/latest "$work/release.json"
case $(uname -m) in
  x86_64)  arch=x86_64 ;;
  aarch64) arch=arm64 ;;
  *) echo 'Unsupported Neovim architecture' >&2; exit 1 ;;
esac
asset="nvim-linux-$arch.tar.gz"
url=$(jq -er --arg a "$asset" '.assets[] | select(.name == $a) | .browser_download_url' "$work/release.json")
[[ $url == https://github.com/neovim/neovim/releases/download/* ]]
digest=$(jq -er --arg a "$asset" '.assets[] | select(.name == $a) | .digest | select(startswith("sha256:"))' "$work/release.json")
download "$url" "$work/$asset"
printf '%s  %s\n' "${digest#sha256:}" "$work/$asset" | sha256sum -c -
tag=$(jq -er '.tag_name | select(test("^v[0-9.]+$"))' "$work/release.json")
install -d -m 755 "/opt/ai-dev-nvim-$tag"
tar -xzf "$work/$asset" -C "/opt/ai-dev-nvim-$tag" --strip-components=1
ln -sfn "/opt/ai-dev-nvim-$tag/bin/nvim" /usr/local/bin/nvim
nvim --headless -u NONE '+lua assert(vim.fn.has("nvim-0.11.2")==1 and jit~=nil, "LazyVim requires Neovim 0.11.2+ with LuaJIT")' +qa

# nvim-treesitter requires a standalone CLI; use its official release binary.
download https://api.github.com/repos/tree-sitter/tree-sitter/releases/latest "$work/tree-sitter-release.json"
case $arch in
  x86_64) tree_sitter_arch=x64 ;;
  arm64) tree_sitter_arch=arm64 ;;
esac
tree_sitter_asset="tree-sitter-cli-linux-$tree_sitter_arch.zip"
url=$(jq -er --arg a "$tree_sitter_asset" '.assets[] | select(.name == $a) | .browser_download_url' "$work/tree-sitter-release.json")
[[ $url == https://github.com/tree-sitter/tree-sitter/releases/download/* ]]
digest=$(jq -er --arg a "$tree_sitter_asset" '.assets[] | select(.name == $a) | .digest | select(startswith("sha256:"))' "$work/tree-sitter-release.json")
download "$url" "$work/$tree_sitter_asset"
printf '%s  %s\n' "${digest#sha256:}" "$work/$tree_sitter_asset" | sha256sum -c -
unzip -p "$work/$tree_sitter_asset" tree-sitter > "$work/tree-sitter"
install -m 755 "$work/tree-sitter" /usr/local/bin/tree-sitter
tree_sitter_version=$(as_user tree-sitter --version | awk '{print $2}')
[[ $tree_sitter_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
dpkg --compare-versions "$tree_sitter_version" ge 0.26.1
printf 'tree-sitter %s\n' "$tree_sitter_version"
jq -er '.tag_name' "$work/tree-sitter-release.json" > /root/ai-dev-installer/tree-sitter-release.txt

config_dir="$home/.config/nvim"
managed=/root/ai-dev-installer/lazyvim-starter.commit
ready=/root/ai-dev-installer/lazyvim-bootstrap.completed
if [[ -f $managed ]] && as_user test -f "$config_dir/init.lua" && as_user test -f "$config_dir/lua/config/lazy.lua"; then
  printf 'Keeping the existing LazyVim configuration and plugin lockfile.\n'
else
  # Move existing editor files into unique sibling backups, as their owner.
  # Backups are never removed or reused by a later installer run.
  as_user /bin/bash -c '
    set -Eeuo pipefail
    for path in "$HOME/.config/nvim" "$HOME/.local/share/nvim" "$HOME/.local/state/nvim" "$HOME/.cache/nvim"; do
      if [[ -e $path || -L $path ]]; then
        backup=$(mktemp -d "$path.ai-dev-backup.XXXXXXXX")
        mv -- "$path" "$backup/original"
        printf "Neovim backup: %s/original\n" "$backup"
      fi
    done
  '
  rm -f -- "$ready" "$managed"
  as_user git clone --depth 1 https://github.com/LazyVim/starter "$config_dir"
  starter_commit=$(as_user git -C "$config_dir" rev-parse HEAD)
  [[ $starter_commit =~ ^[0-9a-f]{40}$ ]]
  # Only the freshly cloned official starter has its Git metadata removed.
  as_user rm -rf -- "$config_dir/.git"
  printf '%s\n' "$starter_commit" > "$managed"
fi

if [[ ! -f $ready ]]; then
  as_user install -d -m 700 "$home/.cache/ai-dev-installer"
  bootstrap=$(as_user mktemp "$home/.cache/ai-dev-installer/lazyvim.XXXXXXXX")
  user_write "$bootstrap" 600 <<'LAZY_BOOTSTRAP'
-- Run once after the official starter has loaded; task errors must fail the stage.
local ok, err = pcall(function()
  local config = require("lazy.core.config")
  assert(config.plugins.LazyVim, "LazyVim specification was not loaded")
  -- Let lazy.nvim retain subprocess failures for inspection in headless mode.
  config.options.headless.process = false
  require("lazy").sync({ wait = true, show = false })
  local failures = {}
  for name, plugin in pairs(config.plugins) do
    if plugin.url and not plugin._.installed then
      table.insert(failures, name .. ": not installed")
    end
    for _, task in ipairs(plugin._.tasks or {}) do
      if task:has_errors() then
        table.insert(failures, name .. ": " .. task:output(vim.log.levels.ERROR))
      end
    end
  end
  if #failures > 0 then error(table.concat(failures, "\n")) end
  if vim.v.errmsg ~= "" then error(vim.v.errmsg) end
  require("lazyvim.config")
end)
if not ok then
  vim.api.nvim_err_writeln(tostring(err))
  vim.cmd("cquit 1")
else
  vim.cmd("qa")
end
LAZY_BOOTSTRAP
  as_user timeout --foreground 1200 env AI_DEV_LAZYVIM_BOOTSTRAP="$bootstrap" nvim --headless '+lua dofile(vim.env.AI_DEV_LAZYVIM_BOOTSTRAP)'
  as_user rm -f -- "$bootstrap"
  as_user test -s "$config_dir/lazy-lock.json"
  as_user cat "$config_dir/lazy-lock.json" > /root/ai-dev-installer/lazyvim-lock.json
  install -m 600 /dev/null "$ready"
else
  # Resume does not sync/update plugins or replace user configuration.
  as_user timeout --foreground 60 nvim --headless '+lua local ok=pcall(require,"lazyvim.config"); if not ok or vim.v.errmsg ~= "" then vim.cmd("cquit 1") end' +qa
fi
printf 'LazyVim is installed. Open nvim and run :LazyHealth for interactive checks.\n'
NEOVIM_STAGE
}

# =============================================================================
# 08. tmux and project sessions
# =============================================================================
# Mouse, true colour, scrollback, split shortcuts and a quoted-path session helper.

tmux_script() {
  cat <<'TMUX_STAGE'
apt-get install -y tmux
user_write "$home/.tmux.conf" 644 <<'TMUX'
set -g mouse on
set -g default-terminal "tmux-256color"
set -as terminal-features ",xterm-256color:RGB"
set -g history-limit 100000
set -g base-index 1
setw -g pane-base-index 1
set -g renumber-windows on
bind | split-window -h -c "#{pane_current_path}"
bind - split-window -v -c "#{pane_current_path}"
bind r source-file ~/.tmux.conf \; display-message "Config reloaded"
TMUX

user_write "$home/bin/project-session" 755 <<'SESSION'
#!/usr/bin/env bash
set -Eeuo pipefail
[[ $# -le 1 ]] || { echo 'Usage: project-session [directory]' >&2; exit 1; }
dir=$(cd -- "${1:-.}" && pwd -P)
name=$(printf '%s' "${dir##*/}" | LC_ALL=C tr -cs 'a-zA-Z0-9_-' '_')
hash=$(printf '%s' "$dir" | sha256sum)
hash=${hash:0:12}
name="${name:0:40}-$hash"
if [[ -n ${TMUX:-} ]]; then
  tmux has-session -t "=$name" 2>/dev/null || tmux new-session -d -s "$name" -c "$dir"
  tmux switch-client -t "=$name"
else
  tmux new-session -A -s "$name" -c "$dir"
fi
SESSION
TMUX_STAGE
}

# =============================================================================
# 09. Docker Engine and Compose
# =============================================================================
# Official Docker repository. Localhost publication defaults and bounded logs.
# Stop on failure; never disable AppArmor or make the LXC privileged.

docker_script() {
  cat <<'DOCKER_STAGE'
install -d -m 755 /etc/apt/keyrings
download https://download.docker.com/linux/ubuntu/gpg /etc/apt/keyrings/docker.asc
chmod 644 /etc/apt/keyrings/docker.asc
arch=$(dpkg --print-architecture)
printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu noble stable\n' "$arch" > /etc/apt/sources.list.d/docker.list
apt-get update --error-on=any
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
install -d -m 755 /etc/docker
if [[ -s /etc/docker/daemon.json ]]; then
  jq '. * {"log-driver":"json-file","ip":"127.0.0.1","default-network-opts":{"bridge":{"com.docker.network.bridge.host_binding_ipv4":"127.0.0.1"}}} | .["log-opts"]={"max-size":"10m","max-file":"3"}' /etc/docker/daemon.json > /etc/docker/daemon.json.ai-dev
  mv /etc/docker/daemon.json.ai-dev /etc/docker/daemon.json
else
  printf '%s\n' '{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"},"ip":"127.0.0.1","default-network-opts":{"bridge":{"com.docker.network.bridge.host_binding_ipv4":"127.0.0.1"}}}' > /etc/docker/daemon.json
fi
dockerd --validate --config-file=/etc/docker/daemon.json
systemctl enable docker
systemctl restart docker
docker run --rm hello-world
docker compose version
docker_version=$(docker version --format '{{.Server.Version}}')
[[ ${docker_version%%.*} =~ ^[0-9]+$ ]] && (( ${docker_version%%.*} >= 28 ))
if [[ $docker_group == yes ]]; then usermod -aG docker "$dev"; fi
DOCKER_STAGE
}

# =============================================================================
# 10. Tailscale installation and authentication
# =============================================================================
# Install inside the LXC only. DNS management defaults to no.
# No broad operator grant, public ingress, subnet routes or exit node.

tailscale_script() {
  cat <<'TAILSCALE_STAGE'
install -d -m 755 /etc/apt/keyrings
download https://pkgs.tailscale.com/stable/ubuntu/noble.noarmor.gpg /etc/apt/keyrings/tailscale.gpg
chmod 644 /etc/apt/keyrings/tailscale.gpg
printf 'deb [signed-by=/etc/apt/keyrings/tailscale.gpg] https://pkgs.tailscale.com/stable/ubuntu noble main\n' > /etc/apt/sources.list.d/tailscale.list
apt-get update --error-on=any
apt-get install -y tailscale
systemctl enable --now tailscaled
TAILSCALE_STAGE
}
tailscale_setup() {
  CURRENT_STAGE=tailscale-auth
  if ! confirm 'Authenticate/verify Tailscale now? Authorization URL is shown only in this terminal'; then
    record tailscale-auth skipped; INCOMPLETE=1; return
  fi
  local dns=false rc=0
  if confirm 'Allow Tailscale to manage DNS inside this LXC?'; then dns=true; fi
  # No operator grant, exit nodes, routes, Tailscale SSH or public ingress.
  pct exec "$CTID" --keep-env 0 -- tailscale up "--accept-dns=$dns" </dev/tty >/dev/tty 2>&1 || rc=$?
  if ((rc != 0)); then record tailscale-auth failed; INCOMPLETE=1; return; fi
  local status
  status=$(pct exec "$CTID" --keep-env 0 -- tailscale status --json)
  DNSNAME=$(printf '%s' "$status" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert d["BackendState"]=="Running"; print(d["Self"]["DNSName"].rstrip("."))') || { record tailscale-auth failed; INCOMPLETE=1; return; }
  [[ $DNSNAME =~ ^[a-zA-Z0-9.-]+\.ts\.net$ ]] || { record tailscale-auth failed; DNSNAME=''; INCOMPLETE=1; return; }
  TSIP=$(pct exec "$CTID" --keep-env 0 -- tailscale ip -4)
  # Resolve only this machine's own HTTPS name even when accept-dns=false.
  # This changes the guest hosts file, never the Proxmox host or its resolver.
  pct exec "$CTID" --keep-env 0 -- python3 -I - "$DNSNAME" "$TSIP" <<'PYHOSTS'
import ipaddress,re,sys
name,ip=sys.argv[1:]; ipaddress.IPv4Address(ip)
assert re.fullmatch(r"[a-zA-Z0-9.-]+\.ts\.net",name)
p='/etc/hosts'; lines=open(p).readlines()
lines=[line for line in lines if not line.rstrip().endswith('# ai-dev-own-tailnet-name')]
with open(p,'w') as f:
 f.writelines(lines)
 f.write('\n'+ip+' '+name+' # ai-dev-own-tailnet-name\n')
PYHOSTS
  printf 'Tailscale IP: %s\nMagicDNS: %s\n' "$TSIP" "$DNSNAME"
  record tailscale-auth completed
}

# =============================================================================
# 11. Private website preview helper
# =============================================================================
# Root-owned restricted helper, narrow sudo rule, managed-route ownership checks.
# Ports 1024–65535 only; HTTPS 443 remains reserved for T3.

previews_script() {
  cat <<'PREVIEWS_STAGE'
install -d -m 755 /usr/local/libexec
cat > /usr/local/libexec/ai-dev-preview <<'PREVIEW'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export HOME=/root
cd /
fail() { printf 'preview: %s\n' "$*" >&2; exit 1; }
port() { [[ $1 =~ ^[1-9][0-9]{3,4}$ ]] && ((10#$1 >= 1024 && 10#$1 <= 65535)); }
[[ $EUID == 0 ]] || fail 'Run through the installed preview wrapper'
[[ $# -ge 1 ]] || fail 'Usage: preview start LOCAL [HTTPS=3100] | stop HTTPS | list | url HTTPS'
case $1 in
 start) [[ $# == 2 || $# == 3 ]] || fail 'start LOCAL [HTTPS]'; port "$2" || fail 'Local port must be 1024..65535'; https=${3:-3100}; port "$https" || fail 'HTTPS port must be 1024..65535 (443 reserved)' ;;
 stop|url) [[ $# == 2 ]] || fail 'Expected HTTPS port'; https=$2; port "$https" || fail 'HTTPS port must be 1024..65535 (443 reserved)' ;;
 list) [[ $# == 1 ]] || fail 'list takes no arguments' ;;
 *) fail 'Unknown command' ;;
esac
state=/var/lib/ai-dev-preview
install -d -m 700 "$state"
exec 9>"$state/lock"
flock -x 9
status=$(tailscale status --json)
dns=$(printf '%s' "$status" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert d["BackendState"]=="Running"; print(d["Self"]["DNSName"].rstrip("."))')
[[ $dns =~ ^[a-zA-Z0-9.-]+\.ts\.net$ ]] || fail 'A running tailnet with MagicDNS is required'
config=$(tailscale serve status --json)
# Return free, owned, or conflict, validating the WHOLE port, not just its / handler.
route() {
  printf '%s' "$config" | python3 -I -c '
import json,sys
c=json.load(sys.stdin) or {}; dns,p,target=sys.argv[1:]; k=dns+":"+p
assert isinstance(c,dict) and set(c)<=set(["TCP","Web","AllowFunnel","Foreground","Services","ETag"]), "Unknown Serve schema"
if c.get("Foreground") or c.get("Services"):
 print("conflict"); sys.exit(0)
web=c.get("Web",{}); tcp=c.get("TCP",{}); funnel=c.get("AllowFunnel",{})
if any(v for k2,v in funnel.items() if k2.endswith(":"+p)): print("conflict")
elif k not in web and p not in tcp and not any(k2.endswith(":"+p) for k2 in web): print("free")
elif web.get(k)=={"Handlers":{"/":{"Proxy":target}}} and tcp.get(p)=={"HTTPS":True} and sum(k2.endswith(":"+p) for k2 in web)==1: print("owned")
else: print("conflict")
' "$dns" "$https" "$1"
}
case $1 in
 start)
   local_port=$2; target="http://127.0.0.1:$local_port"
   ownership=$(route "$target")
   if [[ -f $state/$https ]]; then
     [[ $(cat "$state/$https") == "$dns $local_port" && $ownership == owned ]] || fail 'Managed route changed externally; refusing replacement. Inspect sudo tailscale serve status'
   else
     [[ $ownership == free ]] || fail 'Port is already configured; refusing to replace an unmanaged endpoint'
   fi
   curl --noproxy '*' --max-time 5 -sS -o /dev/null "$target" || fail 'Local HTTP service is unreachable'
   # Tailscale Serve reverse proxies loopback; HTTP errors still prove a server responded.
   tailscale serve --bg --https="$https" "$target"
   config=$(tailscale serve status --json)
   [[ $(route "$target") == owned ]] || fail 'Serve configuration was not verified; inspect status before retrying'
   printf '%s %s\n' "$dns" "$local_port" > "$state/$https"
   printf 'https://%s:%s/\n' "$dns" "$https"
   ;;
 stop|url)
   [[ -f $state/$https ]] || fail 'This endpoint is not managed by preview'
   read -r saved_dns local_port < "$state/$https"
   [[ $saved_dns == "$dns" ]] || fail 'Tailnet hostname changed; inspect the route manually'
   [[ $(route "http://127.0.0.1:$local_port") == owned ]] || fail 'Route changed externally; refusing to touch it'
   if [[ $1 == url ]]; then printf 'https://%s:%s/\n' "$dns" "$https"; exit 0; fi
   tailscale serve --https="$https" --set-path=/ off
   config=$(tailscale serve status --json)
   [[ $(route "http://127.0.0.1:$local_port") == free ]] || fail 'Endpoint removal was not verified'
   rm -- "$state/$https"
   ;;
 list)
   shopt -s nullglob
   for file in "$state"/[0-9]*; do
     https=${file##*/}; port "$https" || continue
     read -r saved_dns local_port < "$file"
     printf 'https://%s:%s/ -> localhost:%s (%s)\n' "$saved_dns" "$https" "$local_port" "$(route "http://127.0.0.1:$local_port")"
   done
   ;;
esac
PREVIEW
chmod 755 /usr/local/libexec/ai-dev-preview
cat > /usr/local/bin/preview <<'WRAP'
#!/usr/bin/env bash
exec /usr/bin/sudo -- /usr/local/libexec/ai-dev-preview "$@"
WRAP
chmod 755 /usr/local/bin/preview
printf '%s ALL=(root) NOPASSWD: /usr/local/libexec/ai-dev-preview *\n' "$dev" > /etc/sudoers.d/ai-dev-preview
chmod 440 /etc/sudoers.d/ai-dev-preview
visudo -cf /etc/sudoers.d/ai-dev-preview
PREVIEWS_STAGE
}

# =============================================================================
# 12. T3 Code service, private HTTPS and pairing
# =============================================================================
# Official installer and systemd user service; backend binds 127.0.0.1:3773.
# Tailscale Serve publishes HTTPS 443. Pairing output stays in the terminal.
# No AI provider or remote browser is installed.

t3_script() {
  cat <<'T3_STAGE'
uid=$(id -u "$dev")
loginctl enable-linger "$dev"
systemctl start "user@$uid.service"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
download https://t3.codes/install.sh "$work/t3.sh"
sha256sum "$work/t3.sh" > /root/ai-dev-installer/t3-installer.sha256
user_write "$home/.local/t3-install.sh" 600 < "$work/t3.sh"
as_user sh "$home/.local/t3-install.sh"
install -d -m 755 /etc/t3code
printf '%s\n' '{"schemaVersion":1,"organization":"AI development workstation","settings":{"enableAgentBrowserAccess":{"value":false,"locked":true}},"limits":{"connect":false}}' > /etc/t3code/policy.json.ai-dev
chmod 644 /etc/t3code/policy.json.ai-dev
as_user t3 policy check /etc/t3code/policy.json.ai-dev
mv /etc/t3code/policy.json.ai-dev /etc/t3code/policy.json
as_user install -d -m 700 "$home/.t3"
# Preserve other service variables, replacing just host and port.
envfile="$home/.t3/service.env"
as_user touch "$envfile"
as_user sed -i '/^T3CODE_HOST=/d; /^T3CODE_PORT=/d' "$envfile"
printf 'T3CODE_HOST=127.0.0.1\nT3CODE_PORT=3773\n' | as_user sh -c 'cat >> "$1"' _ "$envfile"
as_user chmod 600 "$envfile"
user_systemd t3 service install
as_user install -d -m 755 "$home/.config/systemd/user/t3code.service.d"
printf '[Service]\nEnvironment="PATH=%s"\nUMask=0077\n' "$user_path" | user_write "$home/.config/systemd/user/t3code.service.d/ai-dev.conf" 644
user_systemd systemctl --user daemon-reload
user_systemd systemctl --user enable --now t3code.service
user_systemd systemctl --user restart t3code.service
user_systemd systemctl --user is-active --quiet t3code.service
for ((attempt=0; attempt<30; attempt++)); do
  if curl --noproxy '*' -fsS -o /dev/null http://127.0.0.1:3773/; then break; fi
  sleep 1
done
curl --noproxy '*' -fsS -o /dev/null http://127.0.0.1:3773/
listeners=$(ss -H -ltn 'sport = :3773')
grep -q '127.0.0.1:3773' <<< "$listeners"
if grep -Eq '(0\.0\.0\.0|\*|\[::\]):3773' <<< "$listeners"; then echo 'T3 has a non-loopback listener' >&2; exit 1; fi
T3_STAGE
}
publish_t3_https() {
  CURRENT_STAGE=t3-https
  # Conservative port ownership, including explicit non-public assertion.
  local serve decision
  serve=$(pct exec "$CTID" --keep-env 0 -- tailscale serve status --json)
  decision=$(printf '%s' "$serve" | python3 -I -c '
import json,sys
c=json.load(sys.stdin) or {}
assert isinstance(c,dict) and set(c)<=set(["TCP","Web","AllowFunnel","Foreground","Services","ETag"]), "Unknown Serve schema"
k=sys.argv[1]+":443"
if c.get("Foreground") or c.get("Services") or any(c.get("AllowFunnel",{}).values()): print("conflict")
elif not c.get("TCP",{}).get("443") and not any(x.endswith(":443") for x in c.get("Web",{})): print("free")
elif c.get("TCP",{}).get("443")=={"HTTPS":True} and c.get("Web",{}).get(k)=={"Handlers":{"/":{"Proxy":"http://127.0.0.1:3773"}}} and sum(x.endswith(":443") for x in c.get("Web",{}))==1: print("matching")
else: print("conflict")
' "$DNSNAME")
  if [[ $decision == conflict ]]; then
    printf 'HTTPS 443 has a conflicting/public configuration; inspect tailscale serve status manually.\n'
    record t3-https failed; INCOMPLETE=1; return
  fi
  if [[ $decision == free ]]; then
    printf 'Serve may request tailnet HTTPS consent. Review it in your own browser.\n'
    if ! pct exec "$CTID" --keep-env 0 -- tailscale serve --bg --https=443 http://127.0.0.1:3773 </dev/tty >/dev/tty 2>&1; then
      record t3-https failed; INCOMPLETE=1; return
    fi
  fi
  # Compare public discovery identity without logging the JSON (or pairing material).
  if ! pct exec "$CTID" --keep-env 0 -- python3 -I - "$DNSNAME" <<'PY'
import json,sys,time,urllib.request
opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
def get(url):
 with opener.open(url,timeout=10) as r: return json.load(r)
local=get('http://127.0.0.1:3773/.well-known/t3/environment')
for attempt in range(6):
 try:
  remote=get('https://'+sys.argv[1]+'/.well-known/t3/environment')
  assert local.get("environmentId") and remote.get("environmentId")==local["environmentId"]
  break
 except Exception:
  if attempt==5: raise
  time.sleep(2)
PY
  then record t3-https failed; INCOMPLETE=1; return; fi
  record t3-https completed
  printf 'T3: https://%s/\nGenerate a short-lived pairing URL as %s: t3 pair --tailscale\n' "$DNSNAME" "$DEVUSER"
  if confirm 'Generate a T3 pairing URL now (display only, no log)?'; then
    write_interactive t3 pair --tailscale
    if ct_user_tty; then record t3-pairing completed; else record t3-pairing failed; INCOMPLETE=1; fi
  else record t3-pairing skipped; INCOMPLETE=1; fi
}

# =============================================================================
# 13. Installed versions and final status
# =============================================================================

versions_script() {
  cat <<'VERSIONS_STAGE'
umask 077
{
  date -u
  dpkg-query -W -f='${Package}\t${Version}\n'
  as_user mise ls
  nvim --version
  tree-sitter --version
  printf 'LazyVim starter: %s\n' "$(cat /root/ai-dev-installer/lazyvim-starter.commit)"
  as_user t3 --version
  tailscale version
  docker version
} > /root/ai-dev-installer/versions.txt
VERSIONS_STAGE
}
finish_installation() {
  summary
  printf '\nSSH: ssh %s@%s\nProjects: /home/%s/projects\n' "$DEVUSER" "${DNSNAME:-<tailscale-ip-or-magicdns>}" "$DEVUSER"
  printf 'GitHub completion: gh auth login --hostname github.com --git-protocol ssh --web\nT3 pairing: t3 pair --tailscale\nPreview: preview start 3000 3100\n'
  printf 'Installed versions: pct exec %s -- cat /root/ai-dev-installer/versions.txt\n' "$CTID"
  printf 'No provider is installed. Configure an authenticated provider before starting an agent.\n'
  if ((INCOMPLETE)); then
    printf 'Provisioned with incomplete account/pairing configuration. See stage results.\n'
    trap - ERR
    return 2
  fi
  printf 'Provisioning checks completed. Validate access from your own tailnet client and test a reboot.\n'
}

# =============================================================================
# Support functions: guest execution, validation and recovery
# =============================================================================
# Shared plumbing lives below the installation sections. No install logic is hidden here.

system_command() (
  # Proxmox template/setup processes must create traversable system directories.
  # Keep the installer's surrounding state/work files under its private 077 mask.
  umask 022
  "$@"
)

guest_script_header() {
  cat <<'GUEST_COMMON'
#!/usr/bin/env bash
# Shared helpers are used only by the stages that need them (or the error trap).
# shellcheck disable=SC2329
set -Eeuo pipefail
# System packages/configuration need normal public directory traversal.
umask 022
export DEBIAN_FRONTEND=noninteractive
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
stage=$1
dev=$2
# Shared argument contract: these are consumed only by the relevant stages.
# shellcheck disable=SC2034
timezone=$3
# shellcheck disable=SC2034
docker_group=$4
home=/home/$dev
user_path="$home/bin:$home/.local/bin:$home/.local/share/mise/shims:/usr/local/bin:/usr/bin:/bin"
uid=''
as_user() (
  # User tools, authentication state and credentials remain private by default.
  umask 077
  # runuser preserves the caller's directory; change it before user tools start.
  runuser -u "$dev" -- env -i -C "$home" HOME="$home" USER="$dev" LOGNAME="$dev" SHELL=/bin/zsh LANG=C.UTF-8 TERM="${TERM:-xterm-256color}" PATH="$user_path" "$@"
)
user_write() { as_user sh -c 'umask 077; cat > "$1"; chmod "$2" "$1"' _ "$1" "$2"; }
user_systemd() { as_user env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" "$@"; }
download() { curl --proto '=https' --tlsv1.2 -fSL --retry 3 "$1" -o "$2"; }
guest_error() { local rc=$?; printf 'Guest stage %s failed at line %s (exit %s). No container was removed.\n' "$stage" "$1" "$rc" >&2; exit "$rc"; }
trap 'guest_error "$LINENO"' ERR
GUEST_COMMON
}
prepare_guest_directory() {
  CURRENT_STAGE=transfer
  pct exec "$CTID" --keep-env 0 -- install -d -m 700 /root/ai-dev-installer
  pct push "$CTID" "$STATE/incoming.pub" /root/ai-dev-installer/incoming.pub --perms 0600
}

run_stage() {
  local stage_name=$1
  local script_writer=$2
  CURRENT_STAGE=$stage_name
  printf '\n--- %s ---\n' "$stage_name"
  record "$stage_name" started

  guest_script_header > "$WORK/$stage_name.sh"
  "$script_writer" >> "$WORK/$stage_name.sh"
  pct push "$CTID" "$WORK/$stage_name.sh" "/root/ai-dev-installer/$stage_name.sh" --perms 0600
  pct exec "$CTID" --keep-env 0 -- /bin/bash "/root/ai-dev-installer/$stage_name.sh" \
    "$stage_name" "$DEVUSER" "$TIMEZONE" "$DOCKER_GROUP"

  record "$stage_name" completed
}

ct_user() {
  pct exec "$CTID" --keep-env 0 -- runuser -u "$DEVUSER" -- env -i -C "/home/$DEVUSER" LANG=C.UTF-8 TERM="${TERM:-xterm-256color}" HOME="/home/$DEVUSER" USER="$DEVUSER" LOGNAME="$DEVUSER" PATH="/home/$DEVUSER/bin:/home/$DEVUSER/.local/bin:/home/$DEVUSER/.local/share/mise/shims:/usr/local/bin:/usr/bin:/bin" "$@"
}

ct_user_tty() {
  # Allocate a real guest PTY. Never capture or persist authentication output.
  pct exec "$CTID" --keep-env 0 -- /usr/bin/script -q -e -c /root/ai-dev-installer/interactive.sh /dev/null </dev/tty >/dev/tty 2>&1
}

write_interactive() {
  # Only installer-controlled command text is supplied here; usernames are validated.
  {
    printf '#!/usr/bin/env bash\nset -Eeuo pipefail\numask 077\n'
    printf 'exec runuser -u %q -- env -i -C %q LANG=C.UTF-8 TERM=xterm-256color HOME=%q USER=%q PATH=%q ' "$DEVUSER" "/home/$DEVUSER" "/home/$DEVUSER" "$DEVUSER" "/home/$DEVUSER/bin:/home/$DEVUSER/.local/bin:/home/$DEVUSER/.local/share/mise/shims:/usr/local/bin:/usr/bin:/bin"
    printf '%q ' "$@"
    printf '\n'
  } > "$WORK/interactive.sh"
  pct push "$CTID" "$WORK/interactive.sh" /root/ai-dev-installer/interactive.sh --perms 0700
}

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  if [[ -n ${CURRENT_STAGE:-} && -n ${STATE:-} && -d $STATE ]]; then
    record "$CURRENT_STAGE" failed
    summary
    printf 'Inspect the error, then use --resume %s for this owned instance.\n' "$CTID" >&2
  fi
  exit 1
}

usage() {
  cat <<'HELP'
Usage: install-ai-dev-lxc.sh [--dry-run] [--resume CTID]
       [--ctid ID] [--hostname NAME] [--cores N] [--memory MB]
       [--swap MB] [--disk GB] [--storage POOL] [--template-storage POOL]
       [--bridge NAME] [--ip dhcp|IPv4/CIDR] [--gateway IPv4]
       [--timezone ZONE] [--user NAME] [--onboot 0|1] [--ssh-key-file PATH]
Interactive overrides and final confirmation are required for installation.
--dry-run is offline, read-only, and works without root or Proxmox.
--resume only accepts an instance recorded by this installer on this host.
HELP
}

number() { [[ $1 =~ ^(0|[1-9][0-9]{0,8})$ ]] && ((10#$1 >= $2 && 10#$1 <= $3)); }

validate_config() {
  [[ $CTID == auto ]] || number "$CTID" 100 999999999 || fail 'CT ID must be 100..999999999'
  [[ $HOSTNAME =~ ^[a-z][a-z0-9-]{0,61}[a-z0-9]$|^[a-z]$ ]] || fail 'Invalid hostname'
  [[ $DEVUSER =~ ^[a-z][a-z0-9_-]{0,30}$ && $DEVUSER != root ]] || fail 'Invalid development username'
  number "$CORES" 1 1024 || fail 'Invalid CPU cores'
  number "$MEMORY" 1024 1048576 || fail 'Memory must be 1024..1048576 MB'
  number "$SWAP" 0 1048576 || fail 'Invalid swap'
  number "$DISK" 20 1048576 || fail 'Disk must be at least 20 GB'
  [[ $ONBOOT == 0 || $ONBOOT == 1 ]] || fail 'onboot must be 0 or 1'
  local value
  for value in "$STORAGE" "$TEMPLATE_STORAGE" "$BRIDGE"; do
    [[ $value =~ ^[a-zA-Z][a-zA-Z0-9_-]{0,63}$ ]] || fail 'Invalid storage or bridge name'
  done
  [[ $TIMEZONE =~ ^[A-Za-z0-9_+/-]+$ && $TIMEZONE != *..* && -f /usr/share/zoneinfo/$TIMEZONE ]] || fail 'Invalid timezone'
  if [[ $IP != dhcp ]]; then
    command -v python3 >/dev/null || fail 'python3 is required for static IP validation'
    python3 -I - "$IP" "$GATEWAY" <<'PY' || fail 'Static networking requires a valid IPv4/CIDR and gateway in its subnet'
import ipaddress,sys
try:
 i=ipaddress.IPv4Interface(sys.argv[1]); g=ipaddress.IPv4Address(sys.argv[2])
 assert '/' in sys.argv[1] and g in i.network and i.ip != g
 assert i.ip not in (i.network.network_address,i.network.broadcast_address)
 assert g not in (i.network.network_address,i.network.broadcast_address)
except (ValueError,AssertionError): sys.exit(1)
PY
  else
    [[ -z $GATEWAY ]] || fail 'Gateway requires static networking'
  fi
}

ask() { local result; read -r -p "$1 [$2]: " result </dev/tty; printf -v "$3" '%s' "${result:-$2}"; }

confirm() { local answer; read -r -p "$1 [y/N]: " answer </dev/tty; [[ $answer == y || $answer == Y ]]; }

show_config() {
  printf '\nAI development LXC installer %s\n' "$VERSION"
  printf 'CT=%s hostname=%s user=%s unprivileged=yes\n' "$CTID" "$HOSTNAME" "$DEVUSER"
  printf 'cores=%s memory=%sMB swap=%sMB disk=%sGB storage=%s templates=%s\n' "$CORES" "$MEMORY" "$SWAP" "$DISK" "$STORAGE" "$TEMPLATE_STORAGE"
  printf 'bridge=%s ip=%s gateway=%s timezone=%s onboot=%s\n' "$BRIDGE" "$IP" "${GATEWAY:-none}" "$TIMEZONE" "$ONBOOT"
}

validate_key() {
  local file=$1 line
  [[ -f $file && $(awk 'END {print NR}' "$file") == 1 ]] || fail 'Public key must contain exactly one line'
  IFS= read -r line < "$file" || [[ -n $line ]]
  [[ $line =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com)[[:space:]][A-Za-z0-9+/=]+([[:space:]][^[:cntrl:]]*)?$ ]] || fail 'Expected a public key, without authorized_keys options or private-key material'
  ssh-keygen -l -f "$file" >/dev/null 2>&1 || fail 'ssh-keygen rejected the public key'
}

preflight() {
  [[ $EUID == 0 ]] || fail 'Run on the Proxmox host as root'
  local cmd version
  for cmd in pct pvesh pvesm pveam pveversion python3 ssh-keygen flock sha256sum; do
    command -v "$cmd" >/dev/null || fail "Missing host prerequisite: $cmd (no host packages will be installed)"
  done
  version=$(pveversion)
  [[ $version =~ pve-manager/(8|9)\. ]] || fail "Supported host versions are PVE 8/9; found $version"
  [[ -c /dev/net/tun ]] || fail 'Host /dev/net/tun unavailable; configure the host TUN module manually'
  [[ -d /sys/fs/cgroup && -f /sys/fs/cgroup/cgroup.controllers ]] || fail 'A cgroup v2 host is required'
  [[ -r /dev/tty && -w /dev/tty ]] || fail 'Run from an interactive host terminal, without tee or session recording'
  NODE=$(hostname -s)
  # Only informational API queries; no networking or package changes on the host.
  INVENTORY=$(pvesh get "/nodes/$NODE/storage" --output-format json)
  NETWORKS=$(pvesh get "/nodes/$NODE/network" --type bridge --output-format json)
  printf '\nAvailable storage (content/available bytes):\n'
  printf '%s' "$INVENTORY" | python3 -I -c 'import json,sys; [print(s["storage"],s.get("content"),s.get("avail"),"active="+str(s.get("active"))) for s in json.load(sys.stdin)]'
  printf '\nAvailable bridges:\n'
  printf '%s' "$NETWORKS" | python3 -I -c 'import json,sys; [print(s["iface"]) for s in json.load(sys.stdin)]'
}

verify_resources() {
  printf '%s' "$INVENTORY" | python3 -I -c '
import json,sys
items=json.load(sys.stdin)
disk=int(sys.argv[3])*1024**3+1024**3
if sys.argv[1]==sys.argv[2]: disk+=2*1024**3
for name,kind,minimum in [(sys.argv[1],"rootdir",disk),(sys.argv[2],"vztmpl",2*1024**3)]:
 matches=[x for x in items if x["storage"]==name]
 assert len(matches)==1, "Unknown storage: "+name
 x=matches[0]
 assert x.get("active")==1 and x.get("enabled",1)==1, "Storage inactive: "+name
 assert kind in x.get("content","").split(","), "Unsupported content on "+name+": "+kind
 assert int(x.get("avail",0))>=minimum, "Insufficient free capacity on "+name
' "$STORAGE" "$TEMPLATE_STORAGE" "$DISK" || fail 'Storage validation failed (requires disk + 1 GiB and 2 GiB template space)'
  printf '%s' "$NETWORKS" | python3 -I -c 'import json,sys; assert any(x["iface"]==sys.argv[1] for x in json.load(sys.stdin))' "$BRIDGE" || fail 'Bridge is not available on this node'
}

verify_ct_free() {
  local cluster
  cluster=$(pvesh get /cluster/resources --type vm --output-format json)
  printf '%s' "$cluster" | python3 -I -c 'import json,sys; assert not any(str(v["vmid"])==sys.argv[1] for v in json.load(sys.stdin))' "$CTID" || fail "CT/VM ID $CTID is already in use in the cluster"
}

save_config() {
  python3 -I - "$STATE/config.json" "$CTID" "$HOSTNAME" "$CORES" "$MEMORY" "$SWAP" "$DISK" "$STORAGE" "$TEMPLATE_STORAGE" "$BRIDGE" "$IP" "$GATEWAY" "$TIMEZONE" "$DEVUSER" "$ONBOOT" "$MARKER" "$DOCKER_GROUP" <<'PY'
import json,sys,os
keys='CTID HOSTNAME CORES MEMORY SWAP DISK STORAGE TEMPLATE_STORAGE BRIDGE IP GATEWAY TIMEZONE DEVUSER ONBOOT MARKER DOCKER_GROUP'.split()
p=sys.argv[1]; tmp=p+'.tmp'
with open(tmp,'w') as f: json.dump(dict(zip(keys,sys.argv[2:])),f,indent=2)
os.replace(tmp,p)
PY
}

load_config() {
  [[ -f $STATE/config.json && -f $STATE/incoming.pub ]] || fail 'No recorded installer state; refusing resume'
  local key value config
  config=$(python3 -I - "$STATE/config.json" <<'PY'
import json,sys
c=json.load(open(sys.argv[1]))
for k in 'CTID HOSTNAME CORES MEMORY SWAP DISK STORAGE TEMPLATE_STORAGE BRIDGE IP GATEWAY TIMEZONE DEVUSER ONBOOT MARKER DOCKER_GROUP'.split():
 v=c[k]; assert isinstance(v,str) and '\n' not in v and '\t' not in v
 print(k+'='+v)
PY
) || fail 'Invalid saved config'
  while IFS='=' read -r key value; do
    case $key in
      CTID|HOSTNAME|CORES|MEMORY|SWAP|DISK|STORAGE|TEMPLATE_STORAGE|BRIDGE|IP|GATEWAY|TIMEZONE|DEVUSER|ONBOOT|MARKER|DOCKER_GROUP) printf -v "$key" '%s' "$value" ;;
      *) fail 'Unexpected saved config field' ;;
    esac
  done <<< "$config"
  validate_config
  [[ $CTID == "$RESUME" && $MARKER =~ ^ai-dev-installer:[a-f0-9-]+$ && $DOCKER_GROUP =~ ^(yes|no)$ ]] || fail 'Resume marker mismatch'
  local existing
  existing=$(pct config "$CTID")
  validate_owned_container "$existing" "$MARKER" "$HOSTNAME" || fail 'Container ownership, privilege or hostname mismatch; inspect state manually'
  validate_key "$STATE/incoming.pub"
}

validate_owned_container() {
  # pct config percent-encodes description text, including its trailing newline.
  # Decode that value once, then require the exact marker and original hostname.
  printf '%s' "$1" | python3 -I -c '
import sys
from urllib.parse import unquote

properties = {}
for line in sys.stdin:
    key, separator, value = line.rstrip("\n").partition(": ")
    if separator:
        if key in properties:
            raise SystemExit("Duplicate container configuration field")
        properties[key] = value

description = unquote(properties.get("description", "")).rstrip("\n")
if properties.get("unprivileged") != "1":
    raise SystemExit("Refusing to resume a privileged CT")
if description != sys.argv[1]:
    raise SystemExit("Container ownership marker mismatch")
if properties.get("hostname") != sys.argv[2]:
    raise SystemExit("Container hostname changed")
' "$2" "$3"
}

record() { printf '%s\t%s\n' "$1" "$2" >> "$STATE/stages.tsv"; }

summary() {
  printf '\nStage results (latest result per stage):\n'
  if [[ -n ${STATE:-} && -f $STATE/stages.tsv ]]; then
    awk -F '\t' '{if(!seen[$1]++) order[++n]=$1; result[$1]=$2} END {for(i=1;i<=n;i++) print order[i] ": " result[order[i]]}' "$STATE/stages.tsv"
  fi
  printf 'Container %s was retained. Recovery: pct enter %s\n' "${CTID:-unknown}" "${CTID:-unknown}"
}

on_error() {
  local rc=$?
  trap - ERR
  [[ -z ${STATE:-} || ! -d $STATE ]] || record "${CURRENT_STAGE:-host}" failed
  summary
  printf 'Installer stopped (exit %s). Inspect the error above; retry with --resume %s after correction.\n' "$rc" "${CTID:-ID}" >&2
  exit "$rc"
}

# Start only after Bash has read all function definitions.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
