# B5 报告：集成（FFI 导出、真实 CoreTaskStore、应用外壳与菜单、开发包）

分支 `w-b5-integration`，基于 main `ede5833`。macOS 27.2（arm64），Swift 6.4.4，cargo 1.97.1（rustup），.NET 11。

提交（按步骤）：

| 提交 | 内容 |
|---|---|
| `d496856` | FFI 导出（daybook-ffi）、系统时钟、错误码清单，C# 文案表与测试 |
| `9133d75` + `6818dc0` | **核心改动**：⇧⌘Y 的 ChangeSet 漏视图（协调者批准，见 §2） |
| `c6dc99b` | 三份契约样例，Rust / Swift / C# 三个重放器 |
| `076a00e` | `CoreTaskStore`；删掉 `ViewRules.swift` 和模拟端 |
| `0fcb6b3` | 应用外壳：窗口、菜单与快捷键、DayClock、快速查找、帮助面板、设置与备份恢复 |
| `f0ec1e5` | 列表和侧边栏的文案改走 Localizer |
| `b5385fe` | 开发包 `Daybook.app` 与冒烟脚本 |

## 1. 测试汇总

```
$ cd core && cargo test                       # cargo 1.97.1
合计 passed 159, failed 0, ignored 3          # 原 142；新增 ffi_domain 14、clock 单测 2、log_completed 1
  ffi_domain.rs 14 passed · daybook_ffi unittests 2 passed · logbook_trash_dayclock 18 passed
  contract_fixtures 1 passed（4 份样例）· 其余与 B2 结束时相同
$ cargo clippy --all-targets -- -D warnings   → Finished，无警告
$ cargo fmt --check                           → 无差异

$ scripts/build-xcframework.sh && cd apps/macos && swift test
DaybookSidebarTests    19 passed
DaybookQuickFindTests  16 passed
DaybookPlatformTests   22 passed
DaybookListTests       57 passed      （原 54，新增 3）
DaybookCoreTests        2 passed      （契约重放器扩展到 4 份样例）
DaybookCoreStoreTests  48 passed      （新：B3 的 27 个用例 + 决策表 14 + 存储 7）
DaybookCommandsTests   35 passed
DaybookAppTests        13 passed      （新）
TOTAL 212, failures 0
swift build --build-tests：我们自己的模块 0 个 warning（生成的绑定模块是 Swift 5 模式，不计）

$ scripts/csharp-binding-smoke.sh
C# 调用 Rust 核心成功：买猫粮 -> completed，收到 2 次变更通知
Total tests: 25, Passed: 25               （原 14；新增 DomainTests 8，契约重放 1 → 4）

$ scripts/swift-binding-smoke.sh   → Swift 调用 Rust 核心成功
$ swift run ListDemo --smoke       → 七个视图都有输出（ListDemo 现在接内存里的真实核心）
```

189 → 212 个 Swift 测试：删掉的是 `DaybookStoreTests`（41 个 = 模拟端 27 + ViewRules 14），它们都**移到了 `DaybookCoreStoreTests`，改为对真实核心运行**，一个都没丢。

测试先行：`ffi_domain.rs`、三份样例、`CoreTaskStoreAcceptanceTests`、⇧⌘Y 的核心测试都是先写、看到失败（编译失败或断言失败）再实现。关键实现做了变异检查，下面每一处故意改坏后都有测试变红，之后已恢复：
- 不在锁外投递 DayClock 的变更：2 个 FFI 测试变红。
- `canceled` 报成 `completed`：1 个变红。
- 空白新任务行不丢掉：1 个变红。
- 排序 ID 不按列表顺序：1 个变红。
- 点到列表外不收起卡片：1 个变红。
- 命令表漏一条：1 个变红。
- 契约样例里改一个期望：Swift 重放器报出 2 处。

## 2. 对 `core/daybook-core/` 的改动（单独列出，供审查）

按约束先问了协调者，答复是"选 A，允许修这一处"。

