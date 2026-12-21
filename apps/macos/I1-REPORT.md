# I1 报告：侧边栏和列表的彩色图标（Things 3 风格）

分支 `w-i1-icons`（基于 main `bcf9306`）。对照图：`docs/things-reference/sidebar-icons-colored.jpg`、`sidebar-project-mac.png`、`list-today.jpg`、`list-upcoming.jpg`、`list-anytime-tag-filter.jpg`。

## 做了什么

- **图标都在一个文件里生成**：`Sources/DaybookList/ListIcons.swift`。`ListIcon` 枚举有九种（收件箱、今天、计划、随时、某天、日志、垃圾箱、领域、项目），可以从 `ViewID`、`MoveDestination`、`ListKind`（快速查找）得到。图标全是自己画的矢量图（16×16 网格按尺寸缩放，`NSImage(size:flipped:drawingHandler:)`），没有用 Things 的位图，也没有用 SF Symbols 着色：
  - 收件箱：蓝色圆角方块，里面一个白色托盘
  - 今天：黄色五角星
  - 计划：红/粉色日历，白色日期区里有 4×2 小格
  - 随时：青绿色三层（顶层实心，下面两层渐淡）
  - 某天：卡其色档案盒（盖子深一点，有把手槽）
  - 日志：绿色的书，书脊深一点，封面上有白色的勾
  - 垃圾箱：灰色垃圾桶描边
  - 领域：绿色描边立方体
  - 项目：灰色圆圈（侧边栏和标题里实际画的是 H2 的 `ProgressPie` 进度饼图）
- **颜色**：`Theme` 新增 `listInbox / listToday / listUpcoming / listAnytime / listSomeday / listLogbook / listTrash / listArea / listGlyph` 九个 token，浅色、深色各一个值（深色下略亮）。图片设了 `cacheMode = .never`，每次绘制都按当时的外观取色（`NSAppearance.currentDrawing()`），没有写死 CGColor；`ListIconView` 在外观变化时会重画。
- **用到图标的地方**（都通过 `ListIcon` / `ListIconView`）：
  - 侧边栏：16pt，替换原来的 SF Symbols 和 `contentTintColor`。`SidebarModel.Item.symbol` 改成了 `icon: ListIcon`，`systemTitles` 只返回标题。
  - 列表标题：新增 `ListTitleView`（`OrganizeWindows.swift`），放在列表上方，内容是 24pt 图标加 26pt 粗体列表名（Things 的「★ Today」）。项目显示进度饼图；标签页这类没有图标的视图只显示名字。`MainWindowController.refreshHeader()` 同时刷新标题。
  - 移动弹窗的行：只在行视图里加了图标（16pt，放在名字前面）。过滤、选择、确认的逻辑都没改，留给 I2。
  - 快速查找：七个系统列表，以及领域、项目的结果带图标；快速跳转、标签、任务和分组标题没有图标。
  - 菜单栏菜单：「今天 N 项未完成」这一行带黄色星。菜单里没有其他列表。
- 日期选择器（I3 的范围）没有改动。

## 测试（先写测试）

- `Tests/DaybookListTests/ListIconsTests.swift`（6 个）：每个视图对应的图标和颜色 token、各图标的 token 互不相同；移动目标和快速查找的列表对应同一个图标；每个 token 的浅色值和深色值不同；同一张图在浅色和深色外观下画出来，像素颜色分别等于当时的 token；图片不是模板图、尺寸正确；`ListIconView` 的尺寸和图标正确。
- `Tests/DaybookAppTests/ListIconWiringTests.swift`（5 个）：侧边栏每一行有 16pt 图标，项目行仍是饼图；切到各个列表时，标题显示对应的 24pt 图标、名字和 title 字体；移动弹窗的行依次是收件箱、领域、项目的图标；快速查找里七个列表都有图标；菜单栏「今天」那一行带星。
- **回退检验**：逐处去掉接线或改错，确认对应测试变红，之后用 git 恢复：
  - 侧边栏不设图标：8 处失败
  - 标题不刷新：4 处失败
  - 移动弹窗行不设图标：1 处失败
  - 快速查找不加图标：1 处失败
  - 菜单栏不设图片：2 处失败
  - 某个 token 的深色值等于浅色值：1 处失败
  - 绘制时固定按浅色解析：4 处失败
  - 随时用错 token：2 处失败
- `scripts/build-xcframework.sh && cd apps/macos && swift test` 连跑两次，8 个测试包都通过，两次结果相同。DaybookAppTests 有 153 个测试，**跳过 10 个**，都是截图探针，要设环境变量才跑：AnchoredPopover、CardTagsInline、CardTags、Checklist、Group、JumpStartScreenshot、Sidebar、TagBar、ThingsRow，加上这次新增的 ListIconsShotProbe。需要屏幕的显示测试这次都跑了，都通过，没有因为没屏幕而跳过的。
- `scripts/app-smoke.sh`：通过（`app smoke: ok`）。它用临时目录里的副本和临时数据目录，没有设 `OUT`，所以没碰 `~/Applications/Daybook.app`，也没碰用户数据。

## 截图

用 `DAYBOOK_ICON_SHOTS=<目录> swift test --filter ListIconsShotProbe` 生成，浅色、深色各一套：

- `docs/things-reference/daybook-icons-{today,upcoming,anytime,area,project,move}-{light,dark}.png`
- 和 Things 并排的对照图：`daybook-icons-{today,upcoming,anytime}-vs-things-{light,dark}.png`，左边是 Things，右边是 Daybook

## 已知差异和待办

- 图标是近似画法，细节和 Things 不完全一样，比如 Things 收件箱托盘的口更深，随时的三层更立体。在 16pt 下已经能一眼认出来。
- 新加标题后，列表内容整体下移约 50pt。这和 Things 一致，现有的布局测试都通过。
- 截图里计划页的数据是空的，只用来展示标题图标。
