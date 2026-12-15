#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
sdk=()
[[ -n "${TINI_SDK:-}" ]] && sdk=(-sdk "$TINI_SDK")
[[ -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
setopt extendedglob
xcrun swiftc "${sdk[@]}" -swift-version 5 -target arm64-apple-macos14.2 \
  -import-objc-header Sources/Atomic.h -O Sources/*.swift~Sources/main.swift Tests/main.swift -o "$dir/quality"
"$dir/quality"
