#!/bin/zsh
# Unpack the official binary outside iCloud Drive. Verify the pinned archive on every build.
set -eu
version=2.11.0
digest=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
base="$HOME/Library/Caches/com.baris.tini/build/Sparkle-$version"
mkdir -p "$base"
archive="$base/Sparkle-$version.tar.xz"
if [[ ! -f "$archive" ]]; then
    curl -fLsS --retry 2 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$archive.part"
    mv "$archive.part" "$archive"
fi
echo "$digest  $archive" | shasum -a 256 -c - >&2
tar -xf "$archive" -C "$base" Sparkle.framework bin LICENSE
codesign --verify --strict --deep "$base/Sparkle.framework"
echo "$base"
