# C4 报告：提醒（T17）、排期与系统适配

分支 `w-c4-reminders`，从 main `c2d5b34`（C1 重复、C2 录入、C3 组织已合并）分出，未变基、未合并。
Apple M5 Pro，macOS 27.2（arm64），Swift 6.4.4，cargo 1.97.1（rustup），.NET 11。

| 提交 | 内容 |
|---|---|
| `89531a8` | 核心：`reminder.rs`（ReminderPlanner）、`reminder.set` / `reminder.clear` / `repeat.materialise`，删掉 `debug_set_reminder` |
| `396aa7a` | FFI 追加导出、`plan_reminders`；契约样例 `reminders.json`；Rust / Swift / C# 三个重放器 |
| `7e8530b` | Mac：ReminderCoordinator、SystemNotificationCenter、ReminderService、ReminderPicker、行上铃铛、设置 › 提醒、未覆盖提示条、中英文文案 |
| `768e7cf` | 协调者审查后的修复：按库隔离预约、关闭时停止对账、容量收紧最多重跑一次；测试加超时；冒烟加提醒步骤 |
| （本提交） | 本报告 |

测试先行：每一步先写测试、跑一次确认失败（编译失败或断言失败），再实现。核心的 `tests/reminders.rs`、
`ffi_reminders.rs`、Swift 的 `ReminderCoordinatorTests`、`ReminderPickerModelTests`、`ReminderWiringTests` 都是这样写的。

## 1. 测试汇总

```
$ cd core && cargo test --no-fail-fast
合计 passed 343, failed 0, ignored 3（ignored 是原有的基准与崩溃注入测试）
  C4 新增：tests/reminders.rs 27 · reminder.rs 单元 3 · ffi_reminders.rs 5 · contract_fixtures（含 reminders.json）
$ cargo clippy --all-targets -- -D warnings     → 无警告
$ cargo fmt --all --check                       → 无差异

$ scripts/build-xcframework.sh && cd apps/macos && swift test
DaybookSidebarTests 19 · DaybookQuickFindTests 16 · DaybookPlatformTests 59 · DaybookListTests 84
DaybookCoreTests 2 · DaybookCoreStoreTests 67 · DaybookCommandsTests 39 · DaybookAppTests 56
TOTAL 342，失败 1：WindowFrameTests.testRestoringAWideWindowIsNotNarrowedByTheListCap（1266 ≠ 1300）
  这条与 C4 无关：在干净的 main c2d5b34 工作树上同样失败。本机当前显示器宽 1266 点（2532×1170 @2x），
  窗口恢复 1300 宽时被系统按屏幕宽度夹住。之前在更宽的显示器上它是通过的。
  C4 新增：ReminderCoordinatorTests 22 · ReminderPickerModelTests 5 · ReminderWiringTests 12

$ scripts/csharp-binding-smoke.sh
Total tests: 29, Passed: 29（含 reminders.json）

$ scripts/app-smoke.sh
23 个 smoke ok（含 C4 的 4 个：设置提醒并排到今天、规划在 23:59 预约、完成后取消预约、撤销后恢复），app smoke: ok
冒烟只调核心的规划，不碰通知中心；`--smoke` 时 ReminderService 根本不创建，GUI 启动那一次用临时 DAYBOOK_DATA_DIR，
对账不请求权限，而且只读写这个库命名空间下的预约（见 §6 第 1 条）。
```

`NewTaskUserPathTests` 在屏幕锁定时按设计跳过；这次运行没有跳过。

## 2. 退出条件「退出回跳、拒绝权限、容量不足及重复预约有明确结果」

