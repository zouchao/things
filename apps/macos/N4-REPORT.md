# N4 报告：原地新建、重命名领域、项目和分组标题（不弹窗）

## Things 是怎么做的（2026-12-23 用 curl 取官方支持页）
- 快捷键表（文章 2785159）：新建项目 ⌥⌘N，新建分组标题 ⇧⌘N，用选中项新建分组标题 ⌥⇧⌘N。新建领域没有快捷键（文件 → 新建领域，或侧边栏底部「+ 新建列表」→ 新建领域，文章 6037627）。
- 「Using Headings in Projects」（文章 2803577）：分组标题只在项目里有。提示原文是「Add a heading under existing to-dos by selecting the last one and then using the menu or keyboard shortcut」，即选中最后一项再新建，分组就在它下面。New Heading with Selection 原文是「The to-dos you've selected will move under the new heading」。
- 文章里的 iOS 视频 headings-ios-create.mp4（逐帧截图 `docs/things-reference/headings-create-ios-frames.jpg`，放大的一帧 `headings-new-placeholder-ios.jpg`）：
  - 新分组标题马上作为一行插进列表，灰色占位「New Heading」，光标在行首，右边有 ···；
  - 打字直接替换占位（「T|」→「Things to buy」），没有任何弹窗。
- Mac 上的分组标题行是蓝色半粗体文字，下面一条细线，右边 ···（`headings-hero-mac.jpg`、`headings-project-mac.jpg`）。
- 新建项目、领域时怎么起名，文章没有配图；本机没有装 Things，没法亲自确认侧边栏那一行能不能改名、按 Esc 会怎样。Things 会留下一个未命名的项目，用户要求空名字取消，这里按用户的做。

## 做了什么
- **新建项目（⌥⌘N）/ 新建领域**：侧边栏在它将来所在的位置放一行，这一行被选中，光标就在这一行的名字里。
  - 用的是这一行自己的标签：字体、缩进和侧边栏一样，领域名加粗；没有边框，字段编辑器也不画白底。
  - 占位文字是「新建项目」「新建领域」。
  - 位置：新项目放在当前领域的末尾。当前是项目时，放在这个项目所在领域的末尾；不在领域里就放在散放项目的末尾。新领域放在最后。新项目所在的领域原本折叠时，会先展开它。
  - Return 时才写进库（一个撤销组），然后打开这个列表。空名字按 Return，或者按 Esc，这一行消失，什么都不写，也没有撤销记录，选中回到原来的列表。
  - 侧边栏收起（Slim Mode）时会先展开侧边栏。
- **新建分组标题（⇧⌘N）**：在选中的任务下面插入一行分组标题（没有选中时放在最后），光标在这一行里，占位「新分组标题」，用分组标题行本来的样式。
  - 同一分组里排在选中任务后面的任务归到新分组下面，和 Things 一样：分组标题之后的任务都属于这个分组。
  - 按 ⌥⇧⌘N 时，选中的任务移到新分组下面。
  - Return 时一次写进库；空名字按 Return 或按 Esc，这一行去掉，任务回到原处，不写库，也不留撤销。
- **原地改名**：下面四种情况都在那一行里改名；空名字和 Esc 保留原名：
  - 双击侧边栏的项目、领域行；
  - 双击分组标题；
  - 分组 ··· 菜单里的「重命名」；
  - 侧边栏领域右键菜单（以及领域 ···）的「重命名」。在 Slim Mode 里没有侧边栏，这时照旧打开领域、改大标题。
- **删掉的死代码**：`askTitle`（AppWindowActions 协议、MainWindowController 和测试替身里的都删了）、`askText`、`onAskHeadingTitle`，以及不再用到的文案 `alert.create`。确认类的 NSAlert 没动：删除领域、完成还有未完成任务的项目、日期冲突。
- 新增文案：`heading.new_placeholder`（zh-Hans「新分组标题」，en「New Heading」）。

## 撤销的选择
名字提交时核心才建，不采用「先建、取消时悄悄删」的做法，因为核心的撤销栈不能静默弹掉一组，悄悄删就会多出撤销记录或重做记录。
- 项目、领域：本来就有 `createProject` / `createArea`，提交时调一次。
- 分组标题：新增核心命令 `CreateHeadingAt { project, title, before, ids }`（命令 ID 仍是 `heading.create`）。它在同一个事务、同一个撤销组里完成三件事：新建分组，排到 `before` 前面，把 `ids` 移进去。界面先在模型里摆出建好之后的样子（`TaskListModel.insertPendingHeading`），提交时一次写进库，撤销一次全部回去。FFI 和 Swift 适配同步更新：`CoreTaskStore.createHeading(_:in:before:moving:)`，以及 ErrandStore 里的协议 `HeadingCreating`。