- **问题**：`Command::LogCompleted`（⇧⌘Y）的 `ChangeSet.views` 只有 `[logbook]`。`ops::run` 用 `targets(command)` 取变更前的成员，⇧⌘Y 不带 ID，所以那一项是空的，被归档项离开的今天、随时和项目列表都漏掉了。B3 契约要求 views 覆盖变更前后的所有视图。现在 Mac 列表还会按 id 刷新，所以用户暂时看不出来；删掉 ViewRules 之后，按视图刷新的界面就会出问题。
- **测试**：`tests/logbook_trash_dayclock.rs::log_completed_names_the_views_and_lists_items_leave`，+25 行。修复前失败：`left: [Logbook]  right: [Today, Anytime, Logbook]`。
- **修复**：`src/ops.rs`，+18 / −10 行。抽出 `pending_log(conn)`，`apply` 里原来那段查询改成调用它。`run` 里只对 `LogCompleted` 用 pending ids 作为变更前成员，其他命令不变。`6818dc0` 只是把 `targets` 的文档注释挪回原位。
- **`targets()` 默认分支的检查**（协调者第 3 问）：落到 `_ => Vec::new()` 的还有 `CreateTodo/Create/CreateProject/CreateArea/CreateHeading` 和 `Undo/Redo`。
  - 新建类命令：变更前本来就没有这一项，变更后的成员从 `touched` 取，结果正确。
  - Undo/Redo：走 `store.undo_step`，不经过 `ops::run`。
  - DayClock 补归档：用 `all_memberships` 比较前后。
  - 结论：没有发现同类问题。
- 另外 `tests/contract_fixtures.rs`（Rust 重放器，测试代码）扩展了步骤类型，见 §4。没有改业务逻辑。

## 3. FFI 导出清单（`core/daybook-ffi/src/lib.rs`）

`daybook-ffi` 只做类型转换。字符串约定：
- 视图键：`inbox` … `trash`，或 `area:<id>` / `project:<id>` / `heading:<id>`。
- 移动目标：多一个 `no_list`。
- 排序列表：多一个 `evening`。

| 接口 | 对应 |
|---|---|
| `DaybookCore.open(path, day?)`：`day` 为空时读系统时间 | B1 §5 跟进第 2 条；B2 §7 `today` 行。时钟 `SystemClock` 写在 `daybook-ffi/src/clock.rs`（`localtime_r`，每次 `tzset`，时区变化后立即生效），核心没改 |
| `open_in_memory(day, time)`：可推进的时钟；`set_today(day)`、`today()` | 测试和契约样例用。系统时钟的句柄调 `set_today` 返回 `invalid_argument` |
| `execute(FfiCommand, expected: [FfiExpected])` → `FfiOutcome{created_id, unchanged, change}` | B2 §7 逐行：`create` `edit` `setStatus`（complete / cancel / reopen）`setWhen`（today / evening / anytime / someday / on）`setDeadline`（set / clear）`reorder` `move` `delete` `restore` `log_completed`，另有 project / area / heading.create、shift_when / shift_deadline、nudge。**期望版本**：B2 §7 冲突检测行（`execute_expecting`） |
| `view(key)` → `[FfiSection{kind, date?, heading_id?, heading_title?, rows}]`，`item(id)` → `FfiItemRow`（字段同 `ItemRow`，`when` 拆成 `start_bucket` + `start_date` + `evening`，`status` 含 `canceled`） | B2 §7 `query` 行和第 7 节末尾的 `canceled` |
| `sidebar()` → `FfiSidebar` | B2 §7 `sidebar` 行 |
| `delete_preview(ids)` | B2 §7 删除确认行 |
| `FfiChange.lists` | B2 §7 订阅行 |
| `set_log_mode` / `log_mode`、`notify_system_event(launch\|tick\|wake\|time_zone_changed)` → `FfiDayReport` | B2 §7 偏好与时钟行；B2 §8 第 7 条 |
| `Undo` / `Redo`（`FfiCommand`）、`history()` → `FfiHistory` | B1 §5 跟进第 1 条 |
| `snapshot()`、`snapshot_if_due()`、`snapshots()`、`restore(path)` | B1 §5 跟进第 3 条 |
| `command_catalog()`、`search(query, quick_find\|full)` | B4 §6 第 1 条 |
| `command_id(FfiCommand)`、`error_codes()` | 新增：重放器校验命令 ID；两端测试文案是否覆盖全部错误码（核心新增错误码时，这里的穷举 match 会编译失败） |
| `create_todo`、`complete`、`query` | A0，保留不变 |

