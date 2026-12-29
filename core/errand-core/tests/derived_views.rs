//! N59 Stage 4a：两条视图扇出规则从 Swift `CoreTaskStore.deliver()` 搬进核心。
//!
//! 「重复」「明天」「所有项目」没有自己的系统视图键（K3），所以通知计划视图或容器列表时，
//! 界面还要顺带刷新这三个派生列表。规则以前只长在 Swift 绑定里，C# 绑定拿不到；
//! 现在核心用 `ChangeSet::derived()` 给出，两个绑定都照它刷新。
//!
//! 规则逐字照旧（CoreTaskStore.swift 的两个 if）：
//! - views 含 `upcoming` ⇒ 重复、明天；
//! - lists 含项目或领域 ⇒ 所有项目；**分组标题不触发**。

mod support;

use errand_core::{
    ChangeSet, Command, Core, DerivedView, FixedClock, ImportBatch, ImportProject, ImportTodo,
    ListKey, SystemEvent, View, WhenInput,
};
use support::*;

/// 直接构造通知：纯规则，不经过命令。
fn derived(views: Vec<View>, lists: Vec<ListKey>) -> Vec<DerivedView> {
    ChangeSet {
        revision: 1,
        ids: vec![],
        views,
        lists,
    }
    .derived()
}

/// revert-check：旧 Swift 算法原样搬过来（`Set` 语义＝去重，这里按固定顺序输出）。
/// 真实路径（restore/import/undo/redo/跨日）用它对照，规则搬错了就红。
fn legacy_swift(change: &ChangeSet) -> Vec<DerivedView> {
    let mut out = Vec::new();
    if change.views.contains(&View::Upcoming) {
        out.push(DerivedView::Repeating);
        out.push(DerivedView::Tomorrow);
    }
    let container = change
        .lists
        .iter()
        .any(|l| matches!(l, ListKey::Project(_) | ListKey::Area(_)));
    if container {
        out.push(DerivedView::AllProjects);
    }
    out
}

#[test]
fn upcoming_derives_repeating_and_tomorrow() {
    assert_eq!(
        derived(vec![View::Upcoming], vec![]),
        vec![DerivedView::Repeating, DerivedView::Tomorrow]
    );
    // 混在别的视图里也一样。
    assert_eq!(
        derived(vec![View::Inbox, View::Upcoming, View::Anytime], vec![]),
        vec![DerivedView::Repeating, DerivedView::Tomorrow]
    );
}

#[test]
fn project_and_area_lists_derive_all_projects() {
    assert_eq!(
        derived(vec![], vec![ListKey::Project("p1".into())]),
        vec![DerivedView::AllProjects]
    );
    assert_eq!(
        derived(vec![], vec![ListKey::Area("a1".into())]),
        vec![DerivedView::AllProjects]
    );
}

#[test]
fn heading_lists_derive_nothing() {
    // 负例：分组标题不是「所有项目」里的一行，旧规则也不看它。
    assert_eq!(derived(vec![], vec![ListKey::Heading("h1".into())]), vec![]);
    assert_eq!(
        derived(vec![View::Anytime], vec![ListKey::Heading("h1".into())]),
        vec![]
    );
}

#[test]
fn both_rules_fire_in_a_fixed_order() {
    assert_eq!(
        derived(
            vec![View::Upcoming],
            vec![ListKey::Heading("h1".into()), ListKey::Project("p1".into())]
        ),
        vec![
            DerivedView::Repeating,
            DerivedView::Tomorrow,
            DerivedView::AllProjects
        ]
    );
    // 多个容器只加一次。
    assert_eq!(
        derived(
            vec![View::Upcoming],
            vec![ListKey::Project("p1".into()), ListKey::Area("a1".into())]
        ),
        vec![
            DerivedView::Repeating,
            DerivedView::Tomorrow,
            DerivedView::AllProjects
        ]
    );
}

