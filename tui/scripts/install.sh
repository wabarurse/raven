#!/bin/sh
# make install-tui — build raven-tui (bun build --compile) and install the one binary on your PATH.
#
#   make install-tui                      # → ~/.local/bin/raven-tui
#   make install-tui BINDIR=~/.cargo/bin  # any directory you can write; no root needed
#
# It writes exactly one file, $BINDIR/raven-tui (replaced atomically, so a running copy keeps
# working). It never touches the app's data dir (~/.raven), the desktop app, settings, tokens or
# your shell's PATH.
#
# RAVEN_TUI_INSTALL_FROM=<binary> installs that file instead of building (the test suite uses
# it, with a temp BINDIR; no test runs it against a real home).
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
bindir=${BINDIR:-}
[ -n "$bindir" ] || bindir="$HOME/.local/bin"
case $bindir in "~"/*) bindir="$HOME/${bindir#\~/}" ;; esac

if [ -n "${RAVEN_TUI_INSTALL_FROM:-}" ]; then
  built=$RAVEN_TUI_INSTALL_FROM
else
  command -v bun >/dev/null 2>&1 || { echo "install-tui: bun is needed (https://bun.sh)" >&2; exit 1; }
  echo "building raven-tui (bun build --compile --minify)…"
  (cd "$here" && bun install --frozen-lockfile >/dev/null && bun build src/main.ts --compile --minify --outfile dist/raven-tui >/dev/null)
  rm -f "$here"/.*.bun-build
  built="$here/dist/raven-tui"
fi
[ -x "$built" ] || { echo "install-tui: no binary at $built" >&2; exit 1; }

mkdir -p "$bindir"
target="$bindir/raven-tui"
tmp="$bindir/.raven-tui.install.$$"
trap 'rm -f "$tmp"' EXIT
cp "$built" "$tmp"
chmod 0755 "$tmp"
mv -f "$tmp" "$target"
trap - EXIT

version=$(BUN_RUNTIME_TRANSPILER_CACHE_PATH=0 "$target" --version 2>/dev/null || echo "raven-tui")
size=$(wc -c < "$target" | tr -d ' ')
echo "installed $version at $target ($((size / 1024 / 1024)) MB)"
case ":$PATH:" in
  *":$bindir:"*) echo "run it: raven-tui" ;;
  *) echo "note: $bindir is not on your PATH; add it, or run $target" ;;
esac
