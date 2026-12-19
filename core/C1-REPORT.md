# C1 报告：重复任务和项目（规则引擎、模板与副本、预测行、RepeatPicker）

分支 `w-c1-repeat`，基于 main `cd87e5c`（已合入 DELIVERED_EARLY 规则）。macOS 27.2（arm64），cargo 1.97.1（rustup），Swift 6，.NET 11。

| 提交 | 内容 |
|---|---|
| `0021257` | 规则引擎 `src/repeat.rs`：一个纯函数，`tests/repeat_rules.rs` |
| `1d8fbb0` | 模板与副本、8 个命令、DayClock 补生成、预测行、迁移 5；`tests/repeat.rs` |
| `5122e49` | FFI 导出（只追加）、契约样例 `core/fixtures/contract/repeat.json`、Rust 重放器 |
| `b18315f` | Swift、C# 重放器支持 `repeat.json` |
| `7036fdf` | `CoreTaskStore` 的重复方法、`RepeatPickerModel` |
| `aced0a3` | Mac 界面：RepeatPicker、预测行/副本/模板样式、命令接线、DELIVERED_EARLY |

## 1. 测试汇总

```
$ cd core && cargo test --no-fail-fast            # cargo 1.97.1
rust passed 214 failed 0 ignored 3                # 原 159；新增 repeat_rules 15、repeat 33、ffi_repeat 4，commands +0（改了 1 条，见 §7）
  contract_fixtures 1 passed（5 份样例，含新的 repeat.json）
$ cargo clippy --all-targets -- -D warnings       → 0 条
$ cargo fmt --check                               → 无差异

$ scripts/build-xcframework.sh && cd apps/macos && swift test
total 229 failures 0                              # 原 212；新增 CoreTaskStoreRepeatTests 6、RepeatPickerModelTests 6、RepeatCommandTests 5
swift build --build-tests：我们自己的模块 0 个 warning（生成的绑定模块除外）

$ scripts/csharp-binding-smoke.sh
Total tests: 26, Passed: 26                       # 原 25；契约重放多了 repeat.json

$ scripts/app-smoke.sh                            → app smoke: ok
```

**测试先行**：每一步都先写测试、看它失败（编译失败或断言失败），再实现。
- `repeat_rules.rs`：先编译失败（`unresolved import repeat_dates`）。
- `repeat.rs`：先编译失败；第一次实现后 33 个里有 3 个失败。其中 2 个是真 bug：本月还没有月份分组时，预测行被追加到分组末尾，顺序乱了；已修复。另 1 个是我自己的断言写错了：永久删除后墓碑不算副本，测试已改为"墓碑占着期次键、不复活"。
- `ffi_repeat.rs`、Swift 三个测试文件：先编译失败。`RepeatCommandTests` 第一次 5 个里 2 个失败。其中 1 个是真 bug：勾选预测行后列表立即重查，读不到原来那一行，"已提前完成 X 这一期"的播报丢了；已修复。

**变异检查**（故意改坏，确认测试变红，之后已恢复）：
- 规则引擎 4 处，全部变红：
  - 隔周的周序号用错变量（1 个）
  - 月末不回落（2 个）
  - 闰日不回落（1 个）
  - 不过滤锚点之前的日期（3 个）
- 生成逻辑 8 处，全部变红：
  - 补生成不检查期次键（5 个）
  - 补生成忽略提前天数（2 个）
  - 积压只留最后一期（4 个）
  - 完成后模式按开始日而不是完成日算下一份（2 个）
  - 取消后不暂停（1 个）
  - 预测行不排除已落实的期次（3 个）
  - 恢复时补回暂停期间的期次（1 个）
  - 停止后模板标识不清除（1 个）
- 契约样例改一个期望，三个重放器都报错：
  - Rust：`step 35 … start on 2027-01-13, expected 2027-01-11`
  - Swift：2 处断言失败
  - C#：`ContractFixtureReplays(file: "repeat.json")` Failed

## 2. 退出条件：提前完成、积压、改期、撤销均不重生

核心机制：期次键 `(repeat_rule_id, occurrence_date)` 一旦有过副本（含已关闭、垃圾箱里的、永久删除的墓碑），或者被跳过，就算**已消费**。所有可能生成副本的路径都先检查这一点：DayClock 补生成、创建下一份、提前完成、勾选模板、完成后模式的下一份。schema 里的 `UNIQUE(repeat_rule_id, occurrence_date)` 是最后一道防线。

