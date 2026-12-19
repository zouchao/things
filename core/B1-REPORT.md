# B1 报告：存储模块（迁移、事务、撤销、快照与恢复）

分支 `w-b1-storage`，基于 main `c5840a6`。工具链 cargo 1.97.1（rustup）。

## 1. 验证结果

```
$ cargo test            # core/ 下，workspace 全部
backup.rs            test result: ok. 12 passed; 0 failed; 1 ignored   (ignored = 崩溃子进程 helper)
contract_fixtures.rs test result: ok. 1 passed; 0 failed; 0 ignored
contract_smoke.rs    test result: ok. 5 passed; 0 failed; 0 ignored
file_store.rs        test result: ok. 7 passed; 0 failed; 1 ignored   (ignored = 崩溃子进程 helper)
migrations.rs        test result: ok. 8 passed; 0 failed; 0 ignored
search.rs            test result: ok. 12 passed; 0 failed; 0 ignored
search_bench.rs      test result: ok. 0 passed; 0 failed; 1 ignored   (基准，--release --ignored 手动跑)
seed.rs              test result: ok. 3 passed; 0 failed; 0 ignored
undo.rs              test result: ok. 14 passed; 0 failed; 0 ignored
ffi_surface.rs       test result: ok. 4 passed; 0 failed; 0 ignored
合计 passed 66 failed 0 ignored 3（原有 32 个全部仍通过，新增 34 个）

$ cargo clippy --all-targets -- -D warnings   → Finished，无警告
$ cargo fmt --check                           → 无差异
```

`core/fixtures/contract/create_query_complete.json` 未改，Rust 重放通过，FFI 的 `ffi_surface` 通过。

TDD：三个测试文件先写，编译失败（API 不存在）后再实现。实现过程中有两次真实的红灯。
- `file_store::writer_waits_for_a_short_lock_instead_of_failing` 失败（`database is locked`）。原因是撤销组要先读前镜像再写，DEFERRED 事务从读锁升级写锁时，WAL 下直接返回 BUSY，不走 busy_timeout 等待。改为写命令一律 `BEGIN IMMEDIATE`（`Store::write_tx`）。
- `snapshot_with_dangling_references_is_rejected` 测试本身有问题：bundled SQLite 默认开外键，测试要先关外键才能造出悬空引用。

## 2. 迁移（T01）——`src/migrations.rs`

- `schema_migrations(version, name, applied_at)`，`SCHEMA_VERSION = 2`。
  - 迁移 1：`a3_baseline`，原 A0/A3 建表语句原样收编，带 `IF NOT EXISTS`。
  - 迁移 2：`full_data_model`，即 design.md §3 的 items、areas、headings、tags（含 live_tag_name 唯一索引）、item_tags、repeat_rules、skipped_occurrences，以及 checklist_items 补 `done/updated_at/deleted_at` 和 §3 列出的 5 个索引。
- items 和 checklist_items 用「新表 → 复制 → 删旧 → 改名」重建，因为 SQLite 不能给已有表加 CHECK。rowid 原样保留，搜索投影 `doc_id` 不用重建。旧数据回填规则如下：
  - `sort_order = rowid`
  - `created_at/updated_at = 迁移时刻`
  - 已完成项 `closed_at = 关闭日 UTC 零点`、`log_mode = 'next_day'`
- 每个迁移一个 IMMEDIATE 事务，结束前跑 `foreign_key_check`，失败整体回滚。
  - 重建表期间在事务外临时 `foreign_keys = OFF`（这个 PRAGMA 在事务内无效），之后恢复为 ON。
  - 两个连接同时打开时，拿到锁的一方重读版本，不会重复迁移。
- 有待跑迁移且库非空时，先做 `pre_migration` 快照；快照失败则不迁移。
- 库版本 > `SCHEMA_VERSION` 时返回 `ErrorCode::SchemaTooNew`（`"schema_too_new"`，不可重试），不改库也不做快照。
- 只建表和约束，不含视图推导、重复引擎等业务规则。

