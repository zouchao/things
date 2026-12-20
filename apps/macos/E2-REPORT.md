# E2 报告：Jump Start 等弹窗像 Things 3 一样挂在发起它的地方

分支 `w-e2-anchor`，基于 main `7a28409`。没有推送，没有合并。

## 问题

`MainWindowController.present(_:kind:size:)` 把所有弹窗挂在列表顶部正中（`bounds.maxY - 40`，`.maxY`）。
列表的视图是滚动视图，不是翻转坐标，`.maxY` 是上边，弹窗在上面放不下，AppKit 就把它翻到下面，
落在离选中行很远的地方。这就是用户在选中的行上按 ⌘S 时看到的现象。

## 做法

- **TaskListController.anchorRect(for: command) -> (NSView, NSRect)?**（`TaskListView.swift`）
  1. 命令来自卡片右下角的图标（日历、标签、截止日）或移动按钮：返回那个按钮在表格坐标里的矩形。
     按钮记在 `lastCommandSource` 里，只在命令执行期间有效（`defer` 清掉），之后从键盘发出的命令不会挂到旧按钮上。
  2. 来自键盘或菜单、有选中项：先 `scrollRowToVisible` 第一个选中的行。如果那一行是打开的卡片，就挂在卡片里对应的位置：
     When 挂在日期芯片上（没有日期时挂在日历图标上），截止日挂在截止日芯片或图标上，提醒、重复挂在提醒、重复芯片或日期上，
     标签挂在标签图标上，移动挂在移动按钮上；否则挂在整行上。
  3. 没有选中项：返回 nil，窗口照旧挂在列表顶部正中。
- **MainWindowController.popoverAnchor(for: kind)**：When、截止日、提醒、重复、标签编辑、移动问列表要位置；
  快速查找、搜索结果、导航始终在顶部正中。边：表格是翻转坐标，`.maxY` 是下边，所以用 `.maxY`（视图不翻转时用 `.minY`），
  优先放在下面。下面放不下时 AppKit 会翻到上面，但仍然贴着这一行。
  测试入口 `lastPopoverAnchorForTesting` 返回最近一次的视图、矩形和边。
- **TaskRowView.swift 没有改**（E1 正在改它）。卡片的按钮本来就用命令 ID 做 `identifier`，
  我在 `TaskListView.swift` 里给 `TaskCellView` 加了一个只读的 extension（`iconButton(_:)`、`anchorView(for:)`），
  只读取已有的 `addWhenButton`、`whenChip` 等属性。`onRequestCommand` 的类型没有变。
  E1 如果改了这些属性的名字，只需要同步改这个 extension。

## 顺便修的一个 bug

点卡片的日历图标时，Jump Start 的输入框拿到焦点，AppKit 也会经过主窗口的 `makeFirstResponder` 登记一次
（`_makeParentWindowHaveFirstResponder`）。`firstResponderChanged` 把这次当成“点到列表外”，就把卡片收起了：
弹窗刚挂上的图标随之消失，卡片里的草稿也被提交。现在焦点不在主窗口里的视图（也就是弹窗里的视图）一律忽略。
这是单独的一个提交 `58e71aa`。

## 测试

`Tests/DaybookAppTests/PopoverAnchorTests.swift`，共 11 个，都经过真实窗口里的 MainWindowController：

- ⌘S 作用于选中的行：挂在表格上，矩形等于 `table.rect(ofRow:)`，边是 `.maxY`；多选时挂在第一行。
- 截止日、提醒、重复、标签、移动：同样挂在选中的行上。
- 选中的行在可见区域外：先滚动进来，再显示。
- 没有选中项：挂在列表顶部正中。快速查找有选中项时也居中。
- 卡片的日历、标签、截止日图标和移动按钮：矩形等于按钮在表格坐标里的矩形。
- 打开的卡片上按 ⌘S：有日期时挂在日期芯片上，没有日期时挂在日历图标上。
- 先点标签图标、再从键盘发出截止日命令：挂在截止日图标上，不会挂到刚才点过的标签图标上。
- 屏幕上：弹窗窗口的上边贴着那一行的下边（误差 24pt，含箭头）。没有亮着、解锁的显示器时跳过。
  我做了变异检查：恢复成旧的定位方式后，这一条失败（弹窗落在 y 200–502，那一行在 580）。

先写测试（编译失败、红），再写实现。

- `scripts/build-xcframework.sh && cd apps/macos && swift test` 跑了两次，8 个测试包都通过
  （117 个测试，跳过 3 个，都是截图探针，0 失败）。
- `scripts/app-smoke.sh`：`app smoke: ok`。

## 截图

`docs/things-reference/daybook-when-anchored-{row,card}-{light,dark}.png`，由
`AnchoredPopoverShotProbe` 生成（设置 `DAYBOOK_ANCHOR_SHOTS=<目录>` 才跑）：

- `row`：在收件箱里选中「打包行李」，按 ⌘S，Jump Start 挂在这一行下面，箭头指着这一行。
- `card`：展开「打包行李」，点右下角的日历图标，Jump Start 挂在图标下面，箭头指着图标。

## 没做的、要留意的

- 导航弹窗（⇧⌘O）和搜索结果页仍然居中，任务没有要求改。
- 列表底部的工具栏按钮（日期、移动）发出的命令仍然挂在选中的行上，不挂在工具栏按钮上（没有对照 Things 在这种情况下的做法）。
- 屏幕上的测试只检查了“放在下面”的情况。选中行靠近窗口底部时 AppKit 会翻到上面，这一点没有专门测试。
