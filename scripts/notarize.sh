#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

OUT=build/candidate
APP="$OUT/potato.app"
DMG="$OUT/potato.dmg"
PROFILE=${NOTARY_PROFILE:-potato}
for item in "$APP" "$DMG"; do
    codesign --verify --strict --verbose=2 "$item"
    codesign -dv --verbose=4 "$item" 2>&1 | grep -q '^Authority=Developer ID Application:' || {
        echo "Missing Developer ID Application signature on $item" >&2
        exit 1
    }
done
hdiutil verify -quiet "$DMG"

if [ ! -s "$OUT/submission.plist" ]; then
    echo "Submitting the signed disk image to Apple using Keychain profile $PROFILE"
    if ! xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --output-format plist > "$OUT/submission.tmp"; then
        rm -f "$OUT/submission.tmp"
        echo "Submission failed. Retry with ./scripts/build.sh --resume" >&2
        exit 1
    fi
    mv "$OUT/submission.tmp" "$OUT/submission.plist"
fi
ID=$(plutil -extract id raw "$OUT/submission.plist")
echo "Waiting for Apple submission $ID. Resume with ./scripts/build.sh --resume"
xcrun notarytool wait "$ID" --keychain-profile "$PROFILE" --output-format plist > "$OUT/result.plist"
if [ "$(plutil -extract status raw "$OUT/result.plist")" != Accepted ]; then
    xcrun notarytool log "$ID" --keychain-profile "$PROFILE" "$OUT/notary-log.json"
    echo "Notarization failed. See $OUT/notary-log.json" >&2
    exit 1
fi

for item in "$APP" "$DMG"; do
    xcrun stapler staple "$item"
    xcrun stapler validate "$item"
    codesign --verify --deep --strict "$item"
done
spctl --assess --type execute --verbose "$APP"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
ditto -c -k --zlibCompressionLevel 9 --keepParent "$APP" "$OUT/potato.zip"

mkdir -p build/release
for file in potato.app potato.dSYM.zip potato.zip submission.plist result.plist potato.dmg; do
    rm -rf "build/release/$file"
    mv "$OUT/$file" "build/release/$file"
done
for destination in website/public website/dist; do
    mkdir -p "$destination"
    cp build/release/potato.dmg "$OUT/potato.dmg.tmp"
    mv -f "$OUT/potato.dmg.tmp" "$destination/potato.dmg"
done
echo "Verified release in build/release and refreshed the website installer"
