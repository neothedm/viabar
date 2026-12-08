#!/bin/bash
# Build ViaBar.app (status-bar-only macOS app) from SwiftPM sources.
set -euo pipefail
cd "$(dirname "$0")"

# Prefer full Xcode when available: SwiftUI macro plugins ship with it,
# and plain Command Line Tools lack libSwiftUIMacros.
if [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

echo "==> Building (release)…"
swift build -c release

APP="build/ViaBar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp .build/release/ViaBar "$APP/Contents/MacOS/ViaBar"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/Epomaker_Split70.json "$APP/Contents/Resources/"

# Ad-hoc signature so macOS runs it without Gatekeeper complaints.
codesign --force --sign - "$APP" 2>/dev/null || true

echo "==> Built $APP"

# Install to ~/Applications (the copy that opens at login). Pass --no-install to skip.
if [ "${1:-}" != "--no-install" ]; then
    DEST="$HOME/Applications/ViaBar.app"
    mkdir -p "$HOME/Applications"
    RUNNING=0
    if pgrep -x ViaBar >/dev/null; then RUNNING=1; pkill -x ViaBar; sleep 1; fi
    rm -rf "$DEST"
    ditto "$APP" "$DEST"
    echo "==> Installed $DEST"
    if [ "$RUNNING" = 1 ]; then open "$DEST"; echo "    Restarted ViaBar"; fi
fi
