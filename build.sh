#!/bin/zsh
# Build off the Desktop, verify, then replace only the requested Tini.app.
set -eu
SRC="$(cd "$(dirname "$0")" && pwd)"
APP="${TINI_OUTPUT:-$HOME/Applications/Tini.app}"
[[ "$APP" == /* && "$APP" == */Tini.app && ! -L "$APP" ]] || { echo 'Use an absolute path ending in /Tini.app' >&2; exit 1; }
[[ -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
SDK_ARGS=()
[[ -n "${TINI_SDK:-}" ]] && SDK_ARGS=(-sdk "$TINI_SDK")
IDENTITY="${TINI_SIGN_IDENTITY:-}"
OLD=""
if [[ -e "$APP" ]]; then
    [[ "$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")" == com.baris.tini ]] || exit 1
    OLD=$(codesign -dv --verbose=2 "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)
fi
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="${OLD:--}"
fi
if [[ -n "$OLD" && "$IDENTITY" == - ]]; then
    echo 'Refusing to replace an identified build with an ad hoc signature.' >&2
    exit 1
fi
mkdir -p "${APP:h}"
WORK=$(mktemp -d "${APP:h}/.tini-build.XXXXXXXX")
trap 'rm -rf "$WORK/new" 2>/dev/null || true; rmdir "$WORK" 2>/dev/null || true' EXIT
NEW="$WORK/new/Tini.app"
mkdir -p "$NEW/Contents/MacOS" "$NEW/Contents/Resources"
cp -X "$SRC/Info.plist" "$NEW/Contents/Info.plist"
cp -X "$SRC/icon/Tini.icns" "$NEW/Contents/Resources/Tini.icns"
for d in "$SRC"/*.lproj; do [[ -d "$d" ]] && cp -RX "$d" "$NEW/Contents/Resources/"; done
SPARKLE_ARGS=()
if [[ "${TINI_OFFLINE_BUILD:-0}" != 1 ]]; then
    SPARKLE=$("$SRC/scripts/sparkle.sh")
    mkdir -p "$NEW/Contents/Frameworks"
    ditto "$SPARKLE/Sparkle.framework" "$NEW/Contents/Frameworks/Sparkle.framework"
    cp "$SPARKLE/LICENSE" "$NEW/Contents/Resources/Sparkle-LICENSE.txt"
    SPARKLE_ARGS=(-F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi
xcrun swiftc "${SPARKLE_ARGS[@]}" "${SDK_ARGS[@]}" -import-objc-header "$SRC/Sources/Atomic.h" -O -swift-version 5 -target arm64-apple-macos14.2 \
  "$SRC"/Sources/*.swift -o "$NEW/Contents/MacOS/Tini"
SIGN=(--force --sign "$IDENTITY" --timestamp=none)
if [[ "${TINI_DISTRIBUTION:-0}" == 1 ]]; then
    [[ "$IDENTITY" == "Developer ID Application: "* ]] || { echo 'Developer ID Application required' >&2; exit 1; }
    SIGN=(--force --sign "$IDENTITY" --timestamp --options runtime)
    FRAME="$NEW/Contents/Frameworks/Sparkle.framework"
    for inner in "$FRAME/Versions/B"/XPCServices/*.xpc "$FRAME/Versions/B/Autoupdate" "$FRAME/Versions/B/Updater.app" "$FRAME"; do
        codesign "${SIGN[@]}" "$inner"
    done
fi
codesign "${SIGN[@]}" "$NEW"
codesign --verify --deep --strict "$NEW"
if [[ -z "${TINI_OUTPUT:-}" && -n "$OLD" ]]; then
    REQUIREMENT=$(codesign -dr - "$APP" 2>&1 | sed -n 's/^designated => //p')
    [[ -n "$REQUIREMENT" ]] && codesign --verify -R="$REQUIREMENT" "$NEW" || exit 1
fi
if [[ -e "$APP" ]]; then
    for pid in $(pgrep -x Tini || true); do
        if [[ "$(ps -p "$pid" -o comm=)" == "$APP/Contents/MacOS/Tini" ]]; then
            kill -TERM "$pid"
            for i in {1..50}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
            if kill -0 "$pid" 2>/dev/null; then echo 'Tini is still running.' >&2; exit 1; fi
        fi
    done
    mv "$APP" "$WORK/old.app"
fi
if ! mv "$NEW" "$APP" || ! codesign --verify --deep --strict "$APP"; then
    [[ -d "$APP" ]] && mv "$APP" "$WORK/new/Tini.app"
    [[ -d "$WORK/old.app" ]] && mv "$WORK/old.app" "$APP"
    exit 1
fi
[[ ! -d "$WORK/old.app" ]] || rm -rf "$WORK/old.app"
echo "Built $APP"