**回调投递**：核心自己发出的变更（DayClock、恢复）原来只通知核心内部的订阅者，到不了界面层。现在 FFI 在核心里登记一个内部订阅者，它把变更放进队列。每个调用在同一把锁里取走自己产生的变更，释放锁后在调用线程上投递，所以界面层在回调里再调核心不会死锁（测试 `listener_can_reenter_the_core_from_a_day_change`）。

**错误码文案**：`restore_target_missing`、`conflict`、`nothing_to_undo` 等由 `From<CoreError>` 透传。
- Swift：`Localization/{en,zh-Hans}.json` 补了 `error.*`，`AppCommandTests.testEveryCoreErrorCodeHasTextInBothLanguages` 按 `error_codes()` 检查。
- C#：新增 `Daybook.Core/ErrorText.cs`，`DomainTests.EveryErrorCodeHasTextInBothLanguages` 做同样的检查。

## 4. 契约样例

新增 `core/fixtures/contract/` 三份：
- `undo_redo.json`：B1 §6 的序列（新建 → 完成 → 撤销 → 重做 → 新修改清空重做 → `nothing_to_redo`；另有空栈时 `nothing_to_undo`、菜单标签）。
- `trash_restore.json`：删除保留原归属 → 放回 → 原项目已在垃圾箱时报 `restore_target_missing`，选「无项目」后重发 → 撤销。
- `log_modes.json`：立即、次日、手动三种模式；DayClock Launch / Tick 跨日补归档，同日 Tick 没有通知；⇧⌘Y 第二次执行没有改动。这里记录的是修复后的正确行为（views 含 today、anytime、logbook）。

样例格式向后兼容，原有的 `create_query_complete.json` 一字未改。新增的步骤类型有：
- `view` / `expect_sections`：只比较样例里列出的行字段；
- `expect_history`、`set_log_mode`、`set_today`；
- `system_event` / `expect_report`；
- `expect_change` 里的 `lists`，以及可省略的 `revision`；
- `expect_no_change`（不能有通知）。

| 重放器 | 结果 |
|---|---|
| Rust `daybook-core/tests/contract_fixtures.rs` | `every_contract_fixture_replays` ok（4 份） |
| Swift `Tests/DaybookCoreTests/ContractFixtureTests.swift` | `testEveryContractFixtureReplays` passed（4 份） |
| C# `Daybook.Core.Tests/ContractFixtureTests.cs` | 4 个 Theory 全部 Passed |

## 5. `CoreTaskStore` 与 B3 的 27 个验收用例

`Sources/DaybookCoreStore/CoreTaskStore.swift` 实现 `TaskStore`，包住 `DaybookCore`。
- 主线程发出的命令，回调在同一轮主线程里投递（侧边栏计数同步刷新）。其他线程来的变更切回主线程（`testChangeFromAnotherThreadIsDeliveredOnMain`）。
- `FfiError` 转成 `StoreError`（同形）。

`Tests/DaybookCoreStoreTests/CoreTaskStoreAcceptanceTests.swift` 就是原来的 `MockTaskStoreTests.swift`（git 识别为改名），**27 个全部通过**。

模拟端独有的辅助方法换成了核心调用：

| 模拟端 | 换成 |
|---|---|
| `addProject` / `addArea` | `createProject` / `createArea`（`project.create` / `area.create`） |
| `task(_:)` | `item(id)` |
| `advance(to:)` | 改时钟后发 DayClock Tick |
| `MockTaskStore(logMode:)` | `setLogMode` |
| `commandCount` | 核心的 revision（每提交一个命令加一，失败不加） |
| `edits` | 订阅里收到的 ids |

**与模拟端的出入（逐条）**：
1. **项目本身是聚合视图里的一行**。核心把项目作为一行放进随时、某天等列表（Things 也是这样），模拟端没有这一行。涉及 `testCreateUsesTheListDefaults`、`testDeadlineOnAnInboxTaskTurnsItIntoAnytime`、`testRowsInAggregateViewsCarryTheirProjectNameAndTodayStar`：
   - 这些用例的辅助函数改为只比较任务；
   - 另加一条断言"项目自己是随时里的一行"；
   - 列表测试 `testAggregateRowShowsStarAndProjectName` 改为按 ID 找任务行，不再取第 0 行。
