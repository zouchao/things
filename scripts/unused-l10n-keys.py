#!/usr/bin/env python3
"""列出 zh-Hans.json / en.json 里没有代码读取的文案键（K5）。

  scripts/unused-l10n-keys.py          # 打印没用到的键，有则退出码 1
  scripts/unused-l10n-keys.py --check  # 同上，并检查两种语言的键一致

文案两端共用一份，Mac（apps/macos 的 .swift）或 Windows（apps/windows 的 .cs）任一端用到就算用到。

键被读取的方式：源码里的字面量 "key"；命令目录 catalog.json；
以及拼出来的键："prefix.\\(x)"（C# 是 $"prefix.{x}"）或 "prefix." + x（以这个前缀开头的键都算用到了；C# 的前缀要带点，
$"t{x}" 这种不算），
"\\(base)_suffix"（C# 是 $"{base}_suffix"；源码里出现的字面量 base 加上这个后缀也算）。
"""
import json
import os
import re
import sys

APPS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "apps")
ROOT = os.path.join(APPS, "macos")
WINDOWS = os.path.join(APPS, "windows")
LOC = os.path.join(ROOT, "Sources", "ErrandCommands", "Localization")
CATALOG = os.path.join(ROOT, "Sources", "ErrandCommands", "Catalog", "catalog.json")


def sources(top, extension, skip=()):
    for root, dirs, files in os.walk(top):
        dirs[:] = [d for d in dirs if d not in skip]
        for name in files:
            path = os.path.join(root, name)
            # Sources/ErrandCore/errand_ffi.swift 链到生成的绑定，没跑过构建脚本的工作区里是断的；里面没有文案键
            if name.endswith(extension) and os.path.exists(path):
                with open(path, encoding="utf-8") as f:
                    yield f.read()


def main():
    en = json.load(open(os.path.join(LOC, "en.json"), encoding="utf-8"))
    zh = json.load(open(os.path.join(LOC, "zh-Hans.json"), encoding="utf-8"))
    swift = "\n".join(text for top in ("Sources", "Tests") for text in sources(os.path.join(ROOT, top), ".swift"))
    csharp = "\n".join(sources(WINDOWS, ".cs", skip=("bin", "obj", "Generated", ".tools")))
    src = swift + "\n" + csharp
    catalog = open(CATALOG, encoding="utf-8").read()
    prefixes = set(re.findall(r'"([a-z_][a-z_0-9.]*)\\\(', swift))
    prefixes |= set(re.findall(r'\$"([a-z_][a-z_0-9]*\.[a-z_0-9.]*)\{', csharp))
    prefixes |= set(re.findall(r'"([a-z_][a-z_0-9.]*)"\s*\+', src))
    suffixes = set(re.findall(r'"\\\([A-Za-z_.]+\)([a-z_.]+)"', swift))
    suffixes |= set(re.findall(r'\$"\{[A-Za-z_.]+\}([a-z_.]+)"', csharp))

    def used(key):
        if f'"{key}"' in src or f'"{key}"' in catalog or any(key.startswith(p) for p in prefixes):
            return True
        return any(key.endswith(s) and f'"{key[: -len(s)]}"' in src for s in suffixes)

    unused = sorted(k for k in en if not used(k))
    for key in unused:
        print(key)
    status = 1 if unused else 0
    if "--check" in sys.argv and set(en) != set(zh):
        print("only in en:", sorted(set(en) - set(zh)), file=sys.stderr)
        print("only in zh-Hans:", sorted(set(zh) - set(en)), file=sys.stderr)
        status = 1
    sys.exit(status)


if __name__ == "__main__":
    main()
