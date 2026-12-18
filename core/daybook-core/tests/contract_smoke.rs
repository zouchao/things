//! A0 契约冒烟：创建 → 查询 → 完成 → 变更通知。
//! 这组用例同时是两端绑定（Swift / C#）要重放的共享样例。

use std::sync::{Arc, Mutex};

use daybook_core::{ChangeSet, Command, Core, ErrorCode, FixedClock, Status, View};

fn core_on(day: &str) -> Core {
    Core::open_in_memory(FixedClock::at(day, "09:00")).expect("open core")
}

/// 界面层会在后台线程调用核心，所以核心必须能跨线程移动。
#[test]
fn core_can_move_to_another_thread() {
    fn assert_send<T: Send>() {}
    assert_send::<Core>();
}

#[test]
fn created_todo_without_list_lands_in_inbox() {
    let core = core_on("2026-12-18");

    let id = core
        .execute(Command::CreateTodo {
            title: "买猫粮".into(),
        })
        .expect("create")
        .created_id()
        .expect("created id");

    let inbox = core.query(View::Inbox).expect("query inbox");
    assert_eq!(inbox.len(), 1);
    assert_eq!(inbox[0].id, id);
    assert_eq!(inbox[0].title, "买猫粮");
}

#[test]
fn completing_a_todo_closes_it_and_reports_the_change() {
    let core = core_on("2026-12-18");
    let id = core
        .execute(Command::CreateTodo {
            title: "回邮件".into(),
        })
        .unwrap()
        .created_id()
        .unwrap();

    let outcome = core
        .execute(Command::Complete {
            ids: vec![id.clone()],
        })
        .expect("complete");

    let change = outcome.change();
    assert_eq!(change.ids, vec![id.clone()]);
    assert!(change.views.contains(&View::Inbox));
    assert!(change.revision > 0);

    let row = &core.query(View::Inbox).unwrap()[0];
    assert_eq!(row.status, Status::Completed);
    assert_eq!(row.closed_day.as_deref(), Some("2026-12-18"));
}

#[test]
fn completing_an_unknown_id_fails_without_touching_other_items() {
    let core = core_on("2026-12-18");
    let real = core
        .execute(Command::CreateTodo {
            title: "订会议室".into(),
        })
        .unwrap()
        .created_id()
        .unwrap();

    let err = core
        .execute(Command::Complete {
            ids: vec![real.clone(), "no-such-id".into()],
        })
        .expect_err("unknown id must fail");

    assert_eq!(err.code(), ErrorCode::NotFound);
    assert!(!err.retryable());
    let row = &core.query(View::Inbox).unwrap()[0];
    assert_eq!(row.status, Status::Open, "batch is all-or-nothing");
}

#[test]
fn subscribers_hear_committed_changes_only() {
    let core = core_on("2026-12-18");
    let seen: Arc<Mutex<Vec<ChangeSet>>> = Arc::default();
    let sink = seen.clone();
    core.subscribe(Box::new(move |change: &ChangeSet| {
        sink.lock().unwrap().push(change.clone())
    }));

    let id = core
        .execute(Command::CreateTodo {
            title: "写周报".into(),
        })
        .unwrap()
        .created_id()
        .unwrap();
    let _ = core.execute(Command::Complete {
        ids: vec!["missing".into()],
    });
    core.execute(Command::Complete {
        ids: vec![id.clone()],
    })
    .unwrap();

    let seen = seen.lock().unwrap();
    let revisions: Vec<u64> = seen.iter().map(|c| c.revision).collect();
    assert_eq!(
        revisions,
        vec![1, 2],
        "failed command must not notify or consume a revision"
    );
    assert_eq!(seen[1].ids, vec![id]);
}
