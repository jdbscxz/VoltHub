#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

if [ ! -d "VoltHub.app" ]; then
    ./scripts/build-app.sh
fi

DMG_NAME="VoltHub.dmg"
STAGE_DIR="$(mktemp -d /tmp/VoltHubDMG.XXXXXX)"
trap 'rm -rf "$STAGE_DIR"' EXIT

cp -R "VoltHub.app" "$STAGE_DIR/VoltHub.app"
ln -s /Applications "$STAGE_DIR/Applications"

rm -f "$DMG_NAME"
echo "Packaging $DMG_NAME..."
hdiutil create \
    -volname "VoltHub" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_NAME" >/dev/null

echo "Created $PWD/$DMG_NAME successfully."
