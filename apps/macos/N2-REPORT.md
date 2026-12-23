# N2：重启后恢复窗口

分支 `w-n2`，从 main `ef0b198` 开出。没有推送，没有合进 main。同时在跑的 N3（窗口之间拖任务）、N4（就地新建、改名）由协调者通知；
这次对 `MainWindowController.swift` 只做了局部的追加，没有碰 `AppCommandHandler`、`askTitle/askText`、`TaskListView` 和本地化文件。

## 查证（先看 Things 怎么做）

用 curl 取了 Mac 的发布说明 `culturedcode.com/things/releasenotes/`（M2 时取的 `/things/mac/releasenotes/` 是 404，正确的地址是这个），
以及支持文章 2803580「Using Multiple Things Windows」、2785159「Keyboard Shortcuts for Mac」。

| 问题 | 结论 | 依据 |
|---|---|---|
| Things 重启后恢复窗口吗 | **恢复**：窗口的内容（列表）、尺寸、侧边栏（Slim Mode）都回来 | 发布说明 3.15.21（2022-09-14）「Fixed a bug where a window’s contents wouldn’t be restored if the app was relaunched while the Preferences window was open」；3.13.2（2020-11-12）「Fixed an issue where slim windows could be restored to an incorrect size」；3.10.1（2019-11-05）「Fixed an issue where the visible-or-not state of the sidebar would be lost when the app was restarted」 |
| 多个窗口 | 3.9 起有多窗口；3.26（2026-12-22）的 MCP 服务器能「Open and position Things’ windows」 | 发布说明 |
| 支持文章 | 2803580、2785159 都没写重启后的行为 | 同上 |
| 用的是系统的窗口恢复还是自己存 | 发布说明没写；「关闭应用时关闭窗口」这个系统设置 Things 怎么处理也没写。本机没装 Things，没法实测 | — |

记在 `docs/things-reference/README.md` 末尾「Restoring windows after a relaunch」。界面上没有看得见的变化，所以没有新截图。
任务说「把给你的参考图拷进 docs/things-reference/」：这次任务没有附图，所以没有拷。

## 做了什么

### 核心：`window_state` 表（design.md §4.10）
- 第 7 号迁移 `window_state`：每个主窗口一行，`position` 是叠放顺序（0 在最后面，key 窗口最大），
  `view`（视图键，和 `errand://show?view=` 一样：`today`、`project:<id>`、`area:<id>`、`tag:<id>`、`all_projects`…）、
  `x y width height`（macOS 是 AppKit 屏幕坐标）、`screen`（`NSScreenNumber`，可空）、`sidebar_hidden`、`sidebar_width`。
- `Core::save_window_layout(&[WindowState])`：**整表替换**，一个事务；尺寸不是有限正数时报 `invalid_argument`，原布局不动。
- `Core::window_layout()`：按叠放顺序读回。**列表不在了就换成 `today`**，别的字段原样：项目进了垃圾箱或清空垃圾箱后删掉、
  领域删除、分组标题删除（或它的项目不在了）、标签删除、库里没有的 ID、认不出的键。项目从垃圾箱放回原处后又能打开。
- **本机的界面状态，不是用户数据**：写入不经命令管线——不进撤销栈、不递增 revision、不发变更通知、不进搜索投影。
  `DEVICE_LOCAL_TABLES = ["window_state"]` 列出它，将来做同步时不带它（同步载荷只取领域表）。备份快照是整个库文件，会带上布局，
  恢复快照后布局回到快照时的样子；这无害（列表不在了照样回落到今天），也没有特意去掉。
- 布局存在库里，所以 `ERRAND_DATA_DIR` 的试用库各有各的布局。

### FFI / CLI / C# / 契约样例
- FFI：`FfiWindowState`，`ErrandCore.save_window_layout(windows)` / `window_layout()`。
- CLI：`errand windows [--json]`，只读：经应用的 socket 发 `errand://windows`，核心回布局；每个窗口一行
  `序号<TAB>视图键<TAB>x y 宽x高[<TAB>slim]`，`--json` 给全部字段。不提供「从命令行写布局」：布局由正在运行的应用自己存，写了也会被覆盖。
  Swift 的 IPC 观察者不认识 `windows` 这种结果，忽略它（不显示、不激活窗口）。
- 契约样例 `core/fixtures/contract/window_layout.json`，两种新步骤 `save_window_layout`、`window_layout`（`expect_windows` 逐个只比列出的字段）；
  Rust、Swift、C# 三个重放器都认。样例里查了：存布局前后撤销菜单不变、没有变更通知；项目进垃圾箱、领域删除后那两个窗口读回来是今天，位置不变；
  再存是整体替换；存空布局后读回来是空的。