## 测试
- 核心：`organize.rs::creating_a_heading_in_place_inserts_it_before_the_next_heading_in_one_undo_step`，覆盖排位、移入、一次撤销、放在最后，以及空名字报 invalid 且不占撤销。命令目录的全覆盖测试也登记了新变体。
- 应用：`InPlaceNamingTests`，共 10 个：
  - 三个命令都不弹模态窗口：没有 modalWindow、没有 sheet、没有 Alert 面板。命令同步返回本身也说明没有 runModal；
  - 项目在侧边栏起名，放在当前领域、当前项目所在的领域，一次撤销；
  - 空名字、Esc 不留项目、不留撤销；
  - 领域放在最后，Esc 和空名字同上；
  - 双击侧边栏项目、领域改名，空名字和 Esc 保留原名；
  - 右键「重命名」编辑侧边栏那一行；
  - 分组标题插在选中任务下面，Return 命名，一次撤销；
  - 没有选中时放在最后，空名字和 Esc 去掉这一行；
  - 用选中项新建时，任务移到它下面；
  - 双击分组标题和 ··· 重命名都原地改。
- 改了 L2 的旧测试 `testRenameFromTheMenu…`：现在要求侧边栏那一行原地编辑，Slim Mode 下才打开领域改大标题。
- 测试先写，确认失败（未实现时编译不过），再实现。回退检查做了五处，每次相应的测试都会失败，检查完已把源码还原：
  - 空名字也建：`testAnEmptyNameOrEscLeavesNoProjectAndNoUndo` 和 `testNewAreaIsNamedAtTheEndOfTheSidebar` 失败；
  - 新分组忽略选中位置：`testNewHeadingIsInsertedUnderTheSelectedToDo…` 失败；
  - 不移入选中项：`…WithSelection…` 失败；
  - Esc 也提交改名：`testDoubleClickingAHeading…` 失败。
- 结果：
  - `cargo test --no-fail-fast`：455 通过，0 失败；
  - clippy -D warnings 和 fmt --check 都干净；
  - `scripts/swift-test.sh` 跑两次全绿：317 个，0 失败，27 个跳过。跳过的都是截图探针（*ShotProbe、JumpStartScreenshot、L4ShotProbe），要设置环境变量才跑，没有跳过的显示测试；
  - `scripts/csharp-binding-smoke.sh` 39/39 通过；
  - `scripts/app-smoke.sh` ok；
  - `unused-l10n-keys.py --check` 通过。

## 截图
`ERRAND_INPLACE_SHOTS=<目录> swift test --filter InPlaceShotProbe`，窗口用 orderBack，不抢前台：
- `docs/things-reference/errand-inplace-1-project-{light,dark}.png`：在「工作」领域里按 ⌥⌘N，侧边栏新的一行正在输入「年终总结」。
- `docs/things-reference/errand-inplace-2-heading-{light,dark}.png`：选中「订机票」后按 ⇧⌘N，下面插入的分组标题行显示占位「新分组标题」，「订酒店」「换欧元」归到它下面。
- 参照图（仅供个人对照，不打包）：`headings-hero-mac.jpg`、`headings-project-mac.jpg`、`headings-create-ios-frames.jpg`、`headings-new-placeholder-ios.jpg`。

## 共享文件的改动（与 N2、N3 并行）
- `MainWindowController.swift`：删了 `askTitle` / `askText` / `onAskHeadingTitle` 的接线；`renameArea` 改为先试侧边栏；新增 `beginNewList`、`createList`、`renameList`；侧边栏接上 `onCreate` / `onRename`。都集中在领域菜单那一段，没碰窗口恢复的代码。
- `TaskListView.swift`：
  - `onAskHeadingTitle` 换成 `headingEditing`；
  - `refresh` 末尾还原分组标题输入框；
  - `toggleExpanded` 遇到分组标题时开始改名；
  - 新增 `updateModel`；
  - `reloadingCard` 改为 `private(set)`。
  拖放代码没碰；分组编辑的逻辑都在新文件 `TaskListHeadingEditing.swift` 里。
- 文案 json：删 1 个键，加 1 个键。

## 遗留
- 侧边栏里按选中行再按 Return 改名（Things 是否这样做没能确认）没做；Return 在侧边栏行上仍保持原来的行为。
- 起名时如果点到别处，按 Return 处理（有名字就建或改名）；空名字时照样取消。
