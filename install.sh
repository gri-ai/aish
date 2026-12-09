#!/usr/bin/env bash
# Install aish for zsh/bash: copies src/ to ~/.aish and sources the plugin from your rc file.
# Override the target with AISH_INSTALL_DIR.
set -eu

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dest="${AISH_INSTALL_DIR:-$HOME/.aish}"

for f in aish.sh aish.plugin.sh aish.ps1; do
  [ -f "$here/src/$f" ] || { echo "install: missing $here/src/$f" >&2; exit 1; }
done

mkdir -p "$dest"
cp "$here"/src/aish.sh "$here"/src/aish.plugin.sh "$here"/src/aish.ps1 "$dest"/
chmod +x "$dest/aish.sh"

line="source \"$dest/aish.plugin.sh\""
add_line() { # add_line <rcfile>
  if [ -f "$1" ] && grep -qF "aish.plugin.sh" "$1"; then
    echo "already configured: $1"
  else
    printf '\n# aish: natural language to shell command (Ctrl-G)\n%s\n' "$line" >>"$1"
    echo "added to $1"
  fi
}

shell_name="$(basename "${SHELL:-}")"
done_any=0
if [ -f "$HOME/.zshrc" ] || [ "$shell_name" = zsh ]; then add_line "$HOME/.zshrc"; done_any=1; fi
if [ -f "$HOME/.bashrc" ]; then
  add_line "$HOME/.bashrc"; done_any=1
elif [ "$shell_name" = bash ]; then
  # macOS login shells read ~/.bash_profile, not ~/.bashrc
  if [ "$(uname -s)" = Darwin ]; then add_line "$HOME/.bash_profile"; else add_line "$HOME/.bashrc"; fi
  done_any=1
fi
[ "$done_any" = 1 ] || echo "No zsh/bash rc file found; add this to your rc file manually: $line"

echo "Installed to $dest. Open a new shell, then run: aish login"
