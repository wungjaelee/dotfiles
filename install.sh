#!/bin/bash
# Tested on macOS and Debian Linux. Other platforms have not been verified — proceed with caution.

set -e

DOTFILES_DIR="$(cd "$(dirname "$0")" && pwd)"
OS="$(uname -s)"

NO_INTERACTIVE=false
for arg in "$@"; do
  case "$arg" in
    --no-interactive) NO_INTERACTIVE=true ;;
  esac
done

# ── Colors ────────────────────────────────────────────────────────────────────

RED='\033[0;31m'
YELLOW='\033[0;33m'
NC='\033[0m' # no color

# ── Helpers ──────────────────────────────────────────────────────────────────

print_step() { echo "  → $1"; }
WARNINGS=()
# Warnings are also collected and replayed in a summary at the end, since they
# otherwise get buried in the middle of apt/curl output.
print_warn()  { echo -e "  ${YELLOW}⚠ $1${NC}"; WARNINGS+=("$1"); }
print_error() { echo -e "  ${RED}✖ $1${NC}"; }

confirm() {
  read -r -p "$1 [y/N] " response
  [[ "$response" =~ ^[Yy]$ ]]
}

# Per-run scratch dir for downloads, so a failed install can't leave archives in
# the cwd. Removed on exit.
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# User-level install dirs (herdr, pyright, spr, git-branchless). Put on PATH now so
# the "already installed" checks below see them and installers don't warn about it.
# zsh/.zshrc does the same for interactive shells.
export PATH="$HOME/.local/bin:$HOME/bin:$PATH"

link_agent_file() {
  local src="$1"
  local dest="$2"
  if [[ -f "$dest" && ! -L "$dest" ]]; then
    print_warn "skipping $dest - real file exists, back it up and re-run."
    return
  fi
  ln -sfn "$src" "$dest"
}

# ── Intro ─────────────────────────────────────────────────────────────────────

echo ""
echo "dotfiles installer"
echo "────────────────────────────────────────"
echo "This script will:"
echo "  1. Install packages (Homebrew + Brewfile on macOS, apt + Aptfile on Linux)"
echo "  2. Install starship and gh (Linux only, not in apt)"
echo "  3. Symlink $DOTFILES_DIR to ~/.dotfiles"
echo "  4. Symlink dotfiles from $DOTFILES_DIR to $HOME"
echo "  5. Symlink agents/AGENTS.md to agent-specific locations"
echo ""
echo "Conflicting dotfiles will be skipped with a warning — they won't block the rest."
echo ""

if [[ "$NO_INTERACTIVE" != true ]]; then
  confirm "Proceed?" || { echo "Aborted."; exit 0; }
fi
echo ""

# ── Packages ──────────────────────────────────────────────────────────────────

if [[ "$OS" == "Darwin" ]]; then
  if ! command -v brew &>/dev/null; then
    print_step "Installing Homebrew..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    if [[ -f "/opt/homebrew/bin/brew" ]]; then
      eval "$(/opt/homebrew/bin/brew shellenv)"
    fi
  else
    print_step "Homebrew already installed, skipping."
  fi

  if [[ -f "$DOTFILES_DIR/Brewfile" ]]; then
    print_step "Installing packages from Brewfile..."
    brew bundle --file "$DOTFILES_DIR/Brewfile"
  fi

