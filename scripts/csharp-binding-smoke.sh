#!/usr/bin/env bash
# 在 macOS（或 Linux）上用 .NET 验证 Rust 核心 → UniFFI → C# 整条链路（不需要 Windows）。
#
#   scripts/csharp-binding-smoke.sh
#
# 1. cargo build 核心动态库 libdaybook_ffi
# 2. 用 uniffi-bindgen-cs 生成 C# 绑定到 apps/windows/Generated/（不提交）
#    生成器按版本装在 apps/windows/.tools/（项目内，不全局安装）
# 3. 跑控制台冒烟 BindingSmoke，再 dotnet test 跑契约重放、错误、回调、释放
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# 优先用 rustup 的 cargo，让 core/rust-toolchain.toml 生效。本机 PATH 里 Homebrew 的
# rust 排在前面，它不认 rust-toolchain.toml，标准库也按更新的 macOS 版本编译。
for dir in "${CARGO_HOME:-$HOME/.cargo}/bin" "$HOME/.rsvm/current/cargo/bin"; do
  if [[ -x "$dir/rustup" ]]; then PATH="$dir:$PATH"; break; fi
done
CORE="$ROOT/core"
WIN="$ROOT/apps/windows"
LIB="$CORE/target/debug"
# 生成器的 uniffi 版本必须和 core/daybook-ffi 的 uniffi 同属 0.31.x（同一套 FFI 契约），
# 升级 daybook-ffi 的 uniffi 时要一起换成对应的 uniffi-bindgen-cs 标签。
BINDGEN_CS_TAG="v0.11.1+v0.31.0"
TOOLS="$WIN/.tools"
BINDGEN_CS="$TOOLS/bin/uniffi-bindgen-cs"

if [[ ! -x "$BINDGEN_CS" ]] || [[ "$("$BINDGEN_CS" --version)" != *"${BINDGEN_CS_TAG#v}"* ]]; then
  echo "==> installing uniffi-bindgen-cs $BINDGEN_CS_TAG into $TOOLS"
  cargo install -q --locked --force --root "$TOOLS" \
    --git https://github.com/NordSecurity/uniffi-bindgen-cs --tag "$BINDGEN_CS_TAG" uniffi-bindgen-cs
fi

echo "==> cargo build -p daybook-ffi"
(cd "$CORE" && cargo build -q -p daybook-ffi)

case "$(uname -s)" in
  Darwin) DYLIB="$LIB/libdaybook_ffi.dylib" ;;
  *) DYLIB="$LIB/libdaybook_ffi.so" ;;
esac

echo "==> generating C# bindings"
rm -rf "$WIN/Generated"
mkdir -p "$WIN/Generated"
# 生成器用 cargo metadata 找 crate，必须在 workspace 目录里运行；
# CSharpier 没装时只打一条格式化警告，不影响生成结果
(cd "$CORE" && "$BINDGEN_CS" --library "$DYLIB" --config "$WIN/uniffi.toml" \
  --out-dir "$WIN/Generated" 2>&1 | grep -v CSharpier || true)
test -s "$WIN/Generated/daybook_ffi.cs"

cd "$WIN"
echo "==> dotnet run BindingSmoke"
dotnet run --project BindingSmoke -p:DaybookNativeDir="$LIB/"

echo "==> dotnet test"
dotnet test Daybook.Core.Tests -p:DaybookNativeDir="$LIB/" \
  --logger "console;verbosity=normal"
