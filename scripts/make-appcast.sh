#!/bin/bash
set -euo pipefail

DAYLIST_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DAYLIST_DIST_DIR="${DAYLIST_DIST_DIR:-$DAYLIST_ROOT/dist}"
DAYLIST_SPARKLE_TOOLS="$DAYLIST_ROOT/.build/artifacts/sparkle/Sparkle/bin"
DAYLIST_UPDATE_KEY_ACCOUNT=dev.daylist.mac.updates
DAYLIST_ASSET_ID="${1:-}"
if [[ ! "$DAYLIST_ASSET_ID" =~ ^[1-9][0-9]*$ ]]; then
    printf 'Pass the GitHub release asset ID of the uploaded Daylist.dmg.\n' >&2
    exit 1
fi

DAYLIST_PLIST="$DAYLIST_DIST_DIR/Daylist.app/Contents/Info.plist"
DAYLIST_DMG="$DAYLIST_DIST_DIR/Daylist.dmg"
DAYLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DAYLIST_PLIST")"
DAYLIST_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$DAYLIST_PLIST")"
DAYLIST_MINIMUM_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$DAYLIST_PLIST")"
DAYLIST_PUBLIC_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$DAYLIST_PLIST")"
if [[ "$("$DAYLIST_SPARKLE_TOOLS/generate_keys" --account "$DAYLIST_UPDATE_KEY_ACCOUNT" -p)" != "$DAYLIST_PUBLIC_KEY" ]]; then
    printf 'The login Keychain needs the signing key that matches Daylist’s public update key.\n' >&2
    exit 1
fi
[[ "$DAYLIST_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$DAYLIST_BUILD" =~ ^[0-9]+$ &&
   "$DAYLIST_MINIMUM_OS" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]

DAYLIST_SIGNATURE="$("$DAYLIST_SPARKLE_TOOLS/sign_update" --account "$DAYLIST_UPDATE_KEY_ACCOUNT" -p "$DAYLIST_DMG")"
[[ "$DAYLIST_SIGNATURE" =~ ^[[:alnum:]+/=]+$ ]]
DAYLIST_LENGTH="$(stat -f '%z' "$DAYLIST_DMG")"
DAYLIST_STAGE="$(mktemp -d "$DAYLIST_DIST_DIR/.daylist-appcast.XXXXXX")"
trap 'rm -rf -- "$DAYLIST_STAGE"' EXIT

cat > "$DAYLIST_STAGE/appcast.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Daylist</title>
    <item>
      <title>Daylist $DAYLIST_VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S %z')</pubDate>
      <sparkle:version>$DAYLIST_BUILD</sparkle:version>
      <sparkle:shortVersionString>$DAYLIST_VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$DAYLIST_MINIMUM_OS</sparkle:minimumSystemVersion>
      <enclosure url="https://api.github.com/repos/aditya-786/daylist/releases/assets/$DAYLIST_ASSET_ID"
        sparkle:edSignature="$DAYLIST_SIGNATURE" length="$DAYLIST_LENGTH" type="application/octet-stream"/>
    </item>
  </channel>
</rss>
EOF

"$DAYLIST_SPARKLE_TOOLS/sign_update" --account "$DAYLIST_UPDATE_KEY_ACCOUNT" "$DAYLIST_STAGE/appcast.xml"
"$DAYLIST_SPARKLE_TOOLS/sign_update" --account "$DAYLIST_UPDATE_KEY_ACCOUNT" --verify "$DAYLIST_STAGE/appcast.xml"
mv -f "$DAYLIST_STAGE/appcast.xml" "$DAYLIST_DIST_DIR/appcast.xml"
printf 'Signed %s\n' "$DAYLIST_DIST_DIR/appcast.xml"
