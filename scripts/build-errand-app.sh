#!/usr/bin/env bash
# 组装可安装的开发包 Errand.app（requirements T12 的 M1 部分）：bundle ID app.errand.dev，
# ad-hoc 签名。不依赖 Xcode 工程；可以放在 /Applications 以外的任何位置运行。
#
#   scripts/build-errand-app.sh                 # release，产物 apps/macos/build/Errand.app
#   CONFIG=debug scripts/build-errand-app.sh
#   OUT=~/Desktop scripts/build-errand-app.sh   # 另放一份到指定目录
#   WIDGETS=0 scripts/build-errand-app.sh       # 不组装桌面小组件扩展（N42）
#   WIDGET_PATH=/Library/... scripts/build-errand-app.sh  # 小组件副本放哪（相对 home）
#
# 数据在 ~/Library/Application Support/Errand/（design.md §5）；ERRAND_DATA_DIR 可以改到别处。
# 注意：`ERRAND_DATA_DIR=… open Errand.app` 不生效——open 经 launchd 启动应用，不继承终端的
# 环境变量。要用 open 的 --env：
#   open -n --env ERRAND_DATA_DIR=/tmp/errand-try ~/Applications/Errand.app
# 正式发布（Developer ID、公证、universal .dmg、Sparkle）属于 D1。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="$ROOT/apps/macos"
CONFIG="${CONFIG:-release}"
NAME=Errand
BUNDLE_ID=app.errand.dev
APP="$PKG/build/$NAME.app"
# N42：桌面小组件。扩展是 Contents/PlugIns/ErrandWidgets.appex，沙盒化，凭 home 相对的只读例外
# 读应用数据目录下 Widgets/ 里的库副本（app group 容器这条路走不通，见 apps/macos/N42-REPORT.md）。
WIDGETS="${WIDGETS:-1}"
WIDGET_NAME=ErrandWidgets
WIDGET_ID="$BUNDLE_ID.widgets"
WIDGET_PATH="${WIDGET_PATH:-/Library/Application Support/Errand/Widgets/}"
APPEX="$APP/Contents/PlugIns/$WIDGET_NAME.appex"
# Spotlight 会在后台索引新出现的 .app 并把它登记进 LaunchServices，启动台就多一个 Errand。
# 构建目录不需要被索引：放一个 .metadata_never_index。
mkdir -p "$PKG/build" && touch "$PKG/build/.metadata_never_index"
VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/core/errand-core/Cargo.toml" | head -1)"
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
COMMIT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"

# 核心要和 Swift 用同一种配置编译：release 应用链接 release 核心。
PROFILE="$CONFIG" "$ROOT/scripts/build-xcframework.sh"

cd "$PKG"
swift build -c "$CONFIG" --product "$NAME"
if [[ "$WIDGETS" == 1 ]]; then swift build -c "$CONFIG" --product ErrandWidgetExtension; fi
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$NAME" "$APP/Contents/MacOS/$NAME"
# 命令行工具 errand（design.md §9.1）：连正在运行的应用，不自己打开数据库。
# 用法：ln -s "$APP/Contents/MacOS/errand-cli" ~/bin/errand
for dir in "${CARGO_HOME:-$HOME/.cargo}/bin" "$HOME/.rsvm/current/cargo/bin"; do
  if [[ -x "$dir/rustup" ]]; then PATH="$dir:$PATH"; break; fi
