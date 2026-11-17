#!/bin/sh
# make install-tui — build raven-tui in release and install the one binary on your PATH.
#
#   make install-tui                      # → ~/.local/bin/raven-tui
#   make install-tui BINDIR=~/.cargo/bin  # any directory you can write; no root needed
#
# It writes exactly one file, $BINDIR/raven-tui (replaced atomically, so a running copy keeps
# working). It never touches the app's data dir (~/Library/Application Support/com.twozero.tui,
# $XDG_DATA_HOME/raven-tui), the desktop app, settings, tokens or your shell's PATH.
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
  echo "building raven-tui (release: lto, stripped)…"
  cargo build --manifest-path "$here/Cargo.toml" --release --locked -p raven-tui
  built="$here/target/release/raven-tui"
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

version=$("$target" --version 2>/dev/null || echo "raven-tui")
size=$(wc -c < "$target" | tr -d ' ')
echo "installed $version at $target ($((size / 1024 / 1024)) MB)"
case ":$PATH:" in
  *":$bindir:"*) echo "run it: raven-tui" ;;
  *) echo "note: $bindir is not on your PATH; add it, or run $target" ;;
esac
