#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

OUT=build
case "${1:-}" in
    --resume) exec ./scripts/notarize.sh ;;
    --release)
        OUT=build/candidate
        if [ -s "$OUT/submission.plist" ] && [ "$(plutil -extract status raw "$OUT/result.plist" 2>/dev/null || true)" != Invalid ]; then
            echo "A release is already submitted. Run ./scripts/build.sh --resume to finish it." >&2
            exit 1
        fi
        IDENTITY=${DEVELOPER_ID_APPLICATION:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ {print $2}')}
        if [ -z "$IDENTITY" ] || [ "$(printf '%s\n' "$IDENTITY" | wc -l)" -ne 1 ]; then
            echo "Select one Developer ID Application identity with DEVELOPER_ID_APPLICATION." >&2
            exit 1
        fi
        ;;
    ""|--run)
        IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')}"
        ;;
    *) echo "Usage: $0 [--run | --release | --resume]" >&2; exit 1 ;;
esac

swift build -c release -Xswiftc -Osize -Xlinker -dead_strip

APP="$OUT/potato.app"
DMG="$OUT/potato.dmg"
if [ "$OUT" = build/candidate ]; then
    rm -f "$OUT/submission.plist" "$OUT/result.plist" "$OUT/notary-log.json"
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/potato "$APP/Contents/MacOS/potato"
ditto -c -k --zlibCompressionLevel 9 --keepParent .build/release/potato.dSYM "$OUT/potato.dSYM.zip"
xcrun strip -S -x "$APP/Contents/MacOS/potato"
cp Resources/Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns Resources/PotatoTemplate*.png "$APP/Contents/Resources/"
cp Resources/PotatoTemplate.svg "$APP/Contents/Resources/PotatoMark.svg"
cp Resources/overdive-phone.jar "$APP/Contents/Resources/overdive-phone.jar"

if [ "${1:-}" = --release ]; then
    codesign --force --sign "$IDENTITY" --timestamp --options runtime --entitlements Resources/Release.entitlements "$APP"
else
    codesign --force --sign "${IDENTITY:--}" "$APP"
fi

codesign --verify --deep --strict "$APP"

# Drag-to-install disk image: the app next to a shortcut to /Applications.
STAGE="$OUT/dmg"
rm -rf "$STAGE"
rm -f "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname potato -srcfolder "$STAGE" -fs HFS+ -format ULMO "$DMG"
rm -rf "$STAGE"
if [ "${1:-}" = --release ]; then
    codesign --force --sign "$IDENTITY" --timestamp --identifier dev.overdive.Overdive.dmg "$DMG"
    exec ./scripts/notarize.sh
fi
codesign --force --sign "${IDENTITY:--}" "$DMG"
rm -f build/potato.zip
ditto -c -k --zlibCompressionLevel 9 --keepParent "$APP" build/potato.zip

# CPIO supplies the upfront file sizes that ditto needs for transparent filesystem compression.
PACK=$(mktemp -d build/.pack.XXXXXXXX)
trap 'rm -rf "$PACK"' EXIT
if ditto -c --keepParent "$APP" "$PACK/app.cpio" &&
    ditto -x --hfsCompression "$PACK/app.cpio" "$PACK" &&
    cmp -s "$APP/Contents/MacOS/potato" "$PACK/potato.app/Contents/MacOS/potato" &&
    codesign --verify --deep --strict "$PACK/potato.app"; then
    mv "$APP" "$PACK/original.app"
    mv "$PACK/potato.app" "$APP" || { mv "$PACK/original.app" "$APP"; exit 1; }
fi

echo "Built $APP, build/potato.zip and $DMG"
if [ "${1:-}" = "--run" ]; then
    pkill -x Overdive 2>/dev/null || true
    pkill -x potato 2>/dev/null || true
    open "$APP"
fi
