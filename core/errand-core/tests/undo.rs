//! 撤销/重做（T10、design.md §4.4）。

use std::path::Path;
use std::sync::{Arc, Mutex};

use errand_core::{
    ChangeSet, Command, Core, CoreError, ErrorCode, FixedClock, SearchScope, Status, View,
    UNDO_LIMIT,
};

fn core() -> Core {
    Core::open_in_memory(FixedClock::at("2026-12-19", "09:00")).unwrap()
}

fn create(core: &Core, title: &str) -> String {
    core.execute(Command::CreateTodo {
        title: title.into(),
    })
    .unwrap()
    .created_id()
    .unwrap()
}

fn complete(core: &Core, ids: &[&String]) {
    core.execute(Command::Complete {
        ids: ids.iter().map(|s| (*s).clone()).collect(),
    })
    .unwrap();
}

fn inbox(core: &Core) -> Vec<(String, Status)> {
    core.query(View::Inbox)
        .unwrap()
        .into_iter()
        .map(|r| (r.title, r.status))
        .collect()
}

fn undo(core: &Core) -> Result<errand_core::Outcome, CoreError> {
    core.execute(Command::Undo)
}

fn redo(core: &Core) -> Result<errand_core::Outcome, CoreError> {
    core.execute(Command::Redo)
}

#[test]
fn undo_and_redo_have_stable_command_ids() {
    assert_eq!(Command::Undo.id(), "edit.undo");
    assert_eq!(Command::Redo.id(), "edit.redo");
}

#[test]
fn undo_create_removes_the_todo_and_notifies() {
    let core = core();
    let seen: Arc<Mutex<Vec<ChangeSet>>> = Default::default();
    let sink = seen.clone();
    core.subscribe(Box::new(move |c| sink.lock().unwrap().push(c.clone())));

    let id = create(&core, "买猫粮");
    let outcome = undo(&core).expect("undo create");

    assert!(inbox(&core).is_empty());
    assert!(core.search("猫粮", SearchScope::Full).unwrap().is_empty());
    let change = outcome.change();
    assert_eq!(change.ids, vec![id]);
    assert_eq!(change.views, vec![View::Inbox]);
    assert_eq!(change.revision, 2, "undo is a new revision, not a rewind");
    assert_eq!(
        seen.lock().unwrap().len(),
        2,
        "listener sees create and undo"
    );
    assert_eq!(seen.lock().unwrap()[1], *change);
}

#[test]
fn undo_complete_reopens_the_todo() {
    let core = core();
    let id = create(&core, "回邮件");
    complete(&core, &[&id]);
    undo(&core).unwrap();
    let row = &core.query(View::Inbox).unwrap()[0];
    assert_eq!(row.status, Status::Open);
    assert_eq!(row.closed_day, None);
}

#[test]
fn batch_complete_undoes_as_one_group() {
    let core = core();
    let a = create(&core, "甲");
    let b = create(&core, "乙");
    let c = create(&core, "丙");
    complete(&core, &[&a, &b, &c]);

    let outcome = undo(&core).unwrap();
    assert_eq!(outcome.change().ids, vec![a, b, c]);
    assert_eq!(
        inbox(&core),
        vec![
            ("甲".into(), Status::Open),
            ("乙".into(), Status::Open),
            ("丙".into(), Status::Open)
        ],
        "one undo reopens the whole batch"
    );
    undo(&core).unwrap();
    assert_eq!(inbox(&core).len(), 2, "next undo removes the last create");
}

#[test]
fn redo_reapplies_what_undo_reverted() {
    let core = core();
    let id = create(&core, "写周报");
    complete(&core, &[&id]);
    undo(&core).unwrap();
    undo(&core).unwrap();
    assert!(inbox(&core).is_empty());

    redo(&core).unwrap();
    assert_eq!(inbox(&core), vec![("写周报".into(), Status::Open)]);
    assert_eq!(core.query(View::Inbox).unwrap()[0].id, id, "same identity");
    assert_eq!(
        core.search("周报", SearchScope::QuickFind).unwrap().len(),
        1
    );
    redo(&core).unwrap();
    assert_eq!(inbox(&core), vec![("写周报".into(), Status::Completed)]);
    assert_eq!(redo(&core).unwrap_err().code(), ErrorCode::NothingToRedo);

    // 重做后的步骤还能再撤销。
    undo(&core).unwrap();
    assert_eq!(inbox(&core), vec![("写周报".into(), Status::Open)]);
}

#[test]
fn new_change_clears_redo() {
    let core = core();
    create(&core, "一");
    undo(&core).unwrap();
    assert!(core.history().can_redo());
    create(&core, "二");
    assert!(!core.history().can_redo());
    let err = redo(&core).unwrap_err();
    assert_eq!(err.code(), ErrorCode::NothingToRedo);
    assert_eq!(err.code().as_str(), "nothing_to_redo");
    assert_eq!(inbox(&core), vec![("二".into(), Status::Open)]);
}

