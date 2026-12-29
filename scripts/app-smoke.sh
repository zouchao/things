#!/usr/bin/env bash
# 开发包冒烟：组装 Errand.app，拷到 /Applications 以外的临时目录，用临时数据目录跑两次：
#   1. --smoke=write   新建 → 排期到今天 → 完成 → 撤销，然后退出
#   2. --smoke=verify  重新打开同一个库：任务还在、撤销栈已清空；恢复启动时的每日快照
# 再检查签名，并在后台启动一次（--no-window-state：不记忆窗口尺寸），用 pgrep 确认进程在跑。
# 最后在一个临时库上启动、退出、再启动，确认窗口按库里的布局回来（N2）。
# 测试和正式应用共用 bundle ID 与偏好：不加 --no-window-state 的话，测试时的窗口尺寸会留给用户。
# 不碰 ~/Library/Application Support/Errand，也不把窗口拉到前台。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build-errand-app.sh"
APP_SRC="$ROOT/apps/macos/build/Errand.app"

WORK="$(mktemp -d)"
# 包里带着小组件扩展，启动时 LaunchServices 会给扩展建一个沙盒容器（空的）。本来没有的话，跑完删掉。
EXT_CONTAINER="$HOME/Library/Containers/app.errand.dev.widgets"
EXT_BEFORE="$(ls -d "$EXT_CONTAINER" 2>/dev/null || true)"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# open 会把临时副本登记进 LaunchServices；只删文件不注销，启动台和 Spotlight 里就会多出一个 Errand。
trap 'pkill -f "$WORK/Errand.app/Contents/MacOS/Errand" 2>/dev/null || true; "$LSREGISTER" -u "$WORK/Errand.app" 2>/dev/null || true; rm -rf "$WORK"; [[ -n "$EXT_BEFORE" ]] || rm -rf "$EXT_CONTAINER"' EXIT
ditto "$APP_SRC" "$WORK/Errand.app"
BIN="$WORK/Errand.app/Contents/MacOS/Errand"
export ERRAND_DATA_DIR="$WORK/data"
# N42：小组件的库副本也指到临时目录，试用不往用户真的 ~/Library/Application Support/Errand/Widgets 里写。
export ERRAND_WIDGET_DIR="$WORK/widgets"

echo "==> codesign -dv"
codesign -dv "$WORK/Errand.app" 2>&1
codesign --verify --strict --deep "$WORK/Errand.app" && echo "codesign verify: ok"

# N53：Microsoft 登录的回调 scheme 必须在包里注册，否则 ASWebAuthenticationSession 收不到回调。
echo "==> Microsoft OAuth redirect scheme in Info.plist"
plutil -extract CFBundleURLTypes xml1 -o - "$WORK/Errand.app/Contents/Info.plist" | grep -q "msauth.app.errand.dev" \
  || { echo "app-smoke: msauth.app.errand.dev is not registered in CFBundleURLTypes" >&2; exit 1; }

echo "==> smoke: write (first launch)"
"$BIN" --smoke=write
echo "==> smoke: verify (relaunch, then restore a snapshot)"
"$BIN" --smoke=verify

echo "==> launch the bundle without bringing it forward"
# open -g：不激活应用；-n：新实例；--env 只给这个进程换数据目录
open -g -n "$WORK/Errand.app" --env ERRAND_DATA_DIR="$WORK/data-gui" --env ERRAND_WIDGET_DIR="$WORK/widgets" --args --no-window-state
for _ in $(seq 1 50); do
  pgrep -fl "$BIN" && break
  sleep 0.2
done
pgrep -fl "$BIN" >/dev/null || { echo "Errand did not start"; exit 1; }
# 启动后打开库、DayClock Launch 做当天的每日快照
for _ in $(seq 1 50); do
  ls "$WORK/data-gui/errand.sqlite.backups"/daily-*.sqlite >/dev/null 2>&1 && break
  sleep 0.2
