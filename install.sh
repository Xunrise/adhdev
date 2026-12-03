#!/bin/bash
# Installs or updates ADHDev: builds the `adhd` binary, runs `adhd install` and, when Swift is available,
# builds the ADHDev app. Works from a checkout (./install.sh) or piped:
#   curl -fsSL https://raw.githubusercontent.com/Xunrise/adhdev/main/install.sh | bash
set -euo pipefail

repo="${ADHD_REPO:-https://github.com/Xunrise/adhdev}"
die() { echo "error: $*" >&2; exit 1; }

[ "$(uname)" = Darwin ] || die "ADHDev runs on macOS only"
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
"${CARGO_HOME:-$HOME/.cargo}/bin/adhd" install

if command -v swift >/dev/null; then
  "$src/scripts/app-install.sh"
else
  echo "swift not found, skipping the ADHDev app (xcode-select --install, then re-run)"
fi

echo
echo "done. First time? Run: adhd onboard"
