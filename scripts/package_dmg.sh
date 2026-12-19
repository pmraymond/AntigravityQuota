#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$PROJECT_DIR/dist"
STAGING_DIR="$PROJECT_DIR/build/dmg_staging"
VERSION="${VERSION:-1.1.1}"
DMG_PATH="$DIST_DIR/QuotaPulse-${VERSION}.dmg"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

BUILD_ARGS=(
    -project "$PROJECT_DIR/QuotaPulse.xcodeproj"
    -scheme QuotaPulse
    -configuration Release
    -derivedDataPath "$PROJECT_DIR/build"
    "CODE_SIGN_IDENTITY=$SIGN_IDENTITY"
)

if [ -n "$DEVELOPMENT_TEAM" ]; then
    BUILD_ARGS+=("DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM")
fi

if [ "$SIGN_IDENTITY" != "-" ]; then
    BUILD_ARGS+=("OTHER_CODE_SIGN_FLAGS=--timestamp" "CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO")
fi

echo "==> Building QuotaPulse ($VERSION)..."
xcodebuild "${BUILD_ARGS[@]}" build

APP_PATH="$PROJECT_DIR/build/Build/Products/Release/QuotaPulse.app"
if [ ! -d "$APP_PATH" ]; then
    echo "Error: $APP_PATH not found." >&2
    exit 1
fi

echo "==> Verifying app bundle signature..."
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

echo "==> Preparing DMG staging directory..."
rm -rf "$STAGING_DIR" "$DMG_PATH"
mkdir -p "$STAGING_DIR" "$DIST_DIR"

ditto "$APP_PATH" "$STAGING_DIR/QuotaPulse.app"
ln -s /Applications "$STAGING_DIR/Applications"

echo "==> Creating compressed UDZO DMG..."
hdiutil create \
    -volname "QuotaPulse" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

if [ "$SIGN_IDENTITY" != "-" ]; then
    echo "==> Signing DMG with $SIGN_IDENTITY..."
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG_PATH"
    codesign --verify --verbose=2 "$DMG_PATH"
fi

if [ -n "$NOTARY_PROFILE" ]; then
    echo "==> Submitting DMG for Apple Notarization ($NOTARY_PROFILE)..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    echo "==> Stapling notarization ticket..."
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
fi

rm -rf "$STAGING_DIR"
ls -lh "$DMG_PATH"
echo "==> Done: $DMG_PATH"
