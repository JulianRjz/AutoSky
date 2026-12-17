#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="$ROOT_DIR/dist/AutoSky.app"
ARCH="$(uname -m)"
DMG_NAME="AutoSky-macOS-${ARCH}.dmg"
DMG_PATH="$ROOT_DIR/dist/${DMG_NAME}"

if [[ ! -d "$APP_PATH" ]]; then
    echo "❌ $APP_PATH not found. Run ./scripts/build_app.sh first." >&2
    exit 1
fi

STAGE="$(mktemp -d "$ROOT_DIR/dist/.dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

cp -R "$APP_PATH" "$STAGE/AutoSky.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG_PATH"
echo "💿 Creating ${DMG_PATH}..."
hdiutil create \
    -volname "AutoSky" \
    -srcfolder "$STAGE" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null

ls -lh "$DMG_PATH"
echo "✅ $DMG_PATH"