| 验收项 | 测试 |
|---|---|
| 旧库平滑升级（A3 磁盘库：数据、顺序、revision、搜索投影都保留，并生成一份迁移前快照） | `migrations::legacy_a3_library_upgrades_without_losing_data` |
| 再次打开不重复迁移、不再做快照 | `migrations::reopening_a_migrated_library_takes_no_new_snapshot` |
| 迁移中途失败回滚不损坏（触发器在记录 v2 时中止 → 仍为 v1，行不变，integrity/fk 检查干净，修复后重开可完成） | `migrations::failed_migration_rolls_back_and_keeps_data` |
| 迁移前快照失败则停止迁移 | `migrations::failed_pre_migration_snapshot_stops_the_migration` |
| 拒绝过新版本 | `migrations::newer_schema_version_is_refused_without_touching_the_library` |
| 新库直接到最新版本 | `migrations::fresh_library_is_at_latest_schema_version` |
| 完整字段与表 | `migrations::migrated_schema_has_the_full_data_model` |
| CHECK 与外键约束（今晚、dated、提醒、收件箱容器、关闭三字段、logged_at、项目/领域互斥、分组同项目、外键、状态枚举、标签名唯一） | `migrations::full_schema_enforces_check_and_foreign_key_constraints` |

## 3. 撤销/重做（T10、§4.4）——`src/undo.rs`

- 两个栈放在连接级的 TEMP 表 `undo_groups` / `undo_rows` 里，和业务写入同一个事务提交或回滚。连接关闭（重启、恢复）时自动清空。
  - 这就是 design.md §3 里的 `undo_log`，只是改成了 TEMP 表，原因见 §7。
- 每组记录受影响行的前后镜像，镜像是 `json_object` 生成的整行 JSON。
  - 撤销：倒序还原成前镜像。重做：正序还原成后镜像。
  - 还原前校验当前值等于预期镜像（忽略 `version` 和 `updated_at`），不一致就返回 `ErrorCode::Conflict`，不覆盖别处写入的新值，该步留在栈上。
  - 撤销本身是新的写入：`version + 1`、`updated_at = now`、revision 递增，并发出 ChangeSet。
- 用法：命令在写事务里先 `Group::touch(table, id)`，提交前 `record()`。
  - 一次批量操作是一组；没有实际改动时不记组。
  - 新的用户修改清空重做栈；保留最近 `UNDO_LIMIT = 50` 组。
  - 撤销/重做时同一事务重算搜索投影。
- 新命令：`Command::Undo`（`edit.undo`）、`Command::Redo`（`edit.redo`）。空栈时返回 `NothingToUndo` / `NothingToRedo`，不可重试，不发通知。

| 验收项 | 测试 |
|---|---|
| 单条：撤销新建（含搜索投影、通知、revision） | `undo::undo_create_removes_the_todo_and_notifies` |
| 单条：撤销完成 | `undo::undo_complete_reopens_the_todo` |
| 批量同组 | `undo::batch_complete_undoes_as_one_group` |
| 撤销后重做（同一 ID、重做后可再撤销） | `undo::redo_reapplies_what_undo_reverted` |
| 新修改清空重做 | `undo::new_change_clears_redo` |
| 超过 50 组淘汰 | `undo::history_keeps_only_the_last_fifty_groups`、`undo::redo_keeps_history_within_the_limit` |
| 重启清空 | `undo::restart_clears_both_stacks` |
| 失败命令不入栈 | `undo::failed_command_records_no_undo_step` |
| 空栈错误且不通知 | `undo::empty_history_is_an_error_without_notification` |
| 不覆盖其他窗口新值（冲突） | `undo::undo_refuses_to_overwrite_a_change_from_another_window`、`undo::undo_create_conflicts_when_another_window_attached_children` |
| 稳定命令 ID、菜单标签 | `undo::undo_and_redo_have_stable_command_ids`、`undo::history_reports_labels_for_menus` |

## 4. 快照与恢复（§6.1）——`src/backup.rs`

**快照**
- 位置：`<库>.backups/<kind>-<UTC毫秒>-<uuid>.sqlite`，另有同名 `.meta`，记录 kind、app_version、schema_version、created_at、local_day。
- 流程：用 Online Backup API 写 `.tmp`，转成 DELETE 日志模式（单文件，不带 -wal），跑 `integrity_check` 和 `foreign_key_check`。通过后先发布 `.meta`，再把 `.sqlite` 改名发布，并 fsync 目录。只有成功后才轮换同类快照，各保留最新 7 份。
- daily、pre_migration、pre_restore 三种各自轮换，互不挤占。
- `Core::snapshot_if_due()` 按本地日期判断今天是否已有每日快照。