| 条件 | 明确结果 | 证据 |
|---|---|---|
| **退出回跳** | 预约用不带时区的墙钟 `UNCalendarNotificationTrigger` 交给系统，应用退出后由系统弹出；点击 → `didReceive` → `item:` 走 `daybook://show?id=` 同一条定位；`occurrence:` 先 `repeat.materialise` 再定位；代理在 `applicationWillFinishLaunching` 里装上，库打开前的点击先存着 | `ReminderWiringTests.testClickingAnItemOrAnOccurrenceReveals`、`testClicksBeforeTheLibraryOpensAreKept`；`ReminderCoordinatorTests.testClickResolvesItemAndOccurrenceKeys`；`tests/reminders.rs::materialise_creates_the_copy_for_that_key_once_and_undoes`。**真实弹出和冷启动点击需要人工验证（§7）** |
| **拒绝权限** | 什么都不交给系统，状态为 `denied`、全部未覆盖，提示条「N 个提醒未能交给系统，最早 X」，设置 › 提醒显示「已拒绝：提醒未覆盖」和「打开系统设置」；到点后错过的只汇总一次 | `testDeniedPermissionBooksNothingAndReportsEverythingUncovered`、`testLaunchNeverRequestsPermissionAndDeniedShowsUncovered`、`testBannerShowsUncoveredCountAndEarliest`；`reminders.rs::missed_reminders_are_summarised_once`；契约样例 `accept: 0` 段 |
| **容量不足** | 按最近时间填满实测容量（初始 64，系统少持有就收紧，每次对账最多收紧并重跑一次），其余计入 `uncovered_count` / `earliest_uncovered`；更近的提醒会挤掉最远的 | `reminders.rs::capacity_is_filled_nearest_first_and_the_rest_is_reported`、`zero_capacity_means_everything_is_uncovered`；`testCapacityIsMeasuredFromWhatTheSystemAccepts`、`testACenterThatDropsBookingsDoesNotLoopForever`；契约样例 capacity 1 段 |
| **重复预约** | 未来期次按期次键 `occurrence:<rule>:<date>` 预约；副本生成（DayClock 或点击落实）后差集把它换成 `item:<id>`，同一时刻不会有两条；重复对账、并发触发都不产生重复预约 | `reminders.rs::future_occurrences_are_booked_and_the_key_moves_to_the_copy_when_it_is_generated`、`skipped_paused_and_reminderless_rules_are_not_booked`；`testConcurrentTriggersCoalesce`；契约样例最后一段（materialise → 键交接 → 撤销还原） |

## 3. UX 行

| 行 | 核心 | 界面/对账 |
|---|---|---|
| UX05 批量改期 | `ux05_batch_reschedule_updates_each_fire_time_and_one_undo_restores`：各自时刻保留，C 不加，旧预约按同一标识符**更新**，未确认前不算覆盖；一次撤销恢复 | 契约样例 `when.set` / `edit.undo` 段 |
| UX06 清除 When / 某天 | `ux06_clearing_when_or_someday_cancels_the_booking`（含移回收件箱）；B2 原有的 `tasks.rs::ux06_*` 改用真命令 | 「提示将移除提醒」的确认仍是 B3 的界面确认，C4 未改 |
| UX07 删除项目 | `ux07_trashing_a_project_stops_its_childrens_reminders_and_undo_restores`（垃圾箱、完成项目都让子任务停止） | — |
| UX14 立即模式入日志、重开 | `ux14_logged_items_do_not_remind_until_reopened`；`closing_or_deleting_removes_and_reopen_undo_restore_bring_it_back` | `testStoreChangesAndUndoAreReconciledWithoutAskingForPermission` |
| UX23 恢复快照 | 恢复走核心的变更回调（`View::ALL`），ReminderService 订阅了它，恢复后对账；规划读的是恢复后的库 | 未单独写测试（恢复本身由 B1 测试覆盖），见 §8 |

## 4. 新命令与 FFI（全部追加，不改已有签名）

- `Command::SetReminder { ids, time }` → `reminder.set`（批量；没有 When 日期的同时排到今天；模板拒绝，提醒随规则）。
- `Command::ClearReminder { ids }` → `reminder.clear`（批量，When 不变）。
- `Command::MaterialiseOccurrence { id, date }` → `repeat.materialise`（`repeat::materialise` + `ensure_pending_key`，返回副本 ID，已落实或已跳过返回 `invalid_argument`）。
- 三条都在 `commands.rs` 登记为 M2 并加进 `DELIVERED_EARLY`；`catalog.json` 已重新生成。`reminder.set` 原来是非批量，改成批量（§5.8 允许多选）。
- `Core::plan_reminders(now, zone, capacity, pending) -> ReminderPlan`（`reminder` 模块公开类型：`TimeZoneRules`、`TzTransition`、`PendingReminder`、`ReminderEntry`、`ReminderPlan`）。只读业务数据；在 settings 表记下上次对账时刻与系统确认的键（判断错过），不进撤销栈、不发通知。
- FFI：`FfiCommand::SetReminder / ClearReminder / MaterialiseOccurrence`，`DaybookCore::plan_reminders`，`FfiTimeZone`、`FfiTzTransition`、`FfiPendingReminder`、`FfiReminderEntry`、`FfiReminderPlan`。`FfiItemRow.reminder_time` 原来就有。
- 删掉 `Core::debug_set_reminder`；原来用它的测试改用 `reminder.set`（`tests/support/mod.rs::set_reminder`）；`repeat.rs` 里那个「别的连接改了副本」的冲突测试改成真的第二个连接写磁盘库。
- 没有新迁移（`reminder_time` 列和 CHECK 在 v1 就有）。

