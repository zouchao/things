//! 快照与恢复（design.md §6.1）。

use std::path::{Path, PathBuf};
use std::process::Command as Process;
use std::sync::{Arc, Mutex};

use errand_core::{
    backup_dir_for, fail_next_restore, ChangeSet, Command, Core, ErrorCode, FixedClock,
    RestoreFailpoint, SearchScope, SnapshotKind, View, APP_VERSION, SCHEMA_VERSION, SNAPSHOT_KEEP,
};
use rusqlite::Connection;

fn open(path: &Path) -> Core {
    open_on(path, "2026-12-19")
}

fn open_on(path: &Path, day: &str) -> Core {
    Core::open(path, FixedClock::at(day, "09:00")).expect("open file store")
}

fn create(core: &Core, title: &str) -> String {
    core.execute(Command::CreateTodo {
        title: title.into(),
    })
    .unwrap()
    .created_id()
    .unwrap()
}

fn titles(core: &Core) -> Vec<String> {
    core.query(View::Inbox)
        .unwrap()
        .into_iter()
        .map(|r| r.title)
        .collect()
}

fn library() -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    (dir, path)
}

fn leftovers(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .filter(|n| n.contains("restore") || n.ends_with(".tmp"))
        .collect();
    names.sort();
    names
}

#[test]
fn snapshot_is_consistent_verified_and_carries_metadata() {
    let (_dir, path) = library();
    let core = open(&path);
    create(&core, "快照里的任务");

    let info = core.snapshot().expect("snapshot");
    assert_eq!(info.kind, SnapshotKind::Daily);
    assert_eq!(info.app_version, APP_VERSION);
    assert_eq!(info.schema_version, SCHEMA_VERSION);
    assert_eq!(info.local_day.as_deref(), Some("2026-12-19"));
    assert!(info.created_at > 1_700_000_000_000);
    assert!(info.path.starts_with(backup_dir_for(&path)));
    assert_eq!(
        core.snapshots().unwrap(),
        vec![info.clone()],
        "listed from disk"
    );

    let snap = Connection::open(&info.path).unwrap();
    let mode: String = snap
        .query_row("PRAGMA journal_mode", [], |r| r.get(0))
        .unwrap();
    assert_eq!(mode, "delete", "a snapshot is one self-contained file");
    let check: String = snap
        .query_row("PRAGMA integrity_check", [], |r| r.get(0))
        .unwrap();
    assert_eq!(check, "ok");
    let title: String = snap
        .query_row("SELECT title FROM items", [], |r| r.get(0))
        .unwrap();
    assert_eq!(title, "快照里的任务");
    assert!(
        leftovers(&backup_dir_for(&path)).is_empty(),
        "no temp files"
    );
}

#[test]
fn daily_snapshots_rotate_keeping_the_latest_seven() {
    let (_dir, path) = library();
    let core = open(&path);
    let mut made = Vec::new();
    for n in 0..SNAPSHOT_KEEP + 3 {
        create(&core, &format!("第 {n} 份"));
        made.push(core.snapshot().unwrap().path);
    }
    assert_eq!(SNAPSHOT_KEEP, 7);
    let kept: Vec<PathBuf> = core
        .snapshots()
        .unwrap()
        .into_iter()
        .map(|s| s.path)
        .collect();
    assert_eq!(kept, made[3..].to_vec(), "oldest three rotated out");
    for gone in &made[..3] {
        assert!(!gone.exists());
        assert!(!gone.with_extension("meta").exists());
    }
}

#[test]
fn pre_migration_and_pre_restore_snapshots_do_not_evict_daily_ones() {
    let (_dir, path) = library();
    let mut core = open(&path);
    create(&core, "甲");
    for _ in 0..SNAPSHOT_KEEP {
        core.snapshot().unwrap();
    }
    let source = core.snapshots().unwrap()[0].path.clone();
    core.restore(&source).unwrap();
    let all = core.snapshots().unwrap();
    let daily = all.iter().filter(|s| s.kind == SnapshotKind::Daily).count();
    let pre = all
        .iter()
        .filter(|s| s.kind == SnapshotKind::PreRestore)
        .count();
    assert_eq!((daily, pre), (SNAPSHOT_KEEP, 1));
}

#[test]
fn snapshot_if_due_runs_once_per_local_day() {
    let (_dir, path) = library();
    {
        let core = open_on(&path, "2026-12-19");
        create(&core, "甲");
        assert!(core.snapshot_if_due().unwrap().is_some());
        assert!(core.snapshot_if_due().unwrap().is_none(), "same day");
    }
    let core = open_on(&path, "2026-12-20");
    assert!(core.snapshot_if_due().unwrap().is_some(), "next day");
    assert_eq!(core.snapshots().unwrap().len(), 2);
}

