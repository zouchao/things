//! N12：把任务转换为项目（Things：⌃-click → Convert to Project…，文章 8491676「Convert to-dos to
//! projects … instantly turning each checklist item into its own to-do」）。任务原地变成项目（同一个 ID），
//! 清单项按顺序变成项目里的任务，一个撤销组。

mod support;

use errand_core::{
    Command, CoreError, CreateTarget, ErrorCode, ItemKind, ItemStatus, ListKey, ListTarget,
    LogMode, RepeatMode, RepeatSpec, SearchScope, View, ViewKey, When, WhenInput,
};
use support::*;

fn checklist(core: &errand_core::Core, item: &str, titles: &[&str]) -> Vec<String> {
    run(
        core,
        Command::AddChecklist {
            item: item.into(),
            after: None,
            titles: titles.iter().map(|s| s.to_string()).collect(),
        },
    );
    core.checklist(item)
        .unwrap()
        .into_iter()
        .map(|c| c.id)
        .collect()
}

fn checklist_state(core: &errand_core::Core, item: &str) -> Vec<(String, String, bool)> {
    core.checklist(item)
        .unwrap()
        .into_iter()
        .map(|c| (c.id, c.title, c.done))
        .collect()
}

fn convert(core: &errand_core::Core, id: &str) -> Result<errand_core::Outcome, CoreError> {
    convert_all(core, &[id])
}

fn convert_all(core: &errand_core::Core, ids: &[&str]) -> Result<errand_core::Outcome, CoreError> {
    core.execute(Command::ConvertTodo {
        ids: ids.iter().map(|s| s.to_string()).collect(),
    })
}

