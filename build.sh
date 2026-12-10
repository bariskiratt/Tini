#!/bin/zsh
# Builds Tını and installs it to ~/Applications/Tini.app.
# Signing: ad-hoc by default. To keep the audio permission across rebuilds,
# set TINI_SIGN_IDENTITY to your own Apple Development identity.
set -e
SRC="$(cd "$(dirname "$0")" && pwd)"
APP="$HOME/Applications/Tini.app"
IDENTITY="${TINI_SIGN_IDENTITY:--}"
[[ -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

pkill -x Tini 2>/dev/null || true
mkdir -p "$APP/Contents/MacOS"
cp "$SRC/Info.plist" "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources" && cp "$SRC/icon/Tini.icns" "$APP/Contents/Resources/Tini.icns"
for d in "$SRC"/*.lproj; do [[ -d "$d" ]] && cp -R "$d" "$APP/Contents/Resources/"; done
xcrun swiftc -O -swift-version 5 -target arm64-apple-macos14.2 \
  "$SRC"/Sources/*.swift -o "$APP/Contents/MacOS/Tini"
codesign --force --sign "$IDENTITY" --timestamp=none "$APP"
echo "Built $APP"