#[test]
fn empty_change_and_other_views_derive_nothing() {
    assert_eq!(derived(vec![], vec![]), vec![]);
    assert_eq!(
        derived(
            vec![
                View::Inbox,
                View::Today,
                View::Anytime,
                View::Someday,
                View::Logbook,
                View::Trash
            ],
            vec![]
        ),
        vec![]
    );
}

#[test]
fn derived_keys_are_the_special_list_keys() {
    assert_eq!(DerivedView::Repeating.as_str(), "repeating");
    assert_eq!(DerivedView::Tomorrow.as_str(), "tomorrow");
    assert_eq!(DerivedView::AllProjects.as_str(), "all_projects");
}

#[test]
fn restore_notifies_every_system_view_so_repeating_and_tomorrow_follow() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let mut core = Core::open(&path, FixedClock::at(D, "09:00")).unwrap();
    inbox_todo(&core, "旧任务");
    let snap = core.snapshot().unwrap().path;
    inbox_todo(&core, "快照之后");
    let change = core.restore(&snap).expect("restore");
    assert_eq!(change.views, View::ALL.to_vec());
    assert_eq!(
        change.derived(),
        vec![DerivedView::Repeating, DerivedView::Tomorrow]
    );
    assert_eq!(change.derived(), legacy_swift(&change));
}

#[test]
fn import_with_projects_derives_all_projects() {
    let (core, _) = core();
    let seen = record(&core);
    core.import(ImportBatch {
        projects: vec![ImportProject {
            title: "装修".into(),
            notes: String::new(),
        }],
        todos: vec![ImportTodo {
            title: "买瓷砖".into(),
            notes: String::new(),
            checklist: vec![],
            project: Some(0),
        }],
    })
    .unwrap();
    let changes = seen.lock().unwrap().clone();
    let change = changes.last().unwrap();
    assert_eq!(change.derived(), vec![DerivedView::AllProjects]);
    assert_eq!(change.derived(), legacy_swift(change));
}

#[test]
fn import_without_projects_derives_nothing() {
    let (core, _) = core();
    let seen = record(&core);
    core.import(ImportBatch {
        projects: vec![],
        todos: vec![ImportTodo {
            title: "买猫粮".into(),
            notes: String::new(),
            checklist: vec![],
            project: None,
        }],
    })
    .unwrap();
    let changes = seen.lock().unwrap().clone();
    let change = changes.last().unwrap();
    assert_eq!(change.derived(), Vec::new());
    assert_eq!(change.derived(), legacy_swift(change));
}

#[test]
fn undo_and_redo_of_a_dated_todo_derives_repeating_and_tomorrow() {
    let (core, _) = core();
    let t = inbox_todo(&core, "去看牙");
    let seen = record(&core);
    on(&core, &[&t], "2026-12-25");
    let moved = seen.lock().unwrap().last().unwrap().clone();
    assert!(moved.views.contains(&View::Upcoming));
    assert_eq!(
        moved.derived(),
        vec![DerivedView::Repeating, DerivedView::Tomorrow]
    );
    assert_eq!(moved.derived(), legacy_swift(&moved));

    let undone = undo(&core).change().clone();
    assert_eq!(undone.derived(), legacy_swift(&undone));
    assert_eq!(
        undone.derived(),
        vec![DerivedView::Repeating, DerivedView::Tomorrow]
    );
    let redone = run(&core, Command::Redo).change().clone();
    assert_eq!(redone.derived(), legacy_swift(&redone));
    assert_eq!(
        redone.derived(),
        vec![DerivedView::Repeating, DerivedView::Tomorrow]
    );
}

#[test]
fn undo_of_a_project_todo_derives_all_projects() {
    let (core, _) = core();
    let p = project(&core, "装修");
    let t = new_in(
        &core,
        "买瓷砖",
        errand_core::CreateTarget::Project(p.clone()),
    );
    let seen = record(&core);
    complete(&core, &[&t]);
    let done = seen.lock().unwrap().last().unwrap().clone();
    assert!(done.lists.contains(&ListKey::Project(p.clone())));
    assert_eq!(done.derived(), legacy_swift(&done));
    assert!(done.derived().contains(&DerivedView::AllProjects));
    let undone = undo(&core).change().clone();
    assert_eq!(undone.derived(), legacy_swift(&undone));
    assert!(undone.derived().contains(&DerivedView::AllProjects));
}

