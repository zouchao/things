# N35 报告：打印（文件 › 打印…，⌘P）

分支 `w-n35`，从 main `bb0041a` 开出。没有推送，也没有合进 main。

## 结果

⌘P 打开打印窗口：左边预览，右边选范围、备注、字号，点「打印…」出现系统的打印面板。列表、项目、领域、标签页和搜索结果都能打印。

**没有试过的**：系统打印面板本身，和真的打印机。任务书不让测试出现面板、送到打印机，所以测试都是存成 PDF 再读回来。合并后请手动按一次 ⌘P，走到系统面板，用左下角的 PDF 菜单存一份。

## Things 怎么做（2026-12-27 用 curl 取，网站地图里 260 页全部搜过）

| | Things | Errand |
|---|---|---|
| 入口 | File › Print | 文件 › 打印…，⌘P（快捷键是任务书给的，Things 的快捷键文章里没有） |
| 打印窗口 | 有：预览在左边，再到系统面板；存完 PDF 自己关 | 照着做 |
| 范围 | Entire List / 选中的项 | 照着做 |
| 备注 | Full，或最多 8 行 | 照着做，另有「不打印」 |
| 字号 | 可以改 | 小、中、大 |
| 内容 | 备注、标签、项目备注、清单、计划的分组标题；标签只印自己的 | 照着做 |
| 页眉、页脚 | 有，页顶有日期；别的没有说明 | 日期、列表名、页码 |
| 搜索结果 | 能打印 | 能 |
| 页面设置 | 没有提到 | 没有做 |
| 哪些列表不能打印 | 没有一页提到 | **自己定的**：列表是空的时置灰 |

来源：支持文章 2982272、2803566、2785159，2008 年的博客「Things 0.9.1」，Mac 发布说明。原文在 `docs/things-reference/README.md` 的 Print 一节。

**没有找到打印窗口或纸面的图片**，所以纸上的样子是 Errand 自己的，照着屏幕上的列表排。

## 纸上有什么

- 第一页：列表的图标和名字；项目还有 When、截止日、标签、备注。
- 每一行：复选框（项目是饼，笔记是纸），日期块、⭐、🌙、重复标记，标题，标签，提醒，截止日；下面是所属的项目、备注、清单。
- 截止日写日期，不写「还剩 N 天」。
- 每页右上角是日期，页底是「第 1 页，共 2 页」，从第二页起左上角是列表名。
- 一项不会断在两页上，分组标题不会单独留在页底。一页放不下的备注断在两行之间。
- 总是白纸，和深色外观无关。

## 自己定的

- **随时里「显示另外 N 项」折起来的行也印**，因为选的是「整个列表」。用户自己隐藏的（以后的项、没打开的已归档的项）不印。
- 打开了「显示已归档的项」时，纸上给它们加一个「日志」标题；屏幕上是靠那一行开关隔开的。
- 标签筛选开着时只印筛出来的，列表名下面写「标签：跑腿」。
- 只印选中的项时，留着它们的分组标题，不印项目的备注和日期。
- 项目里没有任务、但写了备注，也能打印。
- 备注里的 Markdown 符号照样印出来，和屏幕上一样。

## 做的时候发现的（都有测试）

- AppKit 默认从打印机印得到的角开始放，整页会往右下偏；自己分页的视图，它也不处理面板里的缩放。两样都在 `PrintPagesView` 里处理了，换纸张、方向、缩放会重新分页。
- 备注里的网址打印出来不是蓝色的，和预览不一样，改好了。
- 系统的铃铛图标存进 PDF 是一个实心方块，改成自己画的。这一条是看图发现的，没有测试。

3000 项的列表（251 页）打开打印窗口约 1.7 秒，改选项约 0.1 秒（调试版）。

## 合并时要看的地方

- 命令目录新增 `window.print`，契约样例 `catalog.json` 重新生成了。要重新构建 xcframework（`scripts/swift-test.sh` 会做），不然 `testCatalogFromTheFFIMatchesTheBundledCatalog` 失败。
- 需求表新增 T32「打印」，`docs/ui-design.md` 新增 §5.20 和快捷键表的一行。
- `CommandMenu` 的 `MenuSpec` 多了 `last`：菜单最后单独一段。
- N34b、N34c 改过的日志和已归档项目已经一起合进来了，见最后一节。
- 没有改表，没有删功能。

