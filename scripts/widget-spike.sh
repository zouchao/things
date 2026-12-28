#!/usr/bin/env bash
# N42：桌面小组件在「SwiftPM 构建 + ad-hoc 签名、没有 Developer ID」下到底能走到哪一步的实测。
# 每一步都打印它看到的东西，不猜。跑完把试用副本注销、删掉，不留注册过的小组件。
#
#   scripts/widget-spike.sh              # 先构建再测
#   SKIP_BUILD=1 scripts/widget-spike.sh # 用已经构建好的 apps/macos/build/Errand.app
#
# 不碰 ~/Applications/Errand.app，也不碰 ~/Library/Application Support/Errand：
# 试用副本在临时目录，数据目录用 ERRAND_DATA_DIR 指到临时目录。
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="$ROOT/apps/macos"
BUNDLE_ID=app.errand.dev
WIDGET_ID="$BUNDLE_ID.widgets"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

if [[ "${SKIP_BUILD:-0}" != 1 ]]; then "$ROOT/scripts/build-errand-app.sh" || exit 1; fi
APP_SRC="$PKG/build/Errand.app"
APPEX_SRC="$APP_SRC/Contents/PlugIns/ErrandWidgets.appex"
[[ -d "$APPEX_SRC" ]] || { echo "no widget extension in $APP_SRC (WIDGETS=0?)"; exit 1; }

WORK="$(mktemp -d)"
APP="$WORK/Errand.app"
APPEX="$APP/Contents/PlugIns/ErrandWidgets.appex"
cleanup() {
  pluginkit -r "$APPEX" >/dev/null 2>&1
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT
ditto "$APP_SRC" "$APP"

echo "=== 1. 扩展的外壳与签名 ==="
plutil -p "$APPEX/Contents/Info.plist" | grep -E "CFBundlePackageType|NSExtensionPointIdentifier|LSMinimumSystemVersion|ErrandAppGroup"
codesign -d --entitlements :- "$APPEX" 2>/dev/null | plutil -p - 2>/dev/null || codesign -d --entitlements - "$APPEX" 2>&1 | tail -12
codesign --verify --strict --deep "$APP" && echo "codesign verify: ok"

echo
echo "=== 2. 系统收不收这个插件（PlugInKit / chronod） ==="
START="$(date '+%Y-%m-%d %H:%M:%S')"
"$LSREGISTER" -f "$APP"
pluginkit -a "$APPEX"
sleep 4
if pluginkit -m -i "$WIDGET_ID" -v 2>/dev/null | grep -q "$WIDGET_ID"; then
  echo "PlugInKit: 已登记 $WIDGET_ID"
  pluginkit -mAvvv -p com.apple.widgetkit-extension 2>/dev/null | grep -A6 "$WIDGET_ID"
else
  echo "PlugInKit: 没有登记 $WIDGET_ID"
fi
/usr/bin/log show --start "$START" --predicate 'process == "pkd" OR process == "chronod"' --info --debug 2>/dev/null \
  | grep -i "errand" | grep -v epsext | sed 's/^/  /' | head -20

echo
echo "=== 3. 扩展的二进制自己能不能起来（沙盒 + ad-hoc） ==="
"$APPEX/Contents/MacOS/ErrandWidgets" &
PID=$!
for _ in $(seq 1 20); do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
if kill -0 "$PID" 2>/dev/null; then kill "$PID" 2>/dev/null; echo "起来了（在等系统的 XPC 上下文），已停掉"; else
  wait "$PID"; echo "自己退出了，退出码 $?"
fi

echo
echo "=== 4. 沙盒里读得到什么（app group / 应用的库目录） ==="
GROUP="$(codesign -d --entitlements :- "$APPEX" 2>/dev/null | plutil -extract com.apple.security.application-groups.0 raw - 2>/dev/null)"
echo "组名：${GROUP:-?}"
PROBE="$WORK/probe"
mkdir -p "$PROBE"
cat > "$PROBE/probe.swift" <<'SWIFT'
import Foundation
let fm = FileManager.default
print("  home:", NSHomeDirectory())
for g in CommandLine.arguments.dropFirst() {
    let u = fm.containerURL(forSecurityApplicationGroupIdentifier: g)
    print("  group \(g) ->", u?.path ?? "nil")
    if let u {
        do {
            try fm.createDirectory(at: u, withIntermediateDirectories: true)
            try "probe".write(to: u.appendingPathComponent("probe.txt"), atomically: true, encoding: .utf8)
            print("    写入：可以")
        } catch { print("    写入：不行 —", error.localizedDescription) }
    }
}
let outside = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/N42SpikeTrial/errand.sqlite")
try? fm.createDirectory(at: outside.deletingLastPathComponent(), withIntermediateDirectories: true)
try? Data("trial".utf8).write(to: outside)
do { _ = try Data(contentsOf: outside); print("  读 Application Support 里别的目录：可以") }
catch { print("  读 Application Support 里别的目录：不行 —", error.localizedDescription) }
try? fm.removeItem(at: outside.deletingLastPathComponent())
SWIFT
cat > "$PROBE/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID.spikeprobe</string>
<key>CFBundleName</key><string>N42Probe</string>
<key>CFBundleExecutable</key><string>probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
codesign -d --entitlements :- "$APPEX" > "$PROBE/ent.plist" 2>/dev/null
if swiftc -target arm64-apple-macos14.0 -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
    -Xlinker "$PROBE/Info.plist" -o "$PROBE/probe" "$PROBE/probe.swift" 2>"$PROBE/build.log"; then
  codesign -f -s - --identifier "$BUNDLE_ID.spikeprobe" --entitlements "$PROBE/ent.plist" "$PROBE/probe" 2>/dev/null
  "$PROBE/probe" "$GROUP"
  rm -rf "$HOME/Library/Containers/$BUNDLE_ID.spikeprobe"
else
  echo "  探针没编译起来："; tail -3 "$PROBE/build.log"
fi

echo
echo "=== 5. 应用把副本放进共享容器了吗（临时库，后台启动，不抢前台） ==="
TRIAL="$WORK/data"
open -g -n "$APP" --env ERRAND_DATA_DIR="$TRIAL" --env ERRAND_WIDGET_DIR="$WORK/shared" --args --no-window-state
for _ in $(seq 1 60); do [[ -f "$WORK/shared/errand.sqlite" ]] && break; sleep 0.2; done
pkill -f "$APP/Contents/MacOS/Errand" 2>/dev/null
if [[ -f "$WORK/shared/errand.sqlite" ]]; then
  echo "  副本在：$WORK/shared/errand.sqlite（$(stat -f%z "$WORK/shared/errand.sqlite") 字节）"
else
  echo "  没有副本"
fi

echo
echo "=== 收尾 ==="
echo "注销试用插件、删掉临时副本；没有动 ~/Applications/Errand.app，也没有动用户的库。"
echo "注意：系统真正渲染小组件要打开桌面/通知中心的小组件画廊，那需要接管屏幕，本脚本不做。"