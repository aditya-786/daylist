#!/bin/bash
set -euo pipefail

DAYLIST_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DAYLIST_ROOT"
if [ "${1:-}" = "--verify" ]; then
    swift test
    python3 -B -m unittest discover -s Tests -p 'test_*.py'
fi

DAYLIST_SIGN_IDENTITY="${DAYLIST_SIGN_IDENTITY:--}"
DAYLIST_NOTARY_PROFILE="${DAYLIST_NOTARY_PROFILE:-}"
DAYLIST_DIST_DIR="${DAYLIST_DIST_DIR:-$DAYLIST_ROOT/dist}"
if [ -n "$DAYLIST_NOTARY_PROFILE" ] && [ "$DAYLIST_SIGN_IDENTITY" = "-" ]; then
    printf 'Set DAYLIST_SIGN_IDENTITY to a Developer ID Application identity before notarizing.\n' >&2
    exit 1
fi
DAYLIST_SIGN_FLAGS=(--force --sign "$DAYLIST_SIGN_IDENTITY")
if [ "$DAYLIST_SIGN_IDENTITY" != "-" ]; then
    DAYLIST_SIGN_FLAGS+=(--options runtime --timestamp)
fi

DAYLIST_ARCH_FLAGS=(--arch arm64 --arch x86_64)
swift build -c release "${DAYLIST_ARCH_FLAGS[@]}"
DAYLIST_BIN="$(swift build -c release "${DAYLIST_ARCH_FLAGS[@]}" --show-bin-path)"
mkdir -p "$DAYLIST_ROOT/.build/portable-runtime" "$DAYLIST_DIST_DIR"
DAYLIST_STAGE="$(mktemp -d "$DAYLIST_ROOT/.build/daylist-package.XXXXXX")"
trap 'rm -rf -- "$DAYLIST_STAGE"' EXIT
DAYLIST_DISK_CONTENTS="$DAYLIST_STAGE/disk-image"
DAYLIST_APP="$DAYLIST_DISK_CONTENTS/Daylist.app"
DAYLIST_RESOURCES="$DAYLIST_APP/Contents/Resources"
DAYLIST_ICONSET="$DAYLIST_STAGE/DaylistIcon.iconset"
mkdir -p "$DAYLIST_ICONSET" "$DAYLIST_RESOURCES" "$DAYLIST_APP/Contents/MacOS"

bundle_python() {
    local architecture="$1" target="$2" digest="$3"
    local archive="$DAYLIST_ROOT/.build/portable-runtime/python-$target.tar.gz"
    local destination="$DAYLIST_RESOURCES/Python/$architecture"
    if ! printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 -c --status; then
        curl -L --fail --retry 2 --max-time 120 \
            "https://github.com/astral-sh/python-build-standalone/releases/download/20261026/cpython-3.12.16%2B20261026-$target-apple-darwin-install_only_stripped.tar.gz" \
            -o "$DAYLIST_STAGE/python-$target.tar.gz"
        printf '%s  %s\n' "$digest" "$DAYLIST_STAGE/python-$target.tar.gz" | shasum -a 256 -c
        mv -f "$DAYLIST_STAGE/python-$target.tar.gz" "$archive"
    fi
    mkdir -p "$destination"
    tar -xzf "$archive" --strip-components 1 -C "$destination"
    chmod -R go-w "$destination"
    while IFS= read -r -d '' binary; do
        codesign "${DAYLIST_SIGN_FLAGS[@]}" "$binary"
    done < <(find "$destination" -type f \( -name python3.12 -o -name '*.dylib' -o -name '*.so' \) -print0)
}
bundle_python arm64 aarch64 353d5f1b4fd2715e7053f12f068435d5bbad16b91e057006b5d01e0925709a7e
bundle_python x86_64 x86_64 37c38fda76fec1fbf310adcbafb7f0d96af13b5511bf8ea954c3aa8eec185734

DAYLIST_ASSETS="$DAYLIST_ROOT/Sources/Daylist/Resources"
for points in 16 32 128 256 512; do
    pixels=$((points * 2))
    sips -z "$points" "$points" "$DAYLIST_ASSETS/DaylistIcon.png" --out "$DAYLIST_ICONSET/icon_${points}x${points}.png" >/dev/null
    sips -z "$pixels" "$pixels" "$DAYLIST_ASSETS/DaylistIcon.png" --out "$DAYLIST_ICONSET/icon_${points}x${points}@2x.png" >/dev/null
