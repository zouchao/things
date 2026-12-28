#!/usr/bin/env bash
# N42：桌面小组件在「SwiftPM 构建 + ad-hoc 签名、没有 Developer ID」下到底能走到哪一步的实测。
# 每一步都打印它看到的东西，不猜。跑完把试用副本注销、删掉，不留注册过的小组件。
#
#   scripts/widget-spike.sh              # 先构建再测
#   SKIP_BUILD=1 scripts/widget-spike.sh # 用已经构建好的 apps/macos/build/Errand.app
#
# 不碰 ~/Applications/Errand.app，也不碰 ~/Library/Application Support/Errand 里的库：
# 试用副本在临时目录，数据目录用 ERRAND_DATA_DIR 指到临时目录。第 6 步会用真的默认共享目录
# （~/Library/Application Support/Errand/Widgets）走一遍端到端，跑完删掉——那个子目录只放小组件副本。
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

WIDGET_PATH="$(/usr/libexec/PlistBuddy -c 'Print :ErrandWidgetPath' "$APPEX_SRC/Contents/Info.plist" 2>/dev/null)"
SHARED="$HOME${WIDGET_PATH%/}"
SHARED_BEFORE="$(ls -d "$SHARED" 2>/dev/null)"

WORK="$(mktemp -d)"
APP="$WORK/Errand.app"
APPEX="$APP/Contents/PlugIns/ErrandWidgets.appex"
cleanup() {
  pluginkit -r "$APPEX" >/dev/null 2>&1
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1
  pkill -f "$APP/Contents/MacOS/Errand" 2>/dev/null
  rm -rf "$WORK" "$HOME/Library/Containers/$BUNDLE_ID.widgets" "$HOME/Library/Containers/$BUNDLE_ID.spikeprobe"
  rm -rf "$HOME/Library/Application Support/N42SpikeTrial"
  if [[ -z "$SHARED_BEFORE" ]]; then rm -rf "$SHARED"; fi
}
trap cleanup EXIT
ditto "$APP_SRC" "$APP"

echo "=== 1. 扩展的外壳与签名 ==="
plutil -p "$APPEX/Contents/Info.plist" | grep -E "CFBundlePackageType|NSExtensionPointIdentifier|LSMinimumSystemVersion|ErrandWidgetPath"
codesign -d --entitlements :- "$APPEX" 2>/dev/null | plutil -p -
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
  | grep -i "errand" | grep -v epsext | sed 's/^/  /' | head -12

echo
echo "=== 3. 扩展的二进制自己能不能起来（沙盒 + ad-hoc） ==="
"$APPEX/Contents/MacOS/ErrandWidgets" &
PID=$!
for _ in $(seq 1 20); do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
if kill -0 "$PID" 2>/dev/null; then kill "$PID" 2>/dev/null; echo "起来了（在等系统的 XPC 上下文），已停掉"; else
  wait "$PID"; CODE=$?
  echo "自己退出了，退出码 $CODE"
  echo "  133（SIGTRAP）是 appex 的正常行为：ExtensionFoundation 的 _EXRunningExtension 在没有宿主"
  echo "  给的扩展上下文时直接 trap。这一步只说明签名和沙盒没让进程起不来，说明不了系统会不会加载它。"
fi

