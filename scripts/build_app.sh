#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="SessionOrb"
BUNDLE_ID="${SESSION_ORB_BUNDLE_ID:-dev.sessionorb.app}"
APP_BUNDLE="${SESSION_ORB_OUTPUT_DIR:-$ROOT_DIR/dist}/${APP_NAME}.app"

echo "==> Building ${APP_NAME} (release)..."
cd "$ROOT_DIR"
build_args=(-c release)
if [[ "${SESSION_ORB_UNIVERSAL:-0}" == 1 ]]; then
  export MACOSX_DEPLOYMENT_TARGET=14.0
  build_args+=(--arch arm64 --arch x86_64)
fi
swift build "${build_args[@]}"

BIN_PATH="$(swift build "${build_args[@]}" --show-bin-path)/${APP_NAME}"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Packaging ${APP_BUNDLE}..."
OUTPUT_DIR="$(dirname "$APP_BUNDLE")"
mkdir -p "$OUTPUT_DIR"
STAGING="$(mktemp -d "$OUTPUT_DIR/.sessionorb.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
NEW_APP="$STAGING/$APP_NAME.app"
CONTENTS_DIR="$NEW_APP/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
mkdir -p "$MACOS_DIR" "$CONTENTS_DIR/Resources"
swiftc -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
  Sources/SessionOrb/UI/OrbArtwork.swift scripts/RenderIcon.swift -o "$STAGING/render-icon"
"$STAGING/render-icon" "$STAGING/SessionOrb.iconset"
iconutil -c icns -o "$CONTENTS_DIR/Resources/SessionOrb.icns" "$STAGING/SessionOrb.iconset"
cp "$BIN_PATH" "$MACOS_DIR/${APP_NAME}"
chmod +x "$MACOS_DIR/${APP_NAME}"
# SwiftPM can embed absolute checkout paths in the Mach-O symbol table.
# Strip only the packaged copy, then sign the final executable below.
executable="$MACOS_DIR/$APP_NAME"
if codesign -d "$executable" >/dev/null 2>&1; then
  codesign --remove-signature "$executable"
fi
xcrun strip -S -x "$executable"
if LC_ALL=C grep -aFq -e "$ROOT_DIR/" -e "$HOME/" "$executable"; then
  echo "Error: the packaged binary still contains a local build path." >&2
  exit 1
fi

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>SessionOrb</string>
    <key>CFBundleIconFile</key>
    <string>SessionOrb.icns</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SessionOrb</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.1</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

SIGN_IDENTITY="${SESSION_ORB_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | grep "Apple Development:" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)}"
if [[ -n "$SIGN_IDENTITY" && "$SIGN_IDENTITY" != "-" ]]; then
  echo "==> Signing with local identity"
  codesign --force --sign "$SIGN_IDENTITY" "$NEW_APP"
else
  echo "==> Signing ad-hoc (-)"
  codesign --force --options runtime --sign - "$NEW_APP"
fi
codesign --verify --strict "$NEW_APP"
if [[ "${SESSION_ORB_UNIVERSAL:-0}" == 1 ]]; then
  for architecture in arm64 x86_64; do
    lipo "$MACOS_DIR/$APP_NAME" -verify_arch "$architecture"
  done
fi
plutil -lint "$CONTENTS_DIR/Info.plist"
rm -rf "$APP_BUNDLE"
mv "$NEW_APP" "$APP_BUNDLE"

echo "==> Done! App bundle ready at:"
echo "    $APP_BUNDLE"
