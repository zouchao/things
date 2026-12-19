# B2 报告：领域模块（视图推导、任务命令、入日志、垃圾箱、DayClock）

分支 `w-b2-domain`，基于 main `ea94f5b`。工具链：cargo 1.97.1（rustup），Swift 6.4.4。

提交（按功能小步）：
- `504b02d` 在命令目录登记 B2 新命令（含协调者授权的 Swift 键位表与中英文条目）
- `ccb00f9` 领域核心：视图推导、任务命令、垃圾箱、入日志、DayClock，以及决策表和任务测试
- `4a0c048` 搜索过滤垃圾箱和墓碑（A3 遗留）
- `6bd9ee2` 入日志、垃圾箱、DayClock 的 UX 场景测试
- `283e520` 撤销属性测试，以及 ChangeSet 视图测试
- 最后一个提交：行上的 `container_title`（B3 契约要求）和本报告

## 1. 验证结果

```
$ cd core && cargo test
unittests (daybook-core)      ok. 2 passed            ← 新增：date.rs 的日历日解析与运算
tests/backup.rs               ok. 12 passed; 1 ignored
tests/commands.rs             ok. 9 passed            ← 原 8 个 + batch_flag_matches_the_command_shape
tests/contract_fixtures.rs    ok. 1 passed
tests/contract_smoke.rs       ok. 5 passed
tests/file_store.rs           ok. 7 passed; 1 ignored
tests/logbook_trash_dayclock  ok. 17 passed           ← 新增
tests/migrations.rs           ok. 8 passed
tests/search.rs               ok. 13 passed           ← 原 12 个 + 垃圾箱/墓碑过滤
tests/search_bench.rs         ok. 0 passed; 1 ignored
tests/seed.rs                 ok. 3 passed
tests/tasks.rs                ok. 23 passed           ← 新增
tests/undo.rs                 ok. 14 passed
tests/undo_property.rs        ok. 4 passed            ← 新增（proptest，64 组随机序列）
tests/views.rs                ok. 20 passed           ← 新增
tests/ffi_surface.rs          ok. 4 passed
合计 passed 142, failed 0, ignored 3（原有 74 个全部通过，新增 68 个；3 个 ignored 是原来的基准和崩溃辅助测试）

$ cargo clippy --all-targets -- -D warnings    → Finished，无警告
$ cargo fmt --check                            → 无差异

$ scripts/build-xcframework.sh && cd apps/macos && swift test
DaybookQuickFindTests 16、DaybookPlatformTests 22、DaybookListTests 9、DaybookCoreTests 2、
DaybookCommandsTests 35，全部 0 failures（84 个，与 B4 结束时一致）；swift build 无 warning
```

契约样例 `create_query_complete.json` 没有改动，Rust、FFI（`ffi_surface`）、Swift（`ContractFixtureTests`）都能重放通过。新命令 FFI 还没导出，所以这次没有新增样例。

**测试先行：做到了哪些，哪里没做到。**
- 搜索过滤是严格先写测试的：测试先失败（返回了垃圾箱里的 4 行），实现后才通过。
- 领域核心（视图、命令、DayClock）是先写的实现，场景测试后补，没有做到"先看测试失败"。为了确认这些测试真能抓到问题，逐模块做了变异检查：故意改坏规则，确认测试变红，再恢复。

| 故意改坏的地方 | 变红的测试 |
|---|---|
| 到期不再覆盖休眠；休眠项目的子项不再跟随 | `decision_table_rows`、`row8_…`、`dormant_project_children_…`（3 个） |
| 不检查期望版本；不检查邻居是否相邻；空白新建照样入库 | `stale_expected_version_…`、`batch_conflict_…`、`reorder_with_stale_neighbours_…`、`ux01_…`（4 个） |
| 次日模式当场入日志；不检查原归属；关闭项不再冻结在关闭日 | logbook_trash_dayclock 中 10 个 |
| DayClock 不补归档 | logbook_trash_dayclock 中 6 个 |
| 只在 FTS 路径去掉垃圾箱过滤 | `search_skips_trash_and_tombstones_on_both_paths` |
| 撤销时不还原 `trashed_at` | `undoing_every_group_restores_the_business_projection`（proptest 自动缩小到最小失败序列） |