done
test -f "$WORK/data-gui/errand.sqlite" || { echo "library was not created"; exit 1; }
# N42：应用启动后把库复制一份给桌面小组件（扩展沙盒化，读不到应用的库目录）。
for _ in $(seq 1 50); do [[ -f "$WORK/widgets/errand.sqlite" ]] && break; sleep 0.2; done
test -f "$WORK/widgets/errand.sqlite" || { echo "no widget copy in the shared directory"; exit 1; }
echo "widget copy published: $(stat -f%z "$WORK/widgets/errand.sqlite") bytes"
echo "library created at $WORK/data-gui/errand.sqlite"
ls "$WORK/data-gui/errand.sqlite.backups" | sed 's/^/  backup: /'
pgrep -fl "$BIN" >/dev/null || { echo "Errand exited after launch"; exit 1; }
FIRST="$(pgrep -f "$BIN")"
echo "still running after launch: $FIRST"

# C5：同一数据目录只运行一个实例。第二次打开同一个目录：它把「显示」转给第一个后自己退出，
# 第一个还在；换一个目录的可以并排运行（requirements §2.3a）。两次都用 -g，不抢前台。
echo "==> second instance on the same library hands off and exits"
test -f "$WORK/data-gui/errand.lock" || { echo "no errand.lock in the data directory"; exit 1; }
open -g -n "$WORK/Errand.app" --env ERRAND_DATA_DIR="$WORK/data-gui" --env ERRAND_WIDGET_DIR="$WORK/widgets" --args --no-window-state
for _ in $(seq 1 50); do
  [[ "$(pgrep -f "$BIN" | wc -l | tr -d ' ')" == 1 ]] && sleep 0.5 && break
  sleep 0.2
done
sleep 1
[[ "$(pgrep -f "$BIN")" == "$FIRST" ]] || { echo "expected only the first instance, got: $(pgrep -f "$BIN" | tr '\n' ' ')"; exit 1; }
echo "second instance exited; first still running: $FIRST"
echo "==> another library runs side by side"
open -g -n "$WORK/Errand.app" --env ERRAND_DATA_DIR="$WORK/data-other" --env ERRAND_WIDGET_DIR="$WORK/widgets" --args --no-window-state
for _ in $(seq 1 50); do
  test -f "$WORK/data-other/errand.sqlite" && break
  sleep 0.2
done
test -f "$WORK/data-other/errand.sqlite" || { echo "the second library did not open"; exit 1; }
[[ "$(pgrep -f "$BIN" | wc -l | tr -d ' ')" == 2 ]] || { echo "expected two instances side by side"; exit 1; }
echo "two libraries running: $(pgrep -f "$BIN" | tr '\n' ' ')"
pkill -f "$BIN"

# N2：窗口布局存在库里。在临时库上启动、退出、再启动：第二次按库里的布局恢复窗口。
# --no-window-state 不碰共用的偏好（第一个窗口的尺寸），--restore-windows 只读写这个临时库的布局。
echo "==> windows come back after a relaunch (layout lives in the trial library)"
for _ in $(seq 1 25); do pgrep -f "$BIN" >/dev/null || break; sleep 0.2; done
open -g -n "$WORK/Errand.app" --env ERRAND_DATA_DIR="$WORK/data-restore" --env ERRAND_WIDGET_DIR="$WORK/widgets" --stderr "$WORK/restore-1.log" \
  --args --no-window-state --restore-windows
for _ in $(seq 1 50); do test -S "$WORK/data-restore/errand.sock" && break; sleep 0.2; done
sleep 1
pkill -TERM -f "$BIN"
for _ in $(seq 1 25); do pgrep -f "$BIN" >/dev/null || break; sleep 0.2; done
open -g -n "$WORK/Errand.app" --env ERRAND_DATA_DIR="$WORK/data-restore" --env ERRAND_WIDGET_DIR="$WORK/widgets" \
  --stderr "$WORK/restore-2.log" --args --no-window-state --restore-windows
for _ in $(seq 1 50); do grep -q "restored" "$WORK/restore-2.log" 2>/dev/null && break; sleep 0.2; done
grep "restored 1 window(s)" "$WORK/restore-2.log" || { echo "the window was not restored"; cat "$WORK/restore-2.log"; exit 1; }
pkill -f "$BIN"
echo "app smoke: ok"