done
iconutil -c icns "$DAYLIST_ICONSET" -o "$DAYLIST_RESOURCES/DaylistIcon.icns"
cp "$DAYLIST_BIN/Daylist" "$DAYLIST_APP/Contents/MacOS/Daylist"
cp "$DAYLIST_ROOT/Resources/Info.plist" "$DAYLIST_APP/Contents/Info.plist"
cp "$DAYLIST_ROOT/LICENSE" "$DAYLIST_RESOURCES/Daylist-LICENSE.txt"
DAYLIST_SPARKLE_ARTIFACT="$DAYLIST_ROOT/.build/artifacts/sparkle/Sparkle"
DAYLIST_SPARKLE_FRAMEWORK="$DAYLIST_APP/Contents/Frameworks/Sparkle.framework"
mkdir -p "$DAYLIST_APP/Contents/Frameworks"
ditto "$DAYLIST_SPARKLE_ARTIFACT/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$DAYLIST_SPARKLE_FRAMEWORK"
cp "$DAYLIST_ROOT/.build/checkouts/Sparkle/LICENSE" "$DAYLIST_RESOURCES/Sparkle-LICENSE.txt"
if [ "$DAYLIST_SIGN_IDENTITY" != "-" ]; then
    for component in Autoupdate Updater.app XPCServices/Installer.xpc XPCServices/Downloader.xpc; do
        codesign "${DAYLIST_SIGN_FLAGS[@]}" --preserve-metadata=identifier,entitlements \
            "$DAYLIST_SPARKLE_FRAMEWORK/Versions/Current/$component"
    done
    codesign "${DAYLIST_SIGN_FLAGS[@]}" "$DAYLIST_SPARKLE_FRAMEWORK"
fi
cp "$DAYLIST_ASSETS/"{daylist_bridge,production_reviews,scan_queue,source_paging,custom_model}.py "$DAYLIST_RESOURCES/"
chmod 755 "$DAYLIST_APP/Contents/MacOS/Daylist"
DAYLIST_ARCHITECTURES="$(lipo -archs "$DAYLIST_APP/Contents/MacOS/Daylist")"
for architecture in arm64 x86_64; do
    if [[ " $DAYLIST_ARCHITECTURES " != *" $architecture "* ]]; then
        printf 'Daylist is missing the %s executable slice.\n' "$architecture" >&2
        exit 1
    fi
done
codesign "${DAYLIST_SIGN_FLAGS[@]}" --identifier dev.daylist.mac "$DAYLIST_APP"
codesign --verify --deep --strict "$DAYLIST_APP"

if [ -n "$DAYLIST_NOTARY_PROFILE" ]; then
    ditto -c -k --keepParent "$DAYLIST_APP" "$DAYLIST_STAGE/notarization.zip"
    xcrun notarytool submit "$DAYLIST_STAGE/notarization.zip" --keychain-profile "$DAYLIST_NOTARY_PROFILE" --wait
    xcrun stapler staple "$DAYLIST_APP"
    xcrun stapler validate "$DAYLIST_APP"
fi
ditto -c -k --sequesterRsrc --keepParent "$DAYLIST_APP" "$DAYLIST_STAGE/Daylist.zip"
ln -s /Applications "$DAYLIST_DISK_CONTENTS/Applications"
hdiutil create -volname Daylist -srcfolder "$DAYLIST_DISK_CONTENTS" -fs HFS+ \
    -format UDZO "$DAYLIST_STAGE/Daylist.dmg"

DAYLIST_OUTPUT="$DAYLIST_DIST_DIR/Daylist.app"
if [ -e "$DAYLIST_OUTPUT" ]; then mv "$DAYLIST_OUTPUT" "$DAYLIST_STAGE/previous.app"; fi
if ! mv "$DAYLIST_APP" "$DAYLIST_OUTPUT"; then
    if [ -e "$DAYLIST_STAGE/previous.app" ]; then mv "$DAYLIST_STAGE/previous.app" "$DAYLIST_OUTPUT"; fi
    exit 1
fi
mv -f "$DAYLIST_STAGE/Daylist.zip" "$DAYLIST_DIST_DIR/Daylist.zip"
mv -f "$DAYLIST_STAGE/Daylist.dmg" "$DAYLIST_DIST_DIR/Daylist.dmg"
printf 'Built %s\n' "$DAYLIST_OUTPUT" "$DAYLIST_DIST_DIR/Daylist.dmg"
