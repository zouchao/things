#!/usr/bin/env python3
"""列出 zh-Hans.json / en.json 里没有代码读取的文案键（K5）。

  scripts/unused-l10n-keys.py          # 打印没用到的键，有则退出码 1
  scripts/unused-l10n-keys.py --check  # 同上，并检查两种语言的键一致

键被读取的方式：Swift 源码里的字面量 "key"；命令目录 catalog.json；
以及拼出来的键："prefix.\\(x)" 或 "prefix." + x（以这个前缀开头的键都算用到了），
"\\(base)_suffix"（源码里出现的字面量 base 加上这个后缀也算）。
"""
import json
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "apps", "macos")
LOC = os.path.join(ROOT, "Sources", "DaybookCommands", "Localization")
CATALOG = os.path.join(ROOT, "Sources", "DaybookCommands", "Catalog", "catalog.json")


def swift_sources():
    for top in ("Sources", "Tests"):
        for root, _, files in os.walk(os.path.join(ROOT, top)):
            for name in files:
                if name.endswith(".swift"):
                    with open(os.path.join(root, name), encoding="utf-8") as f:
                        yield f.read()


def main():
    en = json.load(open(os.path.join(LOC, "en.json"), encoding="utf-8"))
    zh = json.load(open(os.path.join(LOC, "zh-Hans.json"), encoding="utf-8"))
    src = "\n".join(swift_sources())
    catalog = open(CATALOG, encoding="utf-8").read()
    prefixes = set(re.findall(r'"([a-z_][a-z_0-9.]*)\\\(', src))
    prefixes |= set(re.findall(r'"([a-z_][a-z_0-9.]*)"\s*\+', src))
    suffixes = set(re.findall(r'"\\\([A-Za-z_.]+\)([a-z_.]+)"', src))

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