**规划规则**（design §4.6）：期望集合 = 开放、未回收、未入日志、非模板、父项目开放未回收的项（有 `start_date` 和 `reminder_time`），加上 366 天内有 `reminder_time` 的未落实期次；只取触发时刻晚于现在的；按（UTC 时刻，键）排序取前 `capacity` 个；与 `pending` 做差（只看 `item:` / `occurrence:` 前缀，别的标识符不动）。缺失时刻（春季拨快）顺延到切换点，重叠只取较早的一次。错过 = 上次对账到现在之间到点、且上次对账时系统没有持有的（副本按它的期次键也算），只在这一次报告。

## 5. Mac

- `DaybookPlatform/ReminderCoordinator.swift`：纯 Swift，`NotificationCenterClient` 协议后面是通知中心，规划器是闭包，测试里两者都是假的。只把回读后第二次规划确认的算作已覆盖；容量从 64 开始按系统实际持有收紧；触发串行、合并；失败按 5 / 30 / 120 秒重试；对账永远不请求权限，`requestPermission()` 期间状态为「等待授权」；`stop()` 后什么都不做。
- `DaybookPlatform/SystemNotificationCenter.swift`：UNUserNotificationCenter 适配与代理；`ReminderPreferences`（通知开关、声音，本机偏好）。
- `DaybookPlatform/LibraryNotificationCenter.swift`：按库隔离标识符（§6 第 1 条）。
- `DaybookApp/ReminderService.swift`：对账触发点 —— 启动、每次数据变更（命令、撤销/重做、DayClock 补生成、恢复都经变更回调）、应用回到前台（重读权限）、DayClock 跨日 / 唤醒 / 时区变化（`DayReport.reconcile_reminders`）、设置里改开关。点击回跳；退出时先 `stop()` 再关库。
- 界面：ReminderPicker（⇧⌘A：时间输入 + 09:00/12:00/15:00/18:00/20:00，无日期时标题「提醒 · 同时安排到今天」，有提醒时「移除提醒」）；Jump Start 底部「🔔 添加提醒」；行尾铃铛 + HH:MM（关闭的项不显示）、卡片里提醒芯片（× 只移除提醒）；读屏读出「提醒 HH:MM」；设置 › 提醒；列表上方提示条（未覆盖或错过，「知道了」后同样的数量不再提示）。
- 第一次设置提醒时（用户操作之后）才请求通知权限；设置 › 提醒的「去授权」也会请求。启动、冒烟都不会。

## 6. 协调者审查后修的两个问题与一个挂起（`768e7cf`）

协调者让我参考备份分支 `backup/copilot-c4-merge`（另一个误启动的 agent 做的合并）。我没有照搬，而是对每一点先写失败测试再修：

1. **试用库会删掉正式库的提醒**（真 bug）。系统的待触发列表按 bundle ID 共用，不按库：用 `DAYBOOK_DATA_DIR` 打开的试用库（包括冒烟的 GUI 启动）对账时，会把正式库的 `item:` 预约当成失效项取消；反过来也一样。修法：`LibraryNotificationCenter` 包住任何通知中心，默认库保留裸键（已有预约照常有效），其他库加上由解析后的绝对路径算出的稳定前缀（`lib-<sha256 前 12 字节>/`）；`pending` 只返回本库的键，`remove` 只碰本库的标识符，别的库的点击忽略。测试：`testAnotherLibrarysBookingsSurviveAReconcile`（含同名键取消）、`testNamespacesRoundTripAndIgnoreEachOther`、`testAClickForAnotherLibraryIsIgnored`、`ReminderWiringTests.testATrialLibraryLeavesTheDefaultLibrarysBookingsAlone`。备份里在 SystemNotificationCenter 内部做命名空间，我放在独立的装饰器里，这样协调器层的测试能用假中心验证。
2. **关闭后还会对账**（真 bug）。`stop()` 原来只断开订阅，排队的 Task 强持有协调器，退出时可能在库关闭后再调规划器。修法：`ReminderCoordinator.stop()`（取消重试、作废排队、之后的对账和权限请求都不做），各个 await 之后检查；`ReminderService.stop()` 先停协调器再断开，触发用弱引用。测试：`testStoppedCoordinatorDoesNothing`、`testStopDuringAReconcileDropsTheQueuedRun`、`testStopDropsTheQueuedRunEvenAfterTheFirstPassedItsChecks`、`ReminderWiringTests.testStopBeforeClosingTheStoreEndsReconciliation`、`testStopDuringAnInFlightReconcileEndsIt`。
3. **容量收紧可能无限重跑**（变异测试挂起暴露的）。原来系统少持有就收紧容量并立刻重跑，系统行为异常（一直少持有）时会一直重跑。修法：每次对账最多收紧并重跑一次。测试 `testACenterThatDropsBookingsDoesNotLoopForever`。异步测试都加了 5 秒超时，以后再挂会失败而不是卡住套件。