### macOS
- **存什么**：每个**看得见的**主窗口的列表、位置大小、屏幕、Slim Mode、侧边栏宽度（收起时是上次展开的宽度），按 `NSApp.orderedWindows`
  从后到前，key 窗口（最近成为 key 的那个）放在最后。关掉的多开窗口、关掉（隐藏）的第一个窗口不存。
- **什么时候存**：新开、关掉、隐藏、移动、缩放、换列表、成为 key、收起/展开侧边栏、拖侧边栏边缘后，**合并 0.5 秒**写一次（拖动、缩放时只写最后一次）；
  ⌘Q 时在关库之前再写一次（`shutdownSteps` 里的 `window_layout`）。崩溃时库里是半秒前的布局。
- **启动时**：有布局就按它建窗口——第一个用原来的第一个窗口（关了只隐藏、Dock 图标找回的那个），其余是多开的窗口（关了就释放）；
  依次放到前面，最后一个成为 key。先收起侧边栏、再显示列表、再放位置、最后恢复侧边栏宽度。都不抢前台：只 `orderFront` / `makeKey`，不激活应用。
  没有布局（新库、上次都关了）就和以前一样只有一个默认窗口（今天，`ErrandMain` 的尺寸）。
- **跑出屏幕的窗口**：整个在某块屏幕的可见区域里就不动；否则放进交叠最多的那块屏幕，都不交叠时放回存它时的屏幕（还接着的话），
  再不然放到第一块屏幕；太大就缩到这块屏幕的可见区域，再推回里面。
- **不在了的列表**：核心已经换成今天；Swift 认不出的键也当今天。不会打开空的、坏的列表，也不会崩。
- **第一个窗口的 `ErrandMain` 自动保存**：选了「两边保持一致」，比迁移简单：第一个窗口照旧先按 `ErrandMain` 摆好；有布局时用布局的位置覆盖，
  AppKit 随即把这个位置写回 `ErrandMain`。所以两边总是一样的；没有布局时（上次都关了）用 `ErrandMain`。侧边栏宽度也一样，
  分栏视图的 `ErrandMain.split` 自动保存照旧，有布局时以布局为准。
- **只有一个来源：Errand 自己恢复**。主窗口 `isRestorable = false`，系统的窗口恢复（`NSQuitAlwaysKeepsWindows` / restorable state）
  不会再建一份主窗口；快速添加、设置、帮助这些窗口本来就不恢复。
- **系统设置「关闭应用时关闭窗口」不起作用，是有意的**：这个设置默认是开着的（`NSQuitAlwaysKeepsWindows` 默认 false），
  照它做的话大多数人重启后什么都不恢复，正好违背这次的需求（用户要的就是「重启后要恢复窗口」）。Things 是否照它做发布说明没写。
  而且它只管系统的窗口恢复，Errand 的布局存在自己的库里，和在侧边栏里选了哪个列表一样是应用自己的状态。以后要加开关的话，放在 设置 → 常规。
- **试用库、冒烟、测试不写用户的布局**：布局在库里，不在偏好里。`--no-window-state`（冒烟脚本和所有测试的 `TestApp`）同时关掉布局的存取；
  测试要在自己的临时库上试恢复时加 `--restore-windows`（`TestApp(restoresWindows: true)`）：读写这个临时库的布局，尺寸仍不进共用的偏好。

## 测试

先写测试、看着失败，再实现：核心 `tests/window_state.rs` 一开始缺 `WindowState`、`save_window_layout` 编译失败；
Swift `WindowRestoreTests` 缺 `windowLayoutSaveDelay`、`saveWindowLayoutNow`、`clamp`、`sidebarWidth` 等编译失败；
实现后第一遍有一个失败（新开的窗口在显示之前就触发了保存，布局里没有它），在 `newWindow` 末尾补一次保存后全绿。

- 核心 `window_state.rs`（9 个）：存了按原顺序读回、再存整体替换、存空；新库是空的；关掉库文件再打开还在；
  删掉的项目、进垃圾箱的项目、删掉的领域 / 分组标题 / 标签、没有的 ID、认不出的键都回落到今天，留着的项目和 `repeating`、`upcoming` 不变；
  进垃圾箱回落、放回原处又能打开；存布局不改撤销菜单、不发通知、不递增 revision，⌘Z 撤销的还是上一条真正的命令；
  布局搜不到；`window_state` 列在 `DEVICE_LOCAL_TABLES`；坏尺寸整体拒绝、原布局不动。
