# N3：窗口之间拖任务

分支 `w-n3`，从 main `ef0b198` 开出。没有推送，没有合进 main。

## 查证（先看 Things 怎么做）

来源（都用 curl 取，2026-12-23）：支持文章 2803582「Using Gestures」、2803580「Using Multiple Things Windows」、4001304「Today, Upcoming, Anytime, Someday」、6037627「Split Up Areas」。本机没有装 Things，没法实测 Mac 上的行为。

| 问题 | Things 的做法 | 依据 |
|---|---|---|
| 能不能在窗口之间拖任务 | 文章只在 iPad 一节写了：「with multiple Things windows open, you can drag and drop to-dos between different lists and insert them exactly in the desired spot」 | 2803582「Drag to-dos between windows (iPad only)」 |
| Mac 上为什么多开窗口 | 「when you want to drag & drop to-dos from one list to another」 | 2803580 第一段 |
| 一次拖几项 | 选中几项，拖其中一项，其余选中的一起拖过去 | 2803582「Drag and drop multiple to-dos at once」 |
| 拖进计划 | 拖到另一天就改开始日 | 2803582 的提示、4001304 |
| 放到各个列表分别是什么效果 | **文章没写** | — |
| 分组的今天里拖到别的组改不改归属 | **文章没写** | 6037627 只讲怎么打开分组 |

所以「放到某个列表 = 用移动菜单或日期命令移过去，再摆到放下的位置」是任务的要求，Things 的文章既没肯定也没否定。分组的今天只改日期：Errand 在今天里拖动（K4）本来就不改归属，跨窗口也一样。

## 做了什么

### 看到的现状
- **多选**：NSTableView 对每一个拖动的行都调用 `pasteboardWriterForRow`，所以选中几行就写几项 `app.errand.ids`，原来就是对的（测试 `testSeveralSelectedRowsGoInOneDropAndOneUndoRestoresThemAll` 检查拖放板上有 2 项）。
- **列表**：`acceptDrop` 把不在这个列表里的 ID 过滤掉，别的窗口拖来的什么也不做；`validateDrop` 却返回 `.move`，所以会显示插入线，放下后什么都没发生。
- **侧边栏**：本来就收任何窗口拖来的任务（同一个进程、同一个拖放类型）。这次补了测试 `testBSidebarTakesADropFromA`，第一次跑就通过，没有改代码。

### 核心：不加新命令，`todo.reorder` 把外来任务收进来
列表内拖动发的是 `Reorder { ids, list, after, before }`。原来随时、某天的分组和项目里的分组标题已经会「先移进这个组再排序」（F1、G2）。N3 把同样的做法推到所有可排序的列表（`ops.rs` 的 `place`）：

| 放到 | 不在这个列表里的任务先做什么 | 等于 |
|---|---|---|
| 收件箱 | 移到收件箱（没有项目、没有日期） | 移动菜单 › 收件箱 |
| 项目（不在分组下） | 移进项目；原来在分组下的离开分组 | 移动菜单 › 项目 |
| 项目里的分组标题下 | 移到这个分组下（任意项目来的都行，原来只收同一个项目的） | 移动菜单 › 分组 |
| 领域 | 移进领域，不在项目里 | 移动菜单 › 领域 |
| 随时 / 随时里的领域或项目组 | 不在随时里的改成随时（清掉日期和提醒）；组带领域或项目时同时移过去 | 日期 › 清除 + 移动 |
| 某天（同上） | 不在某天里的改成某天 | 日期 › 某天 |
| 今天 / 今晚 | 原来就会设今天 / 今晚 | 日期 › 今天 / 今晚 |
| 计划的某一天 | 原来就发 `setWhen on <day>`（Swift 的 `move(in: .upcoming, to: .day)`） | 日期 › 那一天 |

所有这些都在一条命令里，所以**一次放下是一个撤销组**；撤销栈在核心里，哪个窗口按 ⌘Z 都撤回同一步。今天里的任务拖进随时不改日期（它本来就在随时里）。项目不能进收件箱或项目（核心原来就报 `invalid_argument`，这次加了测试）。

因为没有新命令，FFI、CLI、C# 不用改；加了契约样例 `core/fixtures/contract/cross_window_drop.json`，Rust、Swift、C# 三处的重放器都读它。

### macOS 列表
- `validateDrop`：拖来的里面有项目行（别的窗口里所有项目、某天的项目行）就不接、不显示插入线——项目只能拖到侧边栏的领域上（K4），和以前一样。日志、垃圾箱、标签、重复、所有项目这些只读列表原来就返回空操作，没变。
- `acceptDrop`：不在这个列表里的 ID，先按核心的当前值做成行，插在放下的位置（`TaskListModel.insertRows`），接着走和列表内拖动完全一样的 `model.move` → `finishMove` → `store.move(ids, in: view, to: section, after:, before:)`。所以分组、相邻行、计划的哪一天、今晚，都和在这个列表里拖过来一样；放下的行在 B 里被选中，读屏照常播报位置。
- 新的小协议 `TaskReading`（`task(_:)`，CoreTaskStore 和 RecordingTaskStore 实现）：列表要读别的窗口拖来的任务的当前值。
- 两个窗口都是订阅同一个数据源，A 的行离开（或 A 还显示它时留着，比如 A 是随时、B 是今天，A 里多了黄星），B 里出现，不需要窗口之间直接通信。
- 改动都在 `TaskListView.swift`（`validateDrop`、`acceptDrop` 各几行，`tasks` 从 private 改成内部可见）、`TaskListOrganize.swift`（新的一节「别的窗口拖来的任务」）、`TaskListModel.swift`（`insertRows`）。没有碰 `MainWindowController.swift`、窗口和应用的接线、核心迁移（N2 的范围），也没碰清单拖动的代码（L1、N5 的范围）和分组标题的拖动。

