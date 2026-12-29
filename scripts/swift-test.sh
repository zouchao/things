#!/usr/bin/env bash
# 跑 macOS 端的全部测试，整轮有时间上限（K5）：某个测试卡住时不会一直等下去，而是停掉并说出是哪一个。
#
#   scripts/swift-test.sh                         # 先 build-xcframework（核心没变时什么都不换），再跑测试
#   scripts/swift-test.sh --filter CardLayoutTests # 带参数时照旧：原样交给一次 serial 的 swift test
#   SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh  # 上限，秒；默认 600（整轮两分钟出头）
#   SWIFT_TEST_SERIAL=1 scripts/swift-test.sh     # 回到 N54 之前的一趟串行（日志里每个用例都有 started/passed/skipped）
#   SWIFT_TEST_WORKERS=10 scripts/swift-test.sh   # 并行度，默认 8
#
# 不带参数时（N54）：先 `swift test --parallel`，再串行补跑 SERIAL_ONLY 里那些本质上不能并行的用例。
# 并行把整轮从约 300s 压到约 130s。代价：SwiftPM 的并行输出只印失败用例的详情，
# **跳过的用例不再按名字出现在日志里**（串行那趟仍然有）。要逐个用例的日志就用 SWIFT_TEST_SERIAL=1。
#
# 完整日志在 apps/macos/.build/swift-test.log。
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIMIT="${SWIFT_TEST_TIMEOUT:-600}"
# 这些用例依赖同一个进程里先跑过的兄弟用例（不是并行竞争，单独串行跑也红），所以不进并行那趟：
# MultiTagFilterTests.testTheMoreMenuOffersACommandItemThatAddsToTheFilter 要 ⌘ 那一项真的发出 action，
# 而这需要同类的 testCommandClickingTwoTags… 先把窗口立起来。整类一起串行补跑（15 个用例，约 1.2s）。
SERIAL_ONLY='ErrandAppTests.MultiTagFilterTests'
# 并行度：默认的 15（= 逻辑核数）会把机器占满，量位置的用例会在动画没到位时被断言看到
# （N54 实测：15 个 worker 三遍里有一遍 CardDateFieldTests 在嵌套宿主里 32.0 vs 24.0 偶发红）。
# 8 留出余量，实测两遍全绿；10 也两遍全绿但更快一点，8 更保守。
WORKERS="${SWIFT_TEST_WORKERS:-8}"
"$ROOT/scripts/build-xcframework.sh" || exit
cd "$ROOT/apps/macos"
mkdir -p .build
LOG=.build/swift-test.log
: > "$LOG"

/usr/bin/tail -n +1 -f "$LOG" &
TAIL=$!

# 子孙进程：swift test 把 xctest 放在自己的进程组里，按进程组杀不到。
descendants() { local c; for c in $(pgrep -P "$1"); do descendants "$c"; echo "$c"; done; }

# 整轮共用一个截止时刻：两趟加起来也不能超过 LIMIT。
DEADLINE=$(( $(date +%s) + LIMIT ))
run_pass() {
  swift test "$@" >> "$LOG" 2>&1 &
  local PID=$! STATUS=
  while (( $(date +%s) < DEADLINE )); do
    if ! kill -0 "$PID" 2>/dev/null; then wait "$PID"; STATUS=$?; break; fi
    sleep 1
  done
  if [[ -z "$STATUS" ]]; then
    # 正在跑的 xctest 的参数里有当前的测试（swift test 的输出有缓冲，日志里不一定有最后一个 started）。
    local STUCK LAST
    STUCK="$(for p in $(descendants "$PID"); do ps -o command= -p "$p"; done | grep -o -- '-XCTest [^ ]*' | head -1)"
    LAST="$(grep -E "^Test Case '.*' started" "$LOG" | tail -1)"
    # 并行那趟不印 started，进度行是「[N/M] Testing <target>.<class>/<test>」。
    [[ -n "$LAST" ]] || LAST="$(grep -E '^\[[0-9]+/[0-9]+\] Testing ' "$LOG" | tail -1)"
    kill -TERM $(descendants "$PID") "$PID" 2>/dev/null
    sleep 2
    kill -KILL $(descendants "$PID") "$PID" 2>/dev/null
    STATUS=124
    echo "swift-test: stopped after ${LIMIT}s. Running: ${STUCK:-?}; last test started in the log: ${LAST:-none}" >&2
  fi
  return "$STATUS"
}

if [[ $# -gt 0 || -n "${SWIFT_TEST_SERIAL:-}" ]]; then
  run_pass "$@"
  STATUS=$?
else
  run_pass --parallel --num-workers "$WORKERS" --skip "$SERIAL_ONLY"
  STATUS=$?
  # 并行那趟绿了才补串行那趟；红了先把失败交出去。
  if [[ "$STATUS" -eq 0 ]]; then
    echo "==> serial remainder: $SERIAL_ONLY" >> "$LOG"
    run_pass --filter "$SERIAL_ONLY"
    STATUS=$?
  fi
fi
kill "$TAIL" 2>/dev/null
wait "$TAIL" 2>/dev/null
exit "$STATUS"