- FFI `ffi_window_state.rs`、CLI `windows_prints_the_saved_window_layout`、契约样例 `window_layout.json`（Rust / Swift / C# 都重放）。
- Mac `WindowRestoreTests`（12 个）：
  - 三个窗口（收件箱、项目且 Slim Mode、日志），各自摆位置，B 是 key → 退出 → 在同一个库上重新启动：三个都回来，列表、侧边栏选中、
    位置大小（1pt 内）、Slim Mode 都对，key 窗口是 B，第一个恢复的窗口是关了只隐藏的那个；
  - 侧边栏宽度回来；
  - 退出前关掉一个，它不回来；全都关了，下次是一个显示今天的默认窗口；
  - 不退出（模拟崩溃）：新开窗口、换列表、移动后库里已经是新的布局；连着换四次列表只写一次（合并）；
  - 项目进了垃圾箱、领域删了：两个窗口都开今天；
  - 存一个远在所有屏幕之外、屏幕标识不存在的位置：回来时整个在某块屏幕的可见区域里，宽度不变；`clamp` 的单元测试（已在屏幕里不动、
    太大缩小、在第二块屏幕上不动、出界推回、找不到交叠时回到存它时的屏幕）；
  - 主窗口不交给系统恢复（`isRestorable == false`）；
  - 布局跟着库走（另一个库是空的）；不加 `--restore-windows` 的 `--no-window-state` 启动既不读也不写库里的布局。
- `LifecycleTests.TestApp` 加了 `restoresWindows` 参数（默认关，别的测试不变）。

回滚检查（把实现改坏再跑 `WindowRestoreTests`，每次都有对应的测试失败）：
- 核心：不回落 → `lists_that_are_gone_fall_back_to_today`、`a_project_in_the_trash_falls_back_until_it_is_put_back`；
  进垃圾箱的项目也当能打开 → 后者；存的时候不先清空 → `a_saved_layout_comes_back_in_the_same_order`、`saving_the_layout_is_not_undoable_and_notifies_nobody`。
- Mac：启动不恢复 → 5 个恢复测试；key 窗口取第一个 → 三窗口测试；隐藏的窗口也存 → 全都关了的测试；不恢复 Slim Mode → 三窗口测试；
  主窗口可恢复 → `testMainWindowsAreNotRestorableBySystem`；不合并 → `testSavingIsDebounced`；
  去掉「已在屏幕里就不动」→ `clamp` 单元测试。注意：这一条只有单元测试抓得到，跑出屏幕的集成测试仍然通过——AppKit 在 `orderFront`
  时自己会把带标题栏的窗口挪回屏幕，所以集成测试只证明「最后在屏幕里」，换屏、缩小的规则靠单元测试。

运行结果：
- `cd core && cargo test --no-fail-fast`：全绿（0 个失败）。`cargo clippy --all-targets -- -D warnings`、`cargo fmt --check`：通过。
- `scripts/swift-test.sh` 跑了两遍，都全绿（App 测试 318 个）。第一遍屏幕锁着，跳过的显示类测试：`CardLayoutTests` 5 个、
  `NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、`PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`、
  `ChecklistInteractionTests` 2 个；第二遍这些都跑了、都通过，跳过的只有截图探针。
- `scripts/csharp-binding-smoke.sh`：40/40 通过（多了 `window_layout.json`）。
- `scripts/app-smoke.sh`：ok。新加一步：在临时库上 `open -g -n --env ERRAND_DATA_DIR=… --args --no-window-state --restore-windows` 启动、
  SIGTERM 退出、再启动，日志里有「restored 1 window(s)」。
- 另外手动试了一次同样的临时库重启，并用 `errand windows` 看了布局。这次手动试用里调了一次 `errand show inbox`，它会激活应用，
  可能把试用窗口拉到了前面；之后没有再用。没有碰 `~/Applications`、`~/Library/Application Support/Errand` 和 app.errand.dev / app.daybook.dev 的偏好。

## 没做的、留给以后
- Windows 端还没有界面；核心、C# 绑定和契约样例已经能存取布局，坐标约定由 Windows 端自己定（WPF/WinUI 的屏幕坐标原点在左上角）。
- 全屏窗口按普通窗口存（存的是 `frame`），重启后不是全屏。最小化到 Dock 的窗口 `isVisible` 为假，现在**不存**，重启后不回来；这次没有为它写测试，要的话改成「看得见或最小化」。
- 「关闭应用时关闭窗口」的开关：见上文，有意不跟；要的话加在 设置 → 常规。
- 列表里的滚动位置、选中、卡片展开、标签筛选不存（Things 的发布说明只提到内容、尺寸、侧边栏）。
