#!/usr/bin/env bash
# Maintainer build. Keep the local development identity and app out of public downloads.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v dmgbuild >/dev/null; then
  echo "Install dmgbuild as described in CONTRIBUTING.md." >&2
  exit 1
fi
mkdir -p dist
stage="$(mktemp -d "$PWD/dist/.installer.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
SESSION_ORB_SIGN_IDENTITY=- SESSION_ORB_UNIVERSAL=1 SESSION_ORB_OUTPUT_DIR="$stage" \
  SESSION_ORB_BUNDLE_ID=dev.sessionorb.app ./scripts/build_app.sh

app="$stage/SessionOrb.app"
codesign --verify --deep --strict "$app"
swiftc -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
  Sources/SessionOrb/UI/OrbArtwork.swift scripts/RenderInstaller.swift -o "$stage/render-installer"
"$stage/render-installer" "$stage"
dmgbuild -s scripts/dmg_settings.py -D "stage=$stage" SessionOrb "$stage/SessionOrb.dmg"
hdiutil verify "$stage/SessionOrb.dmg"
mv "$stage/SessionOrb.dmg" dist/SessionOrb.dmg
(cd dist && shasum -a 256 SessionOrb.dmg > SessionOrb.dmg.sha256)
echo "Ready in dist/SessionOrb.dmg (universal, ad-hoc signed app, no Apple notarization)."
