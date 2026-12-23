# N10 报告：清理 schema（正式版之前，不兼容旧数据）

分支 `w-n10`，基于 main `d5628d0`。macOS 27.2（arm64），rustup cargo，Swift 6，.NET。
用户的规则：在说发正式版之前，不为旧数据、旧结构妥协；旧库实在不兼容就清空。

| 提交 | 内容 |
|---|---|
| `11faee7` | 7 个迁移合成一个 `baseline`；不兼容的旧库移到旁边、另建新库；同步元数据、STRICT、触发器、索引；删掉升级测试和 `create_library_at_version` |
| `511772b` | FFI `ErrandCore.set_aside_library()`，Swift `CoreTaskStore.setAsideLibrary`，启动时写日志 |
| `c96df8a` | `tests/views_bench.rs`：主视图 1 万条基线（忽略的 Release 测试） |
| （本报告） | `core/N10-REPORT.md` |

## 1. 测试汇总

```
$ cd core && cargo test --no-fail-fast
passed 517 failed 0 ignored 4        # main d5628d0：499 / 0 / 4
  新增：sync_metadata 14、migrations 重写为 11（原 9，删掉 6 个升级测试）、ffi_domain +1、date +1
  backup：old_schema_snapshot_is_migrated_before_switching → old_schema_snapshot_is_refused_not_migrated
$ cargo clippy --all-targets -- -D warnings   → 0 条
$ cargo fmt --check                           → 无差异
$ scripts/swift-test.sh   第 1 次：356 tests, 33 skipped, 0 failures（新增 testIncompatibleLibraryIsSetAsideAndAFreshOneOpens）
$ scripts/swift-test.sh   第 2 次：356 tests, 33 skipped, 0 failures
$ scripts/csharp-binding-smoke.sh   Total tests: 44, Passed: 44
$ scripts/app-smoke.sh              app smoke: ok
```

契约样例（`core/fixtures`）**没有改**：JSON 的形状没变。新增的 FFI 方法 `set_aside_library` 是只追加，C# 绑定重新生成即可，C# 端没有改代码。

### 反向检查（只把关键实现改回去，看测试会不会红）

| 改回去的 | 红的测试 |
|---|---|
| `update_row` 只给 items、headings 加版本号（旧规则） | sync_metadata 6 个：areas、checklist、tags、item_tags、area_tags、repeat_rules |
| `set_aside_if_incompatible` 什么都不做 | migrations 3 个：pre_squash…、library_without_migration_records…、renamed_baseline… |
| baseline 里去掉全部引用触发器 | triggers_enforce_reference_kinds_even_without_foreign_keys |

## 2. 迁移合并与不兼容的旧库

- `MIGRATIONS` 只剩一个 `baseline`，`SCHEMA_VERSION = 1`。注释改为：**正式版之前 baseline 可以原地修改；正式版之后只能追加。**
- 删掉：7 段旧迁移 SQL、数据回填（items/checklist 重建、item_tags 随机 id 回填）、迁移期间关外键、`create_library_at_version`（Rust、`lib.rs` 导出；FFI 和 Swift 本来没有用到）、`tests/migrations.rs` 里 6 个旧库升级测试。
- `migrations::check` 比对 `schema_migrations` 和代码列表，结果四种：
  - 空库 → 建 baseline；
  - 记录是代码列表的前缀 → 补跑（正式版后才会出现；有数据时照旧先做迁移前快照）；
  - 前面全对上、后面多出来 → `SchemaTooNew`，什么都不改、不移；
  - 其余（名字不同、没有 `schema_migrations`、有表没记录）→ **不兼容**。
- 不兼容时（`Store::open` → `set_aside_if_incompatible`，只读检查）：
  1. 主库连同 `-wal`、`-shm` 改名为同目录的 `errand.incompatible-<UTC yyyyMMdd-HHmmss>.sqlite`（`-wal`、`-shm` 跟在后面）；同一秒重名时加 `-2`、`-3`；旧文件不删；
  2. 原位置新建库；
  3. 核心往 stderr 写一行；`Core::set_aside_library()` / FFI `set_aside_library()` / Swift `CoreTaskStore.setAsideLibrary` 返回新路径，macOS 应用启动时 `ErrandApplication.log` 再写一行。没有新界面（brief 说不需要）。
