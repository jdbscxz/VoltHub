#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

echo "Building VoltHub (Release)..."
swift build -c release

BIN_PATH=".build/release/VoltHub"
HELPER_PATH=".build/release/VoltHubFanHelper"
APP_DIR="VoltHub.app"
CONTENTS="$APP_DIR/Contents"

rm -rf "$APP_DIR"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

cp "$BIN_PATH" "$CONTENTS/MacOS/VoltHub"
cp "$HELPER_PATH" "$CONTENTS/MacOS/VoltHubFanHelper"
chmod +x "$CONTENTS/MacOS/VoltHub" "$CONTENTS/MacOS/VoltHubFanHelper"

echo "Generating AppIcon.icns..."
swift scripts/generate-icon.swift "$CONTENTS/Resources/AppIcon.icns"

cat > "$CONTENTS/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>VoltHub</string>
    <key>CFBundleExecutable</key>
    <string>VoltHub</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>local.volthub.mac</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>VoltHub</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>用于读取已配对或近场的 AirPods、Apple Watch 与妙控蓝牙配件的电量及连接状态。</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_DIR"
touch "$APP_DIR"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$PWD/$APP_DIR" || true
echo "Built $PWD/$APP_DIR successfully."
