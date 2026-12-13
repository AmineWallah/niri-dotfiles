#!/usr/bin/env bash
# sync.sh: run on the machine you customize (your desktop).
#  1. Moves any config folders that aren't in the repo yet into it and stows them.
#  2. Snapshots files stow can't manage (Noctalia GUI settings, D-Bus override,
#     VS Code settings, KDE colors, GTK settings, the system fontconfig rule).
#  3. Refreshes the package lists used by install.sh.
#  4. Commits and pushes.
# Usage: ./sync.sh ["commit message"]
set -euo pipefail

DOTFILES="${DOTFILES:-$HOME/dotfiles}"
cd "$DOTFILES"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*"; }

command -v stow >/dev/null || { warn "stow is not installed (sudo pacman -S stow)"; exit 1; }

# ---------------------------------------------------------------------------
# 1. Configs managed with stow: "package-name:path relative to \$HOME"
#    Package names match the ones already used in this repo.
# ---------------------------------------------------------------------------
CONFIGS=(
  "niri:.config/niri"
  "noctalia:.config/noctalia"
  "kitty:.config/kitty"
  "alacritty:.config/alacritty"
  "fish:.config/fish"
  "satty:.config/satty"
  "ranger:.config/ranger"
  "fontconfig:.config/fontconfig"
  "mpd:.config/mpd"
  "rmpc:.config/rmpc"
  "nvim:.config/nvim"
  "luciole:.config/luciole"
  "environment:.config/environment.d"
  "portals:.config/xdg-desktop-portal"
  "xdg-terminals:.config/xdg-terminals.list"
)