- 快照恢复（`backup.rs`）：`prepare_candidate` 用同一个 `check`：更新版本 → `SchemaTooNew`；不兼容或空库 → `SnapshotInvalid`；**从不迁移旧快照**。快照、轮换、恢复前快照、中断恢复都没改。
- `meta` 的初始行在 baseline 里写（`id = 1`，revision 0，当前 `NORMALIZATION_VERSION`）。`Store::init` 只剩「规范化版本不同就重建搜索」一件事；`search_norm_version` 留在 meta 里，因为规范化规则以后还会变，重建搜索不需要动 schema。

## 3. Schema 改动（对比 N9 的第 7 版）

### 同步元数据（9 张表一致）
`areas`、`items`、`headings`、`checklist_items`、`tags`、`item_tags`、`area_tags`、`repeat_rules`、`skipped_occurrences` 都有
`id TEXT PRIMARY KEY NOT NULL`、`created_at INTEGER NOT NULL`、`updated_at INTEGER NOT NULL`、`version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1)`、`deleted_at INTEGER`。列表导出为 `errand_core::SYNCED_TABLES`。

| 表 | 原来缺的 |
|---|---|
| areas | `version` |
| headings | `created_at`（`version` 原来是迁移 5 追加在末尾） |
| checklist_items | `created_at`、`version` |
| tags | `created_at`、`version` |
| item_tags | `id` 原来可空、主键是 (item_id, tag_id)；缺 `created_at`、`version` |
| area_tags | `created_at`、`version` |
| repeat_rules | `created_at`、`version` |
| skipped_occurrences | `id` 原来可空、主键是 (rule_id, occurrence_date)；缺 `created_at`、`version` |

关系表的自然键改为 `UNIQUE`：`item_tags(item_id, tag_id)`、`area_tags(area_id, tag_id)`、`skipped_occurrences(rule_id, occurrence_date)`。原来另建的 `item_tags_id`、`skipped_occurrences_id` 唯一索引不再需要。

**写入：** 一个共用的 `store::update_row(conn, table, id, cols, now)`：值都没变时不写、版本不动；否则 `version + 1`、`updated_at = now`。`Ctx::set`（items）、`organize::set_row`（清单、标签、分组、标签关系）、`repeat::set_rule`、领域改名/删除、回收（Delete）、补归档（`archive_due`）都走它。原来四份各自拼 SQL 的副本删掉了。`store::bump_row` 给「行自己的列没变、显示内容变了」的情况（任务的清单、标签变了）。所有 INSERT 都写 `created_at = updated_at = now`（含导入、默认标签、复制项目、重复副本）。撤销/重做原来就是「版本 +1、updated_at = now、其余按镜像」，镜像里带着 `created_at`，所以重做新建也保留原 `created_at`。`debug_tombstone` 也递增版本。

### STRICT
除 `items_fts` 虚拟表外每张普通表都 `STRICT`（含 `schema_migrations`、`meta`、`settings`、`window_state`、`search_docs`）。代码写入的类型原来就都对：布尔都是 0/1 INTEGER（rusqlite 的 `bool`），排序值是 `f64`/`Value::Real`，时间都是 i64；导入的 `sort_order` 用 `COALESCE(MAX(sort_order), 0) + 1`，结果是 REAL。全部测试在 STRICT 下通过，没有要改的写入。

### meta
`id INTEGER PRIMARY KEY CHECK (id = 1)`：只能有一行。