性能粗测：基准种子（1 万任务、50 项目），release 构建，每个系统视图查询约 9ms，侧边栏约 10ms（一次性计时脚本，没有提交）。

## 2. §2.2 决策表 → 测试（`tests/views.rs`）

`decision_table_rows` 是表驱动测试，每行一个用例。每个用例都用真实命令造数据，再逐个查询七个系统视图，断言该任务恰好出现在期望的视图里，并且每个视图里只出现一行。D = 2026-12-18。

| 决策表行 | 用例名（表内） | 补充规则的单独测试 |
|---|---|---|
| 未整理、无归属 / 无 → 收件箱 | `row1 unfiled, no deadline -> inbox` | `row1_filing_into_an_area_or_project_without_a_date_makes_it_anytime` |
| 随时 / 无 → 随时 | `row2 …` | — |
| 随时 / > D → 随时、计划 | `row3 …` | `row3_upcoming_groups_an_anytime_deadline_by_its_deadline_with_flag` |
| ≤ D / 任意 → 今天、随时 | `row4 …`（开始日为今天或过去，截止日无、过去、未来三种） | `row4_only_a_past_deadline_is_overdue` |
| > D / 无或 > D → 计划 | `row5 …`（两种） | `row5_future_start_groups_by_start_date_and_shows_once` |
| 随时 / ≤ D → 今天、随时 | `row6 …`（截止日为今天、过去） | `row6_due_does_not_rewrite_the_original_when` |
| 某天 / 无或 > D → 某天 | `row7 …`（两种） | — |
| 未来或某天 / ≤ D → 今天 | `row8 …`（三种） | `row8_due_overrides_dormancy_and_removing_the_deadline_restores_it` |

**边界与优先级**
- 收件箱项设截止日转为随时：`boundary_deadline_on_an_inbox_item_files_it_as_anytime`
- 清除排期回随时，不回收件箱：`boundary_clearing_the_schedule_goes_to_anytime_not_the_inbox`
- 开始日晚于截止日，两个值都保留：`boundary_start_after_deadline_keeps_both_values`。冲突提示由界面负责，见 §8。
- 今晚只在当天分组：`boundary_evening_groups_only_on_its_own_day`
- 休眠项目：`dormant_project_children_follow_it_unless_scheduled_or_due`、`project_reaching_its_start_day_enters_today_without_dating_children`
- 关闭或回收的项目不贡献活动子项：`closed_or_trashed_project_contributes_no_active_children`
- 优先级 垃圾箱 > 日志 > 决策表：`priority_trash_then_logbook_then_table`
- 计划视图分组（7 天逐日，之后按月，另有 2 个空月份作拖放目标）：`upcoming_has_seven_daily_groups_then_months_with_two_empty_targets`
- 今天的计数只算未完成项：`todays_count_only_counts_open_items`
- 行尾显示所属项目或领域名（B3 契约的 `containerTitle`）：`rows_carry_their_container_title`
- 项目按分组标题分节：`project_view_groups_by_heading_in_heading_order`；领域、分组标题列表在 `row1_…`、`create_uses_the_lists_defaults` 里覆盖

## 3. UX 验收场景