| 条件 | 测试（`core/daybook-core/tests/repeat.rs`） |
|---|---|
| 提前完成不重生 | `ux16_early_completion_is_not_regenerated_on_restart`（磁盘库，重启两次）、`completing_a_forecast_row_materialises_and_completes_it_atomically`、`checking_a_scheduled_copy_in_upcoming_completes_that_occurrence_early`、`create_next_materialises_the_nearest_occurrence_once` |
| 积压不跳过、不重复 | `ux17_backlog_is_caught_up_in_order_and_rescheduling_does_not_regenerate`、`paused_rules_do_not_catch_up_and_resume_from_the_next_future_day` |
| 改期不重生 | `ux17_…`（改期 21 日副本后跨日，仍是 3 份，期次键不变，模板不变） |
| 撤销不重生 | `undoing_complete_or_delete_of_a_copy_never_regenerates_it`（撤销完成、删除再撤销、永久删除）、`ux18_undoing_an_after_completion_close_rolls_back_the_next_copy`、契约样例 `repeat.json` 第 17–23 步 |

## 3. UX16–UX19 与 design.md §4.8 的边界

| 场景 | 测试 | 结果 |
|---|---|---|
| UX16 每月 15 日截止、提前 5 天；1 月 8 日提前完成，10 日重启两次 | `ux16_early_completion_is_not_regenerated_on_restart` | 通过：日志里 1 月只有一份，10 日不重生；下期 2 月 10 日出现、15 日截止 |
| UX17 每周一，14 日未完成，离线到 28 日，重复唤醒 | `ux17_backlog_is_caught_up_in_order_and_rescheduling_does_not_regenerate`；契约 `repeat.json` | 通过：14、21、28 各一份；改期 21 日那份不改变模板；重复唤醒、重启不复制 |
| UX18 完成后 7 天，18 日完成，撤销，20 日再完成 | `ux18_undoing_an_after_completion_close_rolls_back_the_next_copy`（次日和立即两种入日志模式）；契约 `repeat.json` | 通过：25 日副本随撤销消失，最终只有 27 日一份；入日志时机不影响计算 |
| UX19 1 月 31 日每月；2024-02-29 每年 | `ux19_month_end_and_leap_day_through_generation`；规则层 `month_end_falls_back_without_changing_the_rule`、`leap_day_falls_back_to_the_28th_in_common_years` | 通过：2027-02-28 之后回到 3 月 31 日；年规则 2028 年回到 2 月 29 日 |

| §4.8 边界 | 测试（`tests/repeat_rules.rs`） |
|---|---|
| 月末回落但不改规则（3 月回到 31 日） | `month_end_falls_back_without_changing_the_rule`、`several_month_days_that_fall_back_to_the_same_day_appear_once` |
| 闰年（2 月 29 日 → 非闰年 28 日） | `leap_day_falls_back_to_the_28th_in_common_years` |
| 每月不存在的第 N 个星期几跳过该月 | `a_missing_fifth_weekday_skips_the_month`（5MO：3 月、5 月、8 月） |
| 隔周（锚点所在周为第 0 周） | `every_other_week_counts_weeks_from_the_anchor_week` |
| 其他 | `last_day_of_month_is_bymonthday_minus_one`、`nth_weekday_of_the_month`、`until_is_inclusive_and_count_limits_the_series`、`invalid_rules_are_rejected` |

## 4. 新增命令

全部登记在 `commands.rs`：分组 Dates，作用域 List，需求 T14，里程碑 M2。8 条都已做完、有处理函数，已加进 `DELIVERED_EARLY`（只在末尾追加）。

| `Command` 变体 | 命令 ID | 批量 | 可撤销 | 键位 |
|---|---|---|---|---|
| `SetRepeat { id, spec }` | `repeat.set`（已有） | 否 | 是 | ⇧⌘R |
| `EditRepeat { id, spec }` | `repeat.edit` | 否（§2.4：不批量改规则） | 是 | 无：⇧⌘R 在已重复项上打开同一个编辑器 |
| `PauseRepeat { ids }` | `repeat.pause` | 是 | 是 | 无：卡片、行菜单 |
| `ResumeRepeat { ids, next }` | `repeat.resume` | 是 | 是 | 无：卡片、行菜单 |
| `StopRepeat { ids }` | `repeat.stop` | 是 | 是 | 无：先确认 |
| `CreateNextOccurrence { id }` | `repeat.create_next` | 否 | 是 | 无 |
| `SkipOccurrence { id, date }` | `repeat.skip` | 否 | 是（迁移 5） | 无 |
| `CompleteOccurrence { id, date }` | `repeat.complete_occurrence` | 否 | 是 | 无：勾选预测行、⌘K |