### 触发器（`BEFORE INSERT/UPDATE … RAISE(ABORT, …)`）
外键靠连接上的 PRAGMA，触发器不靠：别的工具关着外键写进来也会被拒（测试里关着外键验证）。
- `items.project_id` 必须指向 `kind = 'project'` 的行（INSERT、UPDATE OF project_id）；
- `headings.project_id` 必须指向项目（INSERT、UPDATE OF project_id）；
- `repeat_rules.template_item_id` 必须指向 `is_template = 1` 的项（INSERT；UPDATE 时**停止的或已删除的规则例外**——`StopRepeat` 把模板转回普通项、规则留作历史，这是现有行为）；
- 反过来：还有生效规则的模板不能把 `is_template` 改回 0（先停止规则）；
- `items.repeat_rule_id` 必须指向存在的规则（INSERT、UPDATE OF repeat_rule_id）；
- 有子项（任务或分组标题）的项目不能改 `kind`。

测试：`triggers_enforce_reference_kinds_even_without_foreign_keys`（每条规则用裸 SQL 违反一次）、`commands_near_the_trigger_rules_undo_and_redo_cleanly`（建分组、移进项目、设重复、停止重复、分组转项目，全部撤销再全部重做），加上整套 517 个 Rust 测试都在触发器下通过。

### 便宜的 CHECK / NOT NULL（顺手修的）
- 所有主键 `NOT NULL`（SQLite 的 TEXT 主键默认允许 NULL）。
- 日期列（`start_date`、`deadline`、`occurrence_date`、`closed_day`、`anchor_date`、`until_date`、`next_date`）`GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'`；时刻列（`items.reminder_time`、`repeat_rules.reminder_time`）`GLOB '[0-2][0-9]:[0-5][0-9]'`。代码早已只写这种格式。
- `tags.shortcut` `length = 1`（代码已校验一个字符）。
- `repeat_rules.lead_days` `BETWEEN 0 AND 365`（原来只有 `>= 0`，代码校验 0–365），且只用于 `mode = 'schedule'`（代码已校验）。
- `search_docs.kind` 限定为 todo/project/area/heading/tag。
- `settings.key` NOT NULL。

### 死列
- `areas.collapsed`：代码从未读写，**删掉**。

### 索引
新增 `headings_by_project (project_id, sort_order)`、`items_by_heading (heading_id)`、`repeat_rules_by_template (template_item_id)`、部分索引 `items_templates ON items(id) WHERE is_template = 1`。

`EXPLAIN QUERY PLAN`（1 万条种子库，`views_bench` 的数据）查过的查询：

| 查询（位置） | 计划 |
|---|---|
| 项目的分组 `headings_of`、`copy_subtree`、新分组的排序值 | `headings_by_project`（新；原来全表扫 headings） |
| 分组下的任务（移动分组、分组转项目） | `items_by_heading`（新；原来全表扫 items） |
| 触发器：项目有没有子分组 / 子任务 | `headings_by_project` / `items_by_project`，覆盖索引 |
| `load_all` 里模板的生效规则 | `repeat_rules_by_template`（新） |
| 「重复」列表 `repeat::templates` | `items_templates`（新部分索引）：1 万条时 3.7 ms → 0.02 ms |
| `membership_map` 子项、`logged_in_project` | `items_by_project` |
| `area_members` | `items_by_area` |
| 入日志 `pending_log`、`archive_due` | `items_by_log` |
| 正文的清单、标签（搜索片段、投影） | `checklist_by_item`、item_tags 的 UNIQUE 自动索引 |
| 打了某标签的任务 | `item_tags_by_tag` |
| 重复副本 `repeat_rule_id = ?` | `UNIQUE(repeat_rule_id, occurrence_date)` 自动索引 |
| 提醒对账 | `items_by_when` |
| `next_sort`（`MAX(sort_order)`） | 覆盖索引 |
| `load_all` 主扫描 | `SCAN i`——设计如此，要全部行 |

只有「重复」列表一处用部分索引（brief：真有查询用到才加）。

### 其余没动的
- `window_state` 留在库里（brief 第 6 条）。
- FTS5、`search_docs` 的触发器、撤销的 TEMP 表都没变。

## 4. `views::load_all` 基线

