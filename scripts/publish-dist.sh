#!/usr/bin/env bash
# Publish a release to the public distribution repo (default gri-ai/aish-dist).
# The source repo stays private; the installers and `aish update` download from the dist repo.
#
#   scripts/publish-dist.sh        copy the shipped files, commit "aish <version>", tag v<version>, push
#   scripts/publish-dist.sh -n     do everything except the push (prints where the result is)
#
# Bump AISH_VERSION in src/aish.sh and $script:AishVersion in src/aish.ps1 first, and commit.
# Environment: AISH_DIST_REPO (git URL of the dist repo).
set -eu

dry=0
[ "${1:-}" = -n ] && dry=1

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
repo="${AISH_DIST_REPO:-https://github.com/gri-ai/aish-dist.git}"
files="install.sh install.ps1 README.md src/aish.sh src/aish.plugin.sh src/aish.ps1"

cd "$root"
version="$(sed -n 's/^AISH_VERSION="\(.*\)"$/\1/p' src/aish.sh)"
ps_version="$(sed -n "s/^\$script:AishVersion = '\(.*\)'\$/\1/p" src/aish.ps1)"
[ -n "$version" ] || { echo "publish: cannot read AISH_VERSION from src/aish.sh" >&2; exit 1; }
[ "$version" = "$ps_version" ] || { echo "publish: version mismatch: aish.sh $version, aish.ps1 $ps_version" >&2; exit 1; }
# shellcheck disable=SC2086
if [ -n "$(git status --porcelain -- $files)" ]; then
  echo "publish: uncommitted changes in the shipped files; commit them first" >&2
  exit 1
fi
src_rev="$(git rev-parse --short HEAD)"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/aish-dist.XXXXXX")"
[ "$dry" = 1 ] || trap 'rm -rf "$tmp"' EXIT
git clone -q "$repo" "$tmp/dist"
cd "$tmp/dist"
git rev-parse -q --verify HEAD >/dev/null || git checkout -q -b main # empty repo
if git rev-parse -q --verify "refs/tags/v$version" >/dev/null; then
  echo "publish: v$version is already published; bump the version first" >&2
  exit 1
fi

# the dist repo mirrors exactly the shipped files
git rm -rq --ignore-unmatch -- . >/dev/null
for f in $files; do
  mkdir -p "$(dirname "$f")"
  cp "$root/$f" "$f"
done
chmod +x install.sh src/aish.sh
git add -A
if git diff --cached --quiet; then
  echo "publish: nothing changed since the last release" >&2
  exit 1
fi
git commit -qm "aish $version (source $src_rev)"
git tag "v$version"

if [ "$dry" = 1 ]; then
  echo "dry run: committed and tagged v$version in $tmp/dist (not pushed)"
  exit 0
fi
git push -q origin HEAD:main "v$version"
echo "published aish $version to $repo"
