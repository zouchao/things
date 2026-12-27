//! 版本化迁移（T01）：`schema_migrations` 记录已执行的迁移（版本号 + 名字），每个迁移一个事务。
//!
//! 打开库时先比对库里的迁移记录和代码的列表（`check`）：
//! - 空库：从头建；
//! - 记录是代码列表的前缀：补跑后面的迁移（正式版之后才会出现）；
//! - 记录比代码多、前面都对得上：更新的版本写的库，拒绝打开（`SchemaTooNew`）；
//! - 其余（名字对不上、正式版之前的旧库、没有记录的库）：不兼容，由 `Store::open` 移到旁边、另建新库。

use std::path::Path;

use rusqlite::{Connection, OptionalExtension, TransactionBehavior};

use crate::backup::{self, SnapshotKind};
use crate::search::NORMALIZATION_VERSION;
use crate::CoreError;

/// 代码认识的最新 schema 版本；库里的版本更高时拒绝打开。
pub const SCHEMA_VERSION: i64 = MIGRATIONS.len() as i64;

struct Migration {
    name: &'static str,
    sql: &'static str,
}

/// 正式版之前 baseline 可以原地修改：结构变了的旧库在打开时被移到旁边（N10，用户的规则：
/// 正式版前不为旧数据妥协）。兼容只看名字，所以改了结构就要换名字：N31 加了 `note`，叫 `baseline_notes`。
///正式版之后只能追加，已发布的迁移不得修改，旧库按版本号逐个补跑。
const MIGRATIONS: &[Migration] = &[Migration {
    name: "baseline_notes",
    sql: BASELINE,
}];

/// 同步表（design.md §2.1）：每张都有 `id`（UUIDv7）、`created_at`、`updated_at`、`version`、`deleted_at`，
/// 写入都走 `store::update_row`。不含本机的 `window_state`、`settings` 和搜索投影。
pub const SYNCED_TABLES: &[&str] = &[
    "areas",
    "items",
    "headings",
    "checklist_items",
    "tags",
    "item_tags",
    "area_tags",
    "repeat_rules",
    "skipped_occurrences",
];

/// FTS 表与同步触发器。baseline 和搜索重建共用，保证两处结构一致。FTS 虚拟表不能 STRICT。
pub(crate) const FTS_SCHEMA: &str = "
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
";

/// design.md §3 的完整数据模型。日期列是本地日 `YYYY-MM-DD`，时刻列是 `HH:MM`，时间点是 UTC 毫秒。
const BASELINE: &str = "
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
  kind TEXT NOT NULL CHECK (kind IN ('todo','project','note')),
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
  CHECK (kind != 'project' OR (project_id IS NULL AND heading_id IS NULL)),
  -- 注（N31）：没有完成状态、截止日、提醒和重复。
  CHECK (kind != 'note' OR (status = 'open' AND deadline IS NULL AND reminder_time IS NULL
                            AND is_template = 0 AND repeat_rule_id IS NULL)),
  CHECK (heading_id IS NULL OR project_id IS NOT NULL),
  FOREIGN KEY (heading_id, project_id) REFERENCES headings(id, project_id),
  CHECK (start_bucket != 'inbox' OR (project_id IS NULL AND area_id IS NULL AND kind != 'project')),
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
  kind TEXT NOT NULL CHECK (kind IN ('todo','project','note','area','heading','tag')),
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

-- 有子项（任务、注或分组标题）的项目不能改成别的。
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
";

/// 库的 schema 和代码的迁移列表比对的结果。
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Compat {
    /// 没有任何表：新库。
    Empty,
    /// 记录是代码列表的前缀（含全部对上）：还差 `pending` 个迁移。
    Current { pending: usize },
    /// 前面都对得上，但库里多出更新版本的迁移。
    TooNew { found: i64 },
    /// 结构对不上：旧库或别的程序写的库。
    Incompatible { reason: String },
}

/// 当前库的 schema 版本：最大的已记录版本号；没有记录算 0。
pub(crate) fn current_version(conn: &Connection) -> Result<i64, CoreError> {
    if !has_migrations_table(conn)? {
        return Ok(0);
    }
    Ok(conn.query_row(
        "SELECT COALESCE(MAX(version), 0) FROM schema_migrations",
        [],
        |r| r.get(0),
    )?)
}

fn has_migrations_table(conn: &Connection) -> Result<bool, CoreError> {
    Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'schema_migrations')",
        [],
        |r| r.get(0),
    )?)
}