elif [[ "$OS" == "Linux" ]]; then
  print_step "Installing packages from Aptfile..."
  sudo apt-get update -qq
  sudo apt-get install -y -qq $(grep -v '^\s*#' "$DOTFILES_DIR/Aptfile" | tr '\n' ' ')

  # gh — not in apt, install via official script
  if ! command -v gh &>/dev/null; then
    print_step "Installing gh..."
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg status=none
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
    sudo apt-get update -qq && sudo apt-get install -y -qq gh
  else
    print_step "gh already installed, skipping."
  fi

  # starship — not in apt, install via official script
  if ! command -v starship &>/dev/null; then
    print_step "Installing starship..."
    # The installer prints setup steps for every shell; we only use zsh and
    # zsh/.zshrc already inits starship, so show its output only on failure.
    if ! starship_out="$(curl -fsSL https://starship.rs/install.sh | sh -s -- --yes 2>&1)"; then
      echo "$starship_out"
      print_warn "starship install failed, skipping."
    fi
  else
    print_step "starship already installed, skipping."
  fi

  # herdr — not in apt, install via official script
  if ! command -v herdr &>/dev/null; then
    print_step "Installing herdr..."
    curl -fsSL https://herdr.dev/install.sh | sh
  else
    print_step "herdr already installed, skipping."
  fi

  # Without this hook, herdr can't tell which Claude Code session was
  # running in a pane, so restoring a workspace after a reboot relaunches a
  # bare shell instead of resuming the prior conversation.
  if command -v herdr &>/dev/null && ! herdr integration status 2>/dev/null | grep -q "^claude: current\|^claude: installed"; then
    print_step "Installing herdr Claude Code integration..."
    # Non-fatal (set -e): fails if Claude Code isn't installed yet.
    herdr integration install claude || print_warn "herdr Claude Code integration failed (is Claude Code installed?); skipping"
  else
    print_step "herdr Claude Code integration already installed, skipping."
  fi

  # pet — not in apt, and release assets embed the version in the filename,
  # so resolve the latest tag via the GitHub API first.
  if ! command -v pet &>/dev/null; then
    print_step "Installing pet..."
    pet_version=$(curl -fsSL https://api.github.com/repos/knqyf263/pet/releases/latest | grep '"tag_name"' | cut -d'"' -f4)
    pet_tar="pet_${pet_version#v}_linux_amd64.tar.gz"
    curl -fsSL -o "$TMP_DIR/$pet_tar" "https://github.com/knqyf263/pet/releases/download/${pet_version}/${pet_tar}"
    tar xzf "$TMP_DIR/$pet_tar" -C "$TMP_DIR" pet
    sudo mv "$TMP_DIR/pet" /usr/local/bin/pet
  else
    print_step "pet already installed, skipping."
  fi

  # yazi — not in apt, use latest binary from GitHub. musl build avoids
  # GLIBC version mismatches on older distros (e.g. Debian stable's glibc
  # trails the gnu build's requirement).
  if ! command -v yazi &>/dev/null; then
    print_step "Installing yazi..."
    curl -fsSL -o "$TMP_DIR/yazi.zip" https://github.com/sxyazi/yazi/releases/latest/download/yazi-x86_64-unknown-linux-musl.zip
    unzip -q "$TMP_DIR/yazi.zip" -d "$TMP_DIR"
    sudo mv "$TMP_DIR/yazi-x86_64-unknown-linux-musl/yazi" /usr/local/bin/yazi
    sudo mv "$TMP_DIR/yazi-x86_64-unknown-linux-musl/ya" /usr/local/bin/ya
  else
    print_step "yazi already installed, skipping."
  fi

  # neovim — apt ships old versions, use latest stable binary from GitHub
  if ! command -v nvim &>/dev/null; then
    print_step "Installing neovim..."
    curl -fsSL -o "$TMP_DIR/nvim.tar.gz" https://github.com/neovim/neovim/releases/latest/download/nvim-linux-x86_64.tar.gz
    tar xzf "$TMP_DIR/nvim.tar.gz" -C "$TMP_DIR"
    sudo mv "$TMP_DIR/nvim-linux-x86_64" /opt/nvim
    sudo ln -s /opt/nvim/bin/nvim /usr/local/bin/nvim
  else
    print_step "neovim already installed, skipping."
  fi

  # pyright — Python language server, not in apt, installed via npm. Uses whatever
  # npm is already on PATH (nvm, devpod image, ...) with a user-level prefix, so no
  # sudo and npm reads our own ~/.npmrc (Uber registry auth). Non-fatal (set -e).
  if ! command -v pyright &>/dev/null; then
    print_step "Installing pyright..."
    if ! command -v npm &>/dev/null; then
      print_warn "pyright: npm not found on PATH, skipping."
    elif ! npm view pyright version &>/dev/null; then
      print_warn "pyright: can't reach the npm registry ($(npm config get registry)); check the auth in ~/.npmrc, then re-run."
    elif ! npm install -g --silent --prefix "$HOME/.local" pyright; then
      print_warn "pyright install failed, skipping."
    fi
  else
    print_step "pyright already installed, skipping."
  fi

  # google-chrome — not in Debian's apt repos; install Google's .deb (x86_64
  # only). The package registers Google's apt repo, so apt keeps it updated.
  # A failure here must not abort the rest of the install (set -e is on).
  if ! command -v google-chrome &>/dev/null; then
    if [[ "$(dpkg --print-architecture)" != "amd64" ]]; then
      print_warn "google-chrome: only amd64 is supported, skipping."
    else
      print_step "Installing google-chrome..."
      chrome_deb="$(mktemp --suffix=.deb)"
      if ! { curl -fsSL -o "$chrome_deb" https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb \
             && sudo apt-get install -y -qq "$chrome_deb"; }; then
        print_warn "google-chrome install failed, continuing."
      fi
      rm -f "$chrome_deb"
    fi
  else
    print_step "google-chrome already installed, skipping."
  fi
fi

# ── Uber tools (spr, git-branchless) ──────────────────────────────────────────
# Fetched from Terrablob, so only on machines with tb-cli. Failures are non-fatal.

if command -v tb-cli &>/dev/null; then
  mkdir -p "$HOME/bin"

  # spr is a small uexec stub that resolves the real binary per platform, and
  # auto_release always points at the latest version, so refresh it every run.
  print_step "Installing spr..."
  if tb-cli get /prod/go_framework/auto_release/spr "$HOME/bin/spr" && chmod +x "$HOME/bin/spr"; then
    :
  else
    print_warn "spr install failed, skipping."
  fi

  # spr needs git-branchless (or Sapling) in the repo. macOS gets it from the
  # Brewfile; on Linux use a precompiled build. `git branchless init` is per-repo
  # and is not done here.
  if [[ "$OS" != "Darwin" ]]; then
    if ! command -v git-branchless &>/dev/null; then
      print_step "Installing git-branchless..."
      if tb-cli get /prod/personal/saulg/branchless "$HOME/bin/git-branchless" && chmod +x "$HOME/bin/git-branchless"; then
        :
      else
        print_warn "git-branchless install failed, skipping."
      fi
    else
      print_step "git-branchless already installed, skipping."
    fi
  fi
else
  print_step "tb-cli not found, skipping spr/git-branchless."
fi

# Note: no generic Java LSP install here — on Uber devboxes, Java (and Go)
# go-to-definition is served by ulsp-daemon, a uexec-launched binary already
# bundled in the monorepo (e.g. fievel/tools/ide/ulsp/ulsp-daemon). See
# lsp_local.lua.example for how to wire neovim to it.

# ── Stow ──────────────────────────────────────────────────────────────────────

if ! command -v stow &>/dev/null; then
  print_step "Installing GNU Stow..."
  if [[ "$OS" == "Darwin" ]]; then
    brew install stow
  else
    sudo apt-get install -y stow
  fi
else
  print_step "Stow already installed, skipping."
fi

# ── Symlink repo to ~/.dotfiles ───────────────────────────────────────────────

print_step "Symlinking $DOTFILES_DIR to ~/.dotfiles..."
ln -sfn "$DOTFILES_DIR" "$HOME/.dotfiles"

# ── Symlink dotfiles ──────────────────────────────────────────────────────────

print_step "Symlinking dotfiles..."
cd "$DOTFILES_DIR"

# herdr writes a stub config.toml on first launch, which makes stow conflict.
# Move any real (non-symlink) file aside so the repo config can take its place.
# Skip when it already resolves into the repo (~/.config/herdr is a stow symlink to it):
# that file is our tracked config, and moving it would wipe the config on every restart.
herdr_conf="$HOME/.config/herdr/config.toml"
if [[ -f "$herdr_conf" && ! -L "$herdr_conf" && "$(readlink -f "$herdr_conf")" != "$DOTFILES_DIR/"* ]]; then
  print_warn "Backing up existing herdr config to ${herdr_conf}.bak"
  mv "$herdr_conf" "${herdr_conf}.bak"
fi

for pkg in */; do
  pkg="${pkg%/}"
  [[ "$pkg" == "agents" ]] && continue
  stow_output=$(stow -t "$HOME" "$pkg" 2>&1) && print_step "  stow: $pkg" || {
    print_warn "skipping $pkg - conflicts with existing files:"
    echo "$stow_output" | sed 's/^/      /'
  }
done

# ── Pet config ────────────────────────────────────────────────────────────────
# Generated rather than stowed: pet's snippetfile setting must be a literal,
# already-resolved absolute path (it doesn't expand ~ or $HOME), so a single
# committed config.toml can't work across machines with different $HOME.

if [[ ! -f "$HOME/.config/pet/config.toml" ]]; then
  print_step "Writing pet config..."
  mkdir -p "$HOME/.config/pet"
  cat > "$HOME/.config/pet/config.toml" <<EOF
[General]
  editor      = "nvim"
  column      = 40
  selectcmd   = "fzf"
  snippetfile = "$HOME/.config/pet/snippet.toml"
EOF
  touch "$HOME/.config/pet/snippet.toml"  # pet errors instead of creating this itself
else
  print_step "pet config already exists, skipping."
fi

# ── Agent memory ──────────────────────────────────────────────────────────────

print_step "Symlinking agent memory files..."
mkdir -p "$HOME/.claude"
mkdir -p "$HOME/.codex"
link_agent_file "$DOTFILES_DIR/agents/AGENTS.md" "$HOME/.claude/CLAUDE.md"  # Claude Code
link_agent_file "$DOTFILES_DIR/agents/AGENTS.md" "$HOME/.codex/AGENTS.md"   # Codex

# Repo-level agent instructions — CLAUDE.md is a relative symlink to AGENTS.md
if [[ ! -e "$DOTFILES_DIR/CLAUDE.md" ]]; then
  print_step "Symlinking CLAUDE.md to AGENTS.md in dotfiles repo..."
  ln -s AGENTS.md "$DOTFILES_DIR/CLAUDE.md"
else
  print_step "CLAUDE.md already exists, skipping."
fi

echo ""
if (( ${#WARNINGS[@]} )); then
  print_warn "${#WARNINGS[@]} step(s) had problems:"
  for w in "${WARNINGS[@]}"; do echo -e "    ${YELLOW}-${NC} $w"; done
  echo ""
fi
echo "Done. Run source ~/.zshrc for changes to take effect."
