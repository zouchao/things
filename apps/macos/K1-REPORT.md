# K1 报告：Slim Mode 的列表名导航、备注里整块的代码块

分支 `k1-slim-codeblocks`，从 main 95955b1 开出。没有推送，没有合并。

## Things 实际怎么做（先查后做）

来源（2026-12-22 用 curl 取）：
- 官方文章 [Show and Hide Things' Sidebar](https://culturedcode.com/things/support/articles/3238254/)（3238254）和它的 Mac 视频 `frozen/2025/11/mac-sidebar.mp4`。抽出来的帧存成 `docs/things-reference/slim-mode-mac.jpg`，标题栏放大后存成 `slim-mode-titlebar-mac.png`；
- [Keyboard Shortcuts for Mac](https://culturedcode.com/things/support/articles/2785159/)（2785159）：Navigate → Show navigation popover ⇧⌘O；
- [Markdown Guide](https://culturedcode.com/things/support/articles/4651820/)（4651820）的配图 `md-codefences-for-code.jpg`，存成 `md-codefences-mac.jpg`；
- 移动菜单的帧 `move-mac-basics-sheet.jpg`（已有）。

查到的结果，**和任务里的预期有一处不同**：
1. Things 收起侧边栏时，**大标题「★ Today」不动，下面也不加任何东西**。列表名以灰色小字加上下箭头的形式出现在**窗口标题栏正中**（「Today ⌃⌄」，见 `slim-mode-titlebar-mac.png`）。侧边栏一显示，它就消失。预期里说「大标题本身变成导航控件」，视频里看到的不是这样。我照视频做了：入口放在标题栏，大标题保持原样。
2. 文章没有拍到导航弹窗本身。Things 的移动菜单、日期弹窗都是没有箭头的深色面板，所以导航弹窗也做成这样，挂在标题栏的列表名正下方，左边和它对齐。用的是 J3 的 DatePanel（子窗口），不用 NSPopover。
3. 代码块：浅灰圆角底**盖住整块**（包括开头、结尾两行 ```），宽度一直到备注文字区的右边，里面的等宽字略有缩进。行内 `code` 仍然只在字后面有底。

这些已写进 `docs/things-reference/README.md` 的「Slim Mode」和「Code fences in notes」两节，`docs/ui-design.md` §5.17、`docs/requirements.md` T26c 也一起改了。

## 做了什么

### 1. Slim Mode
- 删掉了列表头部那个重复标题的「WDP 项目 ▾」小按钮（`ListHeaderBar` 的 `slim:`、`title:` 参数和 `onNavigate` 不再需要，一并删除）。
- 新的 `SlimTitleButton`（OrganizeWindows.swift）：放在窗口标题栏那层视图上（和红绿灯同一层），水平居中。13pt 灰字加 `chevron.up.chevron.down`，悬停时有浅灰圆角底，`mouseDownCanMoveWindow = false`，所以点击不会变成拖动窗口。只在侧边栏收起时显示，标题跟着当前列表变。
- `openNavigation()`：锚点是列表名。Slim Mode 下用标题栏里的列表名，侧边栏可见时（⇧⌘O）用大标题的文字。弹窗经 `present(kind: .navigation)` 进 DatePanel，DatePanel 新增了 `Placement.leftAligned`：面板上边贴着锚点下边，左边对齐（原来的 `underRow: Bool` 改成了 `Placement` 枚举：`underRow` / `centered` / `leftAligned`）。
- `QuickMoveController`（导航弹窗复用的组件）：表格和滚动视图不再画自己的底色，在深色面板上不会出现白块；新增 `focusField()`，面板显示后过滤框直接拿到焦点，打字、↑↓、回车、Esc 照旧可用。

### 2. 代码块整块背景
- `MarkdownStyler`：新增 `codeBlocks(in:)`（从开头的 ``` 到结尾的 ```，没闭合的一直到全文末尾）和自定义属性 `codeBlockKey`。代码块里的字不再设 `.backgroundColor`，改成左右各缩进 6pt 的段落样式。行内 code 保持不变。
- 新文件 `MarkdownLayoutManager.swift`：`drawBackground` 把带 `codeBlockKey` 的范围里所有行片段合成一个矩形，左右撑满文字容器，按圆角 4 画出来。颜色用 `Theme.markdownCode`，画的时候按当前外观取色，深浅两种外观都对。
- `MarkdownNotesView` 用自己建的 TextKit 1 那套（文字存储 → MarkdownLayoutManager → 容器）。注意：用 `init(frame:textContainer:)` 建的文本视图不持有文字存储，所以视图自己留着它；这个初始化方法还会把 `maxSize` 定成初始框的大小，所以要改回不限，否则卡片备注超过 8 行就不能滚动（`testLongNotesStopGrowingAtEightLinesAndScroll` 抓到了这个问题）。
- 高度：`MarkdownNotesView.height(of:)` 也用同一个排版器和同样的段落样式，单元格高度 == 行高这个不变式保持不变（NotesHeightTests、NotesMarkdownEditorTests 全绿，新测试也直接比了这两个高度）。
- 粘贴进代码块（J2 留下的问题）：光标在代码里时不走「转成清单项」，按纯文本原样插入（直引号、`--` 不变），撤销是一步。代码外面的行为不变。为了测试，粘贴读的剪贴板做成了可以替换的属性 `pasteboard`。

## 测试（先写、先看它红）
- `DaybookAppTests/SlimModeTests`（3 个）：Slim Mode 下头部没有重复标题的按钮，大标题不变；标题栏里的列表名在内容区上方、窗口正中，点击能命中它，悬停高亮，跟着列表变，显示侧边栏后隐藏。点它打开的是 DatePanel（没有 NSPopover），深色，子窗口；上边贴着列表名（误差 1pt）、左边对齐；焦点在过滤框，回车跳转并关闭。⇧⌘O 在两种状态下都挂在对应的列表名下面，Esc 关闭。
- `DaybookListTests/CodeBlockTests`（7 个）：排版层面整个 fence 只有一个矩形，从 x=0 到容器宽度，每一行（包括两行 ```）的行片段都在里面，前后的正文不在；两个 fence 是两块；没闭合的到末尾；代码块的字没有 `.backgroundColor`，行内 code 有；`codeBlockKey` 覆盖 "```\n代码\n```" 这一整段；缩进；深浅外观取色；量出来的高度等于编辑器排出来的高度；粘贴进代码块原样插入，不转清单项；代码外粘贴列表仍然交给清单转换。
- 先跑：编译失败（类型、属性都还不存在），就是红。
- 回退检查：把导航面板的位置改回居中，`testClickingTheTitle…` 红（左边差了 86pt）；代码块改回每个字后面画 `.backgroundColor`，3 个代码块测试红；去掉粘贴时「在代码里」的判断，`testPastingIntoAFence…` 红。全部恢复后转绿。另外：把排版器里「撑满宽度」那一句单独去掉，测试不会红，因为 TextKit 的行片段本来就有容器那么宽。这一句是为了以后行片段变窄也有保障，测试保证的是结果。
- 截图探针 `SlimModeShotProbe`（`DAYBOOK_SLIM_SHOTS=<目录>` 才跑）：`docs/things-reference/daybook-slim-1-title-{light,dark}.png`（标题栏的列表名、项目备注和卡片里的代码块）、`daybook-slim-2-navigation-{light,dark}.png`（导航面板挂在列表名下面）。子面板不在主窗口的 cacheDisplay 里，探针单独画出面板，再贴到窗口截图上。

## 验证
- `cd core && cargo test --no-fail-fast`：396 通过，0 失败；`cargo clippy --all-targets -- -D warnings` 无警告；`cargo fmt --check` 通过（这次没改 Rust）。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：跑了两次，都是 747 个测试、0 失败、跳过 17 个。跳过的全是截图探针：AnchoredPopover、CardDateInline、CardTagsInline、CardTags、Checklist、Dates、Group、JumpStartScreenshot、ListIcons、MoveMenu、NotesMarkdown、Repeat、Sidebar、SlimMode（新）、TagBar、ThingsRow、ThingsSymbol。
- `scripts/csharp-binding-smoke.sh`：35/35 通过。`scripts/app-smoke.sh`：`app smoke: ok`（临时数据目录、`open -g -n`，没碰 `~/Applications/Daybook.app` 和用户数据，没把窗口拉到前台）。

## 没做 / 注意
- 共享热点只动了 MainWindowController.swift，改动都在本地范围内：标题栏按钮、`openNavigation` 的锚点、`present` 里导航走 DatePanel、`refreshHeader` 的两行。TaskRowView、ListIcons、Settings、views.rs 都没动。
- 窄窗口时侧边栏自动收起（§3）也算 Slim Mode，标题栏的列表名照样会出现（判断条件和原来一样，都是 `isSidebarCollapsed`）。
- Things 的导航弹窗本身没有公开截图，它的外观（深色、无箭头、左对齐挂在列表名下）是按 Things 的移动菜单推断的。
- 代码块的底在卡片备注框里按备注框的宽度画；卡片备注最多 8 行、再多滚动的规则不变。
