#!/usr/bin/env bash
# 契约 fixture 的执行轨迹（N57 起的类型化阶段做语义一致性核对用）。
#
#   scripts/contract-trace.sh /tmp/trace-before   # 类型化前
#   scripts/contract-trace.sh /tmp/trace-after    # 类型化后
#   diff -r /tmp/trace-before /tmp/trace-after    # 逐条相同＝语义没变
#
# 轨迹是 C# 契约重放里每一步的命令 ID、outcome（created_id / unchanged / change 的 revision、
# ids、views、lists）、变更通知和错误码。JSON fixture 本身不动；ID 是随机 UUID，按首次出现
# 顺序换成 id1、id2… 才可比。输出目录必须是空的或不存在，免得混进上一次的残留。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?usage: $0 <empty-or-new-output-dir>}"
mkdir -p "$OUT"
if [[ -n "$(ls -A "$OUT")" ]]; then
  echo "contract-trace: $OUT is not empty; use a fresh directory" >&2
  exit 2
fi
ERRAND_CONTRACT_TRACE="$OUT" "$ROOT/scripts/csharp-binding-smoke.sh"
echo "==> wrote $(find "$OUT" -name '*.trace' | wc -l | tr -d ' ') trace files to $OUT"
