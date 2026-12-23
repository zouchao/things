# N14 报告：侧边栏「+ 新建列表」的菜单照 Things：图标、粗体标题、说明

## Things 是怎么做的（2026-12-23 用 curl 查）
- 用户的截图（`docs/things-reference/newlist-menu-mac-user.png`，只供个人对照，不打包）：Things 3 Mac 版，点侧边栏底栏「+ New List」：
  - 按钮正上方弹出一个深色圆角面板，差不多和侧边栏一样宽；
  - 第一行：项目饼图标、粗体「New Project」，下面浅色的「Define a goal, then work towards it one to-do at a time.」；
  - 第二行：领域立方体图标、粗体「New Area」，下面「Group your projects and to-dos based on different responsibilities, such as Family or Work.」，分三行；
  - 悬停的那一行蓝底，字和图标变白；
  - 面板里不显示快捷键。
- 支持文章 6037627「Split Up Areas」只说了「File → New Area」，以及 iPad / Vision 上「tap New List in the sidebar and select New Area」，没有配图。
- 其他文章的视频我都看过：mac-sidebar.mp4（3238254）、gestures-addproject.mp4（2803582，是 iPhone 上的魔法加号）、首页的 meettheallnewthings.mp4，逐帧看了，都没有这个菜单。浅色外观下的样子在网上找不到。本机也没有装 Things。
- 深色还是浅色：用户截图的窗口是浅色外观，菜单却是深色的。这和 Move、When、Tags 这几个菜单一样，Things 的菜单在两种外观下都是深色（README「Dark vs. light panels」）。所以这里用 `AnchoredPanel` 的 `.dark`，和重复对话框、移动菜单同一套深色面板。
- 中文：Things 的中文说明文字在网上找不到（中文支持页 404，搜索也没有结果），所以照任务给的译文：
  - 「新建项目」：「确定一个目标，然后一项一项地完成它。」
  - 「新建领域」：「按不同的职责（如家庭或工作）把项目和待办分组。」
  - 标题沿用菜单命令原来的名字。
- 快捷键：原来的 NSMenu 在「新建项目」后面显示 ⌥⌘N。Things 的弹窗不显示快捷键，这里也去掉了。⌥⌘N 照旧在文件菜单里，照旧能用。

## 做了什么
- `ErrandSidebar/NewListMenu.swift`（新文件）：
  - `NewListMenuRow` 表示一行：命令、图标、标题、说明；
  - `NewListMenuController` 是面板内容；
  - `NewListRowsView` 自己画这些行：
    - 图标和侧边栏用的同一套：项目是灰色进度饼（像 Things 菜单里那样画四分之一），领域是官方的立方体符号；
    - 标题粗体 13pt，说明 12pt、浅灰，按面板宽度换行，行高跟着说明的行数变；
    - 高亮的一行是 `Theme.pickerSelection` 圆角蓝底，文字和图标变白；
    - 第一行默认高亮，和 Things 的菜单一样。
- 交互：
  - 悬停（tracking area 的 mouseMoved）和 ↑↓ 移动高亮；
  - Return、Enter、空格或点击执行这一行。执行时先关面板，再走 `onCommand`，也就是 `project.create` / `area.create`，和菜单、快捷键同一条命令，最后进到 `beginNewList`，在侧边栏原地起名（N4）；
  - Esc、点到别处（面板不再是 key）关掉，什么都不执行；
  - 面板开着时再点按钮，只是关掉。
- 读屏：行视图是 `.menu`，每行一个 `.menuItem` 元素，label 是标题，help 是说明，按下（AXPress）执行这一行。
- 位置：`AnchoredPanel.Placement` 新增 `.above`：
  - 放在锚点上面，中间隔 `aboveGap` 4pt；
  - 上面放不下时才挂到下面；
  - 左边和侧边栏左边对齐，留 8pt 边距；宽度是侧边栏宽减两边各 8pt。侧边栏最窄 200 时也不伸出分隔线（截图时发现过伸出 8pt，加了测试再修好）。
- 底栏的布局没有动：按钮、设置图标、分隔线都和原来一样。
- 删掉的：`newListMenu`（NSMenu）、`makeNewListMenu`、`runMenuCommand`。`SidebarController` 的 `keymap` 参数只用来在菜单里显示快捷键，也一起删了，没有其他调用方传它。
- 文案（zh-Hans + en）：`sidebar.new_list.project_detail`、`sidebar.new_list.area_detail`。

## 测试（先写，看着失败，再实现）
- `ErrandSidebarTests/NewListMenuTests`，11 个：
  - 行和文字：命令、图标（项目 / 领域）、标题、说明、粗体，没有快捷键；英文照 Things 原文；
  - 说明在面板内换行，领域那一行不止一行，面板高度等于内容高度；
  - 读屏：两个菜单项，读标题和说明；
  - 键盘：第一行默认高亮，焦点在行上；↓ 到底停住；Return 执行高亮的那一行并关掉面板；Esc 关掉、不执行；点到别处关掉、不执行；
  - 鼠标：悬停高亮所在的行；点第一行、第二行分别执行 `project.create`、`area.create`；
  - 位置：侧边栏 200 宽和 320 宽两种，面板都是主窗口的子窗口、深色、在按钮正上方 4pt，不出侧边栏，宽度接近侧边栏；`.above` 放不下时挂到下面。
- `ErrandAppTests/InPlaceNamingTests.testTheNewListPopupRowsStartTheInlineDrafts`：在真窗口里点弹窗的行，侧边栏出现「新建领域」「新建项目」的原地起名行。
- `SidebarControllerTests.testBottomBarOffersNewProjectNewAreaAndSettings`：改成检查弹窗的行。
- 回退检查（脚本改一处、跑、恢复，每次都有超时）：
  - 回车不执行 → testArrowKeys… 失败；
  - Esc 不处理 → testEscCloses… 失败；
  - 放回按钮下面（`.leftAligned`）→ testThePanelSitsAbove… 失败。第一次这个变异活了下来：窗口底部放不下时，原来的逻辑也会贴到上面。后来把断言收紧到正好是 `aboveGap`；
  - 点击总执行第一行 → testClickingARow… 失败；
  - 去掉读屏说明 → testVoiceOver… 失败；
  - 悬停不高亮 → testHover… 失败；
  - 说明里加快捷键 → 两个文字测试失败。
- 全部检查：
  - `cd core && cargo test --no-fail-fast`：517 通过，0 失败，4 ignored（原有的）；
  - `cargo clippy --all-targets -- -D warnings` 干净，`cargo fmt --check` 干净；
  - `scripts/swift-test.sh` 跑了两遍，都是 358 个测试、0 失败，跳过 34 个，全是需要设环境变量的截图探针（含新的 NewListMenuShotProbe）。没有因为没有显示器而跳过的测试；
  - `scripts/csharp-binding-smoke.sh`：44/44；
  - `scripts/app-smoke.sh`：ok。

## 截图
`docs/things-reference/errand-newlistmenu-light.png`、`errand-newlistmenu-dark.png`：今天列表，侧边栏 200 宽，弹窗开着，第一行「新建项目」高亮。生成方法：`ERRAND_NEWLISTMENU_SHOTS=<dir> swift test --filter NewListMenuShotProbe`，窗口在后面，不抢前台。

## 没做 / 留意
- 浅色外观下 Things 的这个菜单找不到图，这里按其他菜单的规律用了深色。
- Things 的中文说明找不到，用的是任务给的译文。