`cargo test --release -p errand-core --test views_bench -- --ignored --nocapture`。数据：`SeedSpec::benchmark()`（1 万任务、50 项目）+ 10 个领域（20 个项目、2000 个任务移进去）、每个项目 2 个分组、500 个今天、500 个散在以后两个月、2000 个完成入日志。冷 = 新开连接后的第一次（OS 文件缓存仍热），5 次的 p50；热 = 同一连接 30 次。

| 视图 | 行数 | 冷 p50 | 热 p50 | 热 p95 | N9 旧 schema 热 p50 |
|---|---|---|---|---|---|
| 今天 | 380 | 25.3 ms | 24.5 ms | 25.1 ms | 24.2 ms |
| 计划 | 400 | 24.6 ms | 24.7 ms | 27.4 ms | 24.7 ms |
| 随时 | 7260 | 27.6 ms | 27.5 ms | 31.2 ms | 27.1 ms |
| 一个项目 | 137 | 25.0 ms | 24.8 ms | 25.8 ms | 24.6 ms |
| 一个领域 | 165 | 24.9 ms | 24.5 ms | 25.0 ms | 27.2 ms |
| 侧边栏 | 50 项目 | 25.8 ms | 25.7 ms | 34.2 ms | 27.7 ms |

（同一台机器、同一个 bench，旧 schema 在 `d5628d0` 的临时 worktree 里跑。新旧在噪声范围内一样。）

拆开 `load_all` 的 SQL（sqlite3 3.54 直接跑，1 万行）：只取列和两个 LEFT JOIN 约 9.6 ms；每个相关子查询各加 1–4 ms（清单两次计数 +3.7，项目子项两次计数 +3.1，继承标签 +1.9，自己的标签 +1.3）；整句 29 ms。Rust 端分视图、排序几乎不花时间。

**结论和建议：**
1. 所有视图都花 ~25 ms，和视图大小无关：每次都是整库 `load_all` 再在 Rust 里筛。1 万条时还在一帧多一点，不是急事；但它线性涨，5 万条就到 ~125 ms。
2. 推荐的顺序（本任务不改）：
   - 先把视图查询改成按视图的 WHERE 读（今天：`start_bucket='dated' AND start_date <= ?` + 今晚；项目：`project_id = ?`；领域：`area_id = ?` 加它的项目），`load_ids` 已经有按 ID 读的那条路；`items_by_when`、`items_by_project`、`items_by_area` 都已经在。成员规则仍由 `Loaded::membership` 判定，SQL 只负责先缩小候选。估计小视图能从 25 ms 降到 1–3 ms。
   - 侧边栏和 DayClock 的 `all_memberships` 确实要全部行，但不需要正文、标签、清单计数：给它们一个只取成员列的瘦 SELECT，估计能到 ~10 ms。
   - 清单计数、项目子项计数可以改成一次 `GROUP BY` 再在 Rust 里合，省掉每行 4 个相关子查询。
3. 不建议加缓存（revision 驱动的视图缓存）：失效规则和撤销、跨窗口通知纠缠，收益不如先缩小读取范围。

## 5. 试开真实的旧库（v7）

```
$ T=$(mktemp -d /tmp/n10-trial.XXXX)
$ cp ~/Library/Application\ Support/Errand/errand.sqlite* "$T"/     # 只复制出来，源文件不动
$ sqlite3 "file:$T/errand.sqlite?mode=ro" "SELECT version, name FROM schema_migrations"
1|a3_baseline … 7|window_state        # 12 个 items
$ W=$(mktemp -d /tmp/n10-app.XXXX); ditto apps/macos/build/Errand.app "$W/Errand.app"
$ open -n -g --env ERRAND_DATA_DIR=$T --stderr /tmp/n10-trial-stderr.log "$W/Errand.app" --args --no-window-state

之前：errand.sqlite  errand.sqlite-shm  errand.sqlite-wal
之后：errand.incompatible-20261223-133553.sqlite(-shm, -wal)  errand.sqlite(-shm, -wal)
      errand.sqlite.backups/  errand.lock  errand.sock

stderr：
errand-core: …/errand.sqlite is not compatible with this build (migration 1 `a3_baseline` does not match
  this build's 1 `baseline`); moved it to …/errand.incompatible-20261223-133553.sqlite and created a new library
errand: opened …/errand.sqlite today=2026-12-23
errand: the old library is not compatible with this version; moved it to …/errand.incompatible-20261223-133553.sqlite and started a new one
errand: day clock launch: today=2026-12-23 changed=true archived=0 snapshot=…/daily-….sqlite

新库：schema_migrations = 1|baseline，items 0 行，默认标签 家,办公室,跑腿,重要,待定
移开的旧库：max(version) = 7，items 12 行（WAL 里的也在）
```

