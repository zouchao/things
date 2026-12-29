//! 显示简介（N26，Things 的 Items › Get Info）：`item_info` 原样返回库里的时间，只读。

use std::path::PathBuf;

use errand_core::{
    Command, Core, CreateTarget, ErrorCode, ItemInfo, ItemKind, ItemStatus, ManualClock, NewTodo,
};
use rusqlite::Connection;

struct Lib {
    _dir: tempfile::TempDir,
    path: PathBuf,
    core: Core,
}

fn lib() -> Lib {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let core = Core::open(&path, ManualClock::new("2026-12-18")).unwrap();
    Lib {
        _dir: dir,
        path,
        core,
    }
}

impl Lib {
    fn run(&self, command: Command) -> Option<String> {
        self.core.execute(command).unwrap().created_id()
    }

    fn todo(&self, title: &str) -> String {
        self.run(Command::Create(NewTodo {
            title: title.into(),
            target: CreateTarget::Anytime,
            ..NewTodo::default()
        }))
        .unwrap()
    }

    /// 把五个时间写成互不相同的值：哪一列读错了都看得出来。
    fn stamp(&self, id: &str, columns: &str) {
        let n = Connection::open(&self.path)
            .unwrap()
            .execute(&format!("UPDATE items SET {columns} WHERE id = ?1"), [id])
            .unwrap();
        assert_eq!(n, 1);
    }
}

#[test]
fn an_open_todo_has_only_created_and_updated() {
    let l = lib();
    let id = l.todo("买猫粮");
    l.stamp(&id, "created_at = 1000, updated_at = 2000");
    assert_eq!(
        l.core.item_info(&id).unwrap(),
        ItemInfo {
            id,
            kind: ItemKind::Todo,
            title: "买猫粮".into(),
            status: ItemStatus::Open,
            created_at: 1000,
            updated_at: 2000,
            closed_at: None,
            logged_at: None,
            trashed_at: None,
        }
    );
}

#[test]
fn every_time_comes_back_as_stored() {
    let l = lib();
    let id = l.todo("交报告");
    l.run(Command::Complete {
        ids: vec![id.clone()],
    });
    l.run(Command::LogCompleted);
    l.run(Command::Delete {
        ids: vec![id.clone()],
    });
    l.stamp(
        &id,
        "created_at = 1, updated_at = 2, closed_at = 3, logged_at = 4, trashed_at = 5",
    );
    let info = l.core.item_info(&id).unwrap();
    assert_eq!(info.status, ItemStatus::Completed);
    assert_eq!(
        (
            info.created_at,
            info.updated_at,
            info.closed_at,
            info.logged_at,
            info.trashed_at
        ),
        (1, 2, Some(3), Some(4), Some(5))
    );
}

#[test]
fn a_canceled_project_says_so_and_undo_takes_the_time_back() {
    let l = lib();
    let id = l
        .run(Command::CreateProject {
            title: "装修".into(),
            notes: String::new(),
            area: None,
        })
        .unwrap();
    l.run(Command::Cancel {
        ids: vec![id.clone()],
    });
    let info = l.core.item_info(&id).unwrap();
    assert_eq!(
        (info.kind.as_str(), info.status),
        ("project", ItemStatus::Canceled)
    );
    assert!(info.closed_at.unwrap() >= info.created_at);
    l.run(Command::Undo);
    let info = l.core.item_info(&id).unwrap();
    assert_eq!((info.status, info.closed_at), (ItemStatus::Open, None));
}

#[test]
fn unknown_and_permanently_deleted_items_are_not_found() {
    let l = lib();
    let id = l.todo("a");
    l.core.debug_tombstone(&id).unwrap();
    for id in [id.as_str(), "nope"] {
        let err = l.core.item_info(id).unwrap_err();
        assert_eq!(err.code(), ErrorCode::NotFound, "{id}");
    }
}
