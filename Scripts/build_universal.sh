#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
DIST_DIR="$ROOT_DIR/dist"
VERSION="${RAYLINK_VERSION:-1.0.0}"
APP_NAME="Ray-Link.app"
APP_BUNDLE="$DIST_DIR/$APP_NAME"

rm -rf "$BUILD_DIR" "$APP_BUNDLE"
mkdir -p "$BUILD_DIR/x86_64" "$BUILD_DIR/arm64" "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

C_SOURCES=(
  "$ROOT_DIR/Sources/ThirdParty/playfair/hand_garble.c"
  "$ROOT_DIR/Sources/ThirdParty/playfair/modified_md5.c"
  "$ROOT_DIR/Sources/ThirdParty/playfair/omg_hax.c"
  "$ROOT_DIR/Sources/ThirdParty/playfair/playfair.c"
  "$ROOT_DIR/Sources/ThirdParty/playfair/sap_hash.c"
  "$ROOT_DIR/Sources/ThirdParty/tweetnacl/tweetnacl.c"
)

OBJC_SOURCES=(
  "$ROOT_DIR/Sources/RayLinkModels.m"
  "$ROOT_DIR/Sources/RLAudioEngine.m"
  "$ROOT_DIR/Sources/RLVisionOCR.m"
  "$ROOT_DIR/Sources/RLVideoRenderer.m"
  "$ROOT_DIR/Sources/RLAirPlayServer.m"
  "$ROOT_DIR/Sources/RLAppleUSBBridge.m"
  "$ROOT_DIR/Sources/RLAppleHIDBridge.m"
  "$ROOT_DIR/Sources/RLADBClient.m"
  "$ROOT_DIR/Sources/RLScrcpySession.m"
  "$ROOT_DIR/Sources/RLWindowController.m"
  "$ROOT_DIR/Sources/main.m"
)

FRAMEWORKS=(
  -framework Cocoa
  -framework AppKit
  -framework AVFoundation
  -framework CoreMedia
  -framework CoreMediaIO
  -framework CoreVideo
  -framework VideoToolbox
  -framework AudioToolbox
  -framework CoreImage
  -framework QuartzCore
  -framework Vision
  -framework Security
)

compile_arch() {
  local ARCH="$1"
  local OUT_DIR="$BUILD_DIR/$ARCH"
  local OBJS=()

  echo "==> Compiling for $ARCH..."
  for src in "${C_SOURCES[@]}"; do
    local base
    base="$(basename "$src" .c)"
    local obj="$OUT_DIR/${base}.o"
    clang -arch "$ARCH" -mmacosx-version-min=13.0 -O2 -w -I"$ROOT_DIR/Sources" -c "$src" -o "$obj"
    OBJS+=("$obj")
  done

  for src in "${OBJC_SOURCES[@]}"; do
    local base
    base="$(basename "$src" .m)"
    local obj="$OUT_DIR/${base}.o"
    clang -fobjc-arc -arch "$ARCH" -mmacosx-version-min=13.0 -O2 -Wall -Wno-deprecated-declarations -I"$ROOT_DIR/Sources" -c "$src" -o "$obj"
    OBJS+=("$obj")
  done

  clang -fobjc-arc -arch "$ARCH" -mmacosx-version-min=13.0 "${OBJS[@]}" "${FRAMEWORKS[@]}" -o "$OUT_DIR/Ray-Link"
}

compile_arch "x86_64"
compile_arch "arm64"

echo "==> Creating Universal Mach-O binary (x86_64 + arm64)..."
lipo -create "$BUILD_DIR/x86_64/Ray-Link" "$BUILD_DIR/arm64/Ray-Link" -output "$APP_BUNDLE/Contents/MacOS/Ray-Link"
strip -x "$APP_BUNDLE/Contents/MacOS/Ray-Link" || true

cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/Resources/scrcpy-server-v5.0.1" "$APP_BUNDLE/Contents/Resources/scrcpy-server-v5.0.1"
cp "$ROOT_DIR/Resources/scrcpy-LICENSE" "$APP_BUNDLE/Contents/Resources/scrcpy-LICENSE"
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
if [[ -f "$ROOT_DIR/Resources/bin/raylink-apple-hid" ]]; then
  cp "$ROOT_DIR/Resources/bin/raylink-apple-hid" "$APP_BUNDLE/Contents/MacOS/raylink-apple-hid"
  chmod +x "$APP_BUNDLE/Contents/MacOS/raylink-apple-hid"
fi

echo "==> Ad-hoc signing $APP_NAME..."
codesign --deep --force --sign - "$APP_BUNDLE"

echo "==> Packaging lightweight .zip and .dmg..."
ZIP_PATH="$DIST_DIR/Ray-Link-v${VERSION}-macOS-Universal.zip"
DMG_PATH="$DIST_DIR/Ray-Link-v${VERSION}-macOS-Universal.dmg"
rm -f "$ZIP_PATH" "$DMG_PATH"

ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

DMG_STAGE="$BUILD_DIR/dmg_stage"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP_BUNDLE" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"
if hdiutil create -volname "Ray-Link v${VERSION}" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null 2>&1; then
  (cd "$DIST_DIR" && shasum -a 256 "Ray-Link-v${VERSION}-macOS-Universal.zip" "Ray-Link-v${VERSION}-macOS-Universal.dmg" > SHA256SUMS.txt)
else
  echo "⚠️  hdiutil DMG creation skipped in sandboxed environment (zip build succeeded)."
  (cd "$DIST_DIR" && shasum -a 256 "Ray-Link-v${VERSION}-macOS-Universal.zip" > SHA256SUMS.txt)
fi

echo "==> Build complete:"
file "$APP_BUNDLE/Contents/MacOS/Ray-Link"
ls -lh "$DIST_DIR"
