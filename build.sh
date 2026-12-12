#!/bin/bash
# Builds Contr.app and installs it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP="build/Contr.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/Contr "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
codesign --force --sign - "$APP"
mkdir -p ~/Applications
pkill -x Contr || true
sleep 0.5
rm -rf ~/Applications/Contr.app
cp -R "$APP" ~/Applications/
open ~/Applications/Contr.app
echo "Installed to ~/Applications/Contr.app"
