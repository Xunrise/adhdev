#!/bin/bash
# Installs or updates cockpit: builds the binary, runs `cockpit install` and, when Swift is available,
# builds Cockpit Dash. Works from a checkout (./install.sh) or piped:
#   curl -fsSL https://raw.githubusercontent.com/Xunrise/ticket-cockpit/main/install.sh | bash
set -euo pipefail

repo="${COCKPIT_REPO:-https://github.com/Xunrise/ticket-cockpit}"
die() { echo "error: $*" >&2; exit 1; }

[ "$(uname)" = Darwin ] || die "cockpit runs on macOS only"
command -v git >/dev/null || die "git is missing (xcode-select --install)"
command -v cargo >/dev/null || die "cargo is missing (https://rustup.rs)"
command -v tmux >/dev/null || die "tmux is missing (brew install tmux)"
command -v claude >/dev/null || echo "warning: claude is not on PATH; sessions will not start until it is" >&2

# From a checkout use it as is; piped, clone the latest main into a temp dir.
if [ -f "${BASH_SOURCE[0]:-}" ]; then
  src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
else
  src="$(mktemp -d)"
  trap 'rm -rf "$src"' EXIT
  git clone --depth 1 "$repo" "$src"
fi

cargo install --path "$src/backend" --locked --force
"${CARGO_HOME:-$HOME/.cargo}/bin/cockpit" install

if command -v swift >/dev/null; then
  "$src/scripts/dash-app.sh"
else
  echo "swift not found, skipping Cockpit Dash (xcode-select --install, then re-run)"
fi

echo
echo "done. First time? Run: cockpit onboard"
