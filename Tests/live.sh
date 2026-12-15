#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
if (( $# > 1 )) || [[ -n "${1:-}" && "$1" != --watch && "$1" != --spotify ]]; then
  echo "Usage: Tests/live.sh [--watch|--spotify]" >&2
  exit 2
fi
[[ -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
setopt extendedglob
mkdir -p .build
xcrun swiftc -D TINI_LIVE_TEST -swift-version 5 -target arm64-apple-macos14.2 -import-objc-header Sources/Atomic.h \
  Sources/*.swift~Sources/main.swift Tests/Live/main.swift -o .build/route-probe
exec .build/route-probe "$@"
