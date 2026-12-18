#!/usr/bin/env bash
# 用命令行 swiftc 验证 Rust 核心 → UniFFI → Swift 整条链路（不需要 Xcode）。
# 生成的 Swift 绑定放在临时目录，不提交（见 design.md §6）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# 优先用 rustup 的 cargo，让 core/rust-toolchain.toml 生效。本机 PATH 里 Homebrew 的
# rust 排在前面，它不认 rust-toolchain.toml，标准库也按更新的 macOS 版本编译。
for dir in "${CARGO_HOME:-$HOME/.cargo}/bin" "$HOME/.rsvm/current/cargo/bin"; do
  if [[ -x "$dir/rustup" ]]; then PATH="$dir:$PATH"; break; fi
done
CORE="$ROOT/core"
LIB="$CORE/target/debug"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# uniffi-bindgen 用 cargo metadata 找 crate，必须在 workspace 目录里运行
cd "$CORE"
cargo build -q -p daybook-ffi
cargo run -q -p daybook-ffi --bin uniffi-bindgen -- \
  generate --library "$LIB/libdaybook_ffi.dylib" --language swift --out-dir "$OUT"

cp "$ROOT/apps/macos/BindingSmoke/main.swift" "$OUT/"
cd "$OUT"
swiftc -module-name DaybookSmoke \
  -Xcc -fmodule-map-file=daybook_ffiFFI.modulemap -I . \
  daybook_ffi.swift main.swift \
  -L "$LIB" -ldaybook_ffi -o smoke
DYLD_LIBRARY_PATH="$LIB" ./smoke