2. **多行移动的顺序**（`testMoveWithOnlyABeforeNeighbourGoesToTheTop`）：核心按参数顺序放，模拟端按列表顺序放。B3 契约写的是"被移动的行保持它们在列表里的相对顺序"，所以 `CoreTaskStore.move(_:in:…)` 先按当前列表顺序排好再发命令。用例本身没改。
3. **空白新建不入库**（UX01）：B3 的 ⌘N 原来先建一条空标题任务再展开卡片，核心不接受这种操作。现在列表模型先放一行本地占位（`new:<n>`）并展开卡片，第一次提交有内容时才调用 `create`；空着收起就丢掉，不入库、不占撤销。B3 的 `testCommandNCreatesBelowTheSelectionAndOpensTheCard` 原样通过，新增的 `testBlankNewTaskIsNotStoredAndTypedOneIsCreatedOnceBelowTheSelection` 覆盖了"空白不入库"和"只建一次"。

**`ViewRules.swift` 已删除**，模拟端 `MockTaskStore.swift` 也一起删了（它依赖这份规则，留着就是第二份规则）。
- `ViewRulesTests` 的 14 个决策表用例改为用真实命令造数据，再断言核心经 FFI 返回的视图成员（`Tests/DaybookCoreStoreTests/ViewRulesTests.swift`）。
- `TaskListModel` 原来用 `ViewRules.isEvening`，改为读行上的 `isEveningToday`：由 `CoreTaskStore` 从核心给的 `evening`、`start_date` 和今天得到，与核心 `is_evening_today` 是同一个比较。
- B3 的列表和侧边栏测试改用 `RecordingTaskStore`：包一层真实核心，记录 `edits`。

**开始日晚于截止日**（B2 §8 第 2 条）：`TaskRow.dateConflict` 比较两个日期。`AppCommandHandler.warnConflicts` 在排期或截止日命令之后逐个提示，两个值都保留。测试：`testStartAfterDeadlineIsFlaggedForTheUIButBothValuesAreKept`。

## 6. 应用外壳（`Sources/DaybookApp/`，可执行目标 `Daybook`）

- **数据**：`~/Library/Application Support/Daybook/daybook.sqlite`，快照在 `daybook.sqlite.backups/`（`AppPaths`），目录权限 0700。环境变量 `DAYBOOK_DATA_DIR` 可以改到别处（测试、并排试用）。
- **启动**：
  1. 打开磁盘库（迁移和收尾被打断的恢复由核心负责）；
  2. 装主菜单和按键监视器；
  3. `DayClockDriver` 发 Launch，补归档并做当天的每日快照；
  4. 之后每 60 秒 Tick，`NSWorkspace.didWakeNotification` 发 Wake，`NSSystemTimeZoneDidChange` 发 TimeZoneChanged，`NSSystemClockDidChange` 按 Wake 处理（`testDayClockDriverSendsLaunchTickWakeAndTimeZone`）；
  5. 窗口只 `orderFront`，不激活应用。
  启动日志写到 stderr，前缀 `daybook:`。
- **菜单与快捷键**：
  - `NSApp.mainMenu = CommandMenuBuilder.buildMainMenu(router:)`，再调用 `router.installKeyMonitor()`。
  - `FocusContext` 由 `MainWindowController.focusContext` 填写：第一响应者、选中数、最上层弹窗、组字状态。
  - **B3 列表的 `keyDown` 兜底已删除**（B3 §7 第 7 条）：`TaskTableView` 不再处理快捷键，B3 的按键测试改为经过真实的 `CommandRouter` → `AppCommandHandler` → `perform(commandID:)`（`Tests/DaybookListTests/KeyRouting.swift`）。
  - 路由器不认领的 Esc 按 AppKit 惯例走 `cancelOperation` 收起卡片。这是响应链的标准动作，不算第二个快捷键处理者。
  - 卡片备注里的 ⌘Return（`CardNotesView`）在应用里由按键监视器先消费，那段 keyDown 实际不会触发；本次没有删，见 §9 第 6 条。
