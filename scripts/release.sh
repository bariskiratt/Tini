#!/bin/zsh
# Build, verify and sign a local release. Publishing is a separate operation.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
number=$(plutil -extract CFBundleVersion raw Info.plist)
base="$HOME/Library/Developer/Tini/releases/$version"
app="$base/Tini.app"
zip="$base/Tini-$version.zip"
feed="$base/appcast.xml"
production="${TINI_DISTRIBUTION:-0}"
if [[ "$version" == 1.* && "$production" != 1 ]]; then
    echo "1.x requires an accepted notarization." >&2
    exit 1
fi
if [[ "$production" == 1 ]]; then
    [[ "${TINI_SIGN_IDENTITY:-}" == "Developer ID Application: "* && -n "${TINI_NOTARY_PROFILE:-}" ]] ||
      { echo 'Supply TINI_SIGN_IDENTITY and TINI_NOTARY_PROFILE for notarization.' >&2; exit 1; }
else
    export TINI_SIGN_IDENTITY=-
fi
S=$(scripts/sparkle.sh)
account=com.baris.tini
[[ "$("$S/bin/generate_keys" --account "$account" -p)" == "$(plutil -extract SUPublicEDKey raw Info.plist)" ]] ||
    { echo 'Wrong update signing key.' >&2; exit 1; }
unset TINI_OFFLINE_BUILD
Tests/run.sh
TINI_OUTPUT="$app" ./build.sh
"$app/Contents/MacOS/Tini" --verify-updater
Tests/visual.sh "$app"
if [[ "$production" == 1 ]]; then
    ditto -c -k --keepParent "$app" "$base/submission.zip"
    xcrun notarytool submit "$base/submission.zip" --keychain-profile "$TINI_NOTARY_PROFILE" --wait --output-format plist >"$base/notarization.plist"
    [[ "$(plutil -extract status raw "$base/notarization.plist")" == Accepted ]] || exit 1
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose "$app"
fi
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent "$app" "$zip"
unzip -tq "$zip"
sig=$("$S/bin/sign_update" --account "$account" -p "$zip")
"$S/bin/sign_update" --account "$account" --verify "$zip" "$sig"
cat >"$feed" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel>
<title>Tını</title>
<sparkle:bundleIdentifier>com.baris.tini</sparkle:bundleIdentifier>
<item>
<title>Tını $version</title>
<pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
<sparkle:version>$number</sparkle:version>
<sparkle:shortVersionString>$version</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>14.2</sparkle:minimumSystemVersion>
<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
<enclosure url="https://github.com/bariskiratt/Tini/releases/download/v$version/Tini-$version.zip" length="$(stat -f%z "$zip")" type="application/octet-stream" sparkle:edSignature="$sig"/>
</item>
</channel>
</rss>
XML
"$S/bin/sign_update" --account "$account" "$feed"
"$S/bin/sign_update" --account "$account" --verify "$feed"
xmllint --noout "$feed"
(cd "$base"; shasum -a 256 "Tini-$version.zip" appcast.xml > SHA256SUMS; shasum -a 256 -c SHA256SUMS)