# True if ~/$1 is already a stow link into the repo (or a folder stow unfolded).
is_managed() {
  local p="$HOME/$1"
  if [[ -L "$p" ]]; then
    [[ "$(readlink -f "$p")" == "$DOTFILES"/* ]]
    return
  fi
  if [[ -d "$p" ]]; then
    [[ -n "$(find "$p" -maxdepth 2 -type l -lname '*dotfiles*' -print -quit)" ]]
    return
  fi
  return 1
}

adopt() {
  local pkg="$1" rel="$2"
  local src="$HOME/$rel" dst="$DOTFILES/$pkg/$rel"
  [[ -e "$src" || -L "$src" ]] || return 0
  is_managed "$rel" && return 0
  if [[ -e "$dst" ]]; then
    warn "~/$rel is not stowed but $dst already exists, skipping (sort this one out by hand)"
    return 0
  fi
  log "Adding ~/$rel to package '$pkg'"
  mkdir -p "$(dirname "$dst")"
  mv "$src" "$dst"
  stow -d "$DOTFILES" -t "$HOME" "$pkg"
}

for entry in "${CONFIGS[@]}"; do
  adopt "${entry%%:*}" "${entry#*:}"
done

# Files that apps or Noctalia regenerate by themselves: keep them out of git.
IGNORES=(
  "fish/.config/fish/fish_variables"
  "luciole/.config/luciole/colors.toml"
  "kitty/.config/kitty/themes/noctalia.conf"
  "kitty/.config/kitty/current-theme.conf"
  "niri/.config/niri/noctalia.kdl"
)
touch .gitignore
for path in "${IGNORES[@]}"; do
  grep -qxF "$path" .gitignore || echo "$path" >> .gitignore
  git rm -r --cached --ignore-unmatch -q "$path" || true
done

# ---------------------------------------------------------------------------
# 2. Snapshots: copied (not symlinked) because apps rewrite them
#    or because they live outside $HOME.
# ---------------------------------------------------------------------------
SNAP="$DOTFILES/snapshots"
snap() {
  local src="$1" dst="$2"
  [[ -f "$src" ]] || return 0
  mkdir -p "$(dirname "$dst")"
  cp -f "$src" "$dst"
  log "Snapshot: $src"
}

snap "$HOME/.local/state/noctalia/settings.toml" "$SNAP/noctalia/settings.toml"
snap "$HOME/.local/share/dbus-1/services/org.freedesktop.FileManager1.service" \
     "$SNAP/dbus/org.freedesktop.FileManager1.service"
snap "$HOME/.config/kdeglobals" "$SNAP/kde/kdeglobals"
for d in "Code" "Code - OSS" "VSCodium"; do
  snap "$HOME/.config/$d/User/settings.json" "$SNAP/vscode/$d/settings.json"
done
if [[ -d "$HOME/.local/share/color-schemes" ]]; then
  mkdir -p "$SNAP/kde/color-schemes"
  cp -f "$HOME/.local/share/color-schemes/"* "$SNAP/kde/color-schemes/" 2>/dev/null || true
fi

# GTK / GNOME interface settings (icon theme, dark mode, cursor, font)
if command -v gsettings >/dev/null; then
  mkdir -p "$SNAP/gsettings"
  : > "$SNAP/gsettings/interface.txt"
  for key in icon-theme gtk-theme color-scheme cursor-theme font-name; do
    val="$(gsettings get org.gnome.desktop.interface "$key" 2>/dev/null || true)"
    [[ -n "$val" ]] && echo "$key=$val" >> "$SNAP/gsettings/interface.txt"
  done
  log "Snapshot: GTK interface settings"
fi

# System file: kitty's monospace rule for CozetteVector
snap "/etc/fonts/conf.d/50-cozette-mono.conf" "$DOTFILES/system/etc/fonts/conf.d/50-cozette-mono.conf"

# ---------------------------------------------------------------------------
# 3. Package lists
#    core.txt = the packages this setup actually depends on (installed by default)
#    all-*.txt = everything explicitly installed here (install.sh --all)
# ---------------------------------------------------------------------------
PKG="$DOTFILES/packages"
mkdir -p "$PKG"
pacman -Qqen > "$PKG/all-repo.txt"
pacman -Qqem > "$PKG/all-aur.txt"

core=()
add_pkg() { if pacman -Qq "$1" &>/dev/null; then core+=("$1"); fi; }
add_owner_of() {
  local bin owner
  bin="$(command -v "$1" 2>/dev/null)" || return 0
  owner="$(pacman -Qqo "$bin" 2>/dev/null)" || return 0
  core+=("$owner")
}

for p in cachyos-niri-noctalia niri stow git kitty ranger poppler ffmpegthumbnailer \
         satty grim slurp wl-clipboard mpd mpc playerctl ffmpeg gamescope \
         neovim ripgrep fd lazygit nodejs npm unzip python-pipx \
         xdg-desktop-portal-gtk xdg-desktop-portal-kde plasma-integration \
         sddm firefox steam; do
  add_pkg "$p"
done
# Packages whose exact names we resolve from the commands they provide
for c in noctalia luciole tdf rmpc mpd-mpris mprisence linux-wallpaperengine \
         xdg-terminal-exec code codium; do
  add_owner_of "$c"
done
# The Cozette font package
cozette="$(fc-list -f '%{file}\n' CozetteVector 2>/dev/null | head -n1 || true)"
if [[ -n "$cozette" ]]; then
  owner="$(pacman -Qqo "$cozette" 2>/dev/null || true)"
  [[ -n "$owner" ]] && core+=("$owner")
fi

printf '%s\n' "${core[@]}" | sort -u > "$PKG/core.txt"
log "Package lists updated ($(wc -l < "$PKG/core.txt") core packages)"

# ---------------------------------------------------------------------------
# 4. Commit and push
# ---------------------------------------------------------------------------
git add -A
if git diff --cached --quiet; then
  log "Nothing new to commit"
else
  git commit -q -m "${1:-sync $(date +%F)}"
  log "Committed"
  git push -q || warn "Push failed (no remote set up yet?)"
fi

warn "snapshots/ contains your Noctalia settings (may include your weather location). Keep the repo private."
