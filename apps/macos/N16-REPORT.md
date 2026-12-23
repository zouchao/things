# N16 报告：垃圾箱空着时侧边栏不显示

用户原话：「垃圾箱，在没有任何垃圾的时候，不展示」。从 main 84108b2 开始。

## Things 怎么做

- 参考图：`sidebar-project-mac.png`（Things 3 Mac）日志那一组只有「日志」，下面没有垃圾箱；`sidebar-deadlines-mac.png`（Things 3 Mac）日志下面有灰色的「Trash」；`areas-sidebar-ios.jpg`（iPhone）也只有日志。所以 Things 的垃圾箱这一行有时有、有时没有，和用户的要求一致。
- 支持文章（用 curl 拉了支持页上列出的 32 篇）里没有一句话讲垃圾箱什么时候显示。Mac 发行说明里讲到垃圾箱的都是：往侧边栏垃圾箱上拖任务、拖项目，从垃圾箱拖出来，排序，清空垃圾箱；也没有说隐藏。
- 本机没装 Things，「空着就隐藏」这条规则是从截图读出来的，也正是用户要的。已写进 `docs/things-reference/README.md` 新的一节。

## 做了什么

**核心（Rust）**
- `Sidebar` 加 `trash_items`：垃圾箱视图的行数，不论完成与否（未完成、已完成、已取消的任务和项目都算）。跟着项目进垃圾箱的子项和分组标题不单算，和垃圾箱列表一致。分组标题不能单独进垃圾箱（删除标题时任务跟着走），所以「任务、项目、标题都没有」就等于这个数为 0。
- 在 `sidebar()` 已有的 `load_all` 结果上数，不多一次查询。原来的 `counts[Trash]` 只算未完成的任务，已完成的任务、项目进垃圾箱后它仍是 0，所以不能拿来用。
- FFI `FfiSidebar.trash_items`（只追加）。Swift 绑定是生成物，不提交。

**macOS**
- `SidebarSnapshot.trashCount`，`CoreTaskStore.sidebar()` 填它。
- `SidebarModel.showing`：窗口正打开的列表。日志那一组 = 日志 + （`trashCount > 0` 或正打开着垃圾箱时）垃圾箱。
- `SidebarController.select` / `open` 改选中时更新 `showing`，行变了就重载表格。数据变化本来就走 `store.subscribe` → `reload()`，所以别的窗口删东西、清空、恢复、撤销重做都会实时反映到每个窗口。
- 拖放：垃圾箱这一行不在，表格里就没有它，任务拖不上去。删除照旧可以用菜单或 ⌫ 键（`todo.delete`），它直接发命令，不经侧边栏。
- 侧边栏排序（N6）：没有「不属于领域的项目」时，原来是「垃圾箱下面的空行」接住项目（拿出领域）。垃圾箱不显示时，改成日志下面的空行接住。

**选择：打开着的垃圾箱变空**
- 正在看垃圾箱时清空、恢复最后一项，或别的窗口把它清空：这一行留着、保持选中，列表不跳，显示空的垃圾箱。用户切到别的列表后，这一行才收起。
- ⌘7（`nav.trash`）、快速查找跳到垃圾箱、重启后恢复到垃圾箱的窗口：垃圾箱是空的也照样打开，这一行在打开期间出现并选中，切走后收起。这样选中总有地方落，⌘7 不会因为行被隐藏而失效。
- 键盘 ↑↓ 在侧边栏里移动时直接跳过不存在的行。

**Windows**：`apps/windows` 只有核心绑定和测试（BindingSmoke、Errand.Core.Tests），没有界面，也没有侧边栏。C# 绑定会随 uniffi 自动带上 `TrashItems`，没有别的要改。等 Windows 有了侧边栏，用同一个字段做同样的规则即可。

## 测试（先写，看着失败，再实现）

- 核心 `logbook_trash_dayclock.rs::sidebar_counts_everything_in_the_trash_through_empty_restore_undo_and_redo`：已完成的任务算、项目算一行（子项和标题不算）、与垃圾箱列表行数一致；清空、撤销清空、重做清空、恢复最后一项、撤销删除、重做删除。
- FFI `ffi_organize.rs`：关闭的项目进垃圾箱是 1，清空后是 0。
- `SidebarModelTests`：`testTrashRowOnlyShowsWhenTheTrashHoldsSomething`（空、已完成任务、撤销、重做、恢复、项目、清空、撤销清空），`testAnEmptyTrashStaysWhileItIsTheOpenList`；原有三条行顺序的断言改成没有垃圾箱。
- `SidebarControllerTests`：别的命令让这一行出现、消失，选中不跳；打开着的垃圾箱清空后留着、切走收起；藏起来时逐行试放，什么都进不了垃圾箱。
- `SidebarReorderTests`：原来两条测试先放一件进垃圾箱；新增「垃圾箱空着时，日志下面的空行接住项目」。
- `TrashRowTests`（真实主窗口）：⌘7 打开空垃圾箱，这一行选中，切走收起；两个窗口，一个看垃圾箱一个看今天，清空后看今天的那个窗口去掉这一行，看垃圾箱的那个留着且不跳，撤销、重做两边同步。
- 回退检查：核心改回只算未完成任务 → 「a completed to-do counts」失败；模型改成永远显示 → 12 条断言失败；去掉「打开着就留着」→ 3 条失败。改回后全绿。
- `ListIconWiringTests` 原来假设垃圾箱总在侧边栏，测试里先删一件。

## 验证

- `cd core && cargo test --no-fail-fast`：518 通过，0 失败，4 忽略（基准）。`cargo clippy --all-targets -- -D warnings`、`cargo fmt --check` 干净。
- `scripts/swift-test.sh`：359 个测试，连续两轮（第 3、4 轮）全绿，34 个跳过：30 个截图探针、`JumpStartScreenshot`（要 `ERRAND_SCREENSHOT_DIR`），以及 3 个要亮屏解锁的显示测试（`ChecklistInteractionTests` 的 `testDraggingTheHandleReordersTheChecklistAndNeverStartsARowDrag`、`testEscapeDuringARealDragPutsTheItemBackWithoutACommand`、`testTheTableRefusesARowDragThatStartsInsideTheChecklist`）。
  - 第 2 轮有一次失败：`AreaUpcomingTests.testCompletingTheLastUpcomingRowWithImmediateLoggingLeavesNoEmptyHeader`。这条测试有 60ms 的离开计时，整套跑满负载时，第一句断言之前那一行已经走了（拿到的是最终状态）。单独跑 6 次全过。这是 ErrandList 里已有的时序抖动，N16 没碰 ErrandList，没有改它，留给负责列表的人看。
- `scripts/csharp-binding-smoke.sh`：44/44 通过。
- `scripts/app-smoke.sh`：ok（临时副本，临时数据目录，`open -n -g`）。

## 截图

`docs/things-reference/errand-trashhidden-1-empty-{light,dark}.png`：垃圾箱空着，日志下面直接是领域；`errand-trashhidden-2-something-{light,dark}.png`：删了一件，日志下面出现垃圾箱。同一份数据，选中「准备演示」。探针：`ERRAND_TRASHHIDDEN_SHOTS=<dir> swift test --filter TrashHiddenShotProbe`，窗口放在最后面（orderBack），不抢前台。

## 留意

- 和 N14 并行：`SidebarViews.swift` 只改了 `select` / `open`（约 192、266 行），没碰 `makeNewListMenu`（155 行）。
- 没有改字符串（没有新文案）。