| 场景 | 测试 | 结果 | 交给谁 |
|---|---|---|---|
| UX01 | `tasks::ux01_blank_new_todo_is_not_stored_and_takes_no_undo_step` | 通过。只有空白不入库、不占撤销、不通知、不消耗 revision。只填备注会入库，标题存空串。 | 本地化的"无标题"占位由 B3 显示 |
| UX05 | `tasks::ux05_batch_reschedule_keeps_each_reminder_time_and_undoes_once` | 通过（核心部分）。各自保留提醒时刻，C 不会被加上提醒，一次撤销恢复原日期。 | 取消旧预约、补新预约由 C4 的 ReminderPlanner 对账 |
| UX06 | `tasks::ux06_clearing_when_or_someday_drops_reminder_and_evening_keeps_deadline` | 通过。改成随时或某天时清除提醒和今晚，保留截止日。 | "提示将移除提醒 / 取消不写入"由 B3 的确认框负责，取消就不发命令 |
| UX07 | `logbook_trash_dayclock::ux07_delete_project_subtree_preview_trash_and_undo` | 通过。`delete_preview` 返回受影响数量（3 项、1 个分组标题），且只读。确认后整棵子树进垃圾箱，撤销后项目视图与删除前完全相同（顺序、分组、归属、提醒）。 | 确认框由 B3 负责 |
| UX08 | `logbook_trash_dayclock::ux08_restore_when_the_original_home_is_gone`、`restore_returns_to_the_original_home_by_default` | 通过。原归属不存在时返回 `restore_target_missing`（附 ID），项仍在垃圾箱。带 `to: NoList` 重发后清除失效引用，保留截止日和备注。 | "选择新归属"弹窗由 B3/B5 负责；标签（T16）是 M2 |
| UX09 | `tasks::ux09_batch_only_touches_the_field_the_user_changed`，以及 `batch_with_a_missing_id_fails_as_a_whole`、`batch_conflict_rolls_back_the_whole_batch` | 通过（核心部分）。批量只改用户操作的字段，任一项失败整组回滚。 | 标签和混合态属于 T16（M2，C3）；这里用截止日验证了同一条规则 |
| UX13 | `logbook_trash_dayclock::ux13_three_log_modes_on_completion_and_next_day_wake` | 通过。三种模式完成后计数都立即减一：立即模式当天入日志；次日模式唤醒跨日后入日志；手动模式仍保留划线，执行两次手动归档只留一条。 | 划线动画由 B3 负责 |
| UX14 | `logbook_trash_dayclock::ux14_switching_mode_does_not_rewrite_already_closed_items` | 通过。已取消项不受切换模式影响（不会被追溯入日志）；手动归档后只在日志里；重开后回到今天的今晚组，提醒时刻仍在。 | 重新预约提醒由 C4 负责 |
| UX15 | `logbook_trash_dayclock::ux15_deadline_then_start_then_the_day_arrives` | 通过。先同时在随时和计划（25 日一组一行）；设开始日后只在计划（21 日一行）；推进到 21 日，Tick 后进入今天和随时，各一行，通知列出 today、upcoming、anytime。 | — |

## 4. 批量撤销、冲突、跨日、时区、回拨、属性测试

| 项 | 测试 |
|---|---|
| 批量一次撤销 | `tasks::batch_when_is_one_undo_group`、`undo::batch_complete_undoes_as_one_group`（B1）、UX05、UX07 |
| 批量整组失败 | `tasks::batch_with_a_missing_id_fails_as_a_whole`、`tasks::ux09_…` |
| 期望版本冲突（§2.1） | `tasks::stale_expected_version_is_a_conflict_and_writes_nothing`、`tasks::batch_conflict_rolls_back_the_whole_batch` |
| 排序邻居过期是冲突 | `tasks::reorder_with_stale_neighbours_is_a_conflict` |
| 跨零点 | `logbook_trash_dayclock::day_clock_crossing_midnight_notifies_once_and_ticks_are_quiet`、`ux13_…`、`ux15_…`、`views::boundary_evening_groups_only_on_its_own_day` |
| 跨时区 | `logbook_trash_dayclock::time_zone_change_moves_today_but_never_the_stored_dates`（东京 19 日飞到洛杉矶 18 日：存下的开始日、截止日、关闭日都不变，只有"今天"变了） |
| 日期回拨 | `logbook_trash_dayclock::clock_going_back_does_not_unarchive_or_double_archive` |
| 启动与重启 | `day_clock_without_a_launch_still_archives_on_first_use`、`day_clock_state_survives_a_restart` |
| 每日快照 | `day_clock_takes_the_daily_snapshot_on_launch_and_day_change` |
| 属性测试（§7 第 2 条） | `undo_property::undoing_every_group_restores_the_business_projection`。随机生成 16 种命令，最多 46 组，加上 4 个准备组，共 50 组（撤销上限）。全部撤销后，七个视图和领域列表的业务投影（忽略版本号）以及侧边栏计数都和开始时相同。被拒绝或无改动的命令不留撤销组。 |
| 超限淘汰 / 撤销后分叉 | `undo_property::only_the_last_fifty_groups_can_be_undone`、`undo_property::a_new_change_after_undo_drops_the_redo_branch` |
| ChangeSet 列出真实视图（B1 §6 第 3 条） | `undo_property::change_sets_name_the_views_items_left_and_entered`（包括撤销和重做） |
| 搜索过滤垃圾箱和墓碑（A3 遗留） | `search::search_skips_trash_and_tombstones_on_both_paths`：instr 和 FTS 两条路径、两种范围都覆盖，回收项目里的任务也查不到，恢复后又能查到 |

