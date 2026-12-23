//! 迁移框架（T01）：旧库平滑升级、迁移失败回滚、拒绝过新版本、完整 schema 约束。

use std::path::Path;

use daybook_core::{
    backup_dir_for, Command, Core, ErrorCode, FixedClock, SearchScope, SnapshotKind, Status, View,
    SCHEMA_VERSION,
};
use rusqlite::Connection;

/// A0/A3 在 B1 之前写进磁盘的 schema：没有 schema_migrations。
const LEGACY_A3_SCHEMA: &str = "
CREATE TABLE meta (revision INTEGER NOT NULL, search_norm_version INTEGER NOT NULL);
CREATE TABLE items (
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
CREATE TABLE checklist_items (
  id TEXT PRIMARY KEY, item_id TEXT NOT NULL REFERENCES items(id),
  title TEXT NOT NULL, sort_order REAL NOT NULL
);
CREATE INDEX checklist_by_item ON checklist_items(item_id, sort_order);
CREATE TABLE search_docs (
  doc_id INTEGER PRIMARY KEY, entity_id TEXT NOT NULL, kind TEXT NOT NULL,
  title TEXT NOT NULL, body TEXT NOT NULL, UNIQUE(kind, entity_id)
);
CREATE VIRTUAL TABLE items_fts USING fts5(
  title, body, content='search_docs', content_rowid='doc_id',
  tokenize='trigram case_sensitive 1'
);
CREATE TRIGGER search_docs_ai AFTER INSERT ON search_docs BEGIN
  INSERT INTO items_fts(rowid, title, body) VALUES (new.doc_id, new.title, new.body);
END;
CREATE TRIGGER search_docs_ad AFTER DELETE ON search_docs BEGIN
  INSERT INTO items_fts(items_fts, rowid, title, body) VALUES ('delete', old.doc_id, old.title, old.body);
END;
CREATE TRIGGER search_docs_au AFTER UPDATE ON search_docs BEGIN
  INSERT INTO items_fts(items_fts, rowid, title, body) VALUES ('delete', old.doc_id, old.title, old.body);
  INSERT INTO items_fts(rowid, title, body) VALUES (new.doc_id, new.title, new.body);
END;
INSERT INTO meta VALUES (3, 1);
INSERT INTO items (id, kind, title, start_bucket) VALUES ('p1', 'project', '装修', 'anytime');
INSERT INTO items (id, title, project_id, start_bucket) VALUES ('t1', '买油漆', 'p1', 'anytime');
INSERT INTO items (id, title) VALUES ('t2', '回邮件');
INSERT INTO items (id, title, status, closed_day) VALUES ('t3', '交房租', 'completed', '2026-12-17');
INSERT INTO checklist_items VALUES ('c1', 't1', '白色', 0);
INSERT INTO search_docs (entity_id, kind, title, body) VALUES
  ('p1', 'project', '装修', ''), ('t1', 'todo', '买油漆', '白色'),
  ('t2', 'todo', '回邮件', ''), ('t3', 'todo', '交房租', '');
";

const SCHEMA_MIGRATIONS: &str = "CREATE TABLE schema_migrations (
  version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at INTEGER NOT NULL
);";

fn open(path: &Path) -> Result<Core, daybook_core::CoreError> {
    Core::open(path, FixedClock::at("2026-12-19", "09:00"))
}

fn legacy_library(path: &Path) {
    let raw = Connection::open(path).unwrap();
    raw.execute_batch("PRAGMA journal_mode = WAL;").unwrap();
    raw.execute_batch(LEGACY_A3_SCHEMA).unwrap();
}

fn versions(path: &Path) -> Vec<i64> {
    let raw = Connection::open(path).unwrap();
    let mut stmt = raw
        .prepare("SELECT version FROM schema_migrations ORDER BY version")
        .unwrap();
    let rows = stmt.query_map([], |r| r.get(0)).unwrap();
    rows.collect::<Result<_, _>>().unwrap()
}

fn columns(raw: &Connection, table: &str) -> Vec<String> {
    raw.prepare(&format!("SELECT name FROM pragma_table_info('{table}')"))
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap()
}

fn legacy_rows(path: &Path) -> Vec<(String, String, String, Option<String>)> {
    let raw = Connection::open(path).unwrap();
    let mut stmt = raw
        .prepare("SELECT id, title, status, closed_day FROM items ORDER BY rowid")
        .unwrap();
    let rows = stmt
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
        .unwrap();
    rows.collect::<Result<_, _>>().unwrap()
}