## 测试

先写测试、看着失败，再实现。

- 核心 1 个；`CatalogConsistencyTests`、`KeyDispatcherTests` 各 1 个；新文件 `PrintTests` 26 个：今天和今晚、计划、项目、清单、标签、搜索结果、选项、分页、纸张和缩放、深色外观、打印窗口。
- 测试里每次打印都先把去向改成临时目录里的文件；忘了改的话，测试会失败，不会出现面板。
- **撤回检查**：Mac 24 处，23 处有测试失败，放回来通过。没抓住的一处是去掉网址的 `.link` 属性：真正让纸上变蓝的是后面写颜色的那一行，那一行抓得住。

## 跑过的检查

- `cargo test --no-fail-fast`：665 个通过，0 失败，4 个忽略（原来就有的）。clippy `-D warnings`、fmt `--check` 干净。
- `scripts/swift-test.sh` 两遍：每遍 1320 个，1252 个通过，0 失败，68 个跳过。其中 56 个是截图探针；**12 个因为屏幕锁着而跳过，需要在解锁的屏幕上再跑一次**，和打印无关：
  - `CardLayoutTests` 5 个、`NewTaskUserPathTests` 1 个；
  - `ChecklistInteractionTests` 3 个、`QuickEntryLayoutTests` 1 个；
  - `GetInfoTests.testTheKeysReachTheDialog`、`PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`。
- 两遍之后只改了一行注释，又跑了一遍 `PrintTests`。
- `scripts/csharp-binding-smoke.sh`：53 个通过。`scripts/app-smoke.sh`：通过。`scripts/unused-l10n-keys.py --check`：没有多余的键。

## 截图

`docs/things-reference/`：

- `errand-print-today`、`-upcoming`、`-project-1`、`-project-2`、`-search`：从 NSPrintOperation 存的 PDF 画出来的，只有浅色，因为纸上没有深色；
- `errand-print-window-light`、`-dark`：打印窗口，在和 Errand.app 外观一样的宿主里拍（AppLookHost）。

重新生成：`ERRAND_PRINT_SHOTS=<目录> swift test --filter PrintShotProbe`。

# N35b：合进 main，日志按 N34c 打印

main `3c5f058`（N34c 日志、N36 角标、N37 拷贝）合进 `w-n35`。唯一的冲突在 `docs/things-reference/README.md`，角标和打印两节都留着。

## 失败的原因

`testSearchResultsPrintWithTheirNotesChecklistsAndPlace` 还在等灰色日期块。N34c 以后，已归档的项没有日期块，完成日在 `Row.closedDate` 里。打印没有读这个字段，所以**合并后纸上会完全没有完成日期**，不只是测试过时。

## 改了什么

- **分组**：打印和屏幕用同一个 `TaskListModel`，今天、昨天、各月的标题不用改就对了。现在有测试看着。
- **行**：标题前是蓝字的完成日，没有灰底；只有取消的划线；所属的项目、备注、清单和标题对齐。日志、已归档项目、项目页里已归档的项、搜索结果都一样。
- **标题的颜色和划线只有一份规则**：从 `TaskCellView` 里提到 `Row.titleColor`、`Row.isTitleStruck`，屏幕和纸上都用它。屏幕的样子没有变。
- 完成了还没归档的项照旧灰字、划线。

## 测试和检查（合并后的代码）

- 新增 4 个测试，改了 1 个。其中 2 个从存好的 PDF 上量：日期是不是蓝的、有没有灰底、有没有划线、下面几行和标题对不对齐。新的分组和行的测试先跑过，看着失败再实现；已归档项目那一个是实现以后补的。
- **撤回检查** 12 处，每一处都有测试失败，放回来通过。
- `cargo test --no-fail-fast`：683 个通过，0 失败，4 个忽略。clippy、fmt 干净。
- `scripts/swift-test.sh` 两遍：每遍 1290 个通过，0 失败，69 个跳过。其中 57 个是截图探针，**12 个因为屏幕锁着而跳过**，名单和上面一样。
- C# 54 个通过，`app-smoke.sh` 通过，没有多余的文案键。

截图：新增 `errand-print-logbook.png`，重画了 `errand-print-search.png`。屏幕锁着，打印窗口的两张没能重拍，用的还是原来的；窗口这次没有改。

系统打印面板还是没有手动试过。