## 5. 命令清单与 B4 目录

按协调者的答复：含义不同的操作用新 ID，不复用旧 ID。新增 6 个 ID，阶段都是 M1，都已启用。其余命令复用目录里含义一致的已有 ID。所有命令都会进撤销栈（撤销/重做本身除外）。**没有改动的命令**（标题没变、已经关闭的项再点完成、没有待归档项时 ⇧⌘Y、空白新建）不提交、不进撤销栈、不通知，`Outcome::unchanged()` 返回 true。

| `Command` 变体 | 命令 ID | 批量 | 目录状态 |
|---|---|---|---|
| `CreateTodo { title }`（A0）、`Create(NewTodo)` | `todo.create` | 否 | 已有 |
| `CreateProject` | `project.create` | 否 | 已有 |
| `CreateArea` | **`area.create`** | 否 | 新增 |
| `CreateHeading` | `heading.create` | 否 | 已有 |
| `Edit { id, title, notes }` | `todo.save_close` | 否 | 已有（协调者确认含义一致） |
| `Complete` | `todo.complete` | 是 | 已有 |
| `Cancel` | `todo.cancel` | 是 | 已有 |
| `Reopen` | **`todo.reopen`** | 是 | 新增 |
| `LogCompleted` | `todo.log_completed` | 否（作用于全部待归档项） | 已有 |
| `SetWhen` 今天 / 今晚 / 随时（也就是清除排期）/ 某天 | `when.today` / `when.evening` / `when.anytime` / `when.someday` | 是 | 已有 |
| `SetWhen` 具体日期（Jump Start 选日期、计划视图拖到某天或某月） | **`when.set`** | 是 | 新增 |
| `ShiftWhen` ±1 天 / ±1 周 | `when.next_day` / `when.prev_day` / `when.next_week` / `when.prev_week` | 是 | 已有 |
| `SetDeadline` | `deadline.set` | 是 | 已有 |
| `ClearDeadline` | **`deadline.clear`** | 是 | 新增 |
| `ShiftDeadline` | `deadline.next_day` / `prev_day` / `next_week` / `prev_week` | 是 | 已有 |
| `Move { ids, to }` | `todo.move` | 是 | 已有 |
| `Reorder { ids, list, after, before }` | **`todo.reorder`** | 是 | 新增 |
| `Nudge` 上 / 下 / 顶 / 底 | `todo.move_up` / `move_down` / `move_top` / `move_bottom` | 是 | 已有 |
| `Delete` | `todo.delete` | 是 | 已有 |
| `Restore { ids, to }` | **`todo.restore`** | 是 | 新增 |
| `Undo` / `Redo` | `edit.undo` / `edit.redo` | — | 已有 |

`tests/commands.rs` 的穷举 match 已经登记全部 22 个变体。新增的 `batch_flag_matches_the_command_shape` 检查：带 `ids` 的变体在目录里标为批量，其余不标。`core/fixtures/commands/catalog.json` 已重新生成（共 79 条，已启用 62 条）。

**Swift 侧加的条目**（协调者授权：只加条目，不改结构）：
- `apps/macos/Sources/DaybookCommands/MacKeymap.swift` 的 `unboundByDesign` 新增 6 条。ui-design §7 没有给这些命令分配键位：
  - `area.create`：侧栏底部菜单
  - `todo.reopen`：点关闭行的复选框
  - `todo.restore`：垃圾箱行菜单，或从垃圾箱拖出
  - `todo.reorder`：拖放，键盘用 `todo.move_up/down`
  - `when.set`：Jump Start 选日期，或计划视图里放下
  - `deadline.clear`：截止日期选择器里的清除按钮