#[test]
fn in_memory_library_has_no_snapshots() {
    let core = Core::open_in_memory(FixedClock::at("2026-12-19", "09:00")).unwrap();
    assert_eq!(core.snapshot().unwrap_err().code(), ErrorCode::Storage);
}

#[test]
fn restore_replaces_the_library_and_resets_session_state() {
    let (dir, path) = library();
    let mut core = open(&path);
    create(&core, "旧任务");
    let snap = core.snapshot().unwrap().path;
    create(&core, "快照之后");
    let seen: Arc<Mutex<Vec<ChangeSet>>> = Default::default();
    let sink = seen.clone();
    core.subscribe(Box::new(move |c| sink.lock().unwrap().push(c.clone())));
    assert!(core.history().can_undo());

    let change = core.restore(&snap).expect("restore");

    assert_eq!(titles(&core), vec!["旧任务"]);
    assert!(
        change.revision > 2,
        "revision moves forward past what the UI saw"
    );
    assert_eq!(
        seen.lock().unwrap().as_slice(),
        std::slice::from_ref(&change)
    );
    assert!(!core.history().can_undo(), "restore clears undo");
    assert!(!core.history().can_redo());
    assert_eq!(
        core.search("旧任务", SearchScope::QuickFind).unwrap().len(),
        1
    );
    assert!(core
        .search("快照之后", SearchScope::Full)
        .unwrap()
        .is_empty());
    assert!(snap.exists(), "the snapshot itself is untouched");
    assert!(
        leftovers(dir.path()).is_empty(),
        "{:?}",
        leftovers(dir.path())
    );

    let pre: Vec<_> = core
        .snapshots()
        .unwrap()
        .into_iter()
        .filter(|s| s.kind == SnapshotKind::PreRestore)
        .collect();
    assert_eq!(pre.len(), 1);
    let kept: i64 = Connection::open(&pre[0].path)
        .unwrap()
        .query_row("SELECT count(*) FROM items", [], |r| r.get(0))
        .unwrap();
    assert_eq!(kept, 2, "the pre-restore snapshot holds the replaced data");

    create(&core, "恢复后新建");
    drop(core);
    assert_eq!(titles(&open(&path)), vec!["旧任务", "恢复后新建"]);
}

fn assert_original_intact(core: &Core, path: &Path, dir: &Path) {
    assert_eq!(titles(core), vec!["原库"]);
    create(core, "仍可写");
    assert!(leftovers(dir).is_empty(), "{:?}", leftovers(dir));
    let raw = Connection::open(path).unwrap();
    let check: String = raw
        .query_row("PRAGMA integrity_check", [], |r| r.get(0))
        .unwrap();
    assert_eq!(check, "ok");
}

#[test]
fn corrupt_snapshot_is_rejected_and_the_library_stays_usable() {
    let (dir, path) = library();
    let mut core = open(&path);
    create(&core, "原库");
    let good = core.snapshot().unwrap().path;
    let before = core.snapshots().unwrap();

    let bad = dir.path().join("corrupt.sqlite");
    let mut bytes = std::fs::read(&good).unwrap();
    let end = 8192.min(bytes.len());
    for b in &mut bytes[4096..end] {
        *b = 0x5a;
    }
    std::fs::write(&bad, &bytes).unwrap();
    let err = core.restore(&bad).unwrap_err();
    assert_eq!(err.code(), ErrorCode::SnapshotInvalid);
    assert_eq!(err.code().as_str(), "snapshot_invalid");
    assert!(!err.retryable());

    let garbage = dir.path().join("garbage.sqlite");
    std::fs::write(&garbage, b"definitely not sqlite").unwrap();
    assert_eq!(
        core.restore(&garbage).unwrap_err().code(),
        ErrorCode::SnapshotInvalid
    );
    assert_eq!(
        core.restore(&dir.path().join("missing.sqlite"))
            .unwrap_err()
            .code(),
        ErrorCode::SnapshotInvalid
    );
    assert_eq!(core.snapshots().unwrap(), before, "no pre-restore snapshot");
    assert_original_intact(&core, &path, dir.path());
}

#[test]
fn snapshot_from_a_newer_schema_is_rejected() {
    let (dir, path) = library();
    let mut core = open(&path);
    create(&core, "原库");
    let snap = core.snapshot().unwrap().path;
    let future = dir.path().join("future.sqlite");
    std::fs::copy(&snap, &future).unwrap();
    Connection::open(&future)
        .unwrap()
        .execute(
            "INSERT INTO schema_migrations VALUES (?1, 'from_the_future', 0)",
            [SCHEMA_VERSION + 1],
        )
        .unwrap();

    let err = core.restore(&future).unwrap_err();
    assert_eq!(err.code(), ErrorCode::SchemaTooNew);
    assert_original_intact(&core, &path, dir.path());
}