#[test]
fn crossing_midnight_derives_what_the_old_swift_rule_did() {
    let (core, clock) = core();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    let t = anytime(&core, "今天做完");
    on(&core, &[&t], D);
    let seen = record(&core);
    clock.set("2026-12-19");
    let report = core.notify_system_event(SystemEvent::Tick).unwrap();
    assert!(report.day_changed);
    let changes = seen.lock().unwrap().clone();
    let change = changes.last().unwrap();
    assert_eq!(change.derived(), legacy_swift(change));
    assert_eq!(
        change.derived(),
        vec![DerivedView::Repeating, DerivedView::Tomorrow]
    );
}

/// 真实路径上没有「只有分组标题」的通知：分组标题长在项目页里，改它一定连项目一起通知，
/// 所以 `AllProjects` 是项目触发的，不是标题触发的（标题本身不触发见 `heading_lists_derive_nothing`）。
#[test]
fn heading_changes_ride_with_their_project() {
    let (core, _) = core();
    let p = project(&core, "装修");
    let first = heading(&core, &p, "第一步");
    let second = heading(&core, &p, "第二步");
    let seen = record(&core);
    // 整组拖动分组标题只改 headings.sort_order：通知里只有分组标题列表，没有项目。
    run(
        &core,
        Command::ReorderHeading {
            id: second.clone(),
            after: None,
            before: Some(first.clone()),
        },
    );
    let changes = seen.lock().unwrap().clone();
    let change = changes.last().unwrap();
    assert_eq!(
        change.lists,
        vec![ListKey::Project(p), ListKey::Heading(second)]
    );
    assert_eq!(change.derived(), vec![DerivedView::AllProjects]);
    assert_eq!(change.derived(), legacy_swift(change));
}

/// 普通命令的通知路径（ops.rs）与撤销路径（store.rs）都要覆盖：随便挑几个真实命令对照旧规则。
#[test]
fn ordinary_commands_match_the_old_rule() {
    let (core, _) = core();
    let a = area(&core, "生活");
    let p = project(&core, "装修");
    let h = heading(&core, &p, "第一步");
    let t = new_in(
        &core,
        "买瓷砖",
        errand_core::CreateTarget::Project(p.clone()),
    );
    let inbox = inbox_todo(&core, "买猫粮");
    let seen = record(&core);
    let commands = vec![
        Command::SetWhen {
            ids: ids(&[&inbox]),
            when: WhenInput::Someday,
        },
        Command::SetWhen {
            ids: ids(&[&inbox]),
            when: WhenInput::On("2026-12-25".into()),
        },
        Command::Complete { ids: ids(&[&t]) },
        Command::Delete {
            ids: ids(&[&inbox]),
        },
        Command::RenameArea {
            id: a.clone(),
            title: "生活杂事".into(),
        },
        Command::RenameHeading {
            id: h.clone(),
            title: "第二步".into(),
        },
        Command::Undo,
        Command::Redo,
    ];
    for command in commands {
        let label = command.id();
        let change = run(&core, command).change().clone();
        assert_eq!(change.derived(), legacy_swift(&change), "{label}");
    }
    let changes = seen.lock().unwrap().clone();
    assert_eq!(changes.len(), 8);
    for change in &changes {
        assert_eq!(change.derived(), legacy_swift(change));
    }
    // 这一串里两条规则都真的触发过（不是全空的空对照）。
    assert!(changes
        .iter()
        .any(|c| c.derived().contains(&DerivedView::Tomorrow)));
    assert!(changes
        .iter()
        .any(|c| c.derived().contains(&DerivedView::AllProjects)));
}