应用正常启动（没有拉到前台），每日快照照常。之后结束了这个进程、注销临时 bundle、删掉临时副本。`~/Library/Application Support/Errand/errand.sqlite` 修改时间仍是 18:07，没动过。

**提醒：** 用户装上这个版本后，正式库会被移到 `errand.incompatible-….sqlite`，打开的是一个空库（数据还在旧文件里，没有删）。按约定协调者装之前先备份一份，并告诉用户。
```

## 6. 没做 / 留给以后的

- `load_all` 的重写（§4 的建议）。
- 同步元数据目前只给本机写；`deleted_at` 软删除、`version` 递增已就绪，但「清空垃圾箱」仍是墓碑（`deleted_at`），没有物理清理墓碑的策略——同步做的时候再定保留期。
- 撤销「新建」仍是物理删除那一行（不是软删除）：这一行从没离开过这台机器，同步上线前要改成墓碑，或者确保它还没同步出去。
- `remaining_count` 没有 `>= 0` 的 CHECK：代码在 0 时转「等待」，`n - 1` 理论上不会到负，但没有证明全部路径，暂不加。
- `items.title` 没有非空 CHECK：撤销、导入可能写入空标题（UX01 只拦了新建），先不加。
- 日期列只检查格式，不检查是真实日历日（2 月 30 日），那需要 Rust 端的 `Day::parse`；代码写入前都过了 `parse_day`。
- `window_state`、`settings` 没有同步元数据：它们是本机表（`DEVICE_LOCAL_TABLES`）。

## 7. 完整 DDL（baseline + FTS）

```sql
CREATE TABLE schema_migrations (
  version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at INTEGER NOT NULL
) STRICT;
CREATE TABLE meta (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  revision INTEGER NOT NULL,
  search_norm_version INTEGER NOT NULL
) STRICT;

-- 偏好与 DayClock 的状态：入日志模式（§2.3）、上次处理到的本地日。键值表：新增偏好不需要迁移。
CREATE TABLE settings (
  key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL, updated_at INTEGER NOT NULL
) STRICT;

CREATE TABLE areas (
  id TEXT PRIMARY KEY NOT NULL,
  title TEXT NOT NULL,
  sort_order REAL NOT NULL,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1), deleted_at INTEGER
) STRICT;

