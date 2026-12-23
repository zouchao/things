//! 磁盘库：WAL、读写并发、进程中断后已提交数据不丢。

use std::path::Path;
use std::process::Command as Process;
use std::time::Duration;

use daybook_core::{Command, Core, FixedClock, View};
use rusqlite::Connection;

fn open(path: &Path) -> Core {
    Core::open(path, FixedClock::at("2026-12-18", "09:00")).expect("open file store")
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

#[test]
fn file_store_uses_wal_journal() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    let core = open(&path);
    create(&core, "买牛奶");

    let raw = Connection::open(&path).unwrap();
    let mode: String = raw
        .query_row("PRAGMA journal_mode", [], |r| r.get(0))
        .unwrap();
    assert_eq!(mode, "wal", "journal_mode is persistent in the file header");
    assert!(
        dir.path().join("daybook.sqlite-wal").exists(),
        "committed write goes to the -wal file"
    );
}

#[test]
fn reopening_a_file_store_keeps_data_and_revision() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    {
        let core = open(&path);
        create(&core, "第一条");
    }
    let core = open(&path);
    assert_eq!(titles(&core), vec!["第一条"]);
    let change = core
        .execute(Command::CreateTodo {
            title: "第二条".into(),
        })
        .unwrap();
    assert_eq!(
        change.change().revision,
        2,
        "revision continues across reopen"
    );
}

#[test]
fn second_connection_reads_what_the_writer_committed() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    let writer = open(&path);
    let reader = open(&path);
    assert!(titles(&reader).is_empty());

    create(&writer, "写入后可见");
    assert_eq!(titles(&reader), vec!["写入后可见"]);
}

#[test]
fn open_read_snapshot_does_not_block_writer() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    let writer = open(&path);
    create(&writer, "旧");

    // 读者持有快照：WAL 下写者照常提交，读者在快照内看不到新行。
    let reader = Connection::open(&path).unwrap();
    reader.execute_batch("BEGIN").unwrap();
    let before: i64 = reader
        .query_row("SELECT count(*) FROM items", [], |r| r.get(0))
        .unwrap();

    create(&writer, "新");

    let inside: i64 = reader
        .query_row("SELECT count(*) FROM items", [], |r| r.get(0))
        .unwrap();
    reader.execute_batch("COMMIT").unwrap();
    let after: i64 = reader
        .query_row("SELECT count(*) FROM items", [], |r| r.get(0))
        .unwrap();
    assert_eq!((before, inside, after), (1, 1, 2));
}

#[test]
fn writer_waits_for_a_short_lock_instead_of_failing() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    let core = open(&path);

    let blocker = Connection::open(&path).unwrap();
    blocker.execute_batch("BEGIN IMMEDIATE").unwrap();
    let release = std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(200));
        blocker.execute_batch("COMMIT").unwrap();
    });

    create(&core, "等锁后写入");
    release.join().unwrap();
    assert_eq!(titles(&core), vec!["等锁后写入"]);
}

/// 子进程：提交一条，再开一个大的写事务并在提交前 abort（不跑析构、不回滚）。
/// 只在父测试通过环境变量调起时执行。
#[test]
#[ignore = "helper, run by crash_mid_transaction_keeps_committed_data"]
fn crash_helper() {
    let Ok(path) = std::env::var("DAYBOOK_CRASH_DB") else {
        return;
    };
    let core = open(Path::new(&path));
    create(&core, "已提交");

    let raw = Connection::open(&path).unwrap();
    // 小缓存让脏页在提交前溢出写进 -wal，模拟写到一半断电。
    raw.execute_batch(
        "PRAGMA cache_size = 2;
         BEGIN IMMEDIATE;
         UPDATE meta SET revision = 999;
         CREATE TABLE junk (b BLOB);
         WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2000)
         INSERT INTO junk SELECT randomblob(1024) FROM n;",
    )
    .unwrap();
    std::process::abort();
}

#[test]
fn crash_mid_transaction_keeps_committed_data() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    let status = Process::new(std::env::current_exe().unwrap())
        .args(["crash_helper", "--exact", "--ignored", "--nocapture"])
        .env("DAYBOOK_CRASH_DB", &path)
        .status()
        .unwrap();
    assert!(!status.success(), "helper must die mid-transaction");
    assert!(
        std::fs::metadata(dir.path().join("daybook.sqlite-wal"))
            .unwrap()
            .len()
            > 0,
        "uncommitted pages reached the WAL before the crash"
    );

    let core = open(&path);
    assert_eq!(titles(&core), vec!["已提交"]);
    let next = core
        .execute(Command::CreateTodo {
            title: "恢复后".into(),
        })
        .unwrap();
    assert_eq!(
        next.change().revision,
        2,
        "uncommitted revision bump is gone"
    );

    let raw = Connection::open(&path).unwrap();
    let check: String = raw
        .query_row("PRAGMA integrity_check", [], |r| r.get(0))
        .unwrap();
    assert_eq!(check, "ok");
    let junk: i64 = raw
        .query_row(
            "SELECT count(*) FROM sqlite_master WHERE name = 'junk'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(junk, 0, "uncommitted schema change rolled back");
}

#[test]
fn stale_normalization_version_rebuilds_search_index_on_open() {
    use daybook_core::{SearchScope, NORMALIZATION_VERSION};
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    {
        let core = open(&path);
        create(&core, "ＡＢＣ 报表");
    }
    // 模拟旧版本规则写下的索引：投影是原文，版本号落后。
    {
        let raw = Connection::open(&path).unwrap();
        raw.execute_batch("UPDATE search_docs SET title = 'stale'")
            .unwrap();
        raw.execute(
            "UPDATE meta SET search_norm_version = ?1",
            [NORMALIZATION_VERSION - 1],
        )
        .unwrap();
    }
    let core = open(&path);
    let hits = core.search("abc", SearchScope::QuickFind).unwrap();
    assert_eq!(hits.len(), 1, "index rebuilt from domain tables");
    assert!(core.search("stale", SearchScope::Full).unwrap().is_empty());

    let raw = Connection::open(&path).unwrap();
    raw.execute(
        "INSERT INTO items_fts(items_fts, rank) VALUES ('integrity-check', 1)",
        [],
    )
    .expect("FTS index matches its content table");
}