- `id` 可以是模板，也可以是副本（作用于它的规则）。`date` 是期次键（名义重复日），不是出现日。
- 已有命令的行为变化：
  - `todo.complete` 作用于模板时，完成最近一期，模板本身不关闭。
  - 完成后模式下，完成当前副本会在同一撤销组里生成下一份；取消当前副本会暂停规则。
  - 模板上执行 `when.*`、`deadline.*`、`todo.cancel`、`todo.reopen` 返回 `invalid_argument`。
  - 带重复的任务不能移进重复项目。
- `MacKeymap.unboundByDesign` 加了 7 条，写明了触发方式。中英文文案各加 57 条（7 条命令名 + 50 条 RepeatPicker 和行内文案）。

**DayClock**：`day_clock::generate_due_occurrences` 调用 `repeat::generate_due`。新副本、项目子树的新 ID、规则游标（`next_date`）和剩余次数（`remaining_count`）与补归档在同一个事务里提交。这是系统维护，不进撤销栈。`DayReport.generated` 列出新副本，只含顶层项。

## 5. FFI 新增导出（`core/daybook-ffi/src/lib.rs`，只追加）

- `FfiCommand` 新增 8 个变体，同上。
- 新记录类型：
  - `FfiRepeatSpec { mode, rrule, anchor?, lead_days?, reminder_time? }`，`mode` 取 `schedule` / `after_completion`
  - `FfiRepeatRule`（`state` 取 `active` / `waiting` / `paused` / `stopped`）
  - `FfiRepeatPreview { occurrence_date, appear, deadline? }`
  - `FfiOccurrence`
- `FfiItemRow` 新增 4 个字段：
  - `repeat_kind`：`template` / `copy` / `forecast`
  - `repeat_rule_id`
  - `repeat_template_id`
  - `occurrence_date`
- `DaybookCore` 新增方法：`repeat_rule(id)`、`repeat_copies(rule_id)`、`repeat_templates()`、`repeat_preview(spec)`、`occurrences_between(from, to)`。
- 预测行的 `id` 是 `模板ID@期次`（例如 `0193…@2026-12-21`）。它只用来在界面上定位，不是任务 ID；对它的操作要发 `CompleteOccurrence` / `SkipOccurrence`，参数是模板 ID 和期次。Swift 的 `CoreTaskStore.setStatus(.completed)` 已自动转发。
- C# 绑定跟着重新生成，`scripts/csharp-binding-smoke.sh` 通过。`apps/windows/` 只改了契约重放器。

## 6. 交给 C4 的接口

- **未生成的未来期次**：
  - Rust：`Core::occurrences_between(from, to) -> Vec<Occurrence>`
  - FFI：`occurrences_between(from, to) -> [FfiOccurrence]`
  - Swift：`CoreTaskStore.occurrences(from:to:) -> [RepeatOccurrence]`
  - 只含生效（active）的固定日程规则，模板未回收、期次未落实也未跳过，并且出现日在 `[from, to]` 内（含两端）。字段：`rule_id`、`template_id`、`title`、`occurrence_date`（期次键）、`appear`（出现日 = 期次 − 提前天数）、`deadline`（有提前天数时等于期次）、`reminder_time`（`HH:MM`，可空）。按出现日排序。
- **已生成的副本**是普通任务：它的 `reminder_time` 在生成时从规则复制过来，按普通任务排提醒。
- **期次键格式**：`(rule_id, occurrence_date)`，`occurrence_date` 是 `YYYY-MM-DD` 本地日。建议 C4 的稳定预约 ID 用 `occurrence:<rule_id>:<YYYY-MM-DD>`，副本用 `item:<id>`。副本落实后，同一个键的预约要由 `occurrence:` 换成 `item:`，靠对账的差集完成。
- **点通知后定位预测期次**（design §4.6 "先按键落实副本"）：发 `repeat.create_next` 只能落实最近一期，不一定是这一期；应该用 `CompleteOccurrence` 以外的"落实但不完成"。这个命令目前**没有**，C4 需要时请让协调者定一个 ID（例如 `repeat.materialise`），实现是 `repeat::materialise` 加 `ensure_pending_key`，约 15 行。
- **纯函数**：`daybook_core::repeat_dates(rrule, anchor, after, limit)`，预览、预测行和生成都用它背后的 `Rule::series`。C4 如果要在不读库的情况下算日期，可以直接调用。
- 对账触发点：`DayReport.generated` 非空时副本变了；重复命令的 `ChangeSet.views` 一定含 `upcoming`。

## 7. 对共享位置和其他模块的改动（供合并审查）

