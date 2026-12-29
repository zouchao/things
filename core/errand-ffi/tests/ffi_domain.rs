//! B5 导出的领域接口：从绑定层的视角跑一遍 B2 的命令和查询、B1 的撤销与快照、B4 的目录与搜索。
//! 这里只验证类型转换和通知投递，业务规则由 errand-core 的测试负责。

use std::sync::{Arc, Mutex};

use errand_ffi::{
    command_catalog, command_id, error_codes, ChangeListener, ErrandCore, FfiChange, FfiCommand,
    FfiCreateTarget, FfiDayStep, FfiDerivedView, FfiError, FfiExpected, FfiItemKind, FfiItemStatus,
    FfiListKey, FfiListTarget, FfiLogMode, FfiMilestone, FfiNudge, FfiOrderList, FfiScope,
    FfiSearchHitKind, FfiSearchScope, FfiSectionKind, FfiSnapshotKind, FfiStartBucket, FfiStatus,
    FfiSystemEvent, FfiView, FfiViewKey, FfiWhenInput,
};

struct Recorder(Mutex<Vec<FfiChange>>);

impl Recorder {
    fn new() -> Arc<Self> {
        Arc::new(Recorder(Mutex::new(vec![])))
    }
    fn last(&self) -> FfiChange {
        self.0.lock().unwrap().last().cloned().expect("a change")
    }
    fn count(&self) -> usize {
        self.0.lock().unwrap().len()
    }
}

impl ChangeListener for Recorder {
    fn on_change(&self, change: FfiChange) {
        self.0.lock().unwrap().push(change);
    }
}

fn core() -> Arc<ErrandCore> {
    ErrandCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap()
}

fn create(core: &ErrandCore, title: &str, target: FfiCreateTarget) -> String {
    core.execute(
        FfiCommand::Create {
            title: title.into(),
            notes: String::new(),
            target,
            after: None,
        },
        vec![],
    )
    .unwrap()
    .created_id
    .unwrap()
}

fn code(err: FfiError) -> String {
    match err {
        FfiError::Failed { code, .. } => code,
    }
}

/// 系统视图键。
fn sys(view: FfiView) -> FfiViewKey {
    FfiViewKey::System { view }
}

/// 容器键。
fn container(list: FfiListKey) -> FfiViewKey {
    FfiViewKey::List { key: list }
}

fn ids(core: &ErrandCore, key: FfiViewKey) -> Vec<String> {
    core.view(key)
        .unwrap()
        .into_iter()
        .flat_map(|s| s.rows)
        .map(|r| r.id)
        .collect()
}