没有拿 README.md 的改动（README 属于协调者）。

## 7. 变异检查

Rust（`tests/reminders.rs` + 单元测试）：容量填充顺序、occurrence→item 键交接、夏令时缺口、夏令时重叠、关闭即移除、项目回收、错过只报一次、确认要求时刻一致、无日期排到今天、写入时刻、SetWhen 清除提醒、materialise 校验期次键、撤销恢复 —— 13 个全部被杀。只跑契约样例时也杀掉 6/8（项目回收和夏令时由 Rust 场景测试覆盖，样例固定 UTC）。

Swift（ReminderCoordinatorTests + ReminderWiringTests，每个变异 300 秒超时）：回读确认、拒绝时不预约、容量收紧、收紧只重跑一次、串行、外部标识符、stop 入口守卫、命名空间过滤、命名空间内取消、别的库点击、服务包装、stop 时停协调器 —— 12 个被杀。存活 1 个：`stop()` 里的 `again = false` 去掉后行为不变，因为循环条件 `while again && !stopped` 和入口守卫都已经挡住排队的一轮，属于等价变异，保留作双重保险。

## 8. 需要人工验证（没有做过，不要当成已验证）

我不能点系统弹窗，也不对正式 bundle 请求权限。以下步骤都用临时数据目录，不碰 `~/Applications/Daybook.app` 和正式数据：

1. **权限弹窗**：`scripts/build-daybook-app.sh`，`open -n apps/macos/build/Daybook.app --env DAYBOOK_DATA_DIR=/tmp/db-c4`，任选一项 ⇧⌘A 设置提醒 → 系统弹出通知授权。弹窗挂着时打开设置 › 提醒，应显示「等待授权…」；点「允许」后状态变「已允许」，覆盖数变为 1。
2. **拒绝**：在系统设置 › 通知里关掉 Daybook，回到 Daybook（回前台会重读权限）：设置显示「已拒绝：提醒未覆盖」和「打开系统设置」按钮（应打开通知设置）；列表上方出现「1 个提醒未能交给系统，最早 今天 HH:MM」。
3. **退出后弹出**：重新允许，给一项设两分钟后的提醒，⌘Q 退出，`pgrep -f Daybook.app` 确认已退出；到点应弹出横幅，标题是任务标题。
4. **点击冷启动**：点那条通知 → Daybook 启动并在所属列表里选中这项（stderr 有 `opened from notification item(...)`）。
5. **重复期次点击**：给「每周一」模板在重复规则里设 09:30 提醒，等或把系统时间调到下一个周一 09:30，点通知 → 生成那一期副本（未完成）并选中；再点一次不生成第二份。
6. **容量**：造 70 个带未来提醒的任务，设置 › 提醒应显示「已交给系统 64 个，未覆盖 6 个」，并给出最早未覆盖时间（如果系统实际上限不是 64，以显示的为准，日志里有 `notification capacity measured at N`）。
7. **夏令时、时区**：把系统时区改成 Europe/Berlin，给 2027-03-28 设 02:30，`getPendingNotificationRequests` 里应是 03:00；改回原时区后对账重算。
8. **试用库隔离**：正式库有一条待触发提醒时，用临时 DAYBOOK_DATA_DIR 启动并退出一次，正式库那条仍在（`log show --predicate 'process == "Daybook"'` 或系统通知中心里核对）。

## 9. 共享文件的改动（供合并审查）

