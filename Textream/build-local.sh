#!/bin/bash
# Builds Textream ZH for this Mac and other personal Macs: universal, ad-hoc
# signed, sandboxed, and without any network permission. The build fails if the
# signed app carries any entitlement other than the three expected ones.
# usage: Textream/build-local.sh [output folder]
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="${1:-$PROJECT_DIR/build/local}"
APP="$BUILD_DIR/derived/Build/Products/Release/TextreamZH.app"
mkdir -p "$BUILD_DIR"

# Applies to this command only; the Mac's selected developer tools stay as they are.
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
xcodebuild build \
  -project "$PROJECT_DIR/Textream.xcodeproj" \
  -scheme Textream \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -derivedDataPath "$BUILD_DIR/derived" \
  -jobs "${JOBS:-3}" \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  -quiet

codesign --verify --deep --strict "$APP"

EXPECTED="com.apple.security.app-sandbox
com.apple.security.device.audio-input
com.apple.security.files.user-selected.read-write"
SIGNED="$BUILD_DIR/signed-entitlements.plist"
codesign --display --entitlements - --xml "$APP" > "$SIGNED" 2>/dev/null
ACTUAL="$(python3 -I -c '
import plistlib, sys
with open(sys.argv[1], "rb") as source:
    entitlements = plistlib.load(source)
print("\n".join(sorted(k if v is True else f"{k}={v}" for k, v in entitlements.items())))
' "$SIGNED")"
if [ "$ACTUAL" != "$EXPECTED" ]; then
  echo "Unexpected entitlements in the signed app:" >&2
  echo "$ACTUAL" >&2
  exit 1
fi

ditto -c -k --keepParent "$APP" "$BUILD_DIR/TextreamZH.zip"
echo "App:  $APP"
echo "Zip:  $BUILD_DIR/TextreamZH.zip"
echo "Entitlements:"
echo "$ACTUAL"
lipo -archs "$APP/Contents/MacOS/TextreamZH"