- **迁移 5**（协调者分配）：`skipped_occurrence_ids` 给 `skipped_occurrences` 加 `id TEXT` 和唯一索引。撤销栈按 `id` 记录镜像，否则跳过单次撤销不了。表在此之前没有写入者，不用回填。现在 `MIGRATIONS` 里是第 4 个元素；C3 的 4 号合并后，由协调者排好顺序。
- `lib.rs`：一行 `mod repeat;`、一组 `pub use`、`Command` 末尾 8 个变体、`id()` 8 个分支，加 5 个只读查询和 2 个测试钩子（`debug_add_checklist`、`debug_checklist`，清单命令属于 C3，C3 合并后应删掉）。
- `ops.rs`：
  - `targets()` / `apply()` 各加分支，直接调用 `repeat::`。
  - `Ctx` 的几个字段和方法改为 `pub(crate)`，新增 `Ctx::new` 和 `views` 字段：成员推导看不出预测行的变化，重复命令要额外通知 `upcoming`。
  - `run()` 开头调用 `repeat::check`，拦截作用于模板的日期类命令。
  - `close()` 末尾调用 `repeat::after_close`（完成后模式生成下一份、取消即暂停）；遇到模板时调用 `repeat::complete_template`。
- `views.rs`：
  - SELECT 多取 5 列，用来给 `ItemRow.repeat` 赋值。
  - 父项目是模板的子项不进活动列表。
  - 模板留在所属容器的列表里，供模板编辑器使用。
  - 侧栏不显示模板项目。
  - 计划视图调用 `repeat::add_forecasts`。
- `domain.rs`：`ItemRow` 末尾加 `repeat: Option<RepeatInfo>`。
- `store.rs`：撤销/重做涉及 `repeat_rules` 或 `skipped_occurrences` 时，`views` 加上 `upcoming`。
- `date.rs`：加了 `from_ymd`、`ymd`、`weekday`，`days_in_month` 改为 `pub(crate)`。
- **测试里改了别人的 3 条断言**：
  - 改的是哪 3 条：
    - Rust `tests/commands.rs::later_commands_are_registered_but_not_enabled`
    - Swift `CatalogConsistencyTests.testCatalogLoadsFromCoreExportIncludingCoreCommandIDs`
    - Swift `KeyDispatcherTests.testLaterMilestoneCommandsAreNotDispatched`
  - 原因：它们都拿 `repeat.set` 当"尚未启用"的例子，DELIVERED_EARLY 之后这个前提不成立了。已改用 `reminder.set`（仍是 M2、未交付），测试意图不变；Swift 的分派测试另加了一条断言，确认 ⇧⌘R 会分派。
- **Swift 共享模块（不在 C1 清单里，只追加）**：
  - `DaybookStore/Model.swift`：`TaskRow.repeatBadge` 和 `DayReport.generated` 两个带默认值的字段，现有初始化调用不受影响。
  - 新文件 `DaybookStore/Repeat.swift`。
  - `DaybookApp/AppCommandHandler.swift`：`AppWindowActions` 加 `pickRepeat`、`confirmStopRepeat`，带默认实现，`KeyRouting` 等现有实现不用改；`handles` 加 `repeating` 集合。
  - `DaybookApp/MainWindowController.swift`：加这两个方法，以及"打开模板"的接线。
  - 这些都需要协调者确认。

## 8. 需要人工验证的步骤（没有验证过）

在 `apps/macos/build/Daybook.app` 上试用。要用临时数据目录，不能碰正式数据：
```sh
T=$(mktemp -d); open -n -g --env DAYBOOK_DATA_DIR="$T" apps/macos/build/Daybook.app
```
用完在应用里按 ⌘Q 退出；确认只关掉自己启动的那个实例，不要动 `~/Applications` 里的正式应用。

1. **RepeatPicker**：在随时新建"周报"，选中后按 ⇧⌘R，弹出 RepeatPicker。
   - 切换"按日程 / 完成后"：星期几那一行只在"按日程 + 周"时出现，"在 … 日"只在"按日程 + 月"时出现，截止日那一行只在按日程时出现。
   - 改"每 2 周"、勾上周一和周三：上方描述写"每 2 周：周一、周三"，预览"接下来："最多 4 个日期，随每次改动立即刷新。
   - 勾"设截止日"、填 5：预览写成"1月10日（1月15日截止）"这种格式。
   - 切到"完成后"：预览变成"今天完成 → 下次出现在 X"。
   - Return 确认，Esc 关闭且不写入。
   - 这一步要看：控件的 Tab 顺序、焦点是否回到列表、VoiceOver 能否读出预览（预览文字已设 accessibilityLabel）。
