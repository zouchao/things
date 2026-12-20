#!/usr/bin/env bash
# 开发包冒烟：组装 Daybook.app，拷到 /Applications 以外的临时目录，用临时数据目录跑两次：
#   1. --smoke=write   新建 → 排期到今天 → 完成 → 撤销，然后退出
#   2. --smoke=verify  重新打开同一个库：任务还在、撤销栈已清空；恢复启动时的每日快照
# 再检查签名，并在后台启动一次（--no-window-state：不记忆窗口尺寸），用 pgrep 确认进程在跑。
# 测试和正式应用共用 bundle ID 与偏好：不加 --no-window-state 的话，测试时的窗口尺寸会留给用户。
# 不碰 ~/Library/Application Support/Daybook，也不把窗口拉到前台。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build-daybook-app.sh"
APP_SRC="$ROOT/apps/macos/build/Daybook.app"

WORK="$(mktemp -d)"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# open 会把临时副本登记进 LaunchServices；只删文件不注销，启动台和 Spotlight 里就会多出一个 Daybook。
trap 'pkill -f "$WORK/Daybook.app/Contents/MacOS/Daybook" 2>/dev/null || true; "$LSREGISTER" -u "$WORK/Daybook.app" 2>/dev/null || true; rm -rf "$WORK"' EXIT
ditto "$APP_SRC" "$WORK/Daybook.app"
BIN="$WORK/Daybook.app/Contents/MacOS/Daybook"
export DAYBOOK_DATA_DIR="$WORK/data"

echo "==> codesign -dv"
codesign -dv "$WORK/Daybook.app" 2>&1
codesign --verify --strict --deep "$WORK/Daybook.app" && echo "codesign verify: ok"

echo "==> smoke: write (first launch)"
"$BIN" --smoke=write
echo "==> smoke: verify (relaunch, then restore a snapshot)"
"$BIN" --smoke=verify

echo "==> launch the bundle without bringing it forward"
# open -g：不激活应用；-n：新实例；--env 只给这个进程换数据目录
open -g -n "$WORK/Daybook.app" --env DAYBOOK_DATA_DIR="$WORK/data-gui" --args --no-window-state
for _ in $(seq 1 50); do
  pgrep -fl "$BIN" && break
  sleep 0.2
done
pgrep -fl "$BIN" >/dev/null || { echo "Daybook did not start"; exit 1; }
# 启动后打开库、DayClock Launch 做当天的每日快照
for _ in $(seq 1 50); do
  ls "$WORK/data-gui/daybook.sqlite.backups"/daily-*.sqlite >/dev/null 2>&1 && break
  sleep 0.2
done
test -f "$WORK/data-gui/daybook.sqlite" || { echo "library was not created"; exit 1; }
echo "library created at $WORK/data-gui/daybook.sqlite"
ls "$WORK/data-gui/daybook.sqlite.backups" | sed 's/^/  backup: /'
pgrep -fl "$BIN" >/dev/null || { echo "Daybook exited after launch"; exit 1; }
FIRST="$(pgrep -f "$BIN")"
echo "still running after launch: $FIRST"

# C5：同一数据目录只运行一个实例。第二次打开同一个目录：它把「显示」转给第一个后自己退出，
# 第一个还在；换一个目录的可以并排运行（requirements §2.3a）。两次都用 -g，不抢前台。
echo "==> second instance on the same library hands off and exits"
test -f "$WORK/data-gui/daybook.lock" || { echo "no daybook.lock in the data directory"; exit 1; }
open -g -n "$WORK/Daybook.app" --env DAYBOOK_DATA_DIR="$WORK/data-gui" --args --no-window-state
for _ in $(seq 1 50); do
  [[ "$(pgrep -f "$BIN" | wc -l | tr -d ' ')" == 1 ]] && sleep 0.5 && break
  sleep 0.2
done
sleep 1
[[ "$(pgrep -f "$BIN")" == "$FIRST" ]] || { echo "expected only the first instance, got: $(pgrep -f "$BIN" | tr '\n' ' ')"; exit 1; }
echo "second instance exited; first still running: $FIRST"
echo "==> another library runs side by side"
open -g -n "$WORK/Daybook.app" --env DAYBOOK_DATA_DIR="$WORK/data-other" --args --no-window-state
for _ in $(seq 1 50); do
  test -f "$WORK/data-other/daybook.sqlite" && break
  sleep 0.2
done
test -f "$WORK/data-other/daybook.sqlite" || { echo "the second library did not open"; exit 1; }
[[ "$(pgrep -f "$BIN" | wc -l | tr -d ' ')" == 2 ]] || { echo "expected two instances side by side"; exit 1; }
echo "two libraries running: $(pgrep -f "$BIN" | tr '\n' ' ')"
pkill -f "$BIN"
echo "app smoke: ok"