CREATE TABLE items (
  id TEXT PRIMARY KEY NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('todo','project')),
  title TEXT NOT NULL, notes TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','completed','canceled')),
  project_id TEXT REFERENCES items(id),
  heading_id TEXT REFERENCES headings(id),
  area_id TEXT REFERENCES areas(id),
  start_bucket TEXT NOT NULL DEFAULT 'inbox' CHECK (start_bucket IN ('inbox','anytime','someday','dated')),
  start_date TEXT CHECK (start_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'),
  evening INTEGER NOT NULL DEFAULT 0 CHECK (evening IN (0,1)),
  reminder_time TEXT CHECK (reminder_time GLOB '[0-2][0-9]:[0-5][0-9]'),
  deadline TEXT CHECK (deadline GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'),
  sort_order REAL NOT NULL,
  today_order REAL,
  is_template INTEGER NOT NULL DEFAULT 0 CHECK (is_template IN (0,1)),
  repeat_rule_id TEXT REFERENCES repeat_rules(id),
  occurrence_date TEXT CHECK (occurrence_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'),
  closed_at INTEGER,
  closed_day TEXT CHECK (closed_day GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'),
  logged_at INTEGER,
  log_mode TEXT CHECK (log_mode IN ('immediate','next_day','manual')),
  trashed_at INTEGER,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1), deleted_at INTEGER,
  CHECK (NOT (project_id IS NOT NULL AND area_id IS NOT NULL)),
  CHECK (kind = 'todo' OR (project_id IS NULL AND heading_id IS NULL)),
  CHECK (heading_id IS NULL OR project_id IS NOT NULL),
  FOREIGN KEY (heading_id, project_id) REFERENCES headings(id, project_id),
  CHECK (start_bucket != 'inbox' OR (project_id IS NULL AND area_id IS NULL AND kind = 'todo')),
  CHECK (evening = 0 OR start_date IS NOT NULL),
  CHECK ((repeat_rule_id IS NULL) = (occurrence_date IS NULL)),
  CHECK (is_template = 0 OR repeat_rule_id IS NULL),
  UNIQUE (repeat_rule_id, occurrence_date),
  CHECK ((status = 'open') = (closed_at IS NULL)),
  CHECK ((closed_day IS NULL) = (closed_at IS NULL)),
  CHECK ((log_mode IS NULL) = (closed_at IS NULL)),
  CHECK (logged_at IS NULL OR closed_at IS NOT NULL),
  CHECK ((start_bucket = 'dated') = (start_date IS NOT NULL)),
  CHECK (reminder_time IS NULL OR start_date IS NOT NULL)
) STRICT;

CREATE TABLE headings (
  id TEXT PRIMARY KEY NOT NULL,
  project_id TEXT NOT NULL REFERENCES items(id),
  title TEXT NOT NULL, sort_order REAL NOT NULL, archived_at INTEGER,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1), deleted_at INTEGER,
  UNIQUE (id, project_id)
) STRICT;

CREATE TABLE checklist_items (
  id TEXT PRIMARY KEY NOT NULL,
  item_id TEXT NOT NULL REFERENCES items(id),
  title TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0 CHECK (done IN (0,1)),
  sort_order REAL NOT NULL,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1), deleted_at INTEGER
) STRICT;

CREATE TABLE tags (
  id TEXT PRIMARY KEY NOT NULL,
  title TEXT NOT NULL, parent_id TEXT REFERENCES tags(id),
  shortcut TEXT CHECK (length(shortcut) = 1),
  sort_order REAL NOT NULL,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1), deleted_at INTEGER
) STRICT;

-- 标签关系：去掉的关系软删除、再加回复用同一行。`item_tags.item_id` 引用 items，放不下领域，
-- 所以领域的标签（K4）单独一张表，结构相同。
CREATE TABLE item_tags (
  id TEXT PRIMARY KEY NOT NULL,
  item_id TEXT NOT NULL REFERENCES items(id), tag_id TEXT NOT NULL REFERENCES tags(id),
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1), deleted_at INTEGER,
  UNIQUE (item_id, tag_id)
) STRICT;

CREATE TABLE area_tags (
  id TEXT PRIMARY KEY NOT NULL,
  area_id TEXT NOT NULL REFERENCES areas(id), tag_id TEXT NOT NULL REFERENCES tags(id),
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1), deleted_at INTEGER,
  UNIQUE (area_id, tag_id)
) STRICT;