#[test]
fn view_returns_sections_and_full_rows() {
    let core = core();
    let p = core
        .execute(
            FfiCommand::CreateProject {
                title: "搬家".into(),
                notes: String::new(),
                area: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let a = create(&core, "打包", FfiCreateTarget::Project { id: p.clone() });
    let b = create(&core, "读书", FfiCreateTarget::Evening);
    core.execute(
        FfiCommand::SetWhen {
            ids: vec![a.clone()],
            when: FfiWhenInput::Today,
        },
        vec![],
    )
    .unwrap();
    core.execute(
        FfiCommand::SetDeadline {
            ids: vec![a.clone()],
            deadline: "2026-12-17".into(),
        },
        vec![],
    )
    .unwrap();

    let today = core.view(sys(FfiView::Today)).unwrap();
    assert_eq!(
        today.iter().map(|s| s.kind.clone()).collect::<Vec<_>>(),
        [FfiSectionKind::Plain, FfiSectionKind::Evening]
    );
    let row = &today[0].rows[0];
    assert_eq!(row.id, a);
    assert_eq!(row.kind, FfiItemKind::Todo);
    assert_eq!(row.start_bucket, FfiStartBucket::Dated);
    assert_eq!(row.start_date.as_deref(), Some("2026-12-18"));
    assert!(!row.evening);
    assert_eq!(row.project_id.as_deref(), Some(p.as_str()));
    assert_eq!(row.container_title.as_deref(), Some("搬家"));
    assert_eq!(row.deadline.as_deref(), Some("2026-12-17"));
    assert!(row.in_today && row.overdue);
    assert!(row.version >= 1);
    assert_eq!(today[1].rows[0].id, b);
    assert!(today[1].rows[0].evening);

    // 计划视图只有有任务的日子和月份（G2）。
    assert!(core.view(sys(FfiView::Upcoming)).unwrap().is_empty());
    let soon = create(&core, "明天", FfiCreateTarget::Upcoming);
    let later = create(&core, "以后", FfiCreateTarget::Anytime);
    core.execute(
        FfiCommand::SetWhen {
            ids: vec![later.clone()],
            when: FfiWhenInput::On {
                date: "2027-02-14".into(),
            },
        },
        vec![],
    )
    .unwrap();
    let upcoming = core.view(sys(FfiView::Upcoming)).unwrap();
    let shape: Vec<_> = upcoming
        .iter()
        .map(|s| (s.kind.clone(), s.rows.len()))
        .collect();
    assert_eq!(
        shape,
        [
            (
                FfiSectionKind::Day {
                    date: "2026-12-19".into()
                },
                1
            ),
            (
                FfiSectionKind::Month {
                    date: "2027-02-01".into()
                },
                1
            )
        ]
    );
    assert_eq!(upcoming[0].rows[0].id, soon);

    let h = core
        .execute(
            FfiCommand::CreateHeading {
                project: p.clone(),
                title: "厨房".into(),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    create(&core, "碗", FfiCreateTarget::Heading { id: h.clone() });
    let project = core
        .view(container(FfiListKey::Project { id: p.clone() }))
        .unwrap();
    let heading = project
        .iter()
        .find(|s| matches!(s.kind, FfiSectionKind::Heading { .. }))
        .unwrap();
    assert_eq!(
        heading.kind,
        FfiSectionKind::Heading {
            id: h.clone(),
            title: "厨房".into()
        }
    );
    assert_eq!(
        ids(&core, container(FfiListKey::Heading { id: h.clone() })).len(),
        1
    );

    assert_eq!(
        code(
            core.view(container(FfiListKey::Project { id: "nope".into() }))
                .unwrap_err()
        ),
        "not_found"
    );
    // N60：`view` 收 `FfiViewKey`，`"nope"` 这种写法在类型里就写不出来了（十个合法键见
    // ffi_typed_view_keys）。仍然可表示的 invalid_argument：空容器 ID。
    assert_eq!(
        code(
            core.view(container(FfiListKey::Project { id: String::new() }))
                .unwrap_err()
        ),
        "invalid_argument"
    );
}

#[test]
fn status_carries_canceled_and_reopen_clears_it() {
    let core = core();
    let a = create(&core, "A", FfiCreateTarget::Today);
    core.execute(
        FfiCommand::Cancel {
            ids: vec![a.clone()],
        },
        vec![],
    )
    .unwrap();
    assert_eq!(
        core.item(a.clone()).unwrap().status,
        FfiItemStatus::Canceled
    );
    assert_eq!(
        core.item(a.clone()).unwrap().closed_day.as_deref(),
        Some("2026-12-18")
    );
    core.execute(
        FfiCommand::Reopen {
            ids: vec![a.clone()],
        },
        vec![],
    )
    .unwrap();
    assert_eq!(core.item(a).unwrap().status, FfiItemStatus::Open);
}

#[test]
fn change_names_views_and_lists() {
    let core = core();
    let recorder = Recorder::new();
    core.subscribe(recorder.clone());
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
    let a = create(&core, "A", FfiCreateTarget::Inbox);
    core.execute(
        FfiCommand::Move {
            ids: vec![a.clone()],
            to: FfiListTarget::Project { id: p.clone() },
        },
        vec![],
    )
    .unwrap();
    let change = recorder.last();
    assert_eq!(change.ids, vec![a]);
    assert!(change.views.contains(&FfiView::Inbox));
    assert!(change.views.contains(&FfiView::Anytime));
    assert_eq!(change.lists, vec![FfiListKey::Project { id: p.clone() }]);
    assert_eq!(change.derived, vec![FfiDerivedView::AllProjects]);
}

#[test]
fn stale_expected_version_is_a_conflict() {
    let core = core();
    let a = create(&core, "A", FfiCreateTarget::Inbox);
    let version = core.item(a.clone()).unwrap().version;
    let edit = |title: &str, version: i64| {
        core.execute(
            FfiCommand::Edit {
                id: a.clone(),
                title: Some(title.into()),
                notes: None,
            },
            vec![FfiExpected {
                id: a.clone(),
                version,
            }],
        )
    };
    edit("B", version).unwrap();
    assert_eq!(code(edit("C", version).unwrap_err()), "conflict");
    assert_eq!(core.item(a).unwrap().title, "B");
}

#[test]
fn reorder_nudge_and_move_targets_parse() {
    let core = core();
    let a = create(&core, "A", FfiCreateTarget::Inbox);
    let b = create(&core, "B", FfiCreateTarget::Inbox);
    let c = create(&core, "C", FfiCreateTarget::Inbox);
    core.execute(
        FfiCommand::Reorder {
            ids: vec![c.clone()],
            list: FfiOrderList::Inbox,
            after: None,
            before: Some(a.clone()),
        },
        vec![],
    )
    .unwrap();
    assert_eq!(
        ids(&core, sys(FfiView::Inbox)),
        [c.clone(), a.clone(), b.clone()]
    );
    core.execute(
        FfiCommand::Nudge {
            ids: vec![c.clone()],
            list: FfiOrderList::Inbox,
            direction: FfiNudge::Bottom,
        },
        vec![],
    )
    .unwrap();
    assert_eq!(
        ids(&core, sys(FfiView::Inbox)),
        [a.clone(), b.clone(), c.clone()]
    );
    core.execute(
        FfiCommand::ShiftWhen {
            ids: vec![a.clone()],
            step: FfiDayStep::NextWeek,
        },
        vec![],
    )
    .unwrap();
    assert_eq!(
        core.item(a.clone()).unwrap().start_date.as_deref(),
        Some("2026-12-25")
    );
    // 「mars」这种不认识的目标现在写不出来（FfiListTarget 是封闭枚举）；
    // 仍然可表示的错误是目标不存在：照旧 not_found。
    let bad = core.execute(
        FfiCommand::Move {
            ids: vec![b],
            to: FfiListTarget::Project {
                id: "missing".into(),
            },
        },
        vec![],
    );
    assert_eq!(code(bad.unwrap_err()), "not_found");
}

#[test]
fn trash_restore_and_delete_preview() {
    let core = core();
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
    let a = create(&core, "A", FfiCreateTarget::Project { id: p.clone() });
    let preview = core.delete_preview(vec![p.clone()]).unwrap();
    assert_eq!((preview.items, preview.headings), (2, 0));
    core.execute(
        FfiCommand::Delete {
            ids: vec![a.clone()],
        },
        vec![],
    )
    .unwrap();
    core.execute(
        FfiCommand::Delete {
            ids: vec![p.clone()],
        },
        vec![],
    )
    .unwrap();
    let err = core
        .execute(
            FfiCommand::Restore {
                ids: vec![a.clone()],
                to: None,
            },
            vec![],
        )
        .unwrap_err();
    assert_eq!(code(err), "restore_target_missing");
    core.execute(
        FfiCommand::Restore {
            ids: vec![a.clone()],
            to: Some(FfiListTarget::NoList),
        },
        vec![],
    )
    .unwrap();
    assert_eq!(ids(&core, sys(FfiView::Anytime)), [a]);
}

#[test]
fn undo_redo_and_history() {
    let core = core();
    assert_eq!(
        code(core.execute(FfiCommand::Undo, vec![]).unwrap_err()),
        "nothing_to_undo"
    );
    let a = create(&core, "A", FfiCreateTarget::Inbox);
    core.execute(
        FfiCommand::Complete {
            ids: vec![a.clone()],
        },
        vec![],
    )
    .unwrap();
    let history = core.history();
    assert!(history.can_undo && !history.can_redo);
    assert_eq!(history.undo_label.as_deref(), Some("todo.complete"));
    core.execute(FfiCommand::Undo, vec![]).unwrap();
    assert_eq!(core.item(a.clone()).unwrap().status, FfiItemStatus::Open);
    assert_eq!(core.history().redo_label.as_deref(), Some("todo.complete"));
    core.execute(FfiCommand::Redo, vec![]).unwrap();
    assert_eq!(core.item(a).unwrap().status, FfiItemStatus::Completed);
    assert_eq!(
        code(core.execute(FfiCommand::Redo, vec![]).unwrap_err()),
        "nothing_to_redo"
    );
}

#[test]
fn log_mode_and_day_clock_tick_notify() {
    let core = core();
    let recorder = Recorder::new();
    core.subscribe(recorder.clone());
    assert_eq!(core.log_mode().unwrap(), FfiLogMode::NextDay);
    core.set_log_mode(FfiLogMode::Manual).unwrap();
    assert_eq!(core.log_mode().unwrap(), FfiLogMode::Manual);
    // 「never」这种不存在的模式现在写不出来（FfiLogMode 是封闭枚举），
    // 对应的运行时 invalid_argument 路径删掉了；三个合法模式见 ffi_typed_params。
    core.set_log_mode(FfiLogMode::NextDay).unwrap();

    let a = create(&core, "A", FfiCreateTarget::Today);
    core.execute(
        FfiCommand::Complete {
            ids: vec![a.clone()],
        },
        vec![],
    )
    .unwrap();
    assert!(core.has_unlogged().unwrap());
    let launch = core.notify_system_event(FfiSystemEvent::Launch).unwrap();
    assert_eq!(launch.today, "2026-12-18");
    assert_eq!(core.today(), "2026-12-18");
    let before = recorder.count();

    core.set_today("2026-12-19".into()).unwrap();
    let report = core.notify_system_event(FfiSystemEvent::Tick).unwrap();
    assert!(report.day_changed);
    assert_eq!(report.previous_day.as_deref(), Some("2026-12-18"));
    assert_eq!(report.archived, vec![a.clone()]);
    assert!(!core.has_unlogged().unwrap());
    assert!(
        recorder.count() > before,
        "day change reaches foreign listeners"
    );
    assert!(recorder.last().views.contains(&FfiView::Logbook));
    assert_eq!(ids(&core, sys(FfiView::Logbook)), [a]);
    // 「reboot」这种不存在的事件现在写不出来（FfiSystemEvent 是封闭枚举）；
    // 四个合法事件见 ffi_typed_params。
}

#[test]
fn listener_can_reenter_the_core_from_a_day_change() {
    struct Reentrant(Arc<ErrandCore>, Mutex<usize>);
    impl ChangeListener for Reentrant {
        fn on_change(&self, _: FfiChange) {
            *self.1.lock().unwrap() += self.0.view(sys(FfiView::Today)).unwrap().len();
        }
    }
    let core = core();
    create(&core, "A", FfiCreateTarget::Upcoming);
    let listener = Arc::new(Reentrant(core.clone(), Mutex::new(0)));
    core.subscribe(listener.clone());
    core.set_today("2026-12-19".into()).unwrap();
    core.notify_system_event(FfiSystemEvent::Tick).unwrap();
    assert!(*listener.1.lock().unwrap() > 0);
}

#[test]
fn disk_library_snapshots_and_restores() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let path_str = path.to_string_lossy().into_owned();
    let core = ErrandCore::open(path_str.clone(), Some("2026-12-18".into())).unwrap();
    let a = create(&core, "留着", FfiCreateTarget::Inbox);
    let report = core.notify_system_event(FfiSystemEvent::Launch).unwrap();
    let snap = report.snapshot.expect("daily snapshot on launch");
    assert_eq!(snap.kind, FfiSnapshotKind::Daily);
    assert_eq!(snap.local_day.as_deref(), Some("2026-12-18"));
    assert!(core.snapshot_if_due().unwrap().is_none(), "once a day");
    create(&core, "之后", FfiCreateTarget::Inbox);
    assert_eq!(ids(&core, sys(FfiView::Inbox)).len(), 2);

    let recorder = Recorder::new();
    core.subscribe(recorder.clone());
    let change = core.restore(snap.path.clone()).unwrap();
    assert_eq!(ids(&core, sys(FfiView::Inbox)), std::slice::from_ref(&a));
    assert_eq!(
        change.views,
        vec![
            FfiView::Inbox,
            FfiView::Today,
            FfiView::Upcoming,
            FfiView::Anytime,
            FfiView::Someday,
            FfiView::Logbook,
            FfiView::Trash
        ]
    );
    // N59：恢复通知全部系统视图，所以「重复」「明天」跟着刷（扇出规则在核心里）。
    assert_eq!(
        change.derived,
        vec![FfiDerivedView::Repeating, FfiDerivedView::Tomorrow]
    );
    assert_eq!(recorder.last().revision, change.revision);
    let kinds: Vec<FfiSnapshotKind> = core
        .snapshots()
        .unwrap()
        .into_iter()
        .map(|s| s.kind)
        .collect();
    assert!(kinds.contains(&FfiSnapshotKind::PreRestore));
    assert!(!core.history().can_undo, "restore clears history");
    assert_eq!(
        code(
            core.restore(dir.path().join("missing.sqlite").to_string_lossy().into())
                .unwrap_err()
        ),
        "snapshot_invalid"
    );
    drop(core);

    let reopened = ErrandCore::open(path_str, None).unwrap();
    assert_eq!(ids(&reopened, sys(FfiView::Inbox)), [a]);
    assert_eq!(reopened.today().len(), 10, "system clock gives YYYY-MM-DD");
    assert_eq!(
        code(reopened.set_today("2026-12-20".into()).unwrap_err()),
        "invalid_argument",
        "the system clock cannot be moved"
    );
}

/// N10：正式版之前的旧库移到旁边、原位置建新库；句柄报告移到了哪里，新库照常可写。
#[test]
fn incompatible_library_is_set_aside_and_reported() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let path_str = path.to_string_lossy().into_owned();
    {
        let core = ErrandCore::open(path_str.clone(), Some("2026-12-18".into())).unwrap();
        assert_eq!(core.set_aside_library(), None);
        create(&core, "旧库里的", FfiCreateTarget::Inbox);
    }
    rusqlite::Connection::open(&path)
        .unwrap()
        .execute("UPDATE schema_migrations SET name = 'a3_baseline'", [])
        .unwrap();

    let core = ErrandCore::open(path_str, Some("2026-12-18".into())).unwrap();
    let aside = core.set_aside_library().expect("reported");
    assert!(aside.contains("errand.incompatible-"), "{aside}");
    assert!(std::path::Path::new(&aside).exists());
    assert!(
        ids(&core, sys(FfiView::Inbox)).is_empty(),
        "a fresh library"
    );
    create(&core, "新库", FfiCreateTarget::Inbox);
    assert_eq!(ids(&core, sys(FfiView::Inbox)).len(), 1);
}

#[test]
fn in_memory_library_has_no_snapshots() {
    let core = core();
    assert_eq!(code(core.snapshots().unwrap_err()), "storage");
}

#[test]
fn catalog_search_and_command_ids() {
    let catalog = command_catalog();
    assert_eq!(catalog.current_milestone, FfiMilestone::M2);
    let undo = catalog
        .commands
        .iter()
        .find(|c| c.id == "edit.undo")
        .unwrap();
    assert_eq!(undo.resource_key, "command.edit.undo");
    assert!(undo.enabled);
    assert_eq!(undo.scope, FfiScope::Window);
    // 每条命令都带着自己的阶段和是否启用（M2 起目录里已经没有未启用的命令：多窗口提前到了 M2）。
    for c in &catalog.commands {
        let current = [FfiMilestone::M1, FfiMilestone::M2].contains(&c.milestone);
        assert!(
            !current || c.enabled,
            "{} is in the current milestone",
            c.id
        );
    }
    let window_new = catalog
        .commands
        .iter()
        .find(|c| c.id == "window.new")
        .unwrap();
    assert_eq!(
        (window_new.milestone, window_new.enabled),
        (FfiMilestone::M2, true)
    );

    let core = core();
    let a = create(&core, "Buy milk", FfiCreateTarget::Inbox);
    let hits = core
        .search("milk".into(), FfiSearchScope::QuickFind)
        .unwrap();
    assert_eq!(hits.len(), 1);
    assert_eq!(
        (hits[0].id.as_str(), hits[0].kind),
        (a.as_str(), FfiSearchHitKind::Todo)
    );
    assert!(hits[0].in_title);
    assert_eq!(hits[0].status, FfiStatus::Open);
    // 「web」这种不存在的范围现在写不出来（FfiSearchScope 只有两个变体）；
    // 两个范围的区别见 ffi_typed_params。

    assert_eq!(command_id(FfiCommand::Undo).unwrap(), "edit.undo");
    assert_eq!(
        command_id(FfiCommand::SetWhen {
            ids: vec![],
            when: FfiWhenInput::On {
                date: "2026-12-20".into(),
            },
        })
        .unwrap(),
        "when.set"
    );
    assert_eq!(
        command_id(FfiCommand::Nudge {
            ids: vec![],
            list: FfiOrderList::Inbox,
            direction: FfiNudge::Up,
        })
        .unwrap(),
        "todo.move_up"
    );
}

#[test]
fn unchanged_command_reports_no_change_and_does_not_notify() {
    let core = core();
    let recorder = Recorder::new();
    core.subscribe(recorder.clone());
    let outcome = core
        .execute(
            FfiCommand::Create {
                title: "  ".into(),
                notes: String::new(),
                target: FfiCreateTarget::Inbox,
                after: None,
            },
            vec![],
        )
        .unwrap();
    assert!(outcome.unchanged);
    assert_eq!(outcome.created_id, None);
    assert_eq!(recorder.count(), 0);
}

#[test]
fn error_codes_list_every_stable_code() {
    let codes = error_codes();
    for code in [
        "not_found",
        "storage",
        "schema_too_new",
        "nothing_to_undo",
        "nothing_to_redo",
        "conflict",
        "snapshot_invalid",
        "invalid_argument",
        "restore_target_missing",
    ] {
        assert!(codes.contains(&code.to_string()), "{code}");
    }
}

/// H2：侧边栏快照追加的 today_due（今天里截止日期是今天或已过期的未完成任务数）。
#[test]
fn sidebar_reports_todays_due_count() {
    let core = core();
    assert_eq!(core.sidebar().unwrap().today_due, 0);
    let a = create(&core, "a", FfiCreateTarget::Today);
    let _b = create(&core, "b", FfiCreateTarget::Today);
    core.execute(
        FfiCommand::SetDeadline {
            ids: vec![a],
            deadline: "2026-12-18".into(),
        },
        vec![],
    )
    .unwrap();
    let sidebar = core.sidebar().unwrap();
    assert_eq!(sidebar.today_due, 1);
    assert_eq!(sidebar.inbox_due, 0);
    let today = sidebar.counts.iter().find(|c| c.view == "today").unwrap();
    assert_eq!(today.count, 2);
}

/// N26（显示简介）：字段一一对应地到绑定层，时间是 UTC 毫秒。
#[test]
fn item_info_crosses_the_binding_with_every_time() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let core = ErrandCore::open(path.to_string_lossy().into(), Some("2026-12-18".into())).unwrap();
    let a = create(&core, "交报告", FfiCreateTarget::Anytime);
    let open = core.item_info(a.clone()).unwrap();
    assert_eq!(
        (open.id.as_str(), open.kind, open.title.as_str()),
        (a.as_str(), FfiItemKind::Todo, "交报告")
    );
    assert_eq!(open.status, FfiItemStatus::Open);
    assert_eq!(
        (open.closed_at, open.logged_at, open.trashed_at),
        (None, None, None)
    );
    core.complete(vec![a.clone()]).unwrap();
    rusqlite::Connection::open(&path)
        .unwrap()
        .execute(
            "UPDATE items SET created_at = 1, updated_at = 2, closed_at = 3, logged_at = 4, trashed_at = 5",
            [],
        )
        .unwrap();
    let info = core.item_info(a).unwrap();
    assert_eq!(info.status, FfiItemStatus::Completed);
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
    assert_eq!(
        code(core.item_info("missing".into()).unwrap_err()),
        "not_found"
    );
}

/// N30（拷贝为 JSON、纯文本）：到绑定层是一段文字；领域、标签、内置列表的链接给视图键。
#[test]
fn copy_as_and_list_links_cross_the_binding() {
    let core = core();
    let a = create(&core, "交报告", FfiCreateTarget::Inbox);
    let json = core.copy_as_json(vec![a.clone()]).unwrap();
    assert!(json.contains("\"title\": \"交报告\""), "{json}");
    core.execute(
        FfiCommand::SetDeadline {
            ids: vec![a.clone()],
            deadline: "2026-12-25".into(),
        },
        vec![],
    )
    .unwrap();
    assert_eq!(
        core.copy_as_text(vec![a], "截止日期：".into()).unwrap(),
        "交报告\n截止日期：2026-12-25"
    );
    assert_eq!(
        code(core.copy_as_json(vec!["missing".into()]).unwrap_err()),
        "not_found"
    );
    let outcome = core
        .open_url("errand://show?id=all-projects".into())
        .unwrap();
    assert_eq!(
        outcome,
        errand_ffi::FfiUrlOutcome::ShowView {
            view: "all_projects".into()
        }
    );
}
