#!/usr/bin/env bash
# Install aish for zsh/bash: copies src/ to ~/.aish and sources the plugin from your rc file.
# Override the target with AISH_INSTALL_DIR. Run from a clone, or piped from curl (downloads the
# latest AISH_REF, default main, from GitHub).
set -eu

dest="${AISH_INSTALL_DIR:-$HOME/.aish}"
here=""
if [ -n "${BASH_SOURCE[0]:-}" ]; then
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

if [ ! -f "$here/src/aish.sh" ]; then
  for c in curl tar; do
    command -v "$c" >/dev/null 2>&1 || { echo "install: missing required tool: $c" >&2; exit 1; }
  done
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/aish-install.XXXXXX")"
  trap 'rm -rf "$tmp"' EXIT
  url="https://codeload.github.com/veryliz/aish/tar.gz/refs/heads/${AISH_REF:-main}"
  echo "Downloading $url"
  curl -fsSL "$url" -o "$tmp/aish.tar.gz" || { echo "install: download failed" >&2; exit 1; }
  tar -xzf "$tmp/aish.tar.gz" -C "$tmp" --strip-components=1 || { echo "install: unpack failed" >&2; exit 1; }
  here="$tmp"
fi

for f in aish.sh aish.plugin.sh aish.ps1; do
  [ -f "$here/src/$f" ] || { echo "install: missing $here/src/$f" >&2; exit 1; }
done

mkdir -p "$dest"
for f in aish.sh aish.plugin.sh aish.ps1; do
  # copy then rename, so a running aish.sh (e.g. `aish update`) keeps reading its old inode
  cp "$here/src/$f" "$dest/.$f.tmp"
  mv -f "$dest/.$f.tmp" "$dest/$f"
done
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