#[test]
fn fresh_library_is_at_latest_schema_version() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    drop(open(&path).unwrap());

    let expected: Vec<i64> = (1..=SCHEMA_VERSION).collect();
    assert_eq!(versions(&path), expected);
    const { assert!(SCHEMA_VERSION >= 2) };
    assert!(
        !backup_dir_for(&path).exists(),
        "an empty new library has nothing to snapshot before migrating"
    );
}

#[test]
fn migrated_schema_has_the_full_data_model() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    drop(open(&path).unwrap());
    let raw = Connection::open(&path).unwrap();
    let items = columns(&raw, "items");
    for col in [
        "id",
        "kind",
        "title",
        "notes",
        "status",
        "project_id",
        "heading_id",
        "area_id",
        "start_bucket",
        "start_date",
        "evening",
        "reminder_time",
        "deadline",
        "sort_order",
        "today_order",
        "is_template",
        "repeat_rule_id",
        "occurrence_date",
        "closed_at",
        "closed_day",
        "logged_at",
        "log_mode",
        "trashed_at",
        "version",
        "created_at",
        "updated_at",
        "deleted_at",
    ] {
        assert!(items.contains(&col.to_owned()), "items.{col} missing");
    }
    for table in [
        "areas",
        "headings",
        "tags",
        "item_tags",
        "repeat_rules",
        "skipped_occurrences",
        "checklist_items",
    ] {
        assert!(!columns(&raw, table).is_empty(), "table {table} missing");
    }
    for col in ["done", "updated_at", "deleted_at"] {
        assert!(columns(&raw, "checklist_items").contains(&col.to_owned()));
    }
}

#[test]
fn full_schema_enforces_check_and_foreign_key_constraints() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    drop(open(&path).unwrap());
    let raw = Connection::open(&path).unwrap();
    raw.execute_batch("PRAGMA foreign_keys = ON;").unwrap();
    let base = "INSERT INTO items (id, kind, title, sort_order, created_at, updated_at";
    raw.execute_batch(&format!(
        "INSERT INTO areas (id, title, sort_order, created_at, updated_at) VALUES ('a1', '工作', 0, 0, 0);
         {base}, start_bucket, area_id) VALUES ('p1', 'project', 'P', 0, 0, 0, 'anytime', 'a1');
         INSERT INTO headings (id, project_id, title, sort_order, updated_at) VALUES ('h1', 'p1', 'H', 0, 0);
         {base}, start_bucket, project_id, heading_id) VALUES ('ok', 'todo', 'T', 0, 0, 0, 'anytime', 'p1', 'h1');"
    ))
    .expect("valid rows insert");

    let rejected = [
        // 今晚必须有开始日
        format!("{base}, start_bucket, evening) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', 1)"),
        // dated 必须有 start_date，反之亦然
        format!("{base}, start_bucket) VALUES ('x', 'todo', 'T', 0, 0, 0, 'dated')"),
        format!("{base}, start_bucket, start_date) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', '2026-12-20')"),
        // 提醒必须挂在开始日上
        format!("{base}, start_bucket, reminder_time) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', '09:00')"),
        // 收件箱项不能有容器
        format!("{base}, area_id) VALUES ('x', 'todo', 'T', 0, 0, 0, 'a1')"),
        // 已关闭必须有 closed_at / closed_day / log_mode
        format!("{base}, status, closed_day) VALUES ('x', 'todo', 'T', 0, 0, 0, 'completed', '2026-12-19')"),
        // logged_at 需要先关闭
        format!("{base}, logged_at) VALUES ('x', 'todo', 'T', 0, 0, 0, 5)"),
        // 项目与领域二选一
        format!("{base}, start_bucket, project_id, area_id) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', 'p1', 'a1')"),
        // 分组标题必须属于同一个项目
        format!("{base}, start_bucket, project_id, heading_id) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', 'ok', 'h1')"),
        // 外键：不存在的领域
        format!("{base}, start_bucket, area_id) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', 'nope')"),
        // 未知状态
        format!("{base}, status) VALUES ('x', 'todo', 'T', 0, 0, 0, 'done')"),
    ];
    for sql in rejected {
        assert!(raw.execute(&sql, []).is_err(), "should be rejected: {sql}");
    }
    let dup_tag = raw.execute_batch(
        "INSERT INTO tags (id, title, sort_order, updated_at) VALUES ('g1', '家', 0, 0);
         INSERT INTO tags (id, title, sort_order, updated_at) VALUES ('g2', '家', 1, 0);",
    );
    assert!(dup_tag.is_err(), "live tag names are unique");
}