#[test]
fn empty_history_is_an_error_without_notification() {
    let core = core();
    let seen: Arc<Mutex<usize>> = Default::default();
    let sink = seen.clone();
    core.subscribe(Box::new(move |_| *sink.lock().unwrap() += 1));
    let err = undo(&core).unwrap_err();
    assert_eq!(err.code(), ErrorCode::NothingToUndo);
    assert_eq!(err.code().as_str(), "nothing_to_undo");
    assert!(!err.retryable());
    assert_eq!(*seen.lock().unwrap(), 0);
}

#[test]
fn failed_command_records_no_undo_step() {
    let core = core();
    let id = create(&core, "甲");
    let err = core
        .execute(Command::Complete {
            ids: vec![id, "missing".into()],
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
    undo(&core).unwrap();
    assert!(inbox(&core).is_empty(), "the only step is the create");
}

#[test]
fn history_reports_labels_for_menus() {
    let core = core();
    assert_eq!(core.history().undo_label(), None);
    let id = create(&core, "甲");
    complete(&core, &[&id]);
    assert_eq!(core.history().undo_label(), Some("todo.complete"));
    undo(&core).unwrap();
    assert_eq!(core.history().undo_label(), Some("todo.create"));
    assert_eq!(core.history().redo_label(), Some("todo.complete"));
}

#[test]
fn history_keeps_only_the_last_fifty_groups() {
    assert_eq!(UNDO_LIMIT, 50);
    let core = core();
    for n in 0..UNDO_LIMIT + 5 {
        create(&core, &format!("任务 {n}"));
    }
    for _ in 0..UNDO_LIMIT {
        undo(&core).unwrap();
    }
    assert_eq!(undo(&core).unwrap_err().code(), ErrorCode::NothingToUndo);
    let left: Vec<String> = inbox(&core).into_iter().map(|r| r.0).collect();
    assert_eq!(
        left,
        (0..5).map(|n| format!("任务 {n}")).collect::<Vec<_>>(),
        "the oldest five steps were evicted"
    );
}

#[test]
fn redo_keeps_history_within_the_limit() {
    let core = core();
    for n in 0..UNDO_LIMIT {
        create(&core, &format!("任务 {n}"));
    }
    undo(&core).unwrap();
    redo(&core).unwrap();
    for _ in 0..UNDO_LIMIT {
        undo(&core).unwrap();
    }
    assert!(inbox(&core).is_empty());
    assert!(!core.history().can_undo());
}

#[test]
fn restart_clears_both_stacks() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let open = |p: &Path| Core::open(p, FixedClock::at("2026-12-19", "09:00")).unwrap();
    {
        let core = open(&path);
        create(&core, "甲");
        create(&core, "乙");
        undo(&core).unwrap();
        assert!(core.history().can_undo() && core.history().can_redo());
    }
    let core = open(&path);
    assert!(!core.history().can_undo());
    assert!(!core.history().can_redo());
    assert_eq!(undo(&core).unwrap_err().code(), ErrorCode::NothingToUndo);
    assert_eq!(inbox(&core), vec![("甲".into(), Status::Open)]);
}

#[test]
fn undo_refuses_to_overwrite_a_change_from_another_window() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let a = Core::open(&path, FixedClock::at("2026-12-19", "09:00")).unwrap();
    let b = Core::open(&path, FixedClock::at("2026-12-19", "09:00")).unwrap();
    let id = create(&a, "共享");
    complete(&b, &[&id]);

    let err = undo(&a).unwrap_err();
    assert_eq!(err.code(), ErrorCode::Conflict);
    assert_eq!(err.code().as_str(), "conflict");
    assert_eq!(inbox(&a), vec![("共享".into(), Status::Completed)]);
    assert!(
        a.history().can_undo(),
        "the step stays for a later decision"
    );
    undo(&b).unwrap();
    undo(&a).expect("once the other window reverted, undo applies");
    assert!(inbox(&a).is_empty());
}

#[test]
fn undo_create_conflicts_when_another_window_attached_children() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let core = Core::open(&path, FixedClock::at("2026-12-19", "09:00")).unwrap();
    let id = create(&core, "有清单");
    rusqlite::Connection::open(&path)
        .unwrap()
        .execute(
            "INSERT INTO checklist_items (id, item_id, title, sort_order, created_at, updated_at)
             VALUES ('c1', ?1, '子项', 0, 0, 0)",
            [&id],
        )
        .unwrap();

    let err = undo(&core).unwrap_err();
    assert_eq!(err.code(), ErrorCode::Conflict);
    assert_eq!(inbox(&core), vec![("有清单".into(), Status::Open)]);
}