**恢复**（`Core::restore(&mut self, path)`）
1. 只读打开快照，复制到 `<库>.restore-candidate`。
2. 校验 integrity 和 fk，检查版本（过新则 `SchemaTooNew`），再用正常流程迁移并试开候选库。任一步失败都删掉候选库，原库不动，也不做恢复前快照。
3. 给当前库做 pre_restore 快照，记下界面已见的 revision。
4. 原库 checkpoint 后关闭，写切换标记 `<库>.restore-marker`。原库及 WAL/SHM 改名为 `.restore-original`，再把候选库换到原位，然后打开。
5. 打开失败时按标记把原库放回并重新打开。进程中途被杀时，下次 `Core::open` 先查标记，回到原库。
6. 成功后先删标记（这是提交点），再清理隔离副本。之后重建搜索投影，revision 设为 `max(已见, 快照) + 1`，两个撤销栈因换了连接而清空，并通知订阅者。

| 验收项 | 测试 |
|---|---|
| 快照一致、单文件、元数据、无临时文件残留 | `backup::snapshot_is_consistent_verified_and_carries_metadata` |
| 快照轮换 7 份 | `backup::daily_snapshots_rotate_keeping_the_latest_seven` |
| 迁移前/恢复前快照独立轮换 | `backup::pre_migration_and_pre_restore_snapshots_do_not_evict_daily_ones` |
| 每日一次 | `backup::snapshot_if_due_runs_once_per_local_day` |
| 损坏快照被拒绝且原库可用（页损坏、非 SQLite 文件、文件不存在） | `backup::corrupt_snapshot_is_rejected_and_the_library_stays_usable` |
| 悬空外键快照被拒绝 | `backup::snapshot_with_dangling_references_is_rejected` |
| 过新版本快照被拒绝 | `backup::snapshot_from_a_newer_schema_is_rejected` |
| 旧版快照先迁移再切换，源快照不被修改 | `backup::old_schema_snapshot_is_migrated_before_switching` |
| 恢复成功：数据替换、撤销清空、搜索重建、通知、revision 前进、恢复前快照含被替换数据 | `backup::restore_replaces_the_library_and_resets_session_state` |
| 恢复中途失败重新打开原库 | `backup::failure_while_switching_reopens_the_original_library` |
| 恢复中途进程被杀，下次打开回到原库 | `backup::crash_mid_restore_returns_to_the_original_on_next_open` |
| 内存库无快照 | `backup::in_memory_library_has_no_snapshots` |

故障注入用 `#[doc(hidden)] fail_next_restore(RestoreFailpoint)`，是线程局部变量，只影响本线程下一次 restore。

## 5. 公开 API 改动（daybook-core）

**新增**
- `Command::Undo`、`Command::Redo`，命令 ID 为 `edit.undo` / `edit.redo`。
- `Core::history() -> History`（`can_undo`、`can_redo`、`undo_label`、`redo_label`，标签是命令 ID）、`UNDO_LIMIT`。
- `Core::snapshot()`、`Core::snapshot_if_due()`、`Core::snapshots()`、`Core::restore(&mut self, &Path) -> ChangeSet`。
- `SnapshotInfo`、`SnapshotKind { Daily, PreMigration, PreRestore }`、`backup_dir_for(&Path)`、`SNAPSHOT_KEEP`、`APP_VERSION`、`SCHEMA_VERSION`。
- `ErrorCode::{SchemaTooNew, NothingToUndo, NothingToRedo, Conflict, SnapshotInvalid}`，字符串为 `schema_too_new`、`nothing_to_undo`、`nothing_to_redo`、`conflict`、`snapshot_invalid`。
- `CoreError::{Io, SchemaTooNew, NothingToUndo, NothingToRedo, Conflict, SnapshotInvalid}`。`Io` 映射为 `storage`，可重试。
- 隐藏的测试钩子：`fail_next_restore`、`RestoreFailpoint`。

**修改**（行为变化，签名不变）
- `Core::open` 现在会迁移（必要时先做快照），先收尾被打断的恢复，并可能返回 `SchemaTooNew`。
- `todo.create` 和 `todo.complete` 会记录撤销组；complete 额外写 `closed_at`、`log_mode='next_day'`、`version+1`。
- 收件箱查询排除 `trashed_at` / `deleted_at`，按 `sort_order, id` 排序。旧库迁移后 `sort_order = rowid`，顺序不变。
- 写命令改用 IMMEDIATE 事务。
- `ErrorCode`、`CoreError` 增加了变体。下游如果穷尽匹配会编译失败，目前 FFI 没有匹配它们，编译通过。

