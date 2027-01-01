//! N42：只读打开磁盘库。桌面小组件在扩展进程里跑，它沙盒化、拿不到应用的库目录，只能读应用放进
//! 共享容器的那份副本；无论是副本还是真实路径，读的一方都不该迁移、不该收尾恢复、不该写一个字节。
//! `Core::open_read_only` 就是这条只读通道：查询照常，写命令报错，结构对不上时报错而不是把库移开。

use std::path::Path;

use errand_core::{Command, Core, CoreError, FixedClock, View, ViewKey};
use rusqlite::Connection;

fn open(path: &Path) -> Core {
    Core::open(path, FixedClock::at("2026-12-18", "09:00")).expect("open file store")
}

fn read_only(path: &Path) -> Result<Core, CoreError> {
    Core::open_read_only(path, FixedClock::at("2026-12-18", "09:00"))
}

/// 只读打开失败时的错误（`Core` 没有 `Debug`，不能直接 `expect_err`）。
fn read_only_err(path: &Path, why: &str) -> CoreError {
    match read_only(path) {
        Err(e) => e,
        Ok(_) => panic!("{why}"),
    }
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
fn read_only_open_sees_what_the_writer_committed() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let writer = open(&path);
    create(&writer, "买牛奶");

    let reader = read_only(&path).expect("read-only open");
    assert_eq!(titles(&reader), vec!["买牛奶"]);

    // 打开之后写的也能读到：每次查询是一个新的读快照。
    create(&writer, "寄信");
    assert_eq!(titles(&reader), vec!["买牛奶", "寄信"]);
}

#[test]
fn read_only_open_reads_the_sidebar_and_a_list() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let writer = open(&path);
    create(&writer, "买牛奶");

    let reader = read_only(&path).unwrap();
    let sidebar = reader.sidebar().unwrap();
    assert_eq!(sidebar.inbox_due, 0);
    assert!(sidebar.projects.is_empty());
    let inbox = reader.view(&ViewKey::System(View::Inbox)).unwrap();
    assert_eq!(
        inbox
            .sections
            .iter()
            .flat_map(|s| &s.rows)
            .map(|r| r.title.clone())
            .collect::<Vec<_>>(),
        vec!["买牛奶".to_string()]
    );
}

#[test]
fn read_only_open_writes_nothing_and_refuses_commands() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let writer = open(&path);
    create(&writer, "买牛奶");
    // 写者还开着（应用正在跑）：只读连接不该 checkpoint，也不该改主库或 WAL 里的一个字节。
    let before = std::fs::read(&path).unwrap();
    let wal_before = std::fs::read(dir.path().join("errand.sqlite-wal")).unwrap();

    let reader = read_only(&path).unwrap();
    assert_eq!(titles(&reader), vec!["买牛奶"]);
    let err = match reader.execute(Command::CreateTodo {
        title: "不该写进去".into(),
    }) {
        Err(e) => e,
        Ok(_) => panic!("a read-only core must refuse writes"),
    };
    assert!(matches!(err, CoreError::Storage(_)), "{err:?}");

    assert_eq!(
        std::fs::read(&path).unwrap(),
        before,
        "main database changed"
    );
    assert_eq!(
        std::fs::read(dir.path().join("errand.sqlite-wal")).unwrap(),
        wal_before,
        "-wal changed"
    );
    assert_eq!(
        titles(&writer),
        vec!["买牛奶"],
        "the refused write reached the library"
    );
}

#[test]
fn read_only_open_does_not_create_a_missing_library() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let err = read_only_err(&path, "no library there");
    assert!(matches!(err, CoreError::Storage(_)), "{err:?}");
    assert!(!path.exists(), "read-only open created a library");
}

#[test]
fn read_only_open_refuses_an_incompatible_library_without_moving_it() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    {
        let conn = Connection::open(&path).unwrap();
        conn.execute_batch("CREATE TABLE someone_elses(id TEXT);")
            .unwrap();
    }
    let err = read_only_err(&path, "incompatible library");
    assert!(matches!(err, CoreError::SnapshotInvalid { .. }), "{err:?}");
    assert!(path.exists(), "the library was moved aside");
    assert_eq!(
        std::fs::read_dir(dir.path()).unwrap().count(),
        1,
        "read-only open left other files behind"
    );
}

#[test]
fn read_only_open_refuses_a_library_from_a_newer_build() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    {
        let core = open(&path);
        create(&core, "买牛奶");
    }
    {
        let conn = Connection::open(&path).unwrap();
        conn.execute(
            "INSERT INTO schema_migrations (version, name, applied_at) VALUES (999, 'from_the_future', 0)",
            [],
        )
        .unwrap();
    }
    let err = read_only_err(&path, "newer schema");
    assert!(matches!(err, CoreError::SchemaTooNew { .. }), "{err:?}");
    assert!(path.exists());
}

#[test]
fn write_copy_makes_a_snapshot_a_read_only_core_can_open() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let writer = open(&path);
    create(&writer, "买牛奶");

    let copy = dir.path().join("shared").join("errand.sqlite");
    std::fs::create_dir_all(copy.parent().unwrap()).unwrap();
    writer.write_copy(&copy).unwrap();
    // 副本是完整的一刻：写者继续写，副本不动。
    create(&writer, "寄信");

    // 副本是 rollback 日志模式，不是 WAL：只读打开不用建 -shm，扩展只拿到只读权限也读得了（N42）。
    let raw = Connection::open(&copy).unwrap();
    let mode: String = raw
        .query_row("PRAGMA journal_mode", [], |r| r.get(0))
        .unwrap();
    assert_eq!(mode, "delete");
    drop(raw);

    let reader = read_only(&copy).expect("read-only open of the copy");
    assert_eq!(titles(&reader), vec!["买牛奶"]);
    assert_eq!(titles(&writer), vec!["买牛奶", "寄信"]);
}

#[test]
#[cfg_attr(
    windows,
    ignore = "copies onto the library that is still open; Windows cannot replace an open database"
)]
fn write_copy_replaces_an_older_copy() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let writer = open(&path);
    create(&writer, "第一条");
    let copy = dir.path().join("errand.sqlite");
    writer.write_copy(&copy).unwrap();
    create(&writer, "第二条");
    writer.write_copy(&copy).unwrap();
    assert_eq!(titles(&read_only(&copy).unwrap()), vec!["第一条", "第二条"]);
}

/// 同上，但副本是另一个文件（应用的真实用法），两个平台都跑。
#[test]
fn write_copy_replaces_an_older_copy_in_another_file() {
    let dir = tempfile::tempdir().unwrap();
    let writer = open(&dir.path().join("errand.sqlite"));
    create(&writer, "第一条");
    let copy = dir.path().join("copy.sqlite");
    writer.write_copy(&copy).unwrap();
    create(&writer, "第二条");
    writer.write_copy(&copy).unwrap();
    assert_eq!(titles(&read_only(&copy).unwrap()), vec!["第一条", "第二条"]);
}