/// 比对 `schema_migrations` 和代码的迁移列表。只读，不改库。
pub(crate) fn check(conn: &Connection) -> Result<Compat, CoreError> {
    let empty: bool = conn.query_row(
        "SELECT NOT EXISTS(SELECT 1 FROM sqlite_master WHERE type IN ('table', 'view'))",
        [],
        |r| r.get(0),
    )?;
    if empty {
        return Ok(Compat::Empty);
    }
    if !has_migrations_table(conn)? {
        return Ok(Compat::Incompatible {
            reason: "the library has no schema_migrations table".into(),
        });
    }
    let found: Vec<(i64, String)> = conn
        .prepare("SELECT version, name FROM schema_migrations ORDER BY version")
        .and_then(|mut s| s.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?.collect())?;
    let shared = found.len().min(MIGRATIONS.len());
    for (n, (version, name)) in found.iter().take(shared).enumerate() {
        let expected = &MIGRATIONS[n];
        if *version != n as i64 + 1 || name != expected.name {
            return Ok(Compat::Incompatible {
                reason: format!(
                    "migration {version} `{name}` does not match this build's {} `{}`",
                    n + 1,
                    expected.name
                ),
            });
        }
    }
    if found.len() > MIGRATIONS.len() {
        return Ok(Compat::TooNew {
            found: found.last().map(|(v, _)| *v).unwrap_or_default(),
        });
    }
    if found.is_empty() {
        return Ok(Compat::Incompatible {
            reason: "the library has tables but no recorded migrations".into(),
        });
    }
    Ok(Compat::Current {
        pending: MIGRATIONS.len() - found.len(),
    })
}

/// 补跑缺的迁移。库版本比代码新时直接拒绝，不改动任何东西；结构对不上时也拒绝
/// （主库在 `Store::open` 里已经移开，这里只会遇到恢复用的候选库或并发打开的竞争）。
/// `snapshot_from`：磁盘库路径；有待跑迁移且库非空时先做一份迁移前快照，快照失败则不迁移。
pub(crate) fn migrate(conn: &Connection, snapshot_from: Option<&Path>) -> Result<(), CoreError> {
    match check(conn)? {
        Compat::TooNew { found } => {
            return Err(CoreError::SchemaTooNew {
                found,
                supported: SCHEMA_VERSION,
            })
        }
        Compat::Incompatible { reason } => return Err(CoreError::SnapshotInvalid { reason }),
        Compat::Current { pending: 0 } => return Ok(()),
        Compat::Current { .. } => {
            if let Some(path) = snapshot_from {
                backup::write_snapshot(
                    conn,
                    path,
                    SnapshotKind::PreMigration,
                    current_version(conn)?,
                )?;
            }
        }
        Compat::Empty => {}
    }
    loop {
        // IMMEDIATE：两个连接同时打开时，只有一个执行迁移；另一个拿到锁后重读版本。
        let tx = rusqlite::Transaction::new_unchecked(conn, TransactionBehavior::Immediate)?;
        let version = current_version(&tx)?;
        if version > SCHEMA_VERSION {
            return Err(CoreError::SchemaTooNew {
                found: version,
                supported: SCHEMA_VERSION,
            });
        }
        let Some(migration) = MIGRATIONS.get(version as usize) else {
            return Ok(());
        };
        apply(&tx, migration, version + 1)?;
        tx.commit()?;
    }
}

/// 出错时直接返回，事务随 `tx` 丢弃而回滚，库保持上一个版本。
fn apply(conn: &Connection, migration: &Migration, version: i64) -> Result<(), CoreError> {
    let now = crate::store::now_ms();
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS schema_migrations (
           version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at INTEGER NOT NULL
         ) STRICT;",
    )?;
    conn.execute_batch(migration.sql)?;
    if version == 1 {
        conn.execute_batch(FTS_SCHEMA)?;
        conn.execute(
            "INSERT INTO meta (id, revision, search_norm_version) VALUES (1, 0, ?1)",
            [NORMALIZATION_VERSION],
        )?;
    }
    let bad: Option<String> = conn
        .query_row("SELECT \"table\" FROM pragma_foreign_key_check", [], |r| {
            r.get(0)
        })
        .optional()?;
    if let Some(table) = bad {
        return Err(CoreError::Storage(rusqlite::Error::SqliteFailure(
            rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_CONSTRAINT_FOREIGNKEY),
            Some(format!(
                "migration {} left a dangling reference in {table}",
                migration.name
            )),
        )));
    }
    conn.execute(
        "INSERT INTO schema_migrations (version, name, applied_at) VALUES (?1, ?2, ?3)",
        (version, migration.name, now),
    )?;
    Ok(())
}
