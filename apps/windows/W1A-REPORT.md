# W1a 报告：C# 命令层（Localizer、命令目录、Windows 键位、按键分派）

基 `main` 6d08fae。新建 `Errand.App`（net11.0 类库，不引用 WinUI / Windows SDK）和 `Errand.App.Tests`。

## 结论

- 范围内的移植全部完成，`Errand.App.Tests` **78 通过 0 失败**（67 个测试方法）。全程在 Mac 上跑，没有在 Windows 上跑过。
- 与 Mac 的一致性直接跟 Swift 原实现的输出比对：71 条命令 × 8 种焦点的分派结果、133 条命令 × 62 种上下文的可用条件、BMP 全部字符的折叠。唯一的分派差异来自 §7 让两条命令共用 Ctrl+Alt+↑/↓。
- `scripts/csharp-binding-smoke.sh` 通过，`Errand.Core.Tests` 99 通过 0 失败。未用文案键仍为零。
- 变异 30 处，30 杀。
- 有 5 件事要定，见「[要你定的](#要你定的)」。

## 移植对照

| Swift（`apps/macos/Sources/ErrandCommands/`） | C#（`apps/windows/Errand.App/Commands/`） | 说明 |
|---|---|---|
| `Localizer.swift`：`Localizer`、`QuickJumpKeys` | `Localizer.cs`：同名 | `Localization/*.json` 链接成嵌入资源，不复制 |
| `CommandCatalog.swift`：`CommandScope`、`CommandSpec`、`CommandCatalog` | `CommandCatalog.cs`：同名 | 读 `core/fixtures/commands/catalog.json`；Mac 的 `Catalog/` 是指向它的符号链接，Windows 的 git 默认不还原符号链接，所以直接指向源文件 |
| `TextMatch.swift`：`TextMatch` | `TextMatch.cs`：同名 | .NET 没有 Foundation 的那套变换，按 Swift 的实际输出重写 |
| `KeyDispatcher.swift`：`ListKind`、`PopoverKind`、`FocusContext`、`RepeatUnavailable`、`DisabledReason`、`DispatchResult`、`KeyDispatcher` | `KeyDispatcher.cs`：同名 | |
| `KeyDispatcher.swift`：`KeyPress`；`MacKeymap.swift`：`Key`、`Modifiers`、`KeyChord` | `KeyPress.cs`：同名 | 修饰键为 Ctrl / Alt / Shift / Win；多一个 `Backspace` 键 |
| `MacKeymap.swift`：`KeyBinding`、`MacKeymap` | `WindowsKeymap.cs`：`KeyBinding`、`WindowsKeymap` | |
| `ShortcutHelp.swift`：`ShortcutHelp`、`BottomToolbar` | `ShortcutHelp.cs`：同名 | |
| `CommandMenu.swift`：`CommandMenuBuilder`；`MarkdownCommands.swift` 的菜单分组 | `CommandMenu.cs`：`CommandMenuBuilder`、`MenuItem` | 只产出结构，MenuFlyout 由外壳照着建。没有「隐藏」（⌘H），Windows 没有对应操作 |
| `CommandMenu.swift`：`CommandRouter`；`MarkdownCommands.swift`：`TextShortcutHandling` | `CommandRouter.cs`：`CommandRouter`、`ITextShortcutHandling` | 去掉 NSEvent 监听、窗口归属和文本标准动作转发 |

没有移植：

- NSEvent 转换、`InputMethodState`、`ErrandMainMenu`：依赖 AppKit，对应物留到 A2w。
- Markdown 与「在文本中查找」的键位：§7 没有给 Windows 键位。
- `UsageGuide.swift`：不在本任务范围。
- `MacKeymap.commandID(for:)`（只取第一条命令）：只有快速添加面板在用，移植那个面板时用 `CommandIds(...)` 取第一个即可。

## Windows 键位

`WindowsKeymap` 有 73 条绑定，其余 60 条命令都在 `UnboundByDesign` 里写明原因。整列由 `WindowsDefaultsMatchUIDesignTable` 钉住。

### 与 Mac 键位机械换算后不同的 16 条

机械换算指 ⌘/⌃ → Ctrl、⌥ → Alt、⌫ → Delete。`DifferencesFromTheMacKeymapAreExactlyTheDocumentedOnes` 保证不多不少正好这些。

| 命令 | Mac | Windows | 原因 |
|---|---|---|---|
| 重做 | ⇧⌘Z | Ctrl+Y | §7 |
| 截止日期 ±1 天 | ⌃. / ⌃, | Ctrl+Alt+. / Ctrl+Alt+, | 避开中文输入法的标点切换 |
| 截止日期 ±1 周 | ⌃⇧. / ⌃⇧, | Ctrl+Alt+Shift+. / , | 同上 |
| 进入 / 返回 | ⌘→ / ⌘← | Alt+→ / Alt+← | §7 |
| 侧边栏上一项 / 下一项 | ⌃⌥⌘↑ / ↓ | Ctrl+Alt+↑ / ↓ | §7，与移到顶部 / 底部共用 |
| 快速添加（全局） | 首次启用时录制 | Alt+Shift+Space | §7 |
| 快速添加并自动填充（全局） | ⌃⌥Space | Alt+Shift+A | §7 |
| 标签窗口 | ⌃⌘T | Ctrl+Alt+T | §7 |
| 新窗口 | ⌃⌘N | Ctrl+Shift+W | §7 |
| 显示 / 隐藏工具栏 | ⌥⌘T | Ctrl+Alt+B | §7，Ctrl+Alt+T 已给标签窗口 |
| 设置 | ⌘, | Ctrl+Shift+, | 避开中文输入法 |
| 打印 | ⌘P | 无 | §7 是「—」，只在文件菜单里 |

### 表里缺的，我的取法

| 项 | 取法 |
|---|---|
| 在新窗口打开项目（Mac ⌘↩，§7 没有这一行） | Ctrl+Enter，只在列表层；文本框里仍是保存并关闭 |
| 去掉全部标签（Mac ⌃⌫，§7 没有这一行） | Ctrl+Delete，只在列表层；文本框里仍是删字 |
| 列表里的 Backspace | 不绑定。§7 只写了 Delete |
| 文本框自己的键 | 在 Mac 那套之外加 Ctrl+Y；按词删除是 Ctrl+Backspace 和 Ctrl+Delete |

### Alt 的处理

Mac 的分派用「带 ⌘ 或 ⌃」判断一个组合是不是快捷键。§7 把其中一部分换成了 Alt，所以 Windows 上 **Alt+字符、Alt+←/→** 也算快捷键，Alt+↑/↓ 仍按 ⌥ 处理。这样弹窗开着时 Alt+← 仍能返回，标签快捷键 Alt+字母也不会被当成打字。

标签快捷键（`CommandRouter.Unclaimed`）：Alt+键开关标签，Ctrl+Alt+键筛选标签。

## 要你定的

1. **标签筛选和 5 个命令抢 Ctrl+Alt+字母。** Ctrl+Alt+N / K / V / T / B 已是新建项目、取消、移到这里、标签窗口、工具栏。快捷键设成这几个字母的标签，在 Windows 上筛选不了，按下去执行的是命令。Mac 的 ⌃⌥ 没有这个问题。可以给标签设快捷键时提示冲突，或给筛选换一组键。
2. **AltGr 会误触发命令。** Windows 把 AltGr 报成 Ctrl+Alt，在波兰语等布局里打字（如 AltGr+N）会触发「新建项目」。A2w 转换按键时要区分 AltGr。
3. **5 条共用文案写着 Mac 的键位或 Dock。** `disabled.nothing_copied`、`window.new_button.tooltip`、`settings.hotkey.needs_modifier`、`settings.hotkey.note`、`settings.status_item.note`。本任务不许改 `apps/macos`，所以没动；Windows 界面用到之前要改成不带键位，或加 Windows 版本的键。
4. **Markdown 格式和文本内查找没有 Windows 键位。** 菜单里有这些项，暂时不显示键位。
5. **§7 的表要不要补上「在新窗口打开」和「去掉全部标签」两行。** 我没有改文档。

另外给 A2w：.NET 只给一种系统界面语言，要用 Windows 的首选语言列表，由外壳读了传给 `Localizer`。

## TextMatch 的一致程度

- BMP 每个字符的折叠结果与 Swift 相同（`mac-fold.tsv`）。
- 39 组标题和查询的折叠与匹配结果与 Swift 相同（`mac-match.tsv`），包括组合记号、假名浊点、emoji、韩文、天城文。
- 另跑了 40000 组随机串（没有放进测试）：**匹配结果在折叠一致的 35000 组里全部相同**；5000 组折叠结果不同，没有比较匹配。去掉不成立的组合（如拉丁字母接天城文元音、记号开头）后剩 21467 组，其中 377 组折叠不同，都是字母、数字、标点或空格后面紧跟肤色修饰符或变体选择符，正常标题里很少见。

## 测试对照

Swift 的 `ErrandCommandsTests` 共 46 条，43 条有对应，3 条依赖 AppKit 留到 A2w；另译了 `ExternalPagesWiringTests` 里的折叠那条。C# 测试名去掉了 `test` 前缀，下表只列名字有变化或内容有出入的。

| Swift | C# | 出入 |
|---|---|---|
| `LocalizerTests`（5 条） | `LocalizerTests` 同名 | |
| `CatalogConsistencyTests`（11 条）、`BottomToolbarTests`（2 条） | 同名 | 菜单测试比对显示的键位文字，不是 `keyEquivalent` |
| `testMacDefaultsMatchUIDesignTable` | `WindowsDefaultsMatchUIDesignTable` | Mac 抽查，这里整列都查 |
| `KeyDispatcherTests`（16 条） | 同名 | 只换修饰键和 §7 不同的键位 |
| `testCommandCCopiesTheListSelection…` | `CtrlCCopiesTheListSelection…` | |
| `testPrintWorksFromAnyFocus…` | `PrintWorksFromAnyFocus…` | 没有键位，改查菜单的可用条件 |
| `testUnclaimedControlChordGoesToTheTagShortcutHandler` | `CommandRouterTests.UnclaimedAltChordGoesToTheTagShortcutHandler` | ⌃ → Alt，⌃⌥ → Ctrl+Alt |
| `TagShortcutRoutingTests` 其余 3 条 | `CommandRouterTests` 同名 | |
| `InputMethodTests` 里组字的 3 条 | `CommandRouterTests` 同名 | 组字状态由测试直接给出，没有真实输入法 |
| `testMarkdownKeysGoToTheFocusedNoteFirst…` | `CommandRouterTests` 同名 | |
| `testEditMenuHasFindInTextAndTheMarkdownSubmenuWithThingsKeys` | `EditMenuHasFindInTextAndTheMarkdownSubmenu` | 只查结构和译文，没有键位 |
| `testTheFilterFoldsExactlyLikeQuickFind` | `TextMatchTests` 的两条 Theory | 期望值来自 Swift |
| `testMarkedTextIsDetectedThroughNSTextInputClient` | 无，留到 A2w | NSTextView |
| `testMainMenuRoutesKeyEquivalentsThroughTheDispatcher` | 无，留到 A2w | NSMenu |
| `testKeyPressFromEventRestoresUnshiftedPunctuation` | 无，留到 A2w | NSEvent |

C# 新增的主要测试：`MacParityTests`（与 Swift 输出逐条比对）、键位差异清单、系统保留组合没有被绑定、全局键不与应用内的键冲突、Win 组合不算输入、菜单形状。

对照基准在 `Errand.App.Tests/Fixtures/*.tsv`，由同目录的 `dump-mac-commands.swift` 生成。**Mac 的命令、分派或目录改了之后，`MacParityTests` 可能变红，按那个文件头里的命令重跑即可。**

## unused-l10n-keys.py

现在同时扫 `apps/windows/**/*.cs`，认 C# 的 `$"prefix.{x}"` 和 `$"{base}_suffix"`。在临时目录里验证过：只有 C# 用到的键算用到，两端都没用的键会报出来。真实仓库结果：零未用键，两种语言的键一致。

顺带修了一处：没跑过 `build-xcframework.sh` 的工作区里，`Sources/ErrandCore/errand_ffi.swift` 是断开的符号链接，原脚本会直接报错退出；现在跳过。

## 变异

在 `/tmp` 的副本里跑，工作区没有残留。30 处全部被杀：

| 部分 | 处数 | 例子 |
|---|---|---|
| 回退链与查文案 | 6 | 末尾不补英文、TW 推成 Hans、整表回退 |
| 分派层次 | 9 | 去掉组字层、弹窗不遮列表、窗口层先于列表 |
| 打字与可用条件 | 3 | 不排除私用区字符、去掉批量判断 |
| 快捷键判断与键位 | 5 | Alt+字符不算快捷键、重做改成 Ctrl+Shift+Z |
| 折叠 | 2 | 不按字素边界匹配 |
| 路由与菜单 | 5 | 组字时也先问备注、菜单点击不查可用条件 |

## 复现

```sh
cd apps/windows
dotnet test Errand.App.Tests          # 78
../../scripts/csharp-binding-smoke.sh # Errand.Core.Tests 99
../../scripts/unused-l10n-keys.py --check
```