#[test]
fn snapshot_with_dangling_references_is_rejected() {
    let (dir, path) = library();
    let mut core = open(&path);
    create(&core, "原库");
    let snap = core.snapshot().unwrap().path;
    let broken = dir.path().join("broken.sqlite");
    std::fs::copy(&snap, &broken).unwrap();
    // bundled SQLite 默认开外键；关掉才能写进悬空引用，模拟别的工具改坏的文件。
    Connection::open(&broken)
        .unwrap()
        .execute_batch(
            "PRAGMA foreign_keys = OFF;
             INSERT INTO checklist_items (id, item_id, title, sort_order, created_at, updated_at)
             VALUES ('c', 'no-such-item', 'x', 0, 0, 0);",
        )
        .unwrap();
    assert_eq!(
        core.restore(&broken).unwrap_err().code(),
        ErrorCode::SnapshotInvalid
    );
    assert_original_intact(&core, &path, dir.path());
}

/// 正式版之前的旧快照（N10）：迁移记录对不上，不迁移、不切换，原库不动。
#[test]
fn old_schema_snapshot_is_refused_not_migrated() {
    let (dir, path) = library();
    let legacy = dir.path().join("legacy.sqlite");
    {
        let raw = Connection::open(&legacy).unwrap();
        raw.execute_batch(
            "CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at INTEGER NOT NULL);
             INSERT INTO schema_migrations VALUES (1, 'a3_baseline', 0), (2, 'full_data_model', 0);
             CREATE TABLE meta (revision INTEGER NOT NULL, search_norm_version INTEGER NOT NULL);
             CREATE TABLE items (id TEXT PRIMARY KEY, title TEXT NOT NULL);
             INSERT INTO meta VALUES (7, 1);
             INSERT INTO items (id, title) VALUES ('old', '旧版快照');",
        )
        .unwrap();
    }
    let unversioned = dir.path().join("unversioned.sqlite");
    Connection::open(&unversioned)
        .unwrap()
        .execute_batch("CREATE TABLE items (id TEXT PRIMARY KEY);")
        .unwrap();
    let mut core = open(&path);
    create(&core, "原库");
    let before = core.snapshots().unwrap();
    for snap in [&legacy, &unversioned] {
        let err = core.restore(snap).unwrap_err();
        assert_eq!(err.code(), ErrorCode::SnapshotInvalid, "{snap:?}: {err}");
        assert_eq!(core.snapshots().unwrap(), before, "no pre-restore snapshot");
    }
    assert_original_intact(&core, &path, dir.path());
    let names: Vec<String> = Connection::open(&legacy)
        .unwrap()
        .prepare("SELECT name FROM schema_migrations ORDER BY version")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    assert_eq!(
        names,
        ["a3_baseline", "full_data_model"],
        "the source snapshot is never modified"
    );
}

#[test]
fn failure_while_switching_reopens_the_original_library() {
    let (dir, path) = library();
    let mut core = open(&path);
    create(&core, "原库");
    let snap = core.snapshot().unwrap().path;
    Connection::open(&snap)
        .unwrap()
        .execute("UPDATE items SET title = '快照版本'", [])
        .unwrap();

    fail_next_restore(RestoreFailpoint::BeforeReopen);
    let err = core.restore(&snap).unwrap_err();
    assert_eq!(err.code(), ErrorCode::Storage);
    assert_original_intact(&core, &path, dir.path());
    drop(core);
    assert_eq!(titles(&open(&path)), vec!["原库", "仍可写"]);
}

/// 子进程：在原库已隔离、候选库已换到原位时直接结束进程。
#[test]
#[ignore = "helper, run by crash_mid_restore_returns_to_the_original_on_next_open"]
fn restore_crash_helper() {
    let Ok(path) = std::env::var("ERRAND_RESTORE_DB") else {
        return;
    };
    let path = PathBuf::from(path);
    let mut core = open(&path);
    create(&core, "原库");
    let snap = core.snapshot().unwrap().path;
    Connection::open(&snap)
        .unwrap()
        .execute("UPDATE items SET title = '快照版本'", [])
        .unwrap();
    fail_next_restore(RestoreFailpoint::AbortBeforeReopen);
    let _ = core.restore(&snap);
    unreachable!("restore must abort the process");
}

#[test]
fn crash_mid_restore_returns_to_the_original_on_next_open() {
    let (dir, path) = library();
    let status = Process::new(std::env::current_exe().unwrap())
        .args([
            "restore_crash_helper",
            "--exact",
            "--ignored",
            "--nocapture",
        ])
        .env("ERRAND_RESTORE_DB", &path)
        .status()
        .unwrap();
    assert!(!status.success(), "helper must die mid-restore");
    assert!(
        dir.path().join("errand.sqlite.restore-marker").exists(),
        "the switch marker survived the crash"
    );

    let core = open(&path);
    assert_original_intact(&core, &path, dir.path());
}
