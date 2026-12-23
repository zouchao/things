# N6 报告：侧边栏里拖动排序领域和项目

用户反馈：「关于左侧边栏的这些项目,领域也要能进行拖动排序。」

## Things 怎么做（先查再设计，curl 取，2026-12-23）

- 支持页 [Gestures](https://culturedcode.com/things/support/articles/2803582/) 的「Drag lists」：
  "Tap and hold on a list to grab it, or swipe to select multiple lists. When dragging an Area, every Project inside of it will move with it."
- 配的视频 `gestures-dragginglists.mp4`（iPhone，逐帧看过）：领域「Work」里的项目「Onboard Julia」被抬起（蓝色高亮），
  往上越过三个项目，别的行滑开让位，松手落下。截图 `docs/things-reference/sidebar-reorder-ios-poster.jpg`、
  `sidebar-reorder-ios-frames.jpg`（只供对照，不打包）。
- 「Organizing with areas」这一组文章（6037627「Split Up Areas」、6378414、8491676）没有讲拖动排序，也没有 Mac 的插入线图。
- Mac 发行说明（culturedcode.com/things/releasenotes/）：
  - 1.0 RC：「It is now possible to reorder projects and areas in the sidebar.」
  - 1.4：「Projects belonging to different Areas can now be arbitrarily reordered in the sidebar.」
  - 3.9：「Drag and drop of projects and areas in the sidebar is now immediately reflected throughout the entire UI.」
  - 3.15：修了「分组的今天在侧边栏重排后分组顺序不变」；3.15.14：修了「不属于领域的项目拖动时落点位置不对」。
- 快捷键文章 2785159：⌘↑ / ⌘↓ / ⌥⌘↑ / ⌥⌘↓ 是「Move item up / down / to top / to bottom」（列表里的项），
  ⌃⌥⌘↑ / ⌃⌥⌘↓ 只是在侧边栏里**导航**。**Things 没有用键盘重排侧边栏的快捷键，所以 Errand 不加**（`MacKeymap` 里两条新命令注明 no key）。
- README 新增一节「Reordering areas and projects in the sidebar (N6)」。

**选择：** Mac 上用系统 NSTableView 的 `.gap` 拖放样式（和任务列表一样，线下面的行让出一格），只在能放的地方出现。

## 现在的行为

- **领域**：领域行可以拖了（拖放板用领域自己的类型 `app.errand.area`，任务列表不认，不会被当成任务或项目放进别处）。
  放在两个领域之间——某个领域行前面、组与组之间的空行（算下一个领域前面）、表格末尾——就是 `area.reorder`，它的项目跟着走。
- **项目**：
  - 放在同一组两个项目之间：组内排序。
  - 放在另一个领域的项目之间、展开的领域行正下面（那个领域的第一个）、或不属于领域的那一组里：`project.reorder` 带上那个领域，
    移进去和排序是**一个命令、一次撤销**。
  - 放在领域行**上**：照旧（K4）移进那个领域、放在最后。
- **拒绝**（`validateDrop` 返回空，没有插入线）：领域放进别的领域的项目之间、或不属于领域的项目之间；任何东西插在系统列表
  （收件箱、今天、计划、随时、某天）、日志、垃圾箱之间；项目插在折叠领域的下面（看不出要放在哪里）；领域放在任何一项「上」。
- **任务**拖到侧边栏和以前完全一样：只能放在某个列表「上」（`.above` 也改成 `.on`），从不插在两行之间。
- **一次放下一次撤销**，⌘Z 恢复顺序；所有窗口的侧边栏都订阅同一个数据源，马上跟着变（测试用两个 `MainWindowController` 验证）。
- 分组的今天、随时、某天按领域顺序排组：领域换位置时核心把这些视图也放进变更通知（`tagged_areas` → `area_reach`）。

## 核心

- `Command::ReorderArea { id, after, before }` → `area.reorder`；`Command::ReorderProject { id, area, after, before }` → `project.reorder`
  （`containers.rs`）。邻居是界面上相邻的两项（同 `heading.reorder`，复用 `organize::reorder` / `slot_values`，间隔太密时重排这一组）；
  不在这一组或不相邻返回 `conflict`，自己做邻居 `invalid_argument`，领域 / 项目不存在 `not_found`，放回原处不改、不进撤销栈。
- 项目的组是侧边栏里看得见的项目（不含以后的、入了日志的、回收的、模板）；`area` 和现在的不同时先 `move_to` 那个领域（`None` 是拿出领域）。
- 命令目录加两条（`Move` 组，`Window` 作用域，M2），`catalog.json` 重新生成。
- 外部入口（和 `rename-area` 一样要先打开「允许外部添加」）：`errand://reorder-area?area=…&after=…&before=…`、
  `errand://reorder-project?project=…&area=…&after=…&before=…`（名称或 ID；`area` 省略留在原领域，`area=` 空是不属于领域）；
  CLI `errand area move <领域> [--after X] [--before Y]`、`errand project move <项目> [--area A] [--after X] [--before Y]`。
- FFI `FfiCommand::ReorderArea` / `ReorderProject`；契约样例 `core/fixtures/contract/sidebar_reorder.json`，新步骤 `sidebar_order`
  （整个侧边栏的显示顺序），Rust、Swift、C# 三个重放器都认。
- 没有改 `views.rs`（N8 在改），也没有动 TaskListModel / TaskListView（N7）。

## Mac 端

- `ErrandStore.SidebarOrdering`（`reorderArea`、`reorderProject`），`CoreTaskStore`、`RecordingTaskStore` 实现。
- `SidebarModel.insertion(of:above:)`：纯计算，把「插在第 r 行前面」换成要发的命令和去掉被拖项之后的上下邻居。
- `SidebarController`：领域行也给写入器（编辑名字时不给），`draggingDestinationFeedbackStyle = .gap`，
  `validateDrop` / `acceptDrop` 先看是不是单个领域或项目的 `.above`，否则走原来「放在某一项上」的路。
- 本地化：`command.area.reorder`「移动领域」/ Move Area，`command.project.reorder`「移动项目」/ Move Project（只在命令目录里用到）。
- `AppCommandHandler` 把两条命令列为间接命令（只在侧边栏里拖）。

## 测试

- 先写测试、看着失败再实现；关键测试做了反向检查（把实现关掉，测试变红，再恢复）：
  - 核心：关掉「换领域」那一步 → `a_project_moves_into_another_area…` 失败；关掉领域排序 → 4 个领域测试失败；两次契约样例都失败。
  - Mac：关掉 `.above` 排序分支 → 4 个重排测试和两窗口测试失败；去掉「折叠领域下面不放」→ `testRefusedDrops…` 失败。
- 核心 `core/errand-core/tests/sidebar_reorder.rs`（6 个）：领域排序且项目跟着走、分组的随时跟着变、领域内与不属于领域的项目排序、
  拖进另一个领域的某个位置一次撤销、撤销 / 重做恢复顺序、过期邻居冲突和错误 ID；`quick_entry.rs`、`cli.rs`、`ffi_organize.rs` 各一个。
- Mac `SidebarReorderTests`（8 个，经数据源回调模拟拖放）：领域在领域之间、项目在领域内、项目进另一个领域的某个位置、项目放在领域行上（不变）、
  拒绝的位置返回空操作且没有高亮、任务放在列表上（不变、从不插入）、没有不属于领域的项目时放在垃圾箱下面、`.gap` 样式；`SidebarReorderWindowTests`：第二个窗口的侧边栏显示新顺序，撤销两边都回来。
  K4 的旧断言「领域行不能拖」改成「领域行带的不是任务 / 项目类型」。
- `cd core && cargo test --no-fail-fast`：全部通过；`cargo clippy --all-targets -- -D warnings`、`cargo fmt --check`：通过。
- `scripts/swift-test.sh` 两次：8 个测试包共 940 个测试，0 失败（之后补了一个测试，第三次 941 个也全绿）；ErrandAppTests 里 30 个跳过——29 个截图探针（`probe only: set ERRAND_*_SHOTS`）和 `JumpStartScreenshot`
  （`set ERRAND_SCREENSHOT_DIR`）。没有因为没有显示器而跳过的测试。
- `scripts/csharp-binding-smoke.sh`：42 个通过。
- `scripts/app-smoke.sh`：`app smoke: ok`（写入 / 校验、签名、后台启动、两个库并排、重启后窗口回来；只用临时数据目录，不碰用户数据）。

## 截图

`docs/things-reference/errand-sidebarreorder-light.png`、`errand-sidebarreorder-dark.png`：主窗口打开「装修」，侧边栏里「工作」的「周报」
正被拖进「家」、放在「装修」和「买车」之间。`validateDrop` 确认这里能放；NSTableView 只在真实拖动会话里画空隙和插入线，离屏画不出来，
所以空隙、强调色细线和半透明的被拖行由探针照系统 `.gap` 样式画（和 N3 的探针一样）。
重新生成：`ERRAND_SIDEBARREORDER_SHOTS=<目录> swift test --filter SidebarReorderShotProbe`。

## 没做 / 留意

- 没有键盘重排（Things 没有，见上）。
- 一次只拖一个领域或一个项目（侧边栏是单选）；从任务列表拖来的项目行仍然只能放在领域上。
- 不属于领域的项目一个都没有时，只能把项目拖到垃圾箱行下面（那一组的位置）或用领域行以外的方式拿出领域；这种情况线画在垃圾箱下面。
