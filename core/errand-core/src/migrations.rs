//! 版本化迁移（T01）：`schema_migrations` 记录已执行的版本，每个迁移一个事务。

use std::path::Path;

use rusqlite::{Connection, OptionalExtension, TransactionBehavior};

use crate::backup::{self, SnapshotKind};
use crate::CoreError;

/// 代码认识的最新 schema 版本；库里的版本更高时拒绝打开。
pub const SCHEMA_VERSION: i64 = MIGRATIONS.len() as i64;

struct Migration {
    name: &'static str,
    sql: &'static str,
}

/// 只能追加，已发布的迁移不得修改：旧库按版本号逐个补跑。
const MIGRATIONS: &[Migration] = &[
    Migration {
        name: "a3_baseline",
        sql: V1_A3_BASELINE,
    },
    Migration {
        name: "full_data_model",
        sql: V2_FULL_DATA_MODEL,
    },
    Migration {
        name: "settings",
        sql: V3_SETTINGS,
    },
    Migration {
        name: "skipped_occurrence_ids",
        sql: V5_SKIPPED_OCCURRENCE_IDS,
    },
    Migration {
        name: "heading_versions",
        sql: V5_HEADING_VERSIONS,
    },
    Migration {
        name: "area_tags",
        sql: V6_AREA_TAGS,
    },
    Migration {
        name: "window_state",
        sql: V7_WINDOW_STATE,
    },
];

/// N2：重启后恢复窗口（design.md §4.10）。每个主窗口一行，`position` 是叠放顺序（0 在最后面，
/// key 窗口最大）。本机的界面状态：不进撤销栈、搜索和同步，存的时候整表替换（window_state.rs）。
const V7_WINDOW_STATE: &str = "
CREATE TABLE window_state (
  position INTEGER PRIMARY KEY,
  view TEXT NOT NULL,
  x REAL NOT NULL, y REAL NOT NULL,
  width REAL NOT NULL CHECK (width > 0), height REAL NOT NULL CHECK (height > 0),
  screen TEXT,
  sidebar_hidden INTEGER NOT NULL CHECK (sidebar_hidden IN (0,1)),
  sidebar_width REAL NOT NULL CHECK (sidebar_width >= 0),
  updated_at INTEGER NOT NULL
);
";

/// K4：领域的标签（Things：给领域打标签，里面的任务都继承）。`item_tags.item_id` 引用 items，
/// 放不下领域，所以单独一张表，结构同 item_tags：`id` 给撤销栈记行镜像，去掉的关系软删除、再加回复用同一行。
const V6_AREA_TAGS: &str = "
CREATE TABLE area_tags (
  id TEXT PRIMARY KEY,
  area_id TEXT NOT NULL REFERENCES areas(id), tag_id TEXT NOT NULL REFERENCES tags(id),
  updated_at INTEGER NOT NULL, deleted_at INTEGER, UNIQUE (area_id, tag_id)
);
CREATE INDEX area_tags_by_tag ON area_tags(tag_id);
";

/// 跳过单次要能撤销：撤销栈按 `id` 列记录整行镜像，`skipped_occurrences` 原来只有复合主键。
/// 协调者分配的编号是 5（4 号属于 C3）；合并时由协调者按编号排好顺序。表在此之前没有写入者，不用回填。
const V5_SKIPPED_OCCURRENCE_IDS: &str = "
ALTER TABLE skipped_occurrences ADD COLUMN id TEXT;
CREATE UNIQUE INDEX skipped_occurrences_id ON skipped_occurrences(id);
";

/// C3（schema 第 5 版，排在 C1 的 skipped_occurrence_ids 之后）：分组标题带版本号做冲突检测（design.md §2.1，B2 报告 §8 第 3 条）；
/// item_tags 加 `id`，撤销栈按 `id` 记行镜像，打标签、去标签才能撤销。旧行按随机值回填。
const V5_HEADING_VERSIONS: &str = "
ALTER TABLE headings ADD COLUMN version INTEGER NOT NULL DEFAULT 1;
ALTER TABLE item_tags ADD COLUMN id TEXT;
UPDATE item_tags SET id = lower(hex(randomblob(16))) WHERE id IS NULL;
CREATE UNIQUE INDEX item_tags_id ON item_tags(id);
CREATE INDEX item_tags_by_tag ON item_tags(tag_id);
";

/// 偏好与 DayClock 的状态：入日志模式（§2.3）、上次处理到的本地日（跨日与日期回拨判断）。
/// 键值表：新增偏好不需要迁移。
const V3_SETTINGS: &str = "
CREATE TABLE settings (
  key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL
);
";

/// FTS 表与同步触发器。迁移 1 和搜索重建共用，保证两处结构一致。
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