- `core/daybook-core/src/lib.rs`：Command 追加三个变体与 ID、`plan_reminders`、`pub mod reminder`；删 `debug_set_reminder`。
- `core/daybook-core/src/commands.rs`：新增 `reminder.clear`、`repeat.materialise`，`reminder.set` 改为批量；`DELIVERED_EARLY` 追加三条。`core/fixtures/commands/catalog.json` 随之重新生成。
- `core/daybook-core/src/ops.rs`、`repeat.rs`（`is_clock_time` 挪到 `reminder.rs`）、`date.rs`（`epoch_days` / `from_epoch_days`）。
- `core/daybook-ffi/src/lib.rs`：只追加。
- 测试：`contract_fixtures.rs` 新步骤 `plan_reminders` 与 `resolve_value` 支持对象；`tests/support/mod.rs::set_reminder`；`tasks.rs`、`logbook_trash_dayclock.rs`、`repeat.rs`、`commands.rs` 改用真命令。
- Swift / C# 重放器：新步骤 `plan_reminders`、命令 `reminder.set` / `reminder.clear` / `repeat.materialise` / `when.anytime`。
- `apps/macos/Sources/DaybookStore`：`TaskRow.reminderTime`、`DayReport.reconcileReminders`、`ReminderEditing` 协议、`ReminderPlanEntry` / `ReminderPlanSummary`。
- `DaybookList`：`TaskListModel.Row.reminderTime`、行与卡片的提醒显示（`Chip.reminder`）。`noteExpansionChanged` 的先重载再动画顺序与清单的 owner 同步没有动。
- `DaybookApp`：`DaybookApplication`（`applicationWillFinishLaunching` 里创建 ReminderService，冒烟时不创建）、`MainWindowController`（提示条、`pickReminder`）、`AppCommandHandler`、`DatePicker`（添加提醒）、`SettingsWindow`（提醒分页）、`SmokeRun`。
- `DaybookCommands`：中英文文案；`MacKeymap.unboundByDesign` 加两条；`KeyDispatcherTests` / `CatalogConsistencyTests` 里「未交付的例子」从 `reminder.set` 换成 `window.new`。
- spike 的 `ReminderRequest` / `ReminderScheduler` 保留原样（DaybookSpike 还在用）。

## 10. 未解决的问题

1. `WindowFrameTests.testRestoringAWideWindowIsNotNarrowedByTheListCap` 在宽度不到 1300 点的显示器上失败（main 上同样失败），测试应改成按 `NSScreen.main.visibleFrame` 取不超过屏宽的尺寸。不是 C4 的改动，我没修。
2. 期次只看 366 天内的；更远的期次不在期望集合里，也不计入未覆盖（实际上容量 64 早就填满了）。
3. 错过汇总依赖库里的「上次对账时刻」：第一次对账、时钟回拨时没有区间，不报告。错过汇总不区分「权限被拒」和「超出容量」两种原因。
4. 规则 ID → 模板 ID 现在用 `repeatTemplates()` 逐个查规则（点击回跳时才用，量小）；如果以后模板很多，核心可以直接导出按规则 ID 查。
5. UX23（恢复快照后提醒一致）没有单独的端到端测试，只靠「恢复会发全量变更 → 对账」这条链。
6. 设置里关闭「发送提醒通知」时，按「全部未覆盖」显示；提示条在这种情况下也会出现，可能需要产品上决定是否隐藏。
7. Windows 端（Toast、AUMID）不在 C4 范围；C# 绑定和契约样例已经能跑 `plan_reminders`。

## 11. 对 docs 的修改建议（未改 docs）

- design.md §4.6：补一句「系统预约按 bundle ID 共用，非默认数据目录的预约标识符要加库前缀，避免试用库取消正式库的预约」。
- design.md §4.6：写明对账不请求权限，权限只在用户第一次设置提醒或在设置里点「去授权」时请求（冒烟、启动不弹窗）。
- design.md §4.6：「按最近时间填充平台实测容量」可以写明测法：从 64 起，系统持有数少于要求时收紧，每次对账最多重跑一次。
- ui-design.md §5.8：说明多选时间不同时输入框为空、有提醒时显示「移除提醒」；§5.10 提醒分页加「已交给系统 N 个，未覆盖 M 个」。
- requirements.md §7 C4：退出条件可注明「退出后弹出、点击冷启动、权限弹窗需人工验证」（同 A1）。
