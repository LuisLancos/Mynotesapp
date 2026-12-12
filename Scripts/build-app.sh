#!/bin/bash
# Builds MyNotes and wraps it as build/MyNotes.app.
#   Scripts/build-app.sh            build only
#   Scripts/build-app.sh --install  also copy to /Applications and start it
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="build/MyNotes.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/MyNotes" "$APP/Contents/MacOS/MyNotes"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Signed for this Mac only ("ad hoc"), which is enough to run it locally.
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    pkill -x MyNotes 2>/dev/null || true
    rm -rf /Applications/MyNotes.app
    cp -R "$APP" /Applications/MyNotes.app
    open /Applications/MyNotes.app
    echo "Installed to /Applications and started. Look for the note icon in the menu bar."
fi
