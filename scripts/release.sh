#!/bin/bash
# Builds, signs, notarizes and packages MoveOut as dist/MoveOut.dmg.
#
# One-time setup (needs a paid Apple Developer account):
#   1. Install a "Developer ID Application" certificate (Xcode > Settings > Accounts).
#   2. xcrun notarytool store-credentials moveout --apple-id YOU --team-id TEAM
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-moveout}"
IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)"
if [[ -z "$IDENTITY" ]]; then
  echo "No 'Developer ID Application' certificate found. See the setup steps at the top of this script." >&2
  exit 1
fi

WORK="$(mktemp -d)" # macOS clears this by itself
mkdir -p dist "$WORK/dmg"

xcodebuild -project MoveOut.xcodeproj -scheme MoveOut -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath "$WORK/build" CODE_SIGNING_ALLOWED=NO build
APP="$WORK/dmg/MoveOut.app"
ditto "$WORK/build/Build/Products/Release/MoveOut.app" "$APP"
codesign --force --options runtime --timestamp \
  --entitlements MoveOut/MoveOut.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

# Staple the app itself, so it opens offline after being copied out of the disk image
ditto -c -k --keepParent "$APP" "$WORK/app.zip"
xcrun notarytool submit "$WORK/app.zip" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"

ln -s /Applications "$WORK/dmg/Applications"
hdiutil create -volname MoveOut -srcfolder "$WORK/dmg" -ov -format UDZO dist/MoveOut.dmg
codesign --timestamp --sign "$IDENTITY" dist/MoveOut.dmg
xcrun notarytool submit dist/MoveOut.dmg --keychain-profile "$PROFILE" --wait
xcrun stapler staple dist/MoveOut.dmg
echo "Ready: dist/MoveOut.dmg"