#[test]
fn legacy_a3_library_upgrades_without_losing_data() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    legacy_library(&path);
    let before = legacy_rows(&path);

    let core = open(&path).expect("legacy library opens");
    let inbox = core.query(View::Inbox).unwrap();
    let got: Vec<_> = inbox
        .iter()
        .map(|r| {
            (
                r.id.as_str(),
                r.title.as_str(),
                r.status,
                r.closed_day.as_deref(),
            )
        })
        .collect();
    assert_eq!(
        got,
        vec![
            ("t2", "回邮件", Status::Open, None),
            ("t3", "交房租", Status::Completed, Some("2026-12-17")),
        ]
    );
    assert_eq!(
        core.search("油漆", SearchScope::QuickFind).unwrap().len(),
        1,
        "search projection survives the items rebuild"
    );
    assert_eq!(core.search("白色", SearchScope::Full).unwrap().len(), 1);
    let next = core
        .execute(Command::CreateTodo {
            title: "新任务".into(),
        })
        .unwrap();
    assert_eq!(next.change().revision, 4, "revision continues from meta");
    drop(core);

    let after = legacy_rows(&path);
    assert_eq!(&after[..before.len()], &before[..], "rows and order kept");
    let expected: Vec<i64> = (1..=SCHEMA_VERSION).collect();
    assert_eq!(versions(&path), expected);
    let raw = Connection::open(&path).unwrap();
    let (log_mode, closed_at): (Option<String>, Option<i64>) = raw
        .query_row(
            "SELECT log_mode, closed_at FROM items WHERE id = 't3'",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!(log_mode.as_deref(), Some("next_day"));
    assert!(closed_at.is_some());
    let check: String = raw
        .query_row("PRAGMA integrity_check", [], |r| r.get(0))
        .unwrap();
    assert_eq!(check, "ok");

    let pre: Vec<_> = core_snapshots(&path)
        .into_iter()
        .filter(|s| s.kind == SnapshotKind::PreMigration)
        .collect();
    assert_eq!(pre.len(), 1, "one snapshot before migrating");
    assert_eq!(
        pre[0].schema_version, 0,
        "taken from the unversioned library"
    );
    let snap = Connection::open(&pre[0].path).unwrap();
    let n: i64 = snap
        .query_row("SELECT count(*) FROM items", [], |r| r.get(0))
        .unwrap();
    assert_eq!(n, 4, "snapshot holds the pre-migration data");
}

fn core_snapshots(path: &Path) -> Vec<daybook_core::SnapshotInfo> {
    open(path).unwrap().snapshots().unwrap()
}

#[test]
fn reopening_a_migrated_library_takes_no_new_snapshot() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    legacy_library(&path);
    drop(open(&path).unwrap());
    drop(open(&path).unwrap());
    assert_eq!(core_snapshots(&path).len(), 1);
}

#[test]
fn failed_migration_rolls_back_and_keeps_data() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    legacy_library(&path);
    {
        // 库已在版本 1；记录版本 2 时触发器中止，模拟迁移跑到最后一步失败。
        let raw = Connection::open(&path).unwrap();
        raw.execute_batch(SCHEMA_MIGRATIONS).unwrap();
        raw.execute_batch(
            "INSERT INTO schema_migrations VALUES (1, 'a3_baseline', 0);
             CREATE TRIGGER boom BEFORE INSERT ON schema_migrations WHEN NEW.version = 2
             BEGIN SELECT RAISE(ABORT, 'simulated migration failure'); END;",
        )
        .unwrap();
    }
    let before = legacy_rows(&path);

    let err = open(&path).err().expect("migration failure surfaces");
    assert_eq!(err.code(), ErrorCode::Storage);

    assert_eq!(versions(&path), vec![1], "version 2 not recorded");
    assert_eq!(legacy_rows(&path), before, "original rows untouched");
    let raw = Connection::open(&path).unwrap();
    assert!(
        !columns(&raw, "items").contains(&"deadline".to_owned()),
        "items rebuild rolled back"
    );
    assert!(columns(&raw, "areas").is_empty(), "new tables rolled back");
    let check: String = raw
        .query_row("PRAGMA integrity_check", [], |r| r.get(0))
        .unwrap();
    assert_eq!(check, "ok");
    let fk: i64 = raw
        .query_row("SELECT count(*) FROM pragma_foreign_key_check", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(fk, 0);

    // 修复后重启：迁移照常完成，数据还在。
    raw.execute_batch("DROP TRIGGER boom").unwrap();
    drop(raw);
    let core = open(&path).expect("retry after fix");
    assert_eq!(core.query(View::Inbox).unwrap().len(), 2);
    assert_eq!(versions(&path), (1..=SCHEMA_VERSION).collect::<Vec<_>>());
}