- **命令**：`AppCommandHandler` 给目录里每一条已启用的命令都安排了去处（`testEveryEnabledCatalogCommandIsHandled`）。
  - 排期和截止日命令作用于全部选中项，一次撤销（`testSchedulingCommandsActOnTheSelectionAsOneUndoStep`），覆盖 ⌘T / ⌘E / ⌘R / ⌘O 等，也就是 B3 §5 T09 说的接线。
  - 删除项目前用 `delete_preview` 确认（UX07）。放回时原归属不在，弹出选择（UX08）。
- **布局**（UI01）：
  - 侧边栏 200–320；窗口宽度小于 760 时收起侧边栏；列表最大宽度 720 并居中；最小窗口 560×420。
  - 底部工具栏由 B4 的 `BottomToolbar` 生成，按钮可用条件与菜单同源，置灰时保留位置。
- **点击列表外收起卡片**（B3 §7 第 8 条）：`DaybookWindow` 在第一响应者变化时通知窗口控制器，新的第一响应者不在列表里就收起卡片并提交（`testClickingOutsideTheListCollapsesTheCardAndCommits`）。
- **快速查找面板**：`QuickFindPanel.swift`，接 B4 的 `QuickFindController`。搜索在后台线程调核心的 `search`。可以用 ⌘F、工具栏放大镜或 Type Travel 打开。
- **快捷键帮助面板**：`ShortcutHelpWindow.swift`，行数等于已启用命令数（`testShortcutHelpListsExactlyTheEnabledCommands`）。
- **文案走 Localizer**（B3 §7 第 6 条）：列表和侧边栏的 60 条文案改成资源键，通过 `DaybookList/L10n.swift` 查表。
  - B3 原有的中文断言固定界面语言后照样通过；
  - 另加了英文检查和键覆盖检查。
- **目录**：Swift 仍读打包的 `catalog.json`。`testCatalogFromTheFFIMatchesTheBundledCatalog` 检查它和 FFI 导出的 `command_catalog()` 一致（ID 与是否启用）。

## 7. 备份与恢复入口（设置 → 高级）

设置窗口（⌘,）：
- 「常规」页：移入日志模式（立即、次日、手动），并说明只影响之后关闭的项。
- 「高级」页：数据位置和「在访达中显示」；备份列表（时间 · 种类 · 应用版本 / 数据版本）；「立即备份」；「恢复…」，恢复前有确认框。

规则在 `BackupListModel` 里。`BackupListTests.testListsSnapshotsAndRestoresOnlyAfterConfirmation` 覆盖了三件事：
- 确认框说明会替换当前数据；
- 取消时数据不动；
- 确认后恢复，列表刷新出恢复前快照。

其余分页（提醒、日历事件、快速添加、集成）随对应功能交付，这次没有放空页面。

## 8. 完整流程与开发包

`scripts/app-smoke.sh` 依次做这些事：
1. 组装 release 版 `Daybook.app`（`scripts/build-daybook-app.sh`）。
2. 用 `ditto` 拷到临时目录（不在 /Applications）。
3. 用临时数据目录 `--smoke=write` 启动一次，再 `--smoke=verify` 启动一次。
4. 用 `open -g` 在后台启动一次（不激活、不抢前台），用 `pgrep` 确认进程在跑。

全程不碰 `~/Library/Application Support/Daybook`，跑完后这个目录仍然不存在。

```
==> codesign -dv
Executable=/private/var/folders/…/tmp.aUgHfydK1T/Daybook.app/Contents/MacOS/Daybook
Identifier=app.daybook.dev
Format=app bundle with Mach-O thin (arm64)
CodeDirectory v=20400 size=10824 flags=0x2(adhoc) hashes=332+3 location=embedded
Signature=adhoc
Info.plist entries=16
TeamIdentifier=not set
Sealed Resources version=2 rules=13 files=4
codesign verify: ok
==> smoke: write (first launch)
daybook: opened …/data/daybook.sqlite today=2026-12-19
daybook: smoke ok   daily snapshot on launch
daybook: smoke ok   new to-do is in the inbox
daybook: smoke ok   scheduled for today
daybook: smoke ok   completed
daybook: smoke ok   undo reopened it
daybook: smoke ok   still in today after undo
daybook: quit
==> smoke: verify (relaunch, then restore a snapshot)
daybook: opened …/data/daybook.sqlite today=2026-12-19
daybook: smoke ok   after relaunch the to-do is still there, open, in today
daybook: smoke ok   undo history cleared by the restart
daybook: smoke ok   a daily snapshot is listed
daybook: smoke ok   restored snapshot predates the to-do
daybook: smoke ok   restore replaced later changes
daybook: smoke ok   a pre-restore snapshot was kept
daybook: quit
==> launch the bundle without bringing it forward
50972 /private/var/folders/…/Daybook.app/Contents/MacOS/Daybook        ← pgrep -fl
library created at …/data-gui/daybook.sqlite
  backup: daily-1797686958627-….sqlite
still running after launch: 50972
app smoke: ok
```

