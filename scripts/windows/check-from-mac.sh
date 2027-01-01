#!/usr/bin/env bash
# 在 Mac 上给 Windows 两个目标做类型检查（只 check，不链接、不运行）。
#
#   scripts/windows/check-from-mac.sh
#
# 直接 `cargo check --target x86_64-pc-windows-msvc` 会停在 libsqlite3-sys：它的构建脚本要用 MSVC 的头文件
# 编译 sqlite3.c，Mac 上没有。下面两个变量让它跳过 C 编译、用自带的绑定；真正的编译在 Windows 上做。
set -euo pipefail
cd "$(dirname "$0")/../../core"
# 优先用 rustup 的 cargo，让 rust-toolchain.toml 生效（同 csharp-binding-smoke.sh）。
for dir in "${CARGO_HOME:-$HOME/.cargo}/bin" "$HOME/.rsvm/current/cargo/bin"; do
  if [[ -x "$dir/rustup" ]]; then PATH="$dir:$PATH"; break; fi
done
export LIBSQLITE3_SYS_USE_PKG_CONFIG=1 SQLITE3_LIB_DIR=/nonexistent
for target in x86_64-pc-windows-msvc aarch64-pc-windows-msvc; do
  echo "==> cargo check --workspace --target $target --all-targets"
  cargo check --workspace --target "$target" --all-targets
done
