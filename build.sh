#!/bin/zsh
# Builds "OLED Look.app" and installs it into ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/OLED Look.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 Sources/*.swift \
  -framework SwiftUI -framework AppKit -framework IOKit -framework ColorSync -framework ServiceManagement \
  -o "$APP/Contents/MacOS/OLEDLook"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
mkdir -p ~/Applications
pkill -x OLEDLook 2>/dev/null && sleep 1 || true
rm -rf ~/Applications/"OLED Look.app"
cp -R "$APP" ~/Applications/
echo "Installed: ~/Applications/OLED Look.app"
