# M1 报告：标签编辑和重复对话框统一成深色

分支 `w-m1`，从 main `2fd5d36` 开始。提交范围 `2fd5d36..HEAD`，共 5 个提交，最后一个是这份报告。没有 push，没有 merge。

## 先看了 Things 怎么做

- **标签怎么生效**：支持文章 2803581「Using Tags → Tag multiple to-dos at once → Tag Picker」原文是：「Select one or more to-dos, and press ⇧⌘T. Select a tag.」，只说选一个标签，没有「应用」这一步。快捷键文章 2785159 里有一条「Toggle tag on/off within popover」。所以 Things 是点一下就生效，每次点都是一个撤销，面板里没有 Apply 按钮。Daybook 照此实现：点一行或按回车立即写库，面板不关，可以接着点下一个。Esc 或点到别处就关掉。关面板本身不写任何东西，因为改动已经写过了。
- **样子**：按 README「Tags on Mac」和 `tags-create-mac-sheet.jpg`、`move-mac-basics-sheet.jpg`：深色圆角菜单，没有箭头；顶上一个输入框，下面每行是标签图标加粗体名字，高亮行是蓝底；没有同名标签时只有一行蓝色的 `New Tag "X"`。
- **重复对话框**：文章 2803564 和 3743733 都没有对话框本身的截图。用户已经答复「用深色」，所以做成深色。
- **快速查找**：文章 2803584 的 Mac 视频封面（已存为 `docs/things-reference/quickfind-mac-poster.jpg`）在浅色外观下是浅色半透明弹窗：灰色搜索框、浅蓝高亮行、底部「Continue Search」。所以快速查找、继续搜索的结果页和标签窗口（⌃⌘T）**保持 `.standard`，跟着系统外观**。
- 发现已写进 `docs/things-reference/README.md`：「Tags on Mac」下加了一条，另外新加了一节「Dark vs. light panels (M1)」。

## 1. 标签面板（所有入口一个样子）

- 新文件 `Sources/DaybookList/TagPicker.swift`：
  - `TagPickerModel` 是纯 Swift，负责过滤、高亮和三态，并算出点一行该做什么：设成 on、设成 off，或新建；
  - `TagPickerController` 是面板内容：顶上一个「标签」输入框（占位文字就是卡片里的 `card.tags`），下面是**卡片下拉列表的同一个视图 `SuggestionListView`**。没有另写一份画法。
- 过滤规则直接复用卡片的 `TagSuggestions`：不分大小写，前缀匹配的在前，然后是包含输入的；不存在的名字给一行「新建标签“…”」。`TagSuggestions` 只加了一个 `highlight(_:)`，用于鼠标点行。
- `SuggestionListView` 加了两项可选功能，卡片那边的表现不变：
  - `marks`：在行的右边画 ✓（选中项都有）或 –（只有部分有）。颜色是强调色，高亮行上是白色。符号按自身长宽比画；最初把横线塞进正方形，画出来是一块，截图时发现后改了。
  - `drawsBackground`：卡片的下拉列表自己画深色底；标签面板的底由 AnchoredPanel 画。
  - 另外补了读屏：会读出高亮行的名字和状态（`tags.on` / `tags.mixed`）。
- 三态由核心的 `tagStates` 算（UX09、G2），每次写库后重新读，所以行上的状态始终是核心的结果。
- 键盘和鼠标：
  - ↑/↓ 移动高亮（还没输入时没有高亮，和卡片一样）；
  - 回车切换高亮行；如果高亮的是「新建」，就建这个标签并打到所有选中项上，核心的 `tag.create` 一次就是一个撤销；
  - 没有高亮时回车关掉面板；
  - Esc 关掉面板；
  - 输入法组字期间不过滤，也不响应回车。
- `MainWindowController.editTags(for:)` 改为打开这个面板，`present` 里 `.tags` 用 `.dark`。所有入口都走这个方法：
  - 行的右键 → 标签…；
  - ⇧⌘T（选中项不是打开的那张卡片时）；
  - 多选；
  - 项目 ··· → 标签…；
  - 侧边栏领域右键 → 标签…，以及领域标题的 ···。
- **分组标题**：现在分组标题的 ··· 菜单里没有「标签」这一项（只有新建任务、重命名、移动、归档、转换），所以这次没有加；分组标题也不在核心的标签对象里。要加的话需要核心支持，请协调人决定。
- 删掉的代码：
  - `TagEditorModel`、`TagEditorController`（白色的 NSSearchField 加勾选框表格加「应用」按钮），以及 `tagEditorForTesting`；
  - 文案 `tags.search_or_create`。
  - 保留了 `tags.apply`，因为 `askText` 的通用输入框还在用它。
- 新文案：`tags.on`（zh-Hans「选中项都有这个标签」，en「All selected items have this tag」）。

## 2. 重复对话框是深色的