/// A0/A3 的建表语句原样收编。`IF NOT EXISTS`：B1 之前建的库已有这些表，只补记版本 1。
const V1_A3_BASELINE: &str = "
CREATE TABLE IF NOT EXISTS meta (
  revision INTEGER NOT NULL,
  search_norm_version INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS items (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL DEFAULT 'todo' CHECK (kind IN ('todo','project')),
  title TEXT NOT NULL,
  notes TEXT NOT NULL DEFAULT '',
  project_id TEXT REFERENCES items(id),
  start_bucket TEXT NOT NULL DEFAULT 'inbox' CHECK (start_bucket IN ('inbox','anytime')),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','completed')),
  closed_day TEXT,
  CHECK ((status = 'open') = (closed_day IS NULL)),
  CHECK (kind = 'todo' OR project_id IS NULL),
  CHECK (start_bucket != 'inbox' OR (project_id IS NULL AND kind = 'todo'))
);
CREATE TABLE IF NOT EXISTS checklist_items (
  id TEXT PRIMARY KEY,
  item_id TEXT NOT NULL REFERENCES items(id),
  title TEXT NOT NULL,
  sort_order REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS checklist_by_item ON checklist_items(item_id, sort_order);

-- 搜索投影：每个实体一行，title/body 存规范化文本；原文留在领域表。
CREATE TABLE IF NOT EXISTS search_docs (
  doc_id INTEGER PRIMARY KEY, entity_id TEXT NOT NULL, kind TEXT NOT NULL,
  title TEXT NOT NULL, body TEXT NOT NULL, UNIQUE(kind, entity_id)
);
";

/// design.md §3 的完整数据模型。SQLite 不能给已有表加 CHECK，所以 items 和 checklist_items
/// 按官方「新建表 → 复制 → 删旧表 → 改名」重建；rowid 原样复制，搜索投影的 doc_id 不受影响。
/// 旧数据没有排序值和时间点：按 rowid 排序，关闭时间取关闭日 UTC 零点，入日志模式取默认「次日」。
const V2_FULL_DATA_MODEL: &str = "
CREATE TABLE areas (
  id TEXT PRIMARY KEY, title TEXT NOT NULL,
  sort_order REAL NOT NULL, collapsed INTEGER NOT NULL DEFAULT 0 CHECK (collapsed IN (0,1)),
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, deleted_at INTEGER
);

CREATE TABLE items_v2 (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('todo','project')),
  title TEXT NOT NULL, notes TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','completed','canceled')),
  project_id TEXT REFERENCES items(id),
  heading_id TEXT REFERENCES headings(id),
  area_id TEXT REFERENCES areas(id),
  start_bucket TEXT NOT NULL DEFAULT 'inbox' CHECK (start_bucket IN ('inbox','anytime','someday','dated')),
  start_date TEXT,
  evening INTEGER NOT NULL DEFAULT 0 CHECK (evening IN (0,1)),
  reminder_time TEXT,
  deadline TEXT,
  sort_order REAL NOT NULL,
  today_order REAL,
  is_template INTEGER NOT NULL DEFAULT 0 CHECK (is_template IN (0,1)),
  repeat_rule_id TEXT REFERENCES repeat_rules(id),
  occurrence_date TEXT,
  closed_at INTEGER, closed_day TEXT, logged_at INTEGER,
  log_mode TEXT CHECK (log_mode IN ('immediate','next_day','manual')),
  trashed_at INTEGER, version INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  deleted_at INTEGER,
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
);
INSERT INTO items_v2 (rowid, id, kind, title, notes, status, project_id, start_bucket,
                      sort_order, closed_at, closed_day, log_mode, created_at, updated_at)
SELECT rowid, id, kind, title, notes, status, project_id, start_bucket, rowid,
       CASE WHEN status = 'open' THEN NULL
            ELSE CAST((julianday(closed_day) - 2440587.5) * 86400000 AS INTEGER) END,
       closed_day,
       CASE WHEN status = 'open' THEN NULL ELSE 'next_day' END,
       CAST(unixepoch('subsec') * 1000 AS INTEGER), CAST(unixepoch('subsec') * 1000 AS INTEGER)
FROM items ORDER BY rowid;
DROP TABLE items;
ALTER TABLE items_v2 RENAME TO items;

CREATE TABLE headings (
  id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES items(id),
  title TEXT NOT NULL, sort_order REAL NOT NULL, archived_at INTEGER,
  updated_at INTEGER NOT NULL, deleted_at INTEGER,
  UNIQUE (id, project_id)
);

CREATE TABLE checklist_v2 (
  id TEXT PRIMARY KEY, item_id TEXT NOT NULL REFERENCES items(id),
  title TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0 CHECK (done IN (0,1)),
  sort_order REAL NOT NULL, updated_at INTEGER NOT NULL, deleted_at INTEGER
);
INSERT INTO checklist_v2 (rowid, id, item_id, title, sort_order, updated_at)
SELECT rowid, id, item_id, title, sort_order, CAST(unixepoch('subsec') * 1000 AS INTEGER) FROM checklist_items ORDER BY rowid;
DROP TABLE checklist_items;
ALTER TABLE checklist_v2 RENAME TO checklist_items;
CREATE INDEX checklist_by_item ON checklist_items(item_id, sort_order);

CREATE TABLE tags (
  id TEXT PRIMARY KEY, title TEXT NOT NULL, parent_id TEXT REFERENCES tags(id),
  shortcut TEXT, sort_order REAL NOT NULL, updated_at INTEGER NOT NULL, deleted_at INTEGER
);
CREATE UNIQUE INDEX live_tag_name ON tags(title) WHERE deleted_at IS NULL;
CREATE TABLE item_tags (
  item_id TEXT NOT NULL REFERENCES items(id), tag_id TEXT NOT NULL REFERENCES tags(id),
  updated_at INTEGER NOT NULL, deleted_at INTEGER, PRIMARY KEY (item_id, tag_id)
);

CREATE TABLE repeat_rules (
  id TEXT PRIMARY KEY,
  template_item_id TEXT NOT NULL REFERENCES items(id),
  state TEXT NOT NULL CHECK (state IN ('active','waiting','paused','stopped')),
  mode TEXT NOT NULL CHECK (mode IN ('schedule','after_completion')),
  rrule TEXT NOT NULL,
  anchor_date TEXT NOT NULL,
  lead_days INTEGER CHECK (lead_days >= 0),
  reminder_time TEXT,
  until_date TEXT, remaining_count INTEGER,
  next_date TEXT,
  updated_at INTEGER NOT NULL, deleted_at INTEGER
);

CREATE TABLE skipped_occurrences (
  rule_id TEXT NOT NULL REFERENCES repeat_rules(id), occurrence_date TEXT NOT NULL,
  updated_at INTEGER NOT NULL, deleted_at INTEGER, PRIMARY KEY (rule_id, occurrence_date)
);

CREATE INDEX items_by_when ON items(status, trashed_at, start_bucket, start_date);
CREATE INDEX items_by_deadline ON items(status, deadline);
CREATE INDEX items_by_project ON items(project_id, sort_order);
CREATE INDEX items_by_area ON items(area_id, sort_order);
CREATE INDEX items_by_log ON items(logged_at, closed_at);
";

/// 当前库的 schema 版本；B1 之前的库没有 `schema_migrations`，算 0。
pub(crate) fn current_version(conn: &Connection) -> Result<i64, CoreError> {
    let has_table: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'schema_migrations')",
        [],
        |r| r.get(0),
    )?;
    if !has_table {
        return Ok(0);
    }
    Ok(conn.query_row(
        "SELECT COALESCE(MAX(version), 0) FROM schema_migrations",
        [],
        |r| r.get(0),
    )?)
}