- `Localization/en.json` 和 `zh-Hans.json` 各加 6 条：New Area / 新建领域、Reopen / 重新打开、Put Back / 放回原处、Reorder / 调整顺序、Start On Date / 开始于指定日期、Clear Deadline / 清除截止日期。

## 6. 公开 API 改动（daybook-core）

**新增类型**（`domain.rs`、`day_clock.rs`、`clock.rs`）
- `ItemStatus { Open, Completed, Canceled }`。原来的 `Status` 不变：FFI 对它做穷举 match，所以单独新建一个（协调者已同意）。
- `When`、`WhenInput`、`DayStep`、`ListTarget`、`CreateTarget`、`NewTodo`、`OrderList`、`Nudge`、`Expected { id, version }`、`LogMode`。
- `ListKey { Area, Project, Heading }`、`ViewKey { System(View), List(ListKey) }`。
- `ItemRow`：id、kind、title、notes、status、when、deadline、reminder_time、area_id、project_id、heading_id、container_title、closed_day、logged、trashed、in_today、overdue、version。
- `Section`、`SectionKind`（Plain、Evening、Day、Month、ClosedOn、Heading{id,title}）、`ViewResult`。
- `Sidebar`、`AreaRow`、`ProjectRow`（open / completed，不含已取消）、`DeletePreview { items, headings }`。
- `SystemEvent { Launch, Tick, Wake, TimeZoneChanged }`、`DayReport`。
- `ManualClock`：可推进的时钟，供测试跨日、跨时区和回拨。

**新增方法**
- `Core::execute_expecting(command, &[Expected])`：带期望版本执行；`execute` 等于不带期望版本。
- `Core::view(&ViewKey) -> ViewResult`、`Core::item(id) -> ItemRow`、`Core::sidebar()`、`Core::delete_preview(ids)`。
- `Core::set_log_mode(mode)`、`Core::log_mode()`。
- `Core::notify_system_event(event) -> DayReport`。
- `Outcome::unchanged()`、`View::ALL`。
- 隐藏的测试钩子：`Core::debug_set_reminder`（提醒命令属于 C4）、`Core::debug_tombstone`（"清空垃圾箱"属于 C3）。

**修改**（会影响下游）
- `Command` 新增 18 个变体。`View` 从只有 `Inbox` 扩到 7 个，加了 `Hash`。
- `ChangeSet` 新增字段 `lists: Vec<ListKey>`，用 `..Default::default()` 构造的代码不受影响。`views` 现在是真正受影响的视图，按 `View::ALL` 顺序排列：
  - `todo.create` 到收件箱仍然只有 `[inbox]`，A0 样例不变。
  - 完成收件箱项仍然是 `[inbox]`。
  - 恢复快照列出全部 7 个视图。
  - `import` 列出收件箱、随时和新项目。
- `ErrorCode` / `CoreError` 新增：
  - `InvalidArgument`（`invalid_argument`）：与 FFI 现有的同名字符串一致。
  - `RestoreTargetMissing`（`restore_target_missing`）。
  - `CoreError::VersionConflict { id, expected, actual }`：映射为 `conflict`。
  - `CoreError::Invalid { reason }`。
- `Core::query(View)` 现在支持全部 7 个视图（扁平行，按显示顺序）。取消的项报告为 `Status::Completed`，要区分取消请用 `ItemRow.status`。
- `todo.complete` 按当前设置写 `log_mode`（默认仍是 `next_day`）；立即模式会同时写 `logged_at`。
- 迁移 3：`settings(key, value, updated_at)`，保存入日志模式和 DayClock 上次处理到的日期。`SCHEMA_VERSION` 变为 3。
- 搜索结果排除垃圾箱里的项、墓碑，以及垃圾箱里项目下的任务。
- 删掉了 `Store` 内部的 `insert_inbox_todo`、`complete`、`inbox`，统一走 `ops`。这几个函数不是公开 API。
- 新增开发依赖 `proptest = "1"`，`Cargo.lock` 相应变化。

**新增文件**：`src/{date,domain,views,ops,day_clock}.rs`，`tests/{views,tasks,logbook_trash_dayclock,undo_property}.rs`，`tests/support/mod.rs`。

## 7. FFI 需要导出什么、B3 的 `TaskStore` 需要什么

