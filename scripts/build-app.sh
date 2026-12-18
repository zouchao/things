#!/usr/bin/env bash
# 把 DaybookSpike 组装成 .app 并做 ad-hoc 签名。不依赖 Xcode 工程、xcodegen 或其他工具。
# 通知（UNUserNotificationCenter）只能在带 bundle ID 的 .app 里用，所以 A1 必须有这一步。
#
#   scripts/build-app.sh          # debug
#   CONFIG=release scripts/build-app.sh
#
# 产物（不提交）：apps/macos/build/DaybookSpike.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="$ROOT/apps/macos"
CONFIG="${CONFIG:-debug}"
NAME=DaybookSpike
APP="$PKG/build/$NAME.app"

if [[ ! -d "$PKG/Generated/DaybookFFI.xcframework" ]]; then
  "$ROOT/scripts/build-xcframework.sh"
fi

cd "$PKG"
swift build -c "$CONFIG" --product "$NAME"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/$NAME"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>app.daybook.spike</string>
    <key>CFBundleName</key>
    <string>DaybookSpike</string>
    <key>CFBundleDisplayName</key>
    <string>DaybookSpike</string>
    <key>CFBundleExecutable</key>
    <string>DaybookSpike</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.0.1</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>app.daybook.spike</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>daybook</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF
plutil -lint -s "$APP/Contents/Info.plist"

codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "built $APP ($CONFIG)"
