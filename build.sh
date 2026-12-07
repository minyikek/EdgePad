#!/bin/bash
# Build EdgePad.app using Swift Package Manager + custom .app wrapping.
#
# Usage:
#   ./build.sh        → build + wrap into build/EdgePad.app
#   ./build.sh run    → build + wrap + launch (background, no logs)
#   ./build.sh dev    → build + wrap + launch in foreground with live logs
#                       (kills any running EdgePad first)
#   ./build.sh clean  → remove build artifacts

set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="EdgePad"
BUNDLE_ID="com.thomaslenh.EdgePad"
BUILD_DIR="build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS="$CONTENTS/MacOS"
RES="$CONTENTS/Resources"

if [ "${1:-}" = "clean" ]; then
    echo "▸ Cleaning…"
    rm -rf "$BUILD_DIR" .build
    echo "✓ Clean."
    exit 0
fi

echo "▸ Building release binary…"
# SwiftPM records the deployment target (13.0) as the "built with" SDK
# version in LC_BUILD_VERSION. AppKit uses that value to decide whether the
# app gets the macOS 26+ design (Liquid Glass), so pass the real SDK version
# to the linker. Minimum stays at LSMinimumSystemVersion / Package.swift.
MIN_MACOS="13.0"
SWIFT_BUILD_FLAGS=()
if SDK_VERSION=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null) && [ -n "$SDK_VERSION" ]; then
    echo "  linking against macOS SDK $SDK_VERSION (min $MIN_MACOS)"
    SWIFT_BUILD_FLAGS+=(-Xlinker -platform_version -Xlinker macos
                        -Xlinker "$MIN_MACOS" -Xlinker "$SDK_VERSION")
else
    echo "  ⚠ couldn't read the macOS SDK version; building without the SDK stamp"
fi
swift build -c release ${SWIFT_BUILD_FLAGS[@]+"${SWIFT_BUILD_FLAGS[@]}"}

# swift build places the binary at .build/release/$APP_NAME
BINARY=".build/release/$APP_NAME"
if [ ! -x "$BINARY" ]; then
    # Apple Silicon path alternative
    BINARY=".build/arm64-apple-macosx/release/$APP_NAME"
fi
if [ ! -x "$BINARY" ]; then
    echo "✗ Could not find built binary at .build/release/$APP_NAME"
    ls -la .build/release/ 2>/dev/null || true
    exit 1
fi

echo "▸ Assembling .app bundle…"
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS" "$RES"

cp "$BINARY" "$MACOS/$APP_NAME"
chmod +x "$MACOS/$APP_NAME"

cp Resources/Info.plist "$CONTENTS/Info.plist"

echo "▸ App icon…"
if python3 -c "import PIL" >/dev/null 2>&1; then
    python3 "$(dirname "$0")/scripts/generate_app_icon.py"
else
    echo "  Pillow not installed — using the committed icons in Resources/"
fi
cp Resources/AppIcon.icns "$RES/AppIcon.icns"
cp Resources/MenuBarTemplate.png "$RES/MenuBarTemplate.png"

# Sign in a temp dir: inside an iCloud-synced folder (e.g. ~/Documents)
# the file provider keeps adding Finder xattrs, and codesign rejects them
# ("resource fork, Finder information, or similar detritus not allowed").
SIGN_DIR=$(mktemp -d)
trap 'rm -rf "$SIGN_DIR"' EXIT
SIGN_BUNDLE="$SIGN_DIR/$APP_NAME.app"
ditto --norsrc --noextattr "$APP_BUNDLE" "$SIGN_BUNDLE"
xattr -cr "$SIGN_BUNDLE"

CERT_NAME="EdgePad Local Dev"
if security find-certificate -c "$CERT_NAME" >/dev/null 2>&1; then
    echo "▸ Signing with '$CERT_NAME'…"
    codesign --force --deep --sign "$CERT_NAME" "$SIGN_BUNDLE"
else
    echo "▸ Ad-hoc signing… (run scripts/codesign/setup_local.sh once for stable signing)"
    codesign --force --deep --sign - "$SIGN_BUNDLE"
fi

rm -rf "$APP_BUNDLE"
ditto --norsrc --noextattr "$SIGN_BUNDLE" "$APP_BUNDLE"
# Not --strict: iCloud may re-tag the folder with Finder xattrs right after
# the copy, which only the strict check objects to. The signature is valid.
codesign --verify --deep "$APP_BUNDLE"

echo "✓ Built $APP_BUNDLE"
echo ""
echo "  First run: grant Accessibility permission in"
echo "  System Settings → Privacy & Security → Accessibility"
echo ""

if [ "${1:-}" = "run" ]; then
    echo "▸ Launching…"
    open "$APP_BUNDLE"
fi

if [ "${1:-}" = "dev" ]; then
    pkill -x "$APP_NAME" 2>/dev/null || true
    echo "▸ Launching in foreground (Ctrl-C to stop)…"
    exec "$MACOS/$APP_NAME"
fi
