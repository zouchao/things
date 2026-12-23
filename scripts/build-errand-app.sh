#!/usr/bin/env bash
# 组装可安装的开发包 Daybook.app（requirements T12 的 M1 部分）：bundle ID app.daybook.dev，
# ad-hoc 签名。不依赖 Xcode 工程；可以放在 /Applications 以外的任何位置运行。
#
#   scripts/build-daybook-app.sh                 # release，产物 apps/macos/build/Daybook.app
#   CONFIG=debug scripts/build-daybook-app.sh
#   OUT=~/Desktop scripts/build-daybook-app.sh   # 另放一份到指定目录
#
# 数据在 ~/Library/Application Support/Daybook/（design.md §5）；DAYBOOK_DATA_DIR 可以改到别处。
# 注意：`DAYBOOK_DATA_DIR=… open Daybook.app` 不生效——open 经 launchd 启动应用，不继承终端的
# 环境变量。要用 open 的 --env：
#   open -n --env DAYBOOK_DATA_DIR=/tmp/daybook-try ~/Applications/Daybook.app
# 正式发布（Developer ID、公证、universal .dmg、Sparkle）属于 D1。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="$ROOT/apps/macos"
CONFIG="${CONFIG:-release}"
NAME=Daybook
BUNDLE_ID=app.daybook.dev
APP="$PKG/build/$NAME.app"
# Spotlight 会在后台索引新出现的 .app 并把它登记进 LaunchServices，启动台就多一个 Daybook。
# 构建目录不需要被索引：放一个 .metadata_never_index。
mkdir -p "$PKG/build" && touch "$PKG/build/.metadata_never_index"
VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/core/daybook-core/Cargo.toml" | head -1)"
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
COMMIT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"

# 核心要和 Swift 用同一种配置编译：release 应用链接 release 核心。
PROFILE="$CONFIG" "$ROOT/scripts/build-xcframework.sh"

cd "$PKG"
swift build -c "$CONFIG" --product "$NAME"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$NAME" "$APP/Contents/MacOS/$NAME"
# 命令行工具 daybook（design.md §9.1）：连正在运行的应用，不自己打开数据库。
# 用法：ln -s "$APP/Contents/MacOS/daybook-cli" ~/bin/daybook
for dir in "${CARGO_HOME:-$HOME/.cargo}/bin" "$HOME/.rsvm/current/cargo/bin"; do
  if [[ -x "$dir/rustup" ]]; then PATH="$dir:$PATH"; break; fi
done
(cd "$ROOT/core" && if [[ "$CONFIG" == release ]]; then cargo build -q -p daybook-cli --release; else cargo build -q -p daybook-cli; fi)
cp "$ROOT/core/target/$CONFIG/daybook" "$APP/Contents/MacOS/daybook-cli"
# SwiftPM 的资源包（命令目录、本地化表）：Bundle.module 在可执行文件旁边或 Resources 里找它。
for bundle in "$BIN_DIR"/*.bundle; do
  [[ -e "$bundle" ]] || continue
  cp -R "$bundle" "$APP/Contents/Resources/"
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>$NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$NAME</string>
    <key>CFBundleExecutable</key>
    <string>$NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD</string>
    <key>DaybookCommit</key>
    <string>$COMMIT</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.productivity</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Quick Entry with Autofill reads the current page title and address from your browser. / 快速添加并自动填充会读取浏览器当前网页的标题和网址。</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>$BUNDLE_ID</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>daybook</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST
plutil -lint -s "$APP/Contents/Info.plist"

codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP"
codesign --verify --strict --deep "$APP"
echo "built $APP ($CONFIG, $VERSION build $BUILD, $COMMIT)"

if [[ -n "${OUT:-}" ]]; then
  mkdir -p "$OUT"
  rm -rf "$OUT/$NAME.app"
  ditto "$APP" "$OUT/$NAME.app"
  echo "copied to $OUT/$NAME.app"
  # 用户装的是 $OUT 里那份：注销仓库里的构建产物，启动台、Spotlight、URL scheme 只认一个 Daybook。
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$LSREGISTER" -u "$APP" 2>/dev/null || true
  "$LSREGISTER" -f "$OUT/$NAME.app" 2>/dev/null || true
fi
