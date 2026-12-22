#!/usr/bin/env bash
# 把 Rust 核心打包成 XCFramework，并生成 Swift 绑定，供 apps/macos 的 Swift 包使用。
#
#   scripts/build-xcframework.sh            # 只编当前机器的架构（开发用，快）
#   scripts/build-xcframework.sh universal  # arm64 + x86_64（发布用）
#
# 产物（不提交，见 .gitignore）：
#   apps/macos/Generated/DaybookFFI.xcframework   静态库 + 头文件 + modulemap
#   apps/macos/Generated/Swift/daybook_ffi.swift  UniFFI 生成的 Swift 代码
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# 优先用 rustup 的 cargo，让 core/rust-toolchain.toml 生效。本机 PATH 里 Homebrew 的
# rust 排在前面，它不认 rust-toolchain.toml，标准库也按更新的 macOS 版本编译。
for dir in "${CARGO_HOME:-$HOME/.cargo}/bin" "$HOME/.rsvm/current/cargo/bin"; do
  if [[ -x "$dir/rustup" ]]; then PATH="$dir:$PATH"; break; fi
done
CORE="$ROOT/core"
GEN="$ROOT/apps/macos/Generated"
MODE="${1:-host}"
PROFILE="${PROFILE:-debug}"
# 与 Package.swift 的 platforms 和 design.md §5 的最低系统一致。不设置时 Rust 和内置的
# SQLite 会按本机系统版本编译，链接时报 "built for newer macOS"，旧系统上可能崩溃。
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-13.0}"
CARGO_FLAGS=()
[[ "$PROFILE" == "release" ]] && CARGO_FLAGS+=(--release)

case "$MODE" in
  host) TARGETS=("$(rustc -vV | sed -n 's/^host: //p')") ;;
  universal) TARGETS=(aarch64-apple-darwin x86_64-apple-darwin) ;;
  *) echo "usage: $0 [host|universal]" >&2; exit 2 ;;
esac

# uniffi-bindgen 用 cargo metadata 找 crate，必须在 workspace 目录里运行
cd "$CORE"
if [[ "$PROFILE" == "release" ]]; then
  # release 下宿主机的过程宏（serde_derive、thiserror-impl…）如果带着 MACOSX_DEPLOYMENT_TARGET 编，
  # 当前 Xcode 的 ld 产出的 dylib 无法 dlopen（mis-aligned LINKEDIT string pool）。先不带它编一遍
  # 宿主依赖，下面的 --target 构建会复用这些过程宏；目标库本身仍按 13.0 编。
  env -u MACOSX_DEPLOYMENT_TARGET cargo build -q -p daybook-ffi --release
fi
LIBS=()
for target in "${TARGETS[@]}"; do
  cargo build -q -p daybook-ffi --target "$target" "${CARGO_FLAGS[@]}"
  LIBS+=("$CORE/target/$target/$PROFILE/libdaybook_ffi.a")
done

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/headers" "$STAGE/swift"

cargo run -q -p daybook-ffi --bin uniffi-bindgen -- generate \
  --library "${LIBS[0]}" --language swift --out-dir "$STAGE/swift"

# XCFramework 里的 modulemap 必须叫 module.modulemap，模块名与 Swift 代码里的 import 一致
cp "$STAGE/swift/daybook_ffiFFI.h" "$STAGE/headers/"
cat > "$STAGE/headers/module.modulemap" <<'EOF'
module daybook_ffiFFI {
    header "daybook_ffiFFI.h"
    export *
}
EOF

lipo -create "${LIBS[@]}" -output "$STAGE/libdaybook_ffi.a"

xcodebuild -create-xcframework \
  -library "$STAGE/libdaybook_ffi.a" -headers "$STAGE/headers" \
  -output "$STAGE/DaybookFFI.xcframework" >/dev/null
cp "$STAGE/swift/daybook_ffi.swift" "$STAGE/DaybookFFI.swift"

# K5：产物没变就不动 Generated 里的文件。swift build 按头文件的修改时间判断要不要重编，换一遍文件
# 就会把所有模块重编一遍（约 15 秒）。debug 和 release 各留一份（app-smoke 编 release，swift test 用 debug）：
# 切回来时按原来的修改时间恢复，SwiftPM 各配置自己的构建记录认得它，不再重编。
CACHE="$GEN/.cache/$PROFILE-$MODE"
if ! [[ -d "$CACHE" ]] || ! diff -rq "$STAGE/DaybookFFI.xcframework" "$CACHE/DaybookFFI.xcframework" >/dev/null 2>&1 \
  || ! cmp -s "$STAGE/DaybookFFI.swift" "$CACHE/DaybookFFI.swift"; then
  rm -rf "$CACHE"
  mkdir -p "$CACHE"
  mv "$STAGE/DaybookFFI.xcframework" "$STAGE/DaybookFFI.swift" "$CACHE/"
fi
if [[ -d "$GEN/DaybookFFI.xcframework" ]] && diff -rq "$CACHE/DaybookFFI.xcframework" "$GEN/DaybookFFI.xcframework" >/dev/null \
  && cmp -s "$CACHE/DaybookFFI.swift" "$GEN/Swift/daybook_ffi.swift"; then
  echo "up to date $GEN/DaybookFFI.xcframework (${TARGETS[*]}, $PROFILE)"
  exit 0
fi
rm -rf "$GEN/DaybookFFI.xcframework" "$GEN/Swift"
mkdir -p "$GEN/Swift"
cp -Rp "$CACHE/DaybookFFI.xcframework" "$GEN/"
cp -p "$CACHE/DaybookFFI.swift" "$GEN/Swift/daybook_ffi.swift"

echo "built $GEN/DaybookFFI.xcframework (${TARGETS[*]}, $PROFILE)"