**改动的文件**
- 改：`store.rs`、`lib.rs`、`error.rs`、`Cargo.toml`。
- 新增：`migrations.rs`、`undo.rs`、`backup.rs`，`tests/{migrations,undo,backup}.rs`。
- 说明：
  - `error.rs` 不在任务允许清单里。但「拒绝过新版本返回明确错误码」以及撤销空栈和冲突都必须新增错误码，只能改这里。
  - `Cargo.toml` 只给 rusqlite 加了 `backup` 特性，用于 Online Backup API。没有新依赖，`Cargo.lock` 不变。

**FFI 需要跟进导出（留给协调者，本次未改 `daybook-ffi/`）**
1. `undo()` / `redo()`，对应 `Command::Undo/Redo`，以及 `history()` record。导出后可以加撤销的契约样例，见 §6。
2. `open(path, day, time)`：FFI 目前只有 `open_in_memory`，快照和恢复必须用磁盘库。
3. `snapshot()`、`snapshot_if_due()`、`snapshots()`、`restore(path)`，以及 `SnapshotInfo` record。`restore` 要 `&mut Core`，FFI 已经用 `Mutex<Core>`，可以直接用。
4. 新错误码字符串由 `From<CoreError>` 自动带过去，Swift / C# 的本地化表要补上这 5 个码。

## 6. 未解决问题

- **契约样例未新增。** 撤销样例要用 `edit.undo`，但 FFI 还没导出，Swift / C# 的重放器会失败，所以这次没加。FFI 导出后建议加 `undo_redo.json`：create → complete → undo → redo → new create → redo 报 `nothing_to_redo`。
- **属性测试（design.md §7 第 2 条，proptest）没做。** 现在只有两种命令，随机序列意义不大。B2 加了更多命令后再补，需要加 `proptest` 开发依赖。
- **撤销后的 ChangeSet.views 固定是 `[Inbox]`。** 等视图多了，要按被还原的行推导受影响的视图（B2）。
- **冲突检测只比较行内容。** 撤销一个「新建」时，如果别处已经引用了这一行（目前只有清单项），会靠外键失败识别为冲突；以后加了 item_tags 等也适用。设计里的「命令带期望对象版本」（§2.1）是另一层，属于 B2/B4。
- **入日志模式固定为 `next_day`。** 设置项属于 B2。
- **恢复成功后，隔离的原库如果清理失败会留在磁盘上**（已有 pre_restore 快照兜底），下次恢复开始前会先清掉。
- **空间不足时会返回可重试的 `storage` 错误**，旧快照保留。设计说的「提示」由界面层根据错误码处理。
- **恢复要求调用方先暂停写队列、排空读者。** 核心是单连接，`&mut self` 保证了本句柄内互斥；其他窗口或进程的连接需要由界面层协调（多窗口是 V1.1）。
- **每日快照的触发时机**（启动、跨日）由 DayClock 调用 `snapshot_if_due()`，DayClock 属于 B2。
- **A3 留下的问题：搜索还没过滤 `trashed_at` / `deleted_at`。** 字段已经有了，但修改搜索 SQL 超出了本次 schema 的范围，留给 C3 或 B2。

## 7. docs 修改建议（未改 docs）

- design.md §3：`undo_log` 改成「连接级 TEMP 表 `undo_groups` / `undo_rows`，存整行前后镜像」。TEMP 表天然满足「重启与恢复清空两栈」，不写进库文件，也不会被快照或备份带走。
- design.md §3：补上 `schema_migrations(version, name, applied_at)`；`meta(revision, search_norm_version)` 保留。
- design.md §3：checklist_items 的 `done` 加 `CHECK (done IN (0,1))`、areas 的 `collapsed` 加同样的 CHECK，本次已经这样实现。
- design.md §6.1：写明快照目录布局（`<库>.backups/`，`.sqlite` 加 `.meta`）、三类快照各自轮换 7 份，以及切换标记和隔离文件的命名，方便界面层做「从备份恢复」列表。
- design.md §2.1：写明写命令用 `BEGIN IMMEDIATE`。先读后写的事务在 WAL 下从读锁升级会直接返回 BUSY，busy_timeout 管不到。
- requirements.md §6 第 2 条：可以补一句「迁移前快照失败则停止迁移」，design 里已经有了。