CREATE TABLE repeat_rules (
  id TEXT PRIMARY KEY NOT NULL,
  template_item_id TEXT NOT NULL REFERENCES items(id),
  state TEXT NOT NULL CHECK (state IN ('active','waiting','paused','stopped')),
  mode TEXT NOT NULL CHECK (mode IN ('schedule','after_completion')),
  rrule TEXT NOT NULL,
  anchor_date TEXT NOT NULL CHECK (anchor_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'),
  lead_days INTEGER CHECK (lead_days BETWEEN 0 AND 365),
  reminder_time TEXT CHECK (reminder_time GLOB '[0-2][0-9]:[0-5][0-9]'),
  until_date TEXT CHECK (until_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'),
  remaining_count INTEGER,
  next_date TEXT CHECK (next_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'),
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1), deleted_at INTEGER,
  CHECK (lead_days IS NULL OR mode = 'schedule')
) STRICT;

CREATE TABLE skipped_occurrences (
  id TEXT PRIMARY KEY NOT NULL,
  rule_id TEXT NOT NULL REFERENCES repeat_rules(id),
  occurrence_date TEXT NOT NULL CHECK (occurrence_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'),
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1), deleted_at INTEGER,
  UNIQUE (rule_id, occurrence_date)
) STRICT;

-- N2：重启后恢复窗口（design.md §4.10）。每个主窗口一行，`position` 是叠放顺序（0 在最后面，
-- key 窗口最大）。本机的界面状态：不进撤销栈、搜索和同步，存的时候整表替换（window_state.rs）。
CREATE TABLE window_state (
  position INTEGER PRIMARY KEY,
  view TEXT NOT NULL,
  x REAL NOT NULL, y REAL NOT NULL,
  width REAL NOT NULL CHECK (width > 0), height REAL NOT NULL CHECK (height > 0),
  screen TEXT,
  sidebar_hidden INTEGER NOT NULL CHECK (sidebar_hidden IN (0,1)),
  sidebar_width REAL NOT NULL CHECK (sidebar_width >= 0),
  updated_at INTEGER NOT NULL
) STRICT;

-- 搜索投影：每个实体一行，title/body 存规范化文本；原文留在领域表。
CREATE TABLE search_docs (
  doc_id INTEGER PRIMARY KEY, entity_id TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('todo','project','area','heading','tag')),
  title TEXT NOT NULL, body TEXT NOT NULL, UNIQUE (kind, entity_id)
) STRICT;

CREATE UNIQUE INDEX live_tag_name ON tags(title) WHERE deleted_at IS NULL;
CREATE INDEX items_by_when ON items(status, trashed_at, start_bucket, start_date);
CREATE INDEX items_by_deadline ON items(status, deadline);
CREATE INDEX items_by_project ON items(project_id, sort_order);
CREATE INDEX items_by_heading ON items(heading_id);
CREATE INDEX items_by_area ON items(area_id, sort_order);
CREATE INDEX items_by_log ON items(logged_at, closed_at);
-- 「重复」列表和 DayClock 找模板：模板很少，部分索引几乎不占地方（N10 报告 §索引）。
CREATE INDEX items_templates ON items(id) WHERE is_template = 1;
CREATE INDEX headings_by_project ON headings(project_id, sort_order);
CREATE INDEX checklist_by_item ON checklist_items(item_id, sort_order);
CREATE INDEX item_tags_by_tag ON item_tags(tag_id);
CREATE INDEX area_tags_by_tag ON area_tags(tag_id);
CREATE INDEX repeat_rules_by_template ON repeat_rules(template_item_id);

-- 数据库自己守的引用规则（N10）：外键只保证行存在，这些还要求被引用的行是对的那种。
-- 外键靠连接上的 PRAGMA，触发器不靠：别的工具关着外键写进来也会被拒。
CREATE TRIGGER items_project_is_project_insert BEFORE INSERT ON items
WHEN NEW.project_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM items WHERE id = NEW.project_id AND kind = 'project')
BEGIN SELECT RAISE(ABORT, 'items.project_id must reference a project'); END;
CREATE TRIGGER items_project_is_project_update BEFORE UPDATE OF project_id ON items
WHEN NEW.project_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM items WHERE id = NEW.project_id AND kind = 'project')
BEGIN SELECT RAISE(ABORT, 'items.project_id must reference a project'); END;