## 截图
`docs/things-reference/errand-crosswindow-light.png`、`errand-crosswindow-dark.png`：两个窗口并排、收起侧边栏（文章 2803580 建议多窗口时这样）；左边收件箱里选中了「买胶带」「买纸箱」，右边「搬家」项目里插入线在「订车」和「退押金」之间，拖动的两行半透明地跟着。探针 `CrossWindowShotProbe`（`ERRAND_CROSSWINDOW_SHOTS=<目录>`），窗口 `orderBack`、离屏绘制，不抢前台。
**注意**：NSTableView 只在真实的拖动会话里画插入线，离屏绘制画不出来。插入线的位置由 B 的 `validateDrop` 定，线和拖动图像由探针按系统的样子（强调色细线、左端空心小圈）画上去。

参照图：这个任务没有附带新的参照图，所以 `docs/things-reference/` 里没有新拷进来的 Things 图片；查证全靠上面那几篇文章的文字。

## 测试
先写测试、看着它们失败，再实现。
- 核心 `errand-core/tests/cross_window_drop.rs`（11 个）：收件箱 → 项目两行之间；别的项目 → 分组标题下；分组下的 → 另一个项目；→ 领域（不在项目里）；项目里的 → 收件箱；→ 随时、某天；有日期的 → 随时；今天的 → 随时仍在今天；→ 今天、今晚；不同列表来的几项一次放下、一步撤销；项目不能进收件箱或项目。第一次跑 9 个失败（今天、今晚两个原来就过）。
- 契约样例 `cross_window_drop.json`：两项一次进项目（变更通知、撤销标签）、撤销、进分组、进领域、进某天、进收件箱。
- Swift `ErrandAppTests/CrossWindowDragTests.swift`（13 个，两个 `MainWindowController` 共用一个 `CoreTaskStore`，拖放经数据源和 NSDraggingInfo 替身模拟）：A 收件箱 → B 项目两行之间（A 的行离开）；→ 分组标题下；→ 今天、今晚（A 是随时时行留着、多了黄星）；分组的今天只改日期；→ 某天；→ 随时的领域组；→ 计划的某天；→ 领域；两行一次拖、在 A 里 ⌘Z 一步撤回；日志、垃圾箱、标签、重复、所有项目返回空操作；B 的侧边栏收 A 拖来的；同一个列表里拖动照旧只排序；别的窗口的项目行不进列表。第一次跑 11 个失败（侧边栏、只读列表两个原来就过）。
- 没有做真实鼠标在两个窗口之间拖的测试（任务里是可选的）。

回滚检查（改掉实现里的关键一行再跑）：
- 去掉 `acceptDrop` 里的 `insertRows` → `CrossWindowDragTests` 38 个断言失败；
- `validateDrop` 去掉外来项目行的判断 → `testAProjectRowFromAnotherWindowIsNotDroppedIntoAList` 失败；
- 核心 `place` 的项目一支改回只管同一项目 → `cross_window_drop` 3 个失败、契约样例失败。
每次改完都还原，工作区干净。

运行结果：
- `cd core && cargo test --no-fail-fast`：全绿。`cargo clippy --all-targets -- -D warnings`：通过。`cargo fmt --check`：第一遍新测试文件有格式差异，`cargo fmt` 后通过（只改了排版）。
- `scripts/swift-test.sh` 跑了两遍，都全绿：320 个测试，34 个跳过，0 失败。跳过的显示类测试（屏幕锁着）：`CardLayoutTests` 5 个、
  `NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、`PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`、
  `ChecklistInteractionTests` 2 个（L1 的清单拖动守卫：`testDraggingTheHandleReordersTheChecklistAndNeverStartsARowDrag`、`testTheTableRefusesARowDragThatStartsInsideTheChecklist`，要醒着的屏幕，这次没能在真实屏幕上验证 L1 没有回退）、
  `JumpStartScreenshot`；其余跳过的是截图探针（含新的 `CrossWindowShotProbe`）。
- `scripts/csharp-binding-smoke.sh`：40/40 通过（多了新的契约样例）。`scripts/app-smoke.sh`：ok（临时数据目录、`open -g -n`，不碰用户数据）。

## 没做的、留给以后
- Things 在 Mac 上到底支不支持跨窗口拖、各个列表放下的效果，文章没写、本机没法实测；现在的规则是「等于移动菜单或日期命令」。
- 分组的今天：放到别的领域、项目组只改日期，不改归属（文章没写 Things 怎么做）。
- 某天的任务拖进项目：照移动菜单保留某天，它在项目里排在「以后的项」那一段（项目列表把以后的项放在最后），不一定在插入线那个位置。
- 分组标题在窗口之间拖（2803582 的 iPad 提示「drag headings between Things windows」）没有做：现在分组标题只在本项目里拖，换项目用 ··· › 移动。
- Windows 端（`DataPackage`）没有做。