这次没有改 `core/daybook-ffi/`，现有 FFI 照常编译和测试。B5 导出时建议按下表对接，B3 的 `MockTaskStore` 换成真实核心时只需要做类型转换。

| B3 `TaskStore` | 核心 | FFI 需要导出 |
|---|---|---|
| `today` | `DayReport.today`，或时钟 | `open(path, …)`，配一个读系统时间的时钟实现（目前只有 `FixedClock`） |
| `query(ViewID) -> ViewResult` | `Core::view(&ViewKey)` | `view(key: String)`，key 用 `inbox`…`trash` / `area:<id>` / `project:<id>` / `heading:<id>`（B3 的 `ViewID.description` 已经是这个格式，再补 `heading:`）。返回 `FfiSection { kind, date?, heading_id?, heading_title?, rows }` 和 `FfiItemRow`（字段同 `ItemRow`，`when` 拆成 `start_bucket` + `start_date` + `evening`） |
| `sidebar()` | `Core::sidebar()` | `FfiSidebar`。B3 的 `ProjectSummary.doneCount` 对应 `completed` |
| `create(title, notes, in: view, after:)` | `Command::Create(NewTodo)` | `create(title, notes, target, after)`。B3 在计划视图里新建等于明天开始，与 `CreateTarget::Upcoming` 一致 |
| `edit(id, title?, notes?)` | `Command::Edit` | `edit` |
| `setStatus(ids, .completed/.canceled/.open)` | `Complete` / `Cancel` / `Reopen` | 三个方法，或一个带状态参数的方法 |
| `setWhen(ids, When)` | `SetWhen` | `set_when(ids, kind, date?)`。B3 的 `.on(today, evening: true)` 对应 `Evening`，`.on(d, false)` 对应 `On(d)` |
| `setDeadline(ids, day?)` | `SetDeadline` / `ClearDeadline` | 两个方法 |
| `move(ids, in: view, to: section, after:, before:)` | `Reorder`；计划视图的 `.day` / `.month` 对应 `SetWhen(On)`（月份的落点按 ui-design §5.14：1 日已过就改为明天，由调用方计算） | `reorder(ids, list, after?, before?)`。`.today + .evening` 对应 `OrderList::Evening` |
| `move(ids, to: MoveDestination)` | `.inbox / .project / .area` 对应 `Move`；`.today / .anytime / .someday` 对应 `SetWhen`；`.trash` 对应 `Delete` | 同左 |
| （新）从垃圾箱恢复 | `Restore { to }`；错误码 `restore_target_missing` 表示要弹出选择框 | `restore(ids, to?)` |
| `archiveCompleted()` | `LogCompleted` | `log_completed()` |
| `subscribe` / `unsubscribe` | 已有 | `FfiChange` 加 `lists: Vec<String>`（同样用 `area:` / `project:` / `heading:` 格式） |
| （新）删除确认 | `delete_preview` | `delete_preview(ids) -> {items, headings}` |
| （新）偏好与时钟 | `set_log_mode`、`notify_system_event` | 两个方法；`DayReport` 记录。macOS 在启动、每分钟、`NSWorkspaceDidWakeNotification` 和时区变化时调用 |
| （新）冲突检测 | `execute_expecting` | 每个写方法加一个可选的 `expected: [(id, version)]` 参数 |
| 撤销 / 重做 / 历史 | B1 已有 | 见 B1 报告 §5 |

B3 报告 §7 第 1 条要的行字段（`notes`、`when`、`deadline`、`container`、`container_title`、`in_today`）、带分组的 `query`、`sidebar`、`reorder` 与改期分成两个命令，核心都已提供。第 9 条的分组标题：`SectionKind::Heading{id,title}`、`CreateTarget::Heading`、`ListTarget::Heading`、`OrderList::Heading` 已提供；整组拖动、重命名、归档、转为项目的命令还没做（见 §8 第 4 条）。

