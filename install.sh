#!/usr/bin/env bash
# install.sh: set up this dotfiles repo on a fresh CachyOS install (niri + Noctalia).
#   git clone <your repo url> ~/dotfiles && ~/dotfiles/install.sh
# Options:
#   --all   also install every package from the desktop (packages/all-*.txt),
#           not just the ones this setup needs (packages/core.txt)
# Safe to run again: existing files are backed up, never deleted.
set -uo pipefail   # no -e: keep going and report what failed at the end

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP="$HOME/.dotfiles-backup/$(date +%Y%m%d-%H%M%S)"
ALL=0
[[ "${1:-}" == "--all" ]] && ALL=1
FAILED=()

log()  { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*"; }
ask()  { local r; read -rp "$1 [y/N] " r; [[ "$r" =~ ^[Yy]$ ]]; }

[[ $EUID -ne 0 ]] || { echo "Run this as your normal user, not root."; exit 1; }
command -v pacman >/dev/null || { echo "This script is for Arch/CachyOS."; exit 1; }

# ---------------------------------------------------------------------------
# 1. Base tools + AUR helper
# ---------------------------------------------------------------------------
log "Updating the system and installing base tools"
sudo pacman -Syu --needed stow git || FAILED+=("system update")

if command -v paru >/dev/null; then AUR=paru
elif command -v yay >/dev/null; then AUR=yay
else
  sudo pacman -S --needed paru && AUR=paru || { echo "Need paru or yay."; exit 1; }
fi

# ---------------------------------------------------------------------------
# 2. Packages (AUR builds will show you their PKGBUILDs: skim them)
# ---------------------------------------------------------------------------
install_list() {
  local file="$1" p missing=()
  [[ -f "$file" ]] || return 0
  while read -r p; do
    [[ -z "$p" || "$p" == \#* ]] && continue
    pacman -Qq "$p" &>/dev/null || missing+=("$p")
  done < "$file"
  if (( ${#missing[@]} == 0 )); then
    echo "Everything in $(basename "$file") is already installed."
    return 0
  fi
  log "Installing ${#missing[@]} packages from $(basename "$file")"
  # One go first; if any package fails, retry one by one so the rest still install.
  if ! "$AUR" -S --needed "${missing[@]}"; then
    for p in "${missing[@]}"; do
      pacman -Qq "$p" &>/dev/null || "$AUR" -S --needed "$p" || FAILED+=("package: $p")
    done
  fi
}

install_list "$DOTFILES/packages/core.txt"
if (( ALL )); then
  install_list "$DOTFILES/packages/all-repo.txt"
  install_list "$DOTFILES/packages/all-aur.txt"
fi

# ---------------------------------------------------------------------------
# 3. Stow every package folder (backing up whatever is in the way,
#    e.g. the default niri config a fresh install puts in ~/.config/niri)
# ---------------------------------------------------------------------------
log "Linking configs with stow (old files go to $BACKUP)"
# Make sure these exist as real folders so stow links inside them
# instead of turning ~/.config itself into a link.
mkdir -p "$HOME/.config" "$HOME/.local/share" "$HOME/.local/state"
SKIP=" packages snapshots system "
for dir in "$DOTFILES"/*/; do
  pkg="$(basename "$dir")"
  [[ "$SKIP" == *" $pkg "* ]] && continue
  while IFS= read -r -d '' f; do
    rel="${f#"$dir"}"
    tgt="$HOME/$rel"
    if [[ -e "$tgt" && ! -L "$tgt" ]]; then
      mkdir -p "$BACKUP/$(dirname "$rel")"
      mv "$tgt" "$BACKUP/$rel"
    fi
  done < <(find "$dir" \( -type f -o -type l \) -print0)
  if stow -d "$DOTFILES" -t "$HOME" --restow "$pkg"; then
    echo "  stowed $pkg"
  else
    FAILED+=("stow: $pkg")
  fi
done

# ---------------------------------------------------------------------------
# 4. Restore snapshots (copies, because apps rewrite these files)
# ---------------------------------------------------------------------------
log "Restoring settings snapshots"
restore() {
  local src="$1" dst="$2"
  [[ -f "$src" ]] || return 0
  if [[ -f "$dst" ]]; then
    mkdir -p "$BACKUP/restored"
    cp -f "$dst" "$BACKUP/restored/$(basename "$dst")"
  fi
  mkdir -p "$(dirname "$dst")"
  cp -f "$src" "$dst" && echo "  $dst"
}
S="$DOTFILES/snapshots"
restore "$S/noctalia/settings.toml" "$HOME/.local/state/noctalia/settings.toml"
restore "$S/dbus/org.freedesktop.FileManager1.service" \
        "$HOME/.local/share/dbus-1/services/org.freedesktop.FileManager1.service"
restore "$S/kde/kdeglobals" "$HOME/.config/kdeglobals"
for d in "Code" "Code - OSS" "VSCodium"; do
  restore "$S/vscode/$d/settings.json" "$HOME/.config/$d/User/settings.json"
done
if [[ -d "$S/kde/color-schemes" ]]; then
  mkdir -p "$HOME/.local/share/color-schemes"
  cp -f "$S/kde/color-schemes/"* "$HOME/.local/share/color-schemes/" 2>/dev/null || true
fi
if [[ -f "$S/gsettings/interface.txt" ]] && command -v gsettings >/dev/null; then
  while IFS='=' read -r key val; do
    [[ -n "$key" ]] || continue
    gsettings set org.gnome.desktop.interface "$key" "$val" 2>/dev/null || FAILED+=("gsettings: $key")
  done < "$S/gsettings/interface.txt"
fi

# ---------------------------------------------------------------------------
# 5. System tweaks (sudo)
# ---------------------------------------------------------------------------
log "System tweaks"

# kitty: treat CozetteVector as monospace
RULE="$DOTFILES/system/etc/fonts/conf.d/50-cozette-mono.conf"
if [[ -f "$RULE" ]]; then
  sudo install -Dm644 "$RULE" /etc/fonts/conf.d/50-cozette-mono.conf && sudo fc-cache -f \
    && echo "  fontconfig rule for Cozette" || FAILED+=("fontconfig rule")
fi

# Asterisks when typing your sudo password
tmp="$(mktemp)"
echo "Defaults pwfeedback" > "$tmp"
if sudo visudo -cf "$tmp" >/dev/null; then
  sudo install -m 0440 -o root -g root "$tmp" /etc/sudoers.d/pwfeedback && echo "  sudo pwfeedback"
fi
rm -f "$tmp"

# Faster pacman downloads
sudo sed -i -E 's/^#?ParallelDownloads.*/ParallelDownloads = 10/' /etc/pacman.conf \
  && echo "  pacman ParallelDownloads = 10"

# Login manager
if systemctl is-enabled plasmalogin.service &>/dev/null; then
  if ask "Plasma Login Manager is enabled. Switch to SDDM (it remembers your last session)?"; then
    sudo pacman -S --needed sddm \
      && sudo systemctl disable plasmalogin.service \
      && sudo systemctl enable sddm.service \
      || FAILED+=("switch to SDDM")
  fi
fi
if systemctl is-enabled sddm.service &>/dev/null; then
  echo "Autologin skips the password at boot. On a laptop, anyone who opens it gets in."
  if ask "Enable autologin into niri?"; then
    sudo install -d /etc/sddm.conf.d
    printf '[Autologin]\nUser=%s\nSession=niri\n' "$USER" \
      | sudo tee /etc/sddm.conf.d/autologin.conf >/dev/null && echo "  autologin on"
  fi
fi

# ---------------------------------------------------------------------------
# 6. Default apps, user services, Firefox theming host
# ---------------------------------------------------------------------------
log "Default apps and services"
if [[ -f /usr/share/applications/dev.noctalia.luciole.desktop ]]; then
  xdg-mime default dev.noctalia.luciole.desktop inode/directory && echo "  folders -> Luciole"
fi
if [[ -f /usr/share/applications/firefox.desktop ]]; then
  xdg-mime default firefox.desktop application/pdf && echo "  PDFs -> Firefox"
fi

systemctl --user daemon-reload
mkdir -p "$HOME/.local/share/mpd/playlists" "$HOME/.local/state/mpd" "$HOME/Music"
for svc in mpd mpd-mpris mprisence; do
  if systemctl --user cat "$svc.service" &>/dev/null; then
    systemctl --user enable --now "$svc.service" && echo "  started $svc" || FAILED+=("service: $svc")
    sleep 1   # mpd-mpris needs mpd to be up first
  fi
done

if command -v noctalia >/dev/null; then
  noctalia firefox-theme install &>/dev/null && echo "  Firefox (Pywalfox) host registered"
fi

# ---------------------------------------------------------------------------
# Done
# ---------------------------------------------------------------------------
log "Finished"
if (( ${#FAILED[@]} )); then
  warn "These steps failed (everything else went through):"
  printf '   - %s\n' "${FAILED[@]}"
fi
[[ -d "$BACKUP" ]] && echo "Files that were replaced are in $BACKUP"

cat <<'EOF'

Left to do by hand:
  1. Log out and back in (or reboot) so niri, Noctalia and the environment changes load.
  2. Wallpaper: copy your wallpaper images to the same path as on the desktop.
  3. Noctalia > Plugins: reinstall W Engine if it isn't there, then pick a wallpaper.
  4. Firefox: install the Pywalfox extension, then fully restart Firefox.
  5. VS Code: install the NoctaliaTheme extension and select it.
  6. Steam: install Millennium, then Material-Theme with Color set to Matugen.
  7. Luciole: Settings > Appearance > Color Scheme must not be Dark or Light.
  8. Laptop: check touchpad options (tap to click, natural scroll) in
     ~/.config/niri/cfg/input.kdl
EOF
