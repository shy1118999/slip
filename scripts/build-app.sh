#!/usr/bin/env bash
set -euo pipefail

CONFIG="${1:-release}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_DIR="$ROOT_DIR/dist/Slip.app"
ENTITLEMENTS="$ROOT_DIR/Resources/Slip.entitlements"
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT_DIR/Resources/Info.plist")"

echo "Building Slip v${VERSION} (${CONFIG})..."
cd "$ROOT_DIR"

if [ "${UNIVERSAL:-0}" = "1" ]; then
    swift build -c "$CONFIG" --arch arm64 --arch x86_64
    BIN_PATH="$(swift build -c "$CONFIG" --arch arm64 --arch x86_64 --show-bin-path)/Slip"
else
    swift build -c "$CONFIG"
    BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/Slip"
fi

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/Slip"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
if [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

echo "APPL????" > "$APP_DIR/Contents/PkgInfo"

# Determine signing identity:
# 1. Explicit SIGN_IDENTITY env var
# 2. Auto-detect installed "Developer ID Application" certificate for release builds
# 3. Fallback to ad-hoc signing ("-")
RESOLVED_IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$RESOLVED_IDENTITY" ] && [ "$CONFIG" = "release" ] && [ "${ALLOW_ADHOC_ONLY:-0}" != "1" ]; then
    RESOLVED_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:/ {print $2; exit}' || true)"
fi

if [ -n "$RESOLVED_IDENTITY" ] && [ "$RESOLVED_IDENTITY" != "-" ]; then
    echo "Signing with Developer ID: $RESOLVED_IDENTITY"
    codesign --force --deep --options runtime --timestamp \
        --entitlements "$ENTITLEMENTS" \
        --sign "$RESOLVED_IDENTITY" \
        "$APP_DIR"
    codesign --verify --deep --strict --verbose=2 "$APP_DIR"
else
    echo "Signing ad-hoc (no Developer ID certificate selected)..."
    codesign --force --deep --sign - "$APP_DIR" 2>/dev/null || true
fi

ZIP_PATH="$ROOT_DIR/dist/Slip-${VERSION}-macOS.zip"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"

# Optional Apple Notarization (requires Developer ID signature + credentials)
if [ -n "$RESOLVED_IDENTITY" ] && [ "$RESOLVED_IDENTITY" != "-" ]; then
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        echo "Submitting to Apple Notarization (profile: ${NOTARY_PROFILE})..."
        xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$APP_DIR"
        rm -f "$ZIP_PATH"
        ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"
        echo "Notarized and stapled: $ZIP_PATH"
    elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ]; then
        echo "Submitting to Apple Notarization (Apple ID)..."
        xcrun notarytool submit "$ZIP_PATH" \
            --apple-id "$APPLE_ID" \
            --team-id "$APPLE_TEAM_ID" \
            --password "$APPLE_APP_PASSWORD" \
            --wait
        xcrun stapler staple "$APP_DIR"
        rm -f "$ZIP_PATH"
        ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"
        echo "Notarized and stapled: $ZIP_PATH"
    fi
fi

echo "Built bundle at: $APP_DIR"
echo "Packaged archive at: $ZIP_PATH"
