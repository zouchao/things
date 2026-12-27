#!/usr/bin/env bash
# 跑 macOS 端的全部测试，整轮有时间上限（K5）：某个测试卡住时不会一直等下去，而是停掉并说出是哪一个。
#
#   scripts/swift-test.sh                         # 先 build-xcframework（核心没变时什么都不换），再 swift test
#   scripts/swift-test.sh --filter CardLayoutTests
#   SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh  # 上限，秒；默认 600（平时整轮三四分钟，其中一分多钟是在 Errand.app 的外观里再跑一遍布局测试）
#
# 完整日志在 apps/macos/.build/swift-test.log。
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIMIT="${SWIFT_TEST_TIMEOUT:-600}"
"$ROOT/scripts/build-xcframework.sh" || exit
cd "$ROOT/apps/macos"
mkdir -p .build
LOG=.build/swift-test.log

swift test "$@" > "$LOG" 2>&1 &
PID=$!
/usr/bin/tail -n +1 -f "$LOG" &
TAIL=$!

# 子孙进程：swift test 把 xctest 放在自己的进程组里，按进程组杀不到。
descendants() { local c; for c in $(pgrep -P "$1"); do descendants "$c"; echo "$c"; done; }

STATUS=
for ((i = 0; i < LIMIT; i++)); do
  if ! kill -0 "$PID" 2>/dev/null; then wait "$PID"; STATUS=$?; break; fi
  sleep 1
done
if [[ -z "$STATUS" ]]; then
  # 正在跑的 xctest 的参数里有当前的测试（swift test 的输出有缓冲，日志里不一定有最后一个 started）。
  STUCK="$(for p in $(descendants "$PID"); do ps -o command= -p "$p"; done | grep -o -- '-XCTest [^ ]*' | head -1)"
  LAST="$(grep -E "^Test Case '.*' started" "$LOG" | tail -1)"
  kill -TERM $(descendants "$PID") "$PID" 2>/dev/null
  sleep 2
  kill -KILL $(descendants "$PID") "$PID" 2>/dev/null
  STATUS=124
  echo "swift-test: stopped after ${LIMIT}s. Running: ${STUCK:-?}; last test started in the log: ${LAST:-none}" >&2
fi
kill "$TAIL" 2>/dev/null
wait "$TAIL" 2>/dev/null
exit "$STATUS"