另外几点：
- `FfiTodoRow.status` 的映射是穷举的，现在仍然只会是 `open` 或 `completed`。导出 `ItemRow` 时要带上 `canceled`，Swift 和 C# 的本地化表要加 `invalid_argument`（已有）和 `restore_target_missing` 两个错误码。
- B3 的 `ViewRules.swift` 和核心的推导规则一致（我核对过，包括"收件箱项到期也进今天"这条兜底）。接上核心后可以删掉，测试改为断言核心的结果。
- FFI 导出 `todo.reopen`、`todo.restore` 等以后，可以加契约样例，建议用 `trash_restore.json` 和 `log_modes.json`。这次按约束只能用 `todo.create` / `todo.complete`，所以没有加。

## 8. 未解决的问题

1. **视图在 Rust 里过滤。** 每次查询都读出全部未删除的行，再按同一个 `membership` 函数过滤，所以规则只有一份。1 万任务时每个视图约 9ms。每个命令前后各取一次受影响项的成员，只读这些项和它们的子项，不扫全库。DayClock 跨日时扫全库两次。如果 C3 之后数据量明显增大，可以把 design.md §4.1 那条 SQL 作为预过滤，再用 `membership` 校验。
2. **开始日晚于截止日的冲突提示**：核心保留两个值，但没有返回"冲突"提示（§2.2 要求"提示冲突、确认后保留"）。建议界面层比较 `ItemRow` 的两个日期后自己提示，或者以后加一个只读的 `Core::date_conflict`。
3. **期望版本只校验 `items`**：领域和分组标题还没有 `version` 列（schema 里就没有）。改名、排序分组标题属于 B3/C3，到时需要迁移加列。
4. **分组标题整组拖动、归档、转为项目**（T07 的一部分，design.md §4.9）这次没有做命令，只做了分组标题的创建，以及按分组标题查询。归档的分组标题下的任务在项目视图里已经隐藏（查询条件是 `archived_at IS NULL`）。
5. **项目完成时子项怎么处理**：现在项目关闭后，子项不在活动列表里（§2.2），但仍是 open 状态，侧栏进度不变。Things 会在关闭项目时询问"同时完成剩余项？"，这需要产品决策，建议写进 requirements §2.3。
6. **`log_mode` 是库级设置**，存在 `settings` 表里，不进撤销栈，也不发 ChangeSet。界面改完设置后不需要重查。如果以后同步，需要决定它是按设备还是按库。
7. **DayClock 的"每分钟检查"由界面层负责调用 Tick**，核心不起线程。日期没变的 Tick 只读一行 settings，然后立即返回。
8. **重复任务**：`day_clock::generate_due_occurrences` 是 C1 的接入点，与补归档在同一事务里，`DayReport.generated` 已经预留。
9. **测试钩子 `debug_set_reminder` / `debug_tombstone`**：C4 和 C3 加上真正的命令后应该删掉，改用命令。

## 9. docs 修改建议（未改 docs）

- design.md §3：
  - 补上 `settings(key, value, updated_at)` 表，以及键名 `log_mode`、`day_clock.last_day`。
  - 补上撤销栈改为 TEMP 表的说明（B1 已建议）。
- design.md §4.1：
  - 写明视图规则在核心里只实现一次（`membership`），SQL 只用于取数。
  - 计划视图的分组：未来 7 天每天都显示（含空组），之后按月，再额外显示 2 个空月份。7 天包含第 7 天（D+7 在逐日分组里，D+8 起按月）。
- design.md §4.2：
  - DayClock 用 `settings.day_clock.last_day` 判断跨日和回拨。回拨时不撤销归档，也不重复归档。
  - 时区变化、唤醒、启动即使没有跨日也要对账提醒（`DayReport.reconcile_reminders`）。
- requirements.md §2.3：
  - 写明"关闭时记录当时模式"的具体字段（`items.log_mode`）。
  - 补上"已关闭的项再点完成不改变状态，完成与取消互不覆盖，要改须先重开"。
- requirements.md §2.2：补上"清除截止日"的行为：恢复到原 When 对应的列表（决策表第 8 行的"移除截止日后恢复"在测试里已覆盖）。
- ui-design.md §7：
  - 为 `area.create`、`todo.reopen`、`todo.restore`、`todo.reorder`、`when.set`、`deadline.clear` 注明"没有默认快捷键"及触发方式，与 `MacKeymap.unboundByDesign` 一致。
  - 如果希望"放回原处"有快捷键，需要另选一个不冲突的键。