- `present` 里 `.repeatPicker` 改成 `.dark`，和 Jump Start、截止日、移动、导航、标签一样。`AnchoredPanel.Style` 的注释也同步改了。
- `RepeatPickerController` 的根视图固定为 `darkAqua`，弹出菜单、步进器、日期、数字输入框、勾选框、文字和预览行都按深色外观画。数字框是深底浅字，没有浅色底（见截图）。
- 截图时还发现一个以前就有的问题：只有加减日期规则时面板才会跟着改高度。打开「添加截止日期」多出说明行，或预览变成三行时，顶上的描述行会被裁掉。现在只要内容变了（每次 `refresh`），面板都会重新算高度。
- 其他 `.standard` 面板（快速查找、继续搜索结果）保持不变，原因见上面 Things 的快速查找截图。

## 测试

先写测试，看它们失败，再实现。
- 红：标签测试因为 `TagPickerController` 不存在编译失败；重复对话框的新测试有 30 多条断言失败（style 是 standard、外观是 aqua、文字是黑色、数字框是白底）。
- `Tests/DaybookAppTests/TagPanelTests.swift`（新）：
  - 两行标签不同时右键 → 标签…：在浅色和深色系统外观下，面板都是 `.dark`、内容是 darkAqua；行上是 ✓ / – / 空（家 ✓、办公室 –、跑腿 –、重要 空）；没有 NSButton，也没有 NSSearchField；
  - 点一行立即写库，面板不关，状态更新；一次撤销只撤回一次点击；
  - 打字过滤；回车切换；输入新名字回车会新建并打上，`tag.create` 一次撤销就能去掉；
  - ↑↓ 移动高亮，Esc 关掉且不写；
  - ⇧⌘T、侧边栏领域、项目 ··· 和空库（显示说明文字）用的都是同一个面板；
  - `NSClassFromString("DaybookApp.TagEditorController") == nil`，旧控制器已经不存在。
- `TagEditorTests` 改写成新面板的版本，G2 新建、H1 卡片立刻显示新胶囊、H3 ⇧⌘T 这几条行为都保留了。
- `ArrowlessPanelTests`：
  - 重复对话框改为断言深色：在两种外观下 style 都是 `.dark`、外观都是 darkAqua；可见的每个控件都是深色外观，画底的输入框底色亮度 < 0.5，文字亮度 > 0.5；原来「加一条规则面板变高」的断言保留；
  - 标签面板断言 `.dark`。
- 反向检查（每次改一处源码跑相关测试，跑完恢复，`git status` 干净）。下面 7 处都被测试抓到：
  1. 重复对话框改回 standard；
  2. 标签面板改回 standard；
  3. 点 ✓ 的行不再去掉标签；
  4. 写库后不重新读三态；
  5. 「新建」什么都不做；
  6. 混合态当成全选；
  7. AnchoredPanel 不再给深色面板设 darkAqua。

## 跑过的检查

- `cd core && cargo test --no-fail-fast`：453 个通过，0 个失败，3 个忽略（原来就有）。
- `cargo clippy --all-targets -- -D warnings`：通过。`cargo fmt --check`：通过。
- `scripts/swift-test.sh` 跑了两遍，两遍都全绿：每遍 851 个测试，0 个失败。
  - 跳过的是截图探针，加上 10 个需要屏幕没锁的显示测试（屏幕锁着），两遍相同：
    - ChecklistInteractionTests ×2（清单拖动）；
    - CardLayoutTests ×5；
    - NewTaskUserPathTests ×1；
    - PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow；
    - JumpStartScreenshot（这是截图探针）。
- `scripts/csharp-binding-smoke.sh`：39 个通过。
- `scripts/app-smoke.sh`：ok。它用临时数据目录和 `open -g -n`，没碰 `~/Applications/Daybook.app`，也没碰用户数据。

## 截图

`docs/things-reference/daybook-darkpanels-*.png`，由 `DarkPanelsShotProbe` 生成（`DAYBOOK_DARKPANELS_SHOTS=<目录>`）。每张都在浅色、深色两种系统外观下拍，面板在两种外观下都是深色：
- `1-tags-rows`：两行标签不同，右键 → 标签…，可以看到 ✓、–、空三种状态和蓝色高亮行；
- `2-tags-new`：输入「电话」后只有一行蓝色的「新建标签“电话”」；
- `3-repeat`：深色的重复对话框（每月第三个周二、结束日期、截止日提前 5 天、提醒、预览）。
- 卡片里的同一个下拉列表见 H3 的 `daybook-tags-inline-*.png`。这次没有重拍卡片：锁屏时展开动画不跑，卡片停在收起时的高度，拍出来不对。

参照图：这次没有拿到新的参照图。新增的 `quickfind-mac-poster.jpg` 是从 Things 官网取的，只供个人对照，不打包。

## 留给协调人

- 分组标题没有「标签」入口（见上），要不要加需要定，加的话要动核心。
- 改动在共享热点文件里很小：
  - `MainWindowController.swift`：`editTags(for:)` 一处、`present` 里的 style 一行，删了一个测试访问器；
  - Localization：加了 1 个键，删了 1 个键；
  - 没碰 `TaskRowView.swift`、`ListIcons.swift`、`SidebarViews.swift`，也没碰核心。