说明：
- 冒烟流程（`SmokeRun.swift`）调用的是应用用的同一个 `CoreTaskStore`，没有点界面。界面层的同一条路径由 `AppCommandTests`、`StoreListControllerTests` 覆盖（真实 NSTableView，不上屏）。
- 日志里每次启动有一行 `sandbox_extension_issue_file_to_process failed … Operation not permitted`。它来自 LaunchServices，原因是这个终端运行在沙盒里，不影响结果。
- `build-xcframework.sh` 补了一步：release 构建时，先不带 `MACOSX_DEPLOYMENT_TARGET` 编一遍宿主机的过程宏。否则当前 Xcode 的 ld 产出的过程宏 dylib 加载不了（`mis-aligned LINKEDIT string pool`）。目标库本身仍按 13.0 编。debug 构建不受影响。

## 9. 需要用户人工验证的步骤（"日用一周"）

我没有亲眼看过界面，也没有用 VoiceOver 听过，下面这些都要人来做。

**开始**
```sh
OUT=~/Applications scripts/build-daybook-app.sh   # 或把 apps/macos/build/Daybook.app 拖到任意位置
open ~/Applications/Daybook.app                   # 首次打开若提示"无法验证开发者"：右键 → 打开
```
数据在 `~/Library/Application Support/Daybook/`。想先试用、不动正式数据：`open -n --env DAYBOOK_DATA_DIR=/tmp/daybook-try ~/Applications/Daybook.app`。不能写成 `DAYBOOK_DATA_DIR=… open …`：`open` 经 launchd 启动应用，不继承终端的环境变量，那样会直接用正式数据目录。

**第一天：把流程走一遍**（每一步都看列表和侧边栏计数是否立即变化）
1. ⌘N 新建并输入标题，按 ↩ 收起。再按一次 ⌘N，什么都不写就按 Esc：不应留下空任务，⌘Z 也不应撤销出一个空任务。
2. 选中后依次按 ⌘T、⌘E，再试 ⌘S 选日期、⇧⌘D 设截止日：任务应进入今天或今晚、计划。
   - 设一个早于开始日的截止日，应弹出提示，两个日期都保留。
3. ⌘K 完成、⌥⌘K 取消、⌘Z / ⇧⌘Z 撤销重做，⇧⌘Y 移入日志。
4. 删除一个含任务的项目：应提示受影响数量。到垃圾箱「放回原处」（菜单 → 项目 → 放回原处）。
5. ⌘F 或直接在列表里打字：快速查找面板应打开。用中文输入法输入，组字期间按 ↩ 只是选字。
6. ⌘? 打开快捷键面板，⌘, 打开设置：切换移入日志模式；在「高级」里立即备份，再恢复一份，确认框出现后选取消，数据应不变。
7. ⌘Q 退出再打开：数据都在，撤销栈为空。

**接下来几天：每天看这些**
- 第二天打开（或让 Mac 隔夜睡眠后唤醒）：
  - 次日模式下，昨天完成的项应自动进入日志；
  - 设置 → 高级里应多一份当天的每日快照；
  - 计划视图里排在今天的任务应进入今天。
- 改一次系统时区（或出差）：存下的日期不变，只有"今天"跟着变。
- 拖拽手感：今天 ↔ 今晚、项目内排序、拖到侧边栏、计划视图里拖到某天。B3 §6 的步骤仍然适用。
- 窗口拉窄到 760 以下时侧边栏应收起；拉宽时列表最大 720 并居中。
- VoiceOver（⌘F5）：任务行读出"标题，未完成，今天，项目名"；移动后读出新位置。
- 卡片展开后点侧边栏或空白处：卡片收起，修改已保存。
- 每天在 Console.app 里过滤 `daybook:`，看 DayClock 的 `day clock launch/wake/tick` 日志里有没有 `snapshot_error`。