echo
echo "=== 4. 沙盒里读得到什么（只读例外 / 应用的数据目录 / app group） ==="
echo "例外路径：${WIDGET_PATH:-?}"
PROBE="$WORK/probe"
mkdir -p "$PROBE" "$HOME/Library/Application Support/N42SpikeTrial"
echo trial > "$HOME/Library/Application Support/N42SpikeTrial/errand.sqlite"
cat > "$PROBE/probe.swift" <<'SWIFT'
import Foundation
import SQLite3
let fm = FileManager.default
print("  沙盒里的 home:", NSHomeDirectory())
func read(_ path: String, _ label: String) {
    do { _ = try Data(contentsOf: URL(fileURLWithPath: path)); print("  \(label)：读得到") }
    catch { print("  \(label)：读不到 —", error.localizedDescription) }
}
// 真的 home（沙盒把 NSHomeDirectory 换成了容器）。
let home = String(cString: getpwuid(getuid())!.pointee.pw_dir)
read(home + "/Library/Application Support/N42SpikeTrial/errand.sqlite", "应用数据目录里别人写的文件")
if CommandLine.arguments.count > 1 {
    let group = CommandLine.arguments[1]
    let u = fm.containerURL(forSecurityApplicationGroupIdentifier: group)
    print("  app group \(group) ->", u?.path ?? "nil")
    if let u {
        do { try fm.createDirectory(at: u, withIntermediateDirectories: true)
             try "probe".write(to: u.appendingPathComponent("probe.txt"), atomically: true, encoding: .utf8)
             print("    沙盒里写：可以") }
        catch { print("    沙盒里写：不行 —", error.localizedDescription) }
    }
}
if CommandLine.arguments.count > 2 {
    var db: OpaquePointer?
    let rc = sqlite3_open_v2(CommandLine.arguments[2], &db, SQLITE_OPEN_READONLY, nil)
    if rc == 0 {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT count(*) FROM items", -1, &stmt, nil) == SQLITE_OK,
           sqlite3_step(stmt) == SQLITE_ROW {
            print("  只读打开库副本：可以，items =", sqlite3_column_int(stmt, 0))
        } else { print("  只读打开库副本：查询失败 —", String(cString: sqlite3_errmsg(db))) }
        sqlite3_finalize(stmt); sqlite3_close(db)
    } else { print("  只读打开库副本：打不开 —", String(cString: sqlite3_errmsg(db))) }
}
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
if swiftc -target arm64-apple-macos14.0 -lsqlite3 -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
    -Xlinker "$PROBE/Info.plist" -o "$PROBE/probe" "$PROBE/probe.swift" 2>"$PROBE/build.log"; then
  codesign -f -s - --identifier "$BUNDLE_ID.spikeprobe" --entitlements "$PROBE/ent.plist" "$PROBE/probe" 2>/dev/null
  "$PROBE/probe" "app.errand.widgets"
else
  echo "  探针没编译起来："; tail -3 "$PROBE/build.log"
fi

echo
echo "=== 5. 应用把副本写进共享目录了吗（临时库 + 临时共享目录，后台启动，不抢前台） ==="
open -g -n "$APP" --env ERRAND_DATA_DIR="$WORK/data" --env ERRAND_WIDGET_DIR="$WORK/shared" --args --no-window-state
for _ in $(seq 1 60); do [[ -f "$WORK/shared/errand.sqlite" ]] && break; sleep 0.2; done
pkill -f "$APP/Contents/MacOS/Errand" 2>/dev/null
if [[ -f "$WORK/shared/errand.sqlite" ]]; then
  echo "  副本在：$WORK/shared/errand.sqlite（$(stat -f%z "$WORK/shared/errand.sqlite") 字节）"
else
  echo "  没有副本"
fi

echo
echo "=== 6. 默认路径的端到端：应用写 ${SHARED}，沙盒进程只读它 ==="
open -g -n "$APP" --env ERRAND_DATA_DIR="$WORK/data2" --args --no-window-state
for _ in $(seq 1 60); do [[ -f "$SHARED/errand.sqlite" ]] && break; sleep 0.2; done
pkill -f "$APP/Contents/MacOS/Errand" 2>/dev/null
sleep 1
if [[ -f "$SHARED/errand.sqlite" ]]; then
  echo "  应用写出来了：$(stat -f%z "$SHARED/errand.sqlite") 字节"
  [[ -x "$PROBE/probe" ]] && "$PROBE/probe" "app.errand.widgets" "$SHARED/errand.sqlite" | grep "库副本"
else
  echo "  应用没能写进默认共享目录"
fi

echo
echo "=== 收尾 ==="
echo "注销试用插件、删掉临时副本和这次建出来的共享目录；没有动 ~/Applications/Errand.app，也没有动用户的库。"
echo "注意：系统真正渲染小组件要打开桌面/通知中心的小组件画廊，那需要接管屏幕，本脚本不做。"