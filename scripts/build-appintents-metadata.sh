#!/usr/bin/env bash
# N41：把 AppIntents 的元数据放进 Errand.app，快捷指令和 Siri 才看得见这些动作。
#
#   scripts/build-appintents-metadata.sh <Errand.app> <debug|release>
#
# SwiftPM 已经替每个源文件生成 *.swiftconstvalues（编译期的常量），但不跑 Xcode 的
# appintentsmetadataprocessor；没有它产出的 Contents/Resources/Metadata.appintents，
# 快捷指令里一个动作都不会出现。这里补上这一步，另外把 intent.* 文案写成
# en.lproj / zh-Hans.lproj 的 Localizable.strings（动作标题、参数名走 LocalizedStringResource，
# 系统按 bundle 的本地化查表；Siri 短语两种语言都写在 phrases 里，不用短语表）。
set -euo pipefail

APP="${1:?usage: build-appintents-metadata.sh <Errand.app> <debug|release>}"
CONFIG="${2:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="$ROOT/apps/macos"
MODULE=ErrandIntents

if [[ "${ERRAND_SKIP_APPINTENTS:-0}" == 1 ]]; then
  echo "appintents: skipped (ERRAND_SKIP_APPINTENTS=1); Shortcuts will not see Errand's actions" >&2
  exit 0
fi

DEV="$(xcode-select -p)"
TOOLCHAIN="$DEV/Toolchains/XcodeDefault.xctoolchain/usr"
PROCESSOR="$TOOLCHAIN/bin/appintentsmetadataprocessor"
if [[ ! -x "$PROCESSOR" ]]; then
  echo "appintents: $PROCESSOR is missing (need Xcode, not just the Command Line Tools)." >&2
  echo "          Set ERRAND_SKIP_APPINTENTS=1 to build without Shortcuts support." >&2
  exit 1
fi
SDK="$(xcrun --show-sdk-path)"
XCODE_VERSION="$(xcodebuild -version | awk '/^Build version/ {print $3}')"

case "$CONFIG" in
  release) OBJ=Release ;;
  debug) OBJ=Debug ;;
  *) OBJ="$CONFIG" ;;
esac
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ls "$PKG/Sources/$MODULE"/*.swift > "$WORK/sources.txt"
find "$PKG/.build" -path "*/Errand.build/$OBJ/$MODULE-t.build/*" -name '*.swiftconstvalues' \
  | sort > "$WORK/consts.txt"
if [[ ! -s "$WORK/consts.txt" ]]; then
  # 目录名随 SwiftPM 版本变过：退回按模块名找。
  find "$PKG/.build" -path "*$MODULE-t.build*" -name '*.swiftconstvalues' | sort > "$WORK/consts.txt"
fi
if [[ ! -s "$WORK/consts.txt" ]]; then
  echo "appintents: no const values for $MODULE; run swift build -c $CONFIG first" >&2
  exit 1
fi

"$PROCESSOR" --output "$APP/Contents/Resources" \
  --toolchain-dir "$TOOLCHAIN" --module-name "$MODULE" --sdk-root "$SDK" \
  --xcode-version "${XCODE_VERSION:-unknown}" --platform-family macOS \
  --deployment-target 13.0 --target-triple "$(uname -m)-apple-macosx13.0" \
  --source-file-list "$WORK/sources.txt" --swift-const-vals-list "$WORK/consts.txt" \
  --no-app-shortcuts-localization

# 动作标题、参数名、枚举值的文案：Localization/*.json 里 intent.* 那些键。
python3 -I - "$PKG/Sources/ErrandCommands/Localization" "$APP/Contents/Resources" <<'PY'
import json, os, sys
loc, resources = sys.argv[1], sys.argv[2]
def escape(text):
    return text.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n')
for tag in ('en', 'zh-Hans'):
    table = json.load(open(os.path.join(loc, tag + '.json'), encoding='utf-8'))
    keys = sorted(k for k in table if k.startswith('intent.'))
    out = os.path.join(resources, tag + '.lproj')
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, 'Localizable.strings'), 'w', encoding='utf-8') as f:
        f.write('/* Errand 的快捷指令动作（N41）。由 scripts/build-appintents-metadata.sh 生成。 */\n')
        for key in keys:
            f.write('"%s" = "%s";\n' % (escape(key), escape(table[key])))
    print('appintents: %s.lproj/Localizable.strings (%d keys)' % (tag, len(keys)))
PY

plutil -lint -s "$APP/Contents/Resources/en.lproj/Localizable.strings"
plutil -lint -s "$APP/Contents/Resources/zh-Hans.lproj/Localizable.strings"
python3 -I - "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata" <<'PY'
import json, subprocess, sys
raw = subprocess.run(['plutil', '-convert', 'json', '-o', '-', sys.argv[1]],
                     capture_output=True, check=True).stdout
data = json.loads(raw)
print('appintents: %d actions, %d entities, %d shortcuts'
      % (len(data.get('actions', {})), len(data.get('entities', {})), len(data.get('autoShortcuts', []))))
PY