**发现问题时**：记下时间。数据文件和快照都在上面的目录里，「恢复」能回到当天早上的快照（恢复前会自动再做一份，可以再恢复回来）。

## 10. 未解决的问题

1. **Jump Start 是 M1 简化版**：按钮加日期选择器（`DatePicker.swift`）。自然语言输入随 T19，提醒随 T17。
2. **几个命令只有最小实现**：
   - `todo.duplicate`：只复制标题和备注（清单、标签随 M2）；
   - 新建项目、领域、分组标题用一个输入框，而不是 ui-design §5.10 说的"创建后进入标题编辑"；
   - `nav.back`：回到随时（还没有导航历史）；
   - 快速跳转里的「有截止日期」「重复任务」先跳到计划视图（过滤视图随 C3）；
   - 「继续搜索」的结果页、标签随 C3 / T16。
3. **侧边栏底部的「+ 新建列表 / ⚙」按钮没做**（ui-design §5.10）。同样的功能可以从菜单（文件 → 新建项目 / 新建领域，应用菜单 → 设置）和快捷键进入。
4. **快速查找里的领域和分组标题**仍然用 B4 的 `StaticQuickFindSources`（空），核心的 `search` 只返回任务和项目（B4 §6 第 2 条）。
5. **Swift 仍读打包的 `catalog.json`**：FFI 已经导出 `command_catalog()`，测试保证两者一致。没有改成调用 FFI，因为 `DaybookCommands` 是纯 Swift 模块，`KeyDispatcher` 的测试不需要核心。要改的话，可以在 `DaybookApp` 里用 FFI 的结果构造 `CommandCatalog`。
6. **卡片备注里 ⌘Return 的 keyDown**（`CardNotesView`）在应用里被按键监视器先消费，那段代码实际不会触发。B3 §7 第 7 条只点名列表的兜底，所以这次没删；建议后续删掉，统一走 `todo.save_close`。
7. **快速查找面板用 50ms 定时器读模型**来显示异步到达的结果。结果表很小，开销可以忽略，但改成回调会更干净。
8. **`CoreTaskStore.query` 在主线程调核心**（1 万任务时每个视图约 9ms，见 B2）。B5 没有做后台读。
9. **侧边栏的进度环、分组标题的操作**（UI20）仍未做，原因见 B3 §7。
10. **Windows 侧**：`ErrorText.cs` 是临时的字典表，WinUI 接资源系统（.resw）后要迁过去。

## 11. 对 docs 的修改建议（这次没改 docs）

- design.md §2.1：补一句"核心自己发出的变更（DayClock、恢复）同样在锁外、在调用线程上投递；FFI 用待投递队列保证这一点"。
- design.md §5：
  - 数据位置补上文件名 `daybook.sqlite` 和快照目录 `daybook.sqlite.backups/`；
  - 补上开发用的 `DAYBOOK_DATA_DIR`；
  - 开发包的 bundle ID 是 `app.daybook.dev`，正式版需要另定（建议 `app.daybook`）。
- design.md §6：
  - 仓库结构补上 `Sources/DaybookCoreStore`（TaskStore 的真实实现）、`Sources/DaybookApp` 和 `Sources/Daybook`（应用），以及 `scripts/build-daybook-app.sh`、`scripts/app-smoke.sh`；
  - 写明 release 构建要先编宿主机的过程宏（见 §8）。
- design.md §7 第 3 条：契约样例的步骤类型列表（`view`、`expect_history`、`set_today`、`system_event`、`expect_no_change`），三个重放器要同步支持。
- requirements.md §2.2：写明"项目本身作为一行出现在随时、某天等聚合视图"（核心已经这样做，B3 的模拟端没有）。
- ui-design.md §5.2 / §11 UX01：写明"⌘N 先显示本地空白行，有内容才入库；空着收起不留痕迹"。
- ui-design.md §5.10：「常规」页的移入日志三档文案（立即 / 次日 / 手动）在本次资源表里。
