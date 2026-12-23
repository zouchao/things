//! N2：重启后恢复窗口（design.md §4.10 的 `window_state` 表）。窗口布局是本机的界面状态：
//! 存在库里（试用库各有各的布局），不进撤销栈、不发变更通知、不进搜索，将来也不进同步。

mod support;

use errand_core::{Command, Core, ManualClock, WindowState, DEVICE_LOCAL_TABLES};
use std::sync::{Arc, Mutex};
use support::*;

fn window(view: &str, x: f64, sidebar_hidden: bool) -> WindowState {
    WindowState {
        view: view.into(),
        x,
        y: 120.0,
        width: 960.0,
        height: 640.0,
        screen: Some("69733378".into()),
        sidebar_hidden,
        sidebar_width: 220.0,
    }
}

#[test]
fn a_saved_layout_comes_back_in_the_same_order() {
    let (core, _) = core();
    let p = project(&core, "装修");
    let a = area(&core, "家");
    let layout = vec![
        window("inbox", 10.0, false),
        window(&format!("project:{p}"), 40.0, true),
        WindowState {
            screen: None,
            sidebar_width: 260.5,
            ..window(&format!("area:{a}"), 70.0, false)
        },
    ];
    core.save_window_layout(&layout).unwrap();
    assert_eq!(
        core.window_layout().unwrap(),
        layout,
        "back to front, key window last"
    );

    // 再存一次是整体替换：关掉的窗口不再出现。
    core.save_window_layout(&layout[1..]).unwrap();
    assert_eq!(core.window_layout().unwrap(), layout[1..]);
    core.save_window_layout(&[]).unwrap();
    assert!(core.window_layout().unwrap().is_empty());
}

#[test]
fn a_new_library_has_no_layout() {
    let (core, _) = core();
    assert!(core.window_layout().unwrap().is_empty());
}

#[test]
fn the_layout_survives_reopening_the_library_file() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let layout = vec![
        window("logbook", 5.0, true),
        window("all_projects", 9.0, false),
    ];
    {
        let core = Core::open(&path, ManualClock::new(D)).unwrap();
        core.save_window_layout(&layout).unwrap();
    }
    let core = Core::open(&path, ManualClock::new(D)).unwrap();
    assert_eq!(core.window_layout().unwrap(), layout);
}

#[test]
fn lists_that_are_gone_fall_back_to_today() {
    let (core, _) = core();
    let p = project(&core, "要删的项目");
    let trashed = project(&core, "进垃圾箱的项目");
    let a = area(&core, "要删的领域");
    let h = heading(&core, &p, "分组");
    let tag = run(
        &core,
        Command::CreateTag {
            title: "要删的标签".into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    let kept = project(&core, "留着的项目");
    let views = [
        format!("project:{p}"),
        format!("project:{trashed}"),
        format!("area:{a}"),
        format!("heading:{h}"),
        format!("tag:{tag}"),
        format!("project:{kept}"),
        "project:no-such-id".into(),
        "nonsense".into(),
        "repeating".into(),
        "upcoming".into(),
    ];
    let layout: Vec<_> = views.iter().map(|v| window(v, 0.0, false)).collect();
    core.save_window_layout(&layout).unwrap();

    run(
        &core,
        Command::Delete {
            ids: vec![trashed.clone()],
        },
    );
    run(
        &core,
        Command::Delete {
            ids: vec![p.clone()],
        },
    );
    run(&core, Command::EmptyTrash);
    run(&core, Command::DeleteArea { id: a });
    run(&core, Command::DeleteTag { id: tag });

    let got: Vec<String> = core
        .window_layout()
        .unwrap()
        .into_iter()
        .map(|w| w.view)
        .collect();
    assert_eq!(
        got,
        [
            "today",
            "today",
            "today",
            "today",
            "today",
            &format!("project:{kept}"),
            "today",
            "today",
            "repeating",
            "upcoming",
        ]
    );
    // 其余字段原样：窗口还在原来的位置，只是换成今天。
    assert_eq!(core.window_layout().unwrap()[0].x, 0.0);
    assert_eq!(core.window_layout().unwrap().len(), layout.len());
}

#[test]
fn a_project_in_the_trash_falls_back_until_it_is_put_back() {
    let (core, _) = core();
    let p = project(&core, "先删再放回");
    core.save_window_layout(&[window(&format!("project:{p}"), 0.0, false)])
        .unwrap();
    run(
        &core,
        Command::Delete {
            ids: vec![p.clone()],
        },
    );
    assert_eq!(core.window_layout().unwrap()[0].view, "today");
    run(
        &core,
        Command::Restore {
            ids: vec![p.clone()],
            to: None,
        },
    );
    assert_eq!(
        core.window_layout().unwrap()[0].view,
        format!("project:{p}")
    );
}

#[test]
fn saving_the_layout_is_not_undoable_and_notifies_nobody() {
    let (core, _) = core();
    let x = anytime(&core, "最后一条命令");
    let first = run(
        &core,
        Command::Delete {
            ids: vec![x.clone()],
        },
    );
    let before = core.history();
    let changes = Arc::new(Mutex::new(0));
    let sink = changes.clone();
    core.subscribe(Box::new(move |_| *sink.lock().unwrap() += 1));

    core.save_window_layout(&[window("today", 0.0, false)])
        .unwrap();
    core.save_window_layout(&[window("inbox", 1.0, true), window("today", 2.0, false)])
        .unwrap();

    assert_eq!(*changes.lock().unwrap(), 0, "no change notification");
    assert_eq!(core.history(), before, "the undo menu is unchanged");
    // ⌘Z 撤销的是上一条真正的命令（删除），布局不动；revision 只比删除多一。
    let undone = undo(&core);
    assert!(
        !core.item(&x).unwrap().trashed,
        "undo restored the deleted to-do"
    );
    assert_eq!(
        undone.change().revision,
        first.change().revision + 1,
        "saving the layout bumped no revision"
    );
    assert_eq!(core.window_layout().unwrap().len(), 2);
}

#[test]
fn the_layout_is_not_searchable() {
    let (core, _) = core();
    core.save_window_layout(&[window("today", 0.0, false)])
        .unwrap();
    let hits = core
        .search("today", errand_core::SearchScope::Full)
        .unwrap();
    assert!(hits.is_empty(), "{hits:?}");
}

#[test]
fn window_state_is_listed_as_device_local() {
    assert!(DEVICE_LOCAL_TABLES.contains(&"window_state"));
}

#[test]
fn bad_frames_are_refused_and_nothing_is_written() {
    let (core, _) = core();
    core.save_window_layout(&[window("today", 0.0, false)])
        .unwrap();
    for bad in [
        WindowState {
            width: 0.0,
            ..window("inbox", 0.0, false)
        },
        WindowState {
            height: -5.0,
            ..window("inbox", 0.0, false)
        },
        WindowState {
            x: f64::NAN,
            ..window("inbox", 0.0, false)
        },
        WindowState {
            sidebar_width: f64::INFINITY,
            ..window("inbox", 0.0, false)
        },
    ] {
        let err = core
            .save_window_layout(&[window("logbook", 0.0, false), bad])
            .unwrap_err();
        assert_eq!(err.code().as_str(), "invalid_argument");
    }
    let views: Vec<_> = core
        .window_layout()
        .unwrap()
        .into_iter()
        .map(|w| w.view)
        .collect();
    assert_eq!(
        views,
        ["today"],
        "a refused save leaves the previous layout"
    );
}