/// 补跑缺的迁移。库版本比代码新时直接拒绝，不改动任何东西。
/// `snapshot_from`：磁盘库路径；有待跑迁移且库非空时先做一份迁移前快照，快照失败则不迁移。
pub(crate) fn migrate(conn: &Connection, snapshot_from: Option<&Path>) -> Result<(), CoreError> {
    let found = current_version(conn)?;
    if found > SCHEMA_VERSION {
        return Err(CoreError::SchemaTooNew {
            found,
            supported: SCHEMA_VERSION,
        });
    }
    if found == SCHEMA_VERSION {
        return Ok(());
    }
    if let Some(path) = snapshot_from {
        let empty: bool = conn.query_row(
            "SELECT NOT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table')",
            [],
            |r| r.get(0),
        )?;
        if !empty {
            backup::write_snapshot(conn, path, SnapshotKind::PreMigration, found)?;
        }
    }
    // 重建表期间暂时关外键：DROP TABLE items 会对子表做隐式删除检查。
    // 这个 PRAGMA 在事务内无效，只能在事务外切换；提交前用 foreign_key_check 补查。
    conn.execute_batch("PRAGMA foreign_keys = OFF;")?;
    let result = run_pending(conn);
    conn.execute_batch("PRAGMA foreign_keys = ON;")?;
    result
}

fn run_pending(conn: &Connection) -> Result<(), CoreError> {
    run_pending_up_to(conn, SCHEMA_VERSION)
}

/// 测试钩子：建一个停在旧版本的库，验证旧库升级（例如第 4 号迁移）。
#[doc(hidden)]
pub fn create_library_at_version(path: &Path, version: i64) -> Result<(), CoreError> {
    let conn = Connection::open(path)?;
    conn.execute_batch("PRAGMA foreign_keys = OFF;")?;
    run_pending_up_to(&conn, version.min(SCHEMA_VERSION))?;
    conn.execute(
        "INSERT INTO meta (revision, search_norm_version) SELECT 0, 1 WHERE NOT EXISTS (SELECT 1 FROM meta)",
        [],
    )?;
    Ok(())
}

fn run_pending_up_to(conn: &Connection, target: i64) -> Result<(), CoreError> {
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
        if version >= target {
            return Ok(());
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
         );",
    )?;
    conn.execute_batch(migration.sql)?;
    if version == 1 {
        conn.execute_batch(FTS_SCHEMA)?;
    }
    // 重建表时外键是关的，提交前补查一次。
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