done
(cd "$ROOT/core" && if [[ "$CONFIG" == release ]]; then cargo build -q -p errand-cli --release; else cargo build -q -p errand-cli; fi)
cp "$ROOT/core/target/$CONFIG/errand" "$APP/Contents/MacOS/errand-cli"
cp "$PKG/Icon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# SwiftPM 的资源包（命令目录、本地化表）：Bundle.module 在可执行文件旁边或 Resources 里找它。
for bundle in "$BIN_DIR"/*.bundle; do
  [[ -e "$bundle" ]] || continue
  cp -R "$bundle" "$APP/Contents/Resources/"
done

# N41：快捷指令与 Siri 的动作元数据 + 动作文案（脚本自己判断工具在不在）。
"$ROOT/scripts/build-appintents-metadata.sh" "$APP" "$CONFIG"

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
    <key>ErrandCommit</key>
    <string>$COMMIT</string>
    <key>ErrandWidgetPath</key>
    <string>$WIDGET_PATH</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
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
    <!-- N45 日历事件：macOS 14 起要「完全访问」的说明，13 上读老的键。只读，Errand 不改事件。 -->
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Errand shows your calendar events beside your to-dos in Today and Upcoming. It only reads them. / Errand 在「今天」和「计划」里把日历事件显示在待办旁边，只读取，不修改。</string>
    <key>NSCalendarsUsageDescription</key>
    <string>Errand shows your calendar events beside your to-dos in Today and Upcoming. It only reads them. / Errand 在「今天」和「计划」里把日历事件显示在待办旁边，只读取，不修改。</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Quick Entry with Autofill reads the current page title and address from your browser. / 快速添加并自动填充会读取浏览器当前网页的标题和网址。</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>$BUNDLE_ID</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>errand</string>
                <!-- 改名前（N1）的旧 scheme：已有的 daybook:// 链接照样打开 Errand，应用只生成 errand:// -->
                <string>daybook</string>
            </array>
        </dict>
        <!-- N53：Microsoft 登录的回调 scheme（OAuthConfig.defaultRedirectURI = msauth.<bundle-id>://auth）。
             不注册它 ASWebAuthenticationSession 收不到回调，登录永远回不来。 -->
        <dict>
            <key>CFBundleURLName</key>
            <string>$BUNDLE_ID.microsoft</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>msauth.$BUNDLE_ID</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST
plutil -lint -s "$APP/Contents/Info.plist"

# N42：组装小组件扩展。SwiftPM 的可执行文件就是扩展的二进制（Mach-O MH_EXECUTE，和 Xcode 出的一样），
# 补上 bundle 外壳：Info.plist 写 NSExtension = com.apple.widgetkit-extension，资源（命令目录、本地化表、
# Things 符号、配置面板的 Localizable.strings）放 Contents/Resources，Bundle.module 在那儿找得到。
if [[ "$WIDGETS" == 1 ]]; then
  mkdir -p "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"
  cp "$BIN_DIR/ErrandWidgetExtension" "$APPEX/Contents/MacOS/$WIDGET_NAME"
  for bundle in "$BIN_DIR"/*.bundle; do
    [[ -e "$bundle" ]] || continue
    cp -R "$bundle" "$APPEX/Contents/Resources/"
  done
  cp -R "$PKG/Widgets/Strings/"*.lproj "$APPEX/Contents/Resources/"
  cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>$WIDGET_ID</string>
    <key>CFBundleName</key>
    <string>$WIDGET_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$NAME</string>
    <key>CFBundleExecutable</key>
    <string>$WIDGET_NAME</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>ErrandWidgetPath</key>
    <string>$WIDGET_PATH</string>
    <!-- 配置式小组件（AppIntentConfiguration）和桌面小组件都要 macOS 14。 -->
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.widgetkit-extension</string>
    </dict>
</dict>
</plist>
PLIST
  plutil -lint -s "$APPEX/Contents/Info.plist"
  # N42b：扩展自己的 AppIntents 元数据（配置面板的列表/标签/＋）。和主应用那份各归各：
  # 这里只写 $APPEX/Contents/Resources/Metadata.appintents，不动应用的，也不动扩展的文案表。
  "$ROOT/scripts/build-appintents-metadata.sh" "$APPEX" "$CONFIG" ErrandWidgets 14.0
  WIDGET_ENT="$(mktemp -t errand-widget-ent)"
  trap 'rm -f "$WIDGET_ENT"' EXIT
  sed "s|__WIDGET_PATH__|$WIDGET_PATH|" "$PKG/Widgets/ErrandWidgets.entitlements" > "$WIDGET_ENT"
fi

# ad-hoc 签名默认的指定要求是 cdhash，每次构建都不一样：通知系统会把每个构建当成不同的来源，旧构建预约的提醒
# 新构建看不见也取消不了，却一直占着每个 bundle ID 100 条的名额（N25）。所以写明只认 bundle ID。
codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP"
# --deep 会把扩展也重签一遍、抹掉它的权限，所以扩展在这之后单独签，最后再签一次应用把嵌套的封印上。
if [[ "$WIDGETS" == 1 ]]; then
  codesign --force --sign - --identifier "$WIDGET_ID" --entitlements "$WIDGET_ENT" "$APPEX"
fi
# 应用这一侧不加权限：它不沙盒化，副本写在自己的数据目录里，本来就写得了。
codesign --force --sign - --identifier "$BUNDLE_ID" "-r=designated => identifier \"$BUNDLE_ID\"" "$APP"
codesign --verify --strict --deep "$APP"
codesign -d -r- "$APP" 2>/dev/null | grep -qF "designated => identifier \"$BUNDLE_ID\"" \
  || { echo "the designated requirement must not depend on the build" >&2; exit 1; }
echo "built $APP ($CONFIG, $VERSION build $BUILD, $COMMIT)"

if [[ -n "${OUT:-}" ]]; then
  mkdir -p "$OUT"
  rm -rf "$OUT/$NAME.app"
  ditto "$APP" "$OUT/$NAME.app"
  echo "copied to $OUT/$NAME.app"
  # 用户装的是 $OUT 里那份：注销仓库里的构建产物，启动台、Spotlight、URL scheme 只认一个 Errand。
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$LSREGISTER" -u "$APP" 2>/dev/null || true
  "$LSREGISTER" -f "$OUT/$NAME.app" 2>/dev/null || true
fi
