#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="SessionOrb"
BUNDLE_ID="${SESSION_ORB_BUNDLE_ID:-dev.sessionorb.app}"
APP_BUNDLE="$ROOT_DIR/dist/${APP_NAME}.app"

echo "==> Building ${APP_NAME} (release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Packaging ${APP_BUNDLE}..."
mkdir -p "$ROOT_DIR/dist"
STAGING="$(mktemp -d "$ROOT_DIR/dist/.sessionorb.XXXXXX")"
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

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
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
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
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
  codesign --force --sign - "$NEW_APP"
fi
codesign --verify --strict "$NEW_APP"
plutil -lint "$CONTENTS_DIR/Info.plist"
rm -rf "$APP_BUNDLE"
mv "$NEW_APP" "$APP_BUNDLE"

echo "==> Done! App bundle ready at:"
echo "    $APP_BUNDLE"