CREATE TRIGGER headings_project_is_project_insert BEFORE INSERT ON headings
WHEN NOT EXISTS (SELECT 1 FROM items WHERE id = NEW.project_id AND kind = 'project')
BEGIN SELECT RAISE(ABORT, 'headings.project_id must reference a project'); END;
CREATE TRIGGER headings_project_is_project_update BEFORE UPDATE OF project_id ON headings
WHEN NOT EXISTS (SELECT 1 FROM items WHERE id = NEW.project_id AND kind = 'project')
BEGIN SELECT RAISE(ABORT, 'headings.project_id must reference a project'); END;

-- 有子项（任务或分组标题）的项目不能改成任务。
CREATE TRIGGER items_project_keeps_kind BEFORE UPDATE OF kind ON items
WHEN OLD.kind = 'project' AND NEW.kind != 'project'
  AND (EXISTS (SELECT 1 FROM items WHERE project_id = OLD.id)
       OR EXISTS (SELECT 1 FROM headings WHERE project_id = OLD.id))
BEGIN SELECT RAISE(ABORT, 'a project with children cannot change kind'); END;

CREATE TRIGGER items_repeat_rule_exists_insert BEFORE INSERT ON items
WHEN NEW.repeat_rule_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM repeat_rules WHERE id = NEW.repeat_rule_id)
BEGIN SELECT RAISE(ABORT, 'items.repeat_rule_id must reference a repeat rule'); END;
CREATE TRIGGER items_repeat_rule_exists_update BEFORE UPDATE OF repeat_rule_id ON items
WHEN NEW.repeat_rule_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM repeat_rules WHERE id = NEW.repeat_rule_id)
BEGIN SELECT RAISE(ABORT, 'items.repeat_rule_id must reference a repeat rule'); END;

-- 规则的模板必须是模板项。停止的规则例外：停止时模板转成普通项，规则留作历史（repeat.rs）。
CREATE TRIGGER repeat_rules_template_insert BEFORE INSERT ON repeat_rules
WHEN NOT EXISTS (SELECT 1 FROM items WHERE id = NEW.template_item_id AND is_template = 1)
BEGIN SELECT RAISE(ABORT, 'repeat_rules.template_item_id must reference a template'); END;
CREATE TRIGGER repeat_rules_template_update BEFORE UPDATE OF template_item_id, state, deleted_at ON repeat_rules
WHEN NEW.state != 'stopped' AND NEW.deleted_at IS NULL
  AND NOT EXISTS (SELECT 1 FROM items WHERE id = NEW.template_item_id AND is_template = 1)
BEGIN SELECT RAISE(ABORT, 'repeat_rules.template_item_id must reference a template'); END;
-- 反过来：还有生效规则的模板不能变回普通项（先停止规则）。
CREATE TRIGGER items_template_keeps_rule BEFORE UPDATE OF is_template ON items
WHEN OLD.is_template = 1 AND NEW.is_template = 0
  AND EXISTS (SELECT 1 FROM repeat_rules WHERE template_item_id = OLD.id
                AND state != 'stopped' AND deleted_at IS NULL)
BEGIN SELECT RAISE(ABORT, 'a template with a live repeat rule must stay a template'); END;

-- 输入已规范化，trigram 不再做自己的大小写折叠，避免和 Rust 端规则不一致。
CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
  title, body, content='search_docs', content_rowid='doc_id',
  tokenize='trigram case_sensitive 1'
);
CREATE TRIGGER IF NOT EXISTS search_docs_ai AFTER INSERT ON search_docs BEGIN
  INSERT INTO items_fts(rowid, title, body) VALUES (new.doc_id, new.title, new.body);
END;
CREATE TRIGGER IF NOT EXISTS search_docs_ad AFTER DELETE ON search_docs BEGIN
  INSERT INTO items_fts(items_fts, rowid, title, body) VALUES ('delete', old.doc_id, old.title, old.body);
END;
CREATE TRIGGER IF NOT EXISTS search_docs_au AFTER UPDATE ON search_docs BEGIN
  INSERT INTO items_fts(items_fts, rowid, title, body) VALUES ('delete', old.doc_id, old.title, old.body);
  INSERT INTO items_fts(rowid, title, body) VALUES (new.doc_id, new.title, new.body);
END;
```