fn tag(core: &errand_core::Core, title: &str) -> String {
    run(
        core,
        Command::CreateTag {
            title: title.into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap()
}

/// 项目里的任务（含已完成、还没入日志的），按项目里的顺序。
fn children(core: &errand_core::Core, p: &str) -> Vec<errand_core::ItemRow> {
    core.view(&ViewKey::List(ListKey::Project(p.into())))
        .unwrap()
        .rows()
        .cloned()
        .collect()
}

fn project_rows(core: &errand_core::Core, p: &str) -> Vec<(String, ItemStatus)> {
    core.view(&ViewKey::List(ListKey::Project(p.into())))
        .unwrap()
        .rows()
        .map(|r| (r.title.clone(), r.status))
        .collect()
}

#[test]
fn the_todo_becomes_a_project_with_the_same_id_and_fields() {
    let (core, _) = core();
    let a = area(&core, "家");
    let t = new_in(&core, "换护照", CreateTarget::Area(a.clone()));
    run(
        &core,
        Command::Edit {
            id: t.clone(),
            title: None,
            notes: Some("带上旧护照".into()),
        },
    );
    let phone = tag(&core, "电话");
    run(
        &core,
        Command::SetTags {
            ids: vec![t.clone()],
            add: vec![phone.clone()],
            remove: vec![],
        },
    );
    on(&core, &[&t], "2026-12-20");
    set_reminder(&core, &t, "09:30");
    deadline(&core, &[&t], "2026-12-31");
    checklist(&core, &t, &["收集材料", "预约"]);

    let out = convert(&core, &t).unwrap();
    assert_eq!(out.created_id(), Some(t.clone()), "same id comes back");
    let p = row(&core, &t);
    assert_eq!(p.kind, ItemKind::Project);
    assert_eq!(p.title, "换护照");
    assert_eq!(p.notes, "带上旧护照");
    assert_eq!(p.tag_ids, vec![phone]);
    assert_eq!(p.area_id.as_deref(), Some(a.as_str()));
    assert_eq!(
        p.when,
        When::On {
            date: "2026-12-20".into(),
            evening: false
        }
    );
    assert_eq!(p.reminder_time.as_deref(), Some("09:30"));
    assert_eq!(p.deadline.as_deref(), Some("2026-12-31"));
    assert_eq!(p.status, ItemStatus::Open);
    assert!(core.checklist(&t).unwrap().is_empty(), "checklist is gone");
    assert_eq!((p.checklist_done, p.checklist_total), (0, 0));
    assert_eq!(core.history().undo_label(), Some("todo.convert"));
    // 侧边栏里在领域下面（开始日在以后，是领域里的「以后的项目」，L3）。
    let sidebar = core.sidebar().unwrap();
    let in_area: Vec<_> = sidebar
        .later_projects
        .iter()
        .filter(|p| p.area_id.as_deref() == Some(a.as_str()))
        .map(|p| p.id.clone())
        .collect();
    assert_eq!(in_area, vec![t.clone()]);
}

#[test]
fn checklist_items_become_todos_in_order_and_checked_ones_are_completed() {
    let (core, _) = core();
    let t = anytime(&core, "换护照");
    let ids = checklist(&core, &t, &["收集材料", "预约", "去办理", "跟进", "取护照"]);
    run(&core, Command::ToggleChecklist { id: ids[0].clone() });
    run(&core, Command::ToggleChecklist { id: ids[1].clone() });
    // 拖动后的顺序才是清单的顺序。
    run(
        &core,
        Command::ReorderChecklist {
            id: ids[4].clone(),
            after: Some(ids[2].clone()),
            before: Some(ids[3].clone()),
        },
    );
    convert(&core, &t).unwrap();
    let rows: Vec<(String, ItemStatus)> = core
        .view(&ViewKey::List(ListKey::Project(t.clone())))
        .unwrap()
        .rows()
        .map(|r| (r.title.clone(), r.status))
        .collect();
    let open: Vec<&str> = rows
        .iter()
        .filter(|(_, s)| *s == ItemStatus::Open)
        .map(|(t, _)| t.as_str())
        .collect();
    assert_eq!(open, vec!["去办理", "取护照", "跟进"], "checklist order");
    let all: Vec<String> = children(&core, &t)
        .into_iter()
        .map(|r| format!("{}:{}", r.title, r.status.as_str()))
        .collect();
    assert_eq!(
        all,
        vec![
            "收集材料:completed",
            "预约:completed",
            "去办理:open",
            "取护照:open",
            "跟进:open"
        ]
    );
    for child in children(&core, &t) {
        assert_eq!(child.project_id.as_deref(), Some(t.as_str()));
        assert_eq!(child.kind, ItemKind::Todo);
        assert_eq!(child.when, When::Anytime, "children start in Anytime");
    }
    let p = row(&core, &t);
    assert_eq!((p.project_open, p.project_completed), (3, 2));
}

#[test]
fn a_todo_in_a_project_becomes_a_project_in_that_projects_area() {
    let (core, _) = core();
    let a = area(&core, "工作");
    let big = run(
        &core,
        Command::CreateProject {
            title: "大项目".into(),
            notes: String::new(),
            area: Some(a.clone()),
        },
    )
    .created_id()
    .unwrap();
    let h = heading(&core, &big, "第二阶段");
    let t = new_in(&core, "写文档", CreateTarget::Heading(h.clone()));
    let seen = record(&core);
    convert(&core, &t).unwrap();
    let p = row(&core, &t);
    assert_eq!(p.kind, ItemKind::Project);
    assert_eq!(p.project_id, None);
    assert_eq!(p.heading_id, None);
    assert_eq!(p.area_id.as_deref(), Some(a.as_str()), "parent's area");
    assert!(project_rows(&core, &big).is_empty(), "left the old project");
    let change = seen.lock().unwrap()[0].clone();
    assert!(change.lists.contains(&ListKey::Project(big.clone())));
    assert!(change.lists.contains(&ListKey::Heading(h.clone())));
    assert!(change.lists.contains(&ListKey::Project(t.clone())));
    assert!(change.lists.contains(&ListKey::Area(a.clone())));

    // 不在领域里的项目：新项目也不属于领域。
    let loose = project(&core, "零散");
    let u = new_in(&core, "u", CreateTarget::Project(loose.clone()));
    convert(&core, &u).unwrap();
    assert_eq!(row(&core, &u).area_id, None);
}

#[test]
fn an_inbox_todo_becomes_an_anytime_project() {
    let (core, _) = core();
    let t = inbox_todo(&core, "收件箱里的");
    checklist(&core, &t, &["一"]);
    convert(&core, &t).unwrap();
    let p = row(&core, &t);
    assert_eq!(p.when, When::Anytime, "projects never live in the Inbox");
    assert!(!views_of(&core, &t).contains(&View::Inbox));
    assert!(views_of(&core, &t).contains(&View::Anytime));
    // Today / This Evening 留着。
    let e = new_in(&core, "今晚", CreateTarget::Evening);
    convert(&core, &e).unwrap();
    assert_eq!(
        row(&core, &e).when,
        When::On {
            date: D.into(),
            evening: true
        }
    );
    assert!(views_of(&core, &e).contains(&View::Today));
    // 某天也留着。
    let s = new_in(&core, "某天", CreateTarget::Someday);
    convert(&core, &s).unwrap();
    assert_eq!(row(&core, &s).when, When::Someday);
}

#[test]
fn a_todo_without_a_checklist_becomes_an_empty_project() {
    let (core, _) = core();
    let t = anytime(&core, "空的");
    convert(&core, &t).unwrap();
    assert_eq!(row(&core, &t).kind, ItemKind::Project);
    assert!(children(&core, &t).is_empty());
}

#[test]
fn refused_cases_change_nothing() {
    let (core, _) = core();
    let seen = record(&core);
    let invalid = |id: &str, why: &str| {
        let before = seen.lock().unwrap().len();
        let label = core.history().undo_label().map(str::to_owned);
        let err = convert(&core, id).unwrap_err();
        assert_eq!(err.code(), ErrorCode::InvalidArgument, "{why}: {err}");
        assert_eq!(seen.lock().unwrap().len(), before, "{why}: nothing written");
        assert_eq!(
            core.history().undo_label().map(str::to_owned),
            label,
            "{why}"
        );
    };
    // 已经是项目。
    let p = project(&core, "项目");
    invalid(&p, "a project");
    // 重复模板和副本（Things 3.17：「Disabled the Convert to Project command in a repeating to-do's ••• menu」）。
    let r = anytime(&core, "每周");
    run(
        &core,
        Command::SetRepeat {
            id: r.clone(),
            spec: RepeatSpec {
                mode: RepeatMode::Schedule,
                rrule: "FREQ=WEEKLY".into(),
                anchor: Some(D.into()),
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    invalid(&r, "a repeating template");
    let rule = core.repeat_rule(&r).unwrap();
    let copy = core.repeat_copies(&rule.id).unwrap()[0].id.clone();
    invalid(&copy, "a repeating copy");
    // 重复项目里的任务：转出去的项目会脱离模板。
    let rp = project(&core, "每月项目");
    let inside = new_in(&core, "里面", CreateTarget::Project(rp.clone()));
    run(
        &core,
        Command::SetRepeat {
            id: rp.clone(),
            spec: RepeatSpec {
                mode: RepeatMode::Schedule,
                rrule: "FREQ=MONTHLY".into(),
                anchor: Some(D.into()),
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    invalid(&inside, "a to-do inside a repeating project");
    // 已完成、已取消、垃圾箱里的。
    let done = anytime(&core, "做完了");
    complete(&core, &[&done]);
    invalid(&done, "completed");
    let canceled = anytime(&core, "不做了");
    cancel(&core, &[&canceled]);
    invalid(&canceled, "canceled");
    let trashed = anytime(&core, "删了");
    delete(&core, &[&trashed]);
    invalid(&trashed, "trashed");
    // 不存在。
    let err = convert(&core, "nope").unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
}

#[test]
fn undo_restores_the_todo_and_its_checklist_exactly_and_redo_redoes() {
    let (core, _) = core();
    let a = area(&core, "工作");
    let big = run(
        &core,
        Command::CreateProject {
            title: "大项目".into(),
            notes: String::new(),
            area: Some(a.clone()),
        },
    )
    .created_id()
    .unwrap();
    let h = heading(&core, &big, "阶段");
    let before_sibling = new_in(&core, "前", CreateTarget::Heading(h.clone()));
    let t = new_in(&core, "写文档", CreateTarget::Heading(h.clone()));
    let after_sibling = new_in(&core, "后", CreateTarget::Heading(h.clone()));
    let ids = checklist(&core, &t, &["大纲", "初稿", "校对"]);
    run(&core, Command::ToggleChecklist { id: ids[1].clone() });
    let list_before = checklist_state(&core, &t);
    let row_before = row(&core, &t);
    let order_before = project_rows(&core, &big);

    convert(&core, &t).unwrap();
    let kids: Vec<String> = children(&core, &t).into_iter().map(|r| r.id).collect();
    assert_eq!(kids.len(), 3);

    let seen = record(&core);
    undo(&core);
    let back = row(&core, &t);
    assert_eq!(back.kind, ItemKind::Todo);
    assert_eq!(back.project_id.as_deref(), Some(big.as_str()));
    assert_eq!(back.heading_id.as_deref(), Some(h.as_str()));
    assert_eq!(back.area_id, None);
    assert_eq!(back.when, row_before.when);
    assert_eq!(checklist_state(&core, &t), list_before, "ids, order, done");
    assert_eq!(
        (back.checklist_done, back.checklist_total),
        (1, 3),
        "row shows 1/3 again"
    );
    assert_eq!(project_rows(&core, &big), order_before, "same place");
    for c in &kids {
        assert!(core.item(c).is_err(), "child to-dos are gone");
    }
    let change = seen.lock().unwrap()[0].clone();
    assert!(change.lists.contains(&ListKey::Project(big.clone())));
    assert!(change.lists.contains(&ListKey::Project(t.clone())));
    let _ = (before_sibling, after_sibling);

    run(&core, Command::Redo);
    assert_eq!(row(&core, &t).kind, ItemKind::Project);
    let redone: Vec<String> = children(&core, &t).into_iter().map(|r| r.id).collect();
    assert_eq!(redone, kids, "redo brings back the same to-dos");
    assert!(core.checklist(&t).unwrap().is_empty());
}

#[test]
fn completed_children_follow_the_log_mode() {
    let (core, _) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let t = anytime(&core, "t");
    let ids = checklist(&core, &t, &["a", "b"]);
    run(&core, Command::ToggleChecklist { id: ids[0].clone() });
    convert(&core, &t).unwrap();
    let logbook = titles(&core, &ViewKey::System(View::Logbook));
    assert_eq!(
        logbook,
        vec!["a"],
        "logged at once like any completed to-do"
    );
}

#[test]
fn search_docs_follow_the_conversion_and_its_undo() {
    let (core, _) = core();
    let t = anytime(&core, "装修房子");
    checklist(&core, &t, &["买瓷砖"]);
    let kinds = |q: &str, scope| -> Vec<(String, String)> {
        core.search(q, scope)
            .unwrap()
            .into_iter()
            .map(|h| (h.kind.as_str().to_owned(), h.title))
            .collect()
    };
    assert_eq!(
        kinds("瓷砖", SearchScope::Full),
        vec![("todo".into(), "装修房子".into())],
        "checklist line hits the to-do"
    );
    convert(&core, &t).unwrap();
    assert_eq!(
        kinds("装修", SearchScope::QuickFind),
        vec![("project".to_string(), "装修房子".to_string())],
        "found once, as a project"
    );
    assert_eq!(
        kinds("瓷砖", SearchScope::QuickFind),
        vec![("todo".to_string(), "买瓷砖".to_string())],
        "the checklist line is a to-do now"
    );
    undo(&core);
    assert_eq!(
        kinds("装修", SearchScope::QuickFind),
        vec![("todo".to_string(), "装修房子".to_string())],
        "back to a to-do"
    );
    assert_eq!(
        kinds("瓷砖", SearchScope::Full),
        vec![("todo".into(), "装修房子".into())],
        "only the checklist line again"
    );
    run(&core, Command::Redo);
    assert_eq!(
        kinds("装修", SearchScope::QuickFind),
        vec![("project".to_string(), "装修房子".to_string())]
    );
}

#[test]
fn notification_names_the_views_it_leaves_and_enters() {
    let (core, _) = core();
    let t = inbox_todo(&core, "t");
    let seen = record(&core);
    convert(&core, &t).unwrap();
    let change = seen.lock().unwrap()[0].clone();
    assert!(change.views.contains(&View::Inbox));
    assert!(change.views.contains(&View::Anytime));
    assert!(change.ids.contains(&t));
    let _ = ListTarget::Inbox;
    let _ = WhenInput::Today;
}

// MARK: 一次转换几个任务（N33）

/// 三个地方各一个任务：收件箱、领域里的项目的分组、随时；前后都有别的任务，各带清单（勾过一项）。
struct Several {
    core: errand_core::Core,
    area: String,
    big: String,
    inbox: String,
    inside: String,
    loose: String,
}

fn several() -> Several {
    let (core, _) = core();
    let area = area(&core, "工作");
    let big = run(
        &core,
        Command::CreateProject {
            title: "大项目".into(),
            notes: String::new(),
            area: Some(area.clone()),
        },
    )
    .created_id()
    .unwrap();
    let h = heading(&core, &big, "阶段");
    inbox_todo(&core, "收件箱前");
    let inbox = inbox_todo(&core, "换护照");
    inbox_todo(&core, "收件箱后");
    new_in(&core, "分组前", CreateTarget::Heading(h.clone()));
    let inside = new_in(&core, "写文档", CreateTarget::Heading(h.clone()));
    new_in(&core, "分组后", CreateTarget::Heading(h.clone()));
    anytime(&core, "随时前");
    let loose = anytime(&core, "装修");
    anytime(&core, "随时后");
    for (t, lines) in [
        (&inbox, ["收集材料", "预约"]),
        (&inside, ["大纲", "初稿"]),
        (&loose, ["买瓷砖", "找师傅"]),
    ] {
        let ids = checklist(&core, t, &lines);
        run(&core, Command::ToggleChecklist { id: ids[1].clone() });
    }
    on(&core, &[&loose], D);
    set_reminder(&core, &loose, "09:30");
    Several {
        core,
        area,
        big,
        inbox,
        inside,
        loose,
    }
}

/// 列表里能看到的全部：每个视图的分组和行（版本号不比，撤销也会加一），和三个任务的清单。
type Seen = (
    Vec<Vec<errand_core::Section>>,
    Vec<Vec<(String, String, bool)>>,
);

fn seen(s: &Several) -> Seen {
    let keys = [
        ViewKey::System(View::Inbox),
        ViewKey::System(View::Today),
        ViewKey::System(View::Anytime),
        ViewKey::List(ListKey::Project(s.big.clone())),
        ViewKey::List(ListKey::Area(s.area.clone())),
    ];
    let views = keys
        .iter()
        .map(|k| {
            let mut sections = s.core.view(k).unwrap().sections;
            for row in sections.iter_mut().flat_map(|s| s.rows.iter_mut()) {
                row.version = 0;
            }
            sections
        })
        .collect();
    let lists = [&s.inbox, &s.inside, &s.loose]
        .iter()
        .map(|t| checklist_state(&s.core, t))
        .collect();
    (views, lists)
}

#[test]
fn several_todos_each_become_their_own_project_in_one_step() {
    let s = several();
    let changes = record(&s.core);
    let out = convert_all(&s.core, &[&s.inbox, &s.inside, &s.loose]).unwrap();
    assert_eq!(out.created_id(), Some(s.inbox.clone()), "the first one");

    for (id, title, area) in [
        (&s.inbox, "换护照", None),
        (&s.inside, "写文档", Some(s.area.as_str())),
        (&s.loose, "装修", None),
    ] {
        let p = row(&s.core, id);
        assert_eq!((p.kind.as_str(), p.title.as_str()), ("project", title));
        assert_eq!(p.area_id.as_deref(), area, "{title}");
        assert_eq!((p.project_id, p.heading_id), (None, None), "{title}");
        assert!(s.core.checklist(id).unwrap().is_empty(), "{title}");
    }
    assert_eq!(row(&s.core, &s.inbox).when, When::Anytime);
    assert_eq!(
        row(&s.core, &s.loose).reminder_time.as_deref(),
        Some("09:30")
    );
    assert_eq!(
        project_rows(&s.core, &s.inbox),
        vec![
            ("收集材料".into(), ItemStatus::Open),
            ("预约".into(), ItemStatus::Completed)
        ]
    );
    assert_eq!(
        project_rows(&s.core, &s.inside),
        vec![
            ("大纲".into(), ItemStatus::Open),
            ("初稿".into(), ItemStatus::Completed)
        ]
    );
    // 侧边栏里按选中的顺序排（同一领域或都没有领域时）。
    let loose: Vec<String> = s
        .core
        .sidebar()
        .unwrap()
        .projects
        .into_iter()
        .filter(|p| p.area_id.is_none())
        .map(|p| p.id)
        .collect();
    assert_eq!(loose, vec![s.inbox.clone(), s.loose.clone()]);

    let changes = changes.lock().unwrap();
    assert_eq!(changes.len(), 1, "one command, one notification");
    assert_eq!(
        changes[0].ids[..3],
        [s.inbox.clone(), s.inside.clone(), s.loose.clone()]
    );
    for list in [
        ListKey::Project(s.big.clone()),
        ListKey::Area(s.area.clone()),
        ListKey::Project(s.inbox.clone()),
        ListKey::Project(s.inside.clone()),
        ListKey::Project(s.loose.clone()),
    ] {
        assert!(changes[0].lists.contains(&list), "{list:?}");
    }
    assert!(changes[0].views.contains(&View::Inbox));
}

#[test]
fn one_undo_restores_every_todo_exactly_and_redo_gives_the_same_ids() {
    let s = several();
    let before = seen(&s);
    convert_all(&s.core, &[&s.inbox, &s.inside, &s.loose]).unwrap();
    let after = seen(&s);
    assert_ne!(before, after);
    let kids = |s: &Several| -> Vec<String> {
        [&s.inbox, &s.inside, &s.loose]
            .iter()
            .flat_map(|p| children(&s.core, p))
            .map(|r| r.id)
            .collect()
    };
    let made = kids(&s);
    assert_eq!(made.len(), 6);

    undo(&s.core);
    assert_eq!(
        seen(&s),
        before,
        "places, fields, checklist IDs, order and ticks"
    );
    for c in &made {
        assert!(s.core.item(c).is_err(), "child to-dos are gone");
    }
    assert_ne!(
        s.core.history().undo_label(),
        Some("todo.convert"),
        "one step for all three"
    );

    run(&s.core, Command::Redo);
    assert_eq!(seen(&s), after);
    assert_eq!(kids(&s), made, "redo brings back the same to-dos");
    undo(&s.core);
    assert_eq!(seen(&s), before, "and undoes again");
}

#[test]
fn a_selection_with_one_that_cannot_convert_changes_nothing() {
    let s = several();
    let done = anytime(&s.core, "做完了");
    complete(&s.core, &[&done]);
    let weekly = anytime(&s.core, "每周");
    run(
        &s.core,
        Command::SetRepeat {
            id: weekly.clone(),
            spec: RepeatSpec {
                mode: RepeatMode::Schedule,
                rrule: "FREQ=WEEKLY".into(),
                anchor: Some(D.into()),
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    let before = seen(&s);
    let label = s.core.history().undo_label().map(str::to_owned);
    let changes = record(&s.core);
    for (bad, code) in [
        (done.as_str(), ErrorCode::InvalidArgument),
        (weekly.as_str(), ErrorCode::InvalidArgument),
        (s.big.as_str(), ErrorCode::InvalidArgument),
        ("nope", ErrorCode::NotFound),
    ] {
        // 不能转的排在最后：前面几个已经转了，也要整个退回去。
        let err = convert_all(&s.core, &[&s.inbox, &s.inside, bad]).unwrap_err();
        assert_eq!(err.code(), code, "{bad}");
        assert_eq!(seen(&s), before, "{bad}: nothing converted");
    }
    assert!(changes.lock().unwrap().is_empty());
    assert_eq!(s.core.history().undo_label().map(str::to_owned), label);
}
