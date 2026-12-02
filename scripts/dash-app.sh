#!/bin/bash
# Builds the dashboard in release mode, wraps it in "Cockpit Dash.app", ad-hoc signs it and installs it to
# ~/Applications. No notarization: single user, local build.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
name="Cockpit Dash"
dest="${DASH_INSTALL_DIR:-$HOME/Applications}"

cd "$root/dash"
swift build -c release
bin="$(swift build -c release --show-bin-path)/CockpitDash"

app="$dest/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin" "$app/Contents/MacOS/CockpitDash"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.cockpit.dash</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleDisplayName</key><string>$name</string>
  <key>CFBundleExecutable</key><string>CockpitDash</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
codesign --force -s - "$app"
echo "installed $app"