2. **预测行样式**：打开计划视图。
   - 未生成的期次是虚线框，已生成的副本是实线框。
   - 模板在它所属的项目或领域列表里，行内有循环箭头。
   - 这一步要看：深浅两种主题下框线是否清楚、和悬停背景叠在一起是否好看。
3. **提前完成**：勾选一条预测行。
   - 它变成实线框的已完成副本，读屏播报"已提前完成 12月21日 这一期"，⌘Z 能撤回。
4. **卡片芯片**：展开副本卡片，右下角显示"仅此副本 · 打开模板"，点它会跳到模板所在的列表。展开模板卡片，显示"⟳ 模板"。
5. **停止重复**：在 RepeatPicker 里点"移除重复"，先弹出说明"模板会转为普通任务，已生成的副本保留"；点取消不改任何东西。

## 9. 未解决的问题

1. **复制标签**：`item_tags` 还没有 `id` 列，C3 的 4 号迁移会加。在那之前撤销栈记录不了标签关系，所以副本暂时**不复制标签**。接入点是 `repeat.rs::copy_tags`（现在是空函数），C3 合并后在那里先对每一行 `group.touch(conn, "item_tags", id)` 再插入。项目副本的子任务也走同一个函数。
2. **模板内清单不可勾选**：清单的勾选命令属于 C3。C3 实现时要在它的勾选命令里拒绝模板（`items.is_template = 1`）及模板项目子树里的清单，返回 `invalid_argument`。副本复制清单时已把勾选清掉（`copies_carry_notes_checklist_and_container_but_not_ticks`）。
3. **完成后模式撤销冲突**：新副本被**撤销栈之外**的写入改过时，撤销返回 `conflict`，不丢弃新副本（`undo_of_an_after_completion_close_conflicts_if_the_next_copy_was_edited`）。但如果是用户在撤销栈**之内**改了新副本，撤销会先撤那一步，这符合栈的顺序，不算冲突。界面上目前只用通用的 `conflict` 文案，没有专门的"下一份已被修改"提示。
4. **改规则后 DayClock 推进了游标**：这时撤销"改规则"会返回 `conflict`（`changing_the_rule_affects_only_future_occurrences`），因为系统维护改过规则行，撤销不覆盖它。这符合 design §4.4"冲突时不覆盖"，但用户可能觉得意外。
5. **"落实但不完成"命令**：点通知定位预测期次要用到，见 §6。
6. **"重复任务"列表**：核心提供了 `repeat_templates()`，快速查找的 `jump.repeating` 文案也已存在，但这次没有做这个列表视图（不在 C1 的界面清单里）。
7. **模板编辑**：改模板的标题、备注走普通的 `todo.save_close`，只影响以后生成的副本（`editing_a_copy_changes_only_that_copy_and_editing_the_template_changes_future_copies`）。模板的出现日、截止日由规则决定，所以模板上的日期命令都被拒绝。
8. **"打开模板"**：没有容器的模板（在随时里设的重复）会跳到随时，但模板不显示在随时。等"重复任务"列表做好后，应该跳到那里。

## 10. 对 docs 的修改建议（未改 docs）

- design.md §3：
  - `skipped_occurrences` 加 `id TEXT UNIQUE`（迁移 5）。
  - 写明 `repeat_rules.next_date` 是固定日程的游标（下一个尚未经过出现日的名义期次），完成后模式下是当前副本的期次。
  - 写明 `remaining_count` 从游标起计数，`rrule` 列不含 `UNTIL` / `COUNT`。
- design.md §4.3：
  - 补上"期次键被消费"的定义：有过副本，含垃圾箱里的和墓碑；或者被跳过。
  - 预测行 ID 的约定是 `模板ID@期次`。
  - 计划视图的预测窗口到最后一个月份分组的月末，即今天所在月之后 2 个月。
- design.md §4.3 / requirements §2.4：写明模板上的日期、取消、重开命令被拒绝，勾选模板完成最近一期。"最近一期"的定义：最早的开放副本；没有开放副本时，取游标起第一个未消费的期次。
- requirements §2.4：写明"完成后"模式的"恢复时显式选择下一日"在 Mac 上默认今天，RepeatPicker 里还没有给出选日期的控件。
- ui-design.md §7：给 `repeat.edit`、`repeat.pause`、`repeat.resume`、`repeat.stop`、`repeat.create_next`、`repeat.skip`、`repeat.complete_occurrence` 注明"无默认快捷键"及触发方式，与 `MacKeymap.unboundByDesign` 一致。