#[test]
fn newer_schema_version_is_refused_without_touching_the_library() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    {
        let core = open(&path).unwrap();
        core.execute(Command::CreateTodo {
            title: "未来版本写的库".into(),
        })
        .unwrap();
    }
    {
        let raw = Connection::open(&path).unwrap();
        raw.execute(
            "INSERT INTO schema_migrations VALUES (?1, 'from_the_future', 0)",
            [SCHEMA_VERSION + 1],
        )
        .unwrap();
    }
    let err = open(&path).err().expect("too-new schema refused");
    assert_eq!(err.code(), ErrorCode::SchemaTooNew);
    assert_eq!(err.code().as_str(), "schema_too_new");
    assert!(!err.retryable());
    assert!(!backup_dir_for(&path).exists());

    let raw = Connection::open(&path).unwrap();
    let n: i64 = raw
        .query_row("SELECT count(*) FROM items", [], |r| r.get(0))
        .unwrap();
    assert_eq!(n, 1);
}

#[test]
fn failed_pre_migration_snapshot_stops_the_migration() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    legacy_library(&path);
    let before = legacy_rows(&path);
    // 快照目录的位置被一个普通文件占住：建目录失败，相当于磁盘满或没有权限。
    std::fs::write(backup_dir_for(&path), b"not a directory").unwrap();

    let err = open(&path).err().expect("snapshot failure stops migration");
    assert_eq!(err.code(), ErrorCode::Storage);
    let raw = Connection::open(&path).unwrap();
    let migrated: bool = raw
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name = 'schema_migrations')",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert!(!migrated, "no migration ran");
    drop(raw);
    assert_eq!(legacy_rows(&path), before);
}

/// 第 4 号迁移（C3）：版本 3 的旧库升级后，分组标题有版本号，item_tags 每行有唯一 `id`，
/// 原有数据不丢，新命令可以直接在升级后的库上运行。
#[test]
fn version_3_library_upgrades_to_heading_versions_and_item_tag_ids() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    daybook_core::create_library_at_version(&path, 3).unwrap();
    {
        let raw = Connection::open(&path).unwrap();
        assert!(!columns(&raw, "headings").contains(&"version".to_owned()));
        raw.execute_batch(
            "INSERT INTO items (id, kind, title, start_bucket, sort_order, created_at, updated_at)
               VALUES ('p', 'project', '旧项目', 'anytime', 1, 0, 0),
                      ('t', 'todo', '旧任务', 'anytime', 2, 0, 0);
             INSERT INTO headings (id, project_id, title, sort_order, updated_at)
               VALUES ('h', 'p', '旧分组', 1, 0);
             INSERT INTO tags (id, title, sort_order, updated_at) VALUES ('g1', '甲', 1, 0), ('g2', '乙', 2, 0);
             INSERT INTO item_tags (item_id, tag_id, updated_at) VALUES ('t', 'g1', 0), ('t', 'g2', 0);",
        )
        .unwrap();
    }
    assert_eq!(versions(&path), vec![1, 2, 3]);

    let core = open(&path).expect("version 3 library opens");
    assert_eq!(versions(&path), (1..=SCHEMA_VERSION).collect::<Vec<_>>());
    const { assert!(SCHEMA_VERSION >= 4) };
    let raw = Connection::open(&path).unwrap();
    let heading_version: i64 = raw
        .query_row("SELECT version FROM headings WHERE id = 'h'", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(heading_version, 1);
    let ids: Vec<Option<String>> = raw
        .prepare("SELECT id FROM item_tags ORDER BY tag_id")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    assert_eq!(ids.len(), 2, "rows kept");
    assert!(ids.iter().all(Option::is_some), "ids backfilled");
    assert_ne!(ids[0], ids[1], "ids are unique");
    let dup = raw.execute(
        "INSERT INTO item_tags (item_id, tag_id, updated_at, id) VALUES ('p', 'g1', 0, ?1)",
        [ids[0].clone().unwrap()],
    );
    assert!(dup.is_err(), "unique index on item_tags.id");
    drop(raw);

    assert_eq!(core.item("t").unwrap().tag_ids, vec!["g1", "g2"]);
    core.execute(Command::RenameHeading {
        id: "h".into(),
        title: "新分组".into(),
    })
    .unwrap();
    assert_eq!(core.headings("p").unwrap()[0].version, 2);
    core.execute(Command::Undo).unwrap();
    assert_eq!(core.headings("p").unwrap()[0].title, "旧分组");
}
