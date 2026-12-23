//! N2：窗口布局经绑定层存取（Swift、C# 走同一组导出）。规则由 errand-core 的 window_state 测试负责。

use std::sync::{Arc, Mutex};

use errand_ffi::{ChangeListener, ErrandCore, FfiChange, FfiCommand, FfiError, FfiWindowState};

struct Count(Mutex<usize>);

impl ChangeListener for Count {
    fn on_change(&self, _change: FfiChange) {
        *self.0.lock().unwrap() += 1;
    }
}

fn window(view: &str, sidebar_hidden: bool) -> FfiWindowState {
    FfiWindowState {
        view: view.into(),
        x: 40.0,
        y: 80.0,
        width: 900.0,
        height: 600.0,
        screen: Some("1".into()),
        sidebar_hidden,
        sidebar_width: 230.0,
    }
}

#[test]
fn the_window_layout_round_trips_without_undo_or_notifications() {
    let core = ErrandCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap();
    let p = core
        .execute(
            FfiCommand::CreateProject {
                title: "P".into(),
                notes: String::new(),
                area: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let count = Arc::new(Count(Mutex::new(0)));
    core.subscribe(count.clone());
    let history = core.history();

    let layout = vec![
        window("inbox", false),
        window(&format!("project:{p}"), true),
    ];
    core.save_window_layout(layout.clone()).unwrap();
    assert_eq!(core.window_layout().unwrap(), layout);
    assert_eq!(*count.0.lock().unwrap(), 0, "no change notification");
    assert_eq!(core.history(), history, "no undo entry");

    core.execute(FfiCommand::Delete { ids: vec![p] }, vec![])
        .unwrap();
    let views: Vec<_> = core
        .window_layout()
        .unwrap()
        .into_iter()
        .map(|w| w.view)
        .collect();
    assert_eq!(
        views,
        ["inbox", "today"],
        "a trashed project falls back to Today"
    );

    let bad = FfiWindowState {
        width: 0.0,
        ..window("today", false)
    };
    match core.save_window_layout(vec![bad]) {
        Err(FfiError::Failed { code, .. }) => assert_eq!(code, "invalid_argument"),
        other => panic!("{other:?}"),
    }
}
