//! L2：领域的重命名和删除、完成项目、复制项目（模板）。
//! - 领域（article 6037627）：长期的，可以改名；删除领域时它的项目和任务一起进垃圾箱，领域本身不在了。
//!   从垃圾箱恢复时原归属不在，走 UX08 选新归属。一次撤销全部回来。
//! - 完成项目：已有的 `Close`（带剩余子项的处理）；完成的项目在入日志前留在侧边栏（`closed`），
//!   入日志后项目页仍列出它已关闭的任务（project-completed-mac-dark.png，「Hide logged items」上面的那一组）。
//! - 模板（article 2693493）：Things 没有模板功能，做法是一个打了 Template 标签、放在某天的项目，
//!   用 More → Duplicate Project 复制。复制带分组、任务、清单、备注、标签；某天照旧（用户自己清掉日期），
//!   清单勾选清空（design.md §4.3）；重复项目不能复制（URL scheme 文档：Repeating projects cannot be duplicated）。
//!   ⌘D 复制任务同样带清单、备注、标签，放在原任务下面。

mod support;

use errand_core::{
    Command, CreateTarget, ErrorCode, ItemKind, ItemStatus, ListKey, ListQuery, ListTarget,
    LogMode, PageKey, Remaining, RepeatMode, RepeatSpec, SearchHitKind, SearchScope, SectionKind,
    View, ViewKey, When, WhenInput,
};
use support::*;

fn rename_area(core: &errand_core::Core, id: &str, title: &str) -> errand_core::Outcome {
    run(
        core,
        Command::RenameArea {
            id: id.into(),
            title: title.into(),
        },
    )
}

fn area_titles(core: &errand_core::Core) -> Vec<String> {
    core.sidebar()
        .unwrap()
        .areas
        .into_iter()
        .map(|a| a.title)
        .collect()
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

fn add_tags(core: &errand_core::Core, id: &str, tags: &[&String]) {
    run(
        core,
        Command::SetTags {
            ids: vec![id.into()],
            add: ids(tags),
            remove: Vec::new(),
        },
    );
}

fn checklist(core: &errand_core::Core, item: &str, titles: &[&str]) {
    run(
        core,
        Command::AddChecklist {
            item: item.into(),
            after: None,
            titles: titles.iter().map(|t| (*t).to_owned()).collect(),
        },
    );
}

fn checklist_of(core: &errand_core::Core, item: &str) -> Vec<(String, bool)> {
    core.checklist(item)
        .unwrap()
        .into_iter()
        .map(|c| (c.title, c.done))
        .collect()
}

fn project_page(core: &errand_core::Core, id: &str) -> Vec<(SectionKind, Vec<String>)> {
    core.view(&ViewKey::List(ListKey::Project(id.into())))
        .unwrap()
        .sections
        .into_iter()
        .map(|s| (s.kind, s.rows.into_iter().map(|r| r.title).collect()))
        .collect()
}

// ---- 领域：重命名 ----

#[test]
fn renaming_an_area_changes_the_sidebar_search_and_container_titles_and_undoes() {
    let (core, _) = core();
    let a = area(&core, "工作");
    let t = new_in(&core, "写周报", CreateTarget::Area(a.clone()));
    let seen = record(&core);
    let out = rename_area(&core, &a, "教英语");
    assert_eq!(area_titles(&core), vec!["教英语"]);
    assert_eq!(row(&core, &t).container_title.as_deref(), Some("教英语"));
    let hits = core.search("英语", SearchScope::QuickFind).unwrap();
    assert!(
        hits.iter()
            .any(|h| h.id == a && h.kind == SearchHitKind::Area),
        "{hits:?}"
    );
    assert!(out.change().lists.contains(&ListKey::Area(a.clone())));
    assert_eq!(seen.lock().unwrap().len(), 1);

    undo(&core);
    assert_eq!(area_titles(&core), vec!["工作"]);
    assert!(core
        .search("英语", SearchScope::QuickFind)
        .unwrap()
        .is_empty());
}

#[test]
fn renaming_an_area_trims_rejects_blank_titles_and_unknown_areas() {
    let (core, _) = core();
    let a = area(&core, "工作");
    rename_area(&core, &a, "  家务  ");
    assert_eq!(area_titles(&core), vec!["家务"]);
    let err = core
        .execute(Command::RenameArea {
            id: a.clone(),
            title: "   ".into(),
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument);
    let err = core
        .execute(Command::RenameArea {
            id: "nope".into(),
            title: "x".into(),
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
    // 同名不改：不进撤销栈。
    assert!(rename_area(&core, &a, "家务").unchanged());
    assert_eq!(core.history().undo_label(), Some("area.rename"));
}

// ---- 领域：删除 ----

#[test]
fn deleting_an_area_trashes_its_projects_and_to_dos_and_undo_brings_everything_back() {
    let (core, _) = core();
    let a = area(&core, "摄影社");
    let other = area(&core, "家务");
    let p = run(
        &core,
        Command::CreateProject {
            title: "学生展览".into(),
            notes: String::new(),
            area: Some(a.clone()),
        },
    )
    .created_id()
    .unwrap();
    let h = heading(&core, &p, "布展");
    let in_project = new_in(&core, "洗照片", CreateTarget::Heading(h.clone()));
    let loose = new_in(&core, "订场地", CreateTarget::Area(a.clone()));
    set_when(&core, &[&loose], WhenInput::Today);
    let elsewhere = new_in(&core, "倒垃圾", CreateTarget::Area(other.clone()));

    let preview = core.delete_preview(std::slice::from_ref(&a)).unwrap();
    assert_eq!((preview.items, preview.headings), (3, 1));

    let out = run(&core, Command::DeleteArea { id: a.clone() });
    assert_eq!(area_titles(&core), vec!["家务"]);
    // 项目和领域里直接的任务进垃圾箱（项目的子项随项目），别的领域不受影响。
    let trash = titles(&core, &ViewKey::System(View::Trash));
    assert_eq!(trash, vec!["订场地", "学生展览"]);
    assert!(views_of(&core, &loose) == vec![View::Trash]);
    assert!(views_of(&core, &in_project).is_empty());
    assert!(!row(&core, &elsewhere).trashed);
    assert!(core.sidebar().unwrap().projects.is_empty());
    assert!(out.change().views.contains(&View::Today));
    assert!(out.change().views.contains(&View::Trash));
    assert!(out.change().lists.contains(&ListKey::Area(a.clone())));
    assert_eq!(
        core.view(&ViewKey::List(ListKey::Area(a.clone())))
            .unwrap_err()
            .code(),
        ErrorCode::NotFound
    );
    assert!(core
        .search("摄影", SearchScope::QuickFind)
        .unwrap()
        .is_empty());
    assert_eq!(core.history().undo_label(), Some("area.delete"));

    undo(&core);
    assert_eq!(area_titles(&core), vec!["摄影社", "家务"]);
    assert!(titles(&core, &ViewKey::System(View::Trash)).is_empty());
    assert_eq!(views_of(&core, &loose), vec![View::Today, View::Anytime]);
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Project(p.clone()))),
        vec!["洗照片"]
    );
    assert_eq!(core.sidebar().unwrap().projects.len(), 1);
}

#[test]
fn items_of_a_deleted_area_restore_into_a_chosen_list() {
    let (core, _) = core();
    let a = area(&core, "摄影社");
    let keep = area(&core, "家务");
    let loose = new_in(&core, "订场地", CreateTarget::Area(a.clone()));
    run(&core, Command::DeleteArea { id: a.clone() });
    let err = core
        .execute(Command::Restore {
            ids: vec![loose.clone()],
            to: None,
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::RestoreTargetMissing);
    run(
        &core,
        Command::Restore {
            ids: vec![loose.clone()],
            to: Some(ListTarget::Area(keep.clone())),
        },
    );
    assert_eq!(row(&core, &loose).area_id.as_deref(), Some(keep.as_str()));
}

#[test]
fn deleting_an_area_twice_or_an_unknown_area_is_not_found() {
    let (core, _) = core();
    let a = area(&core, "摄影社");
    run(&core, Command::DeleteArea { id: a.clone() });
    for id in [a.clone(), "nope".to_owned()] {
        let err = core.execute(Command::DeleteArea { id }).unwrap_err();
        assert_eq!(err.code(), ErrorCode::NotFound);
    }
    let err = core
        .execute(Command::RenameArea {
            id: a,
            title: "x".into(),
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
}

// ---- 完成项目 ----

#[test]
fn a_completed_project_stays_in_the_sidebar_as_closed_until_it_is_logged() {
    let (core, clock) = core();
    let p = project(&core, "分享会");
    let t = new_in(&core, "确定时间", CreateTarget::Project(p.clone()));
    complete(&core, &[&t]);
    complete(&core, &[&p]);
    let sidebar = core.sidebar().unwrap();
    let rows: Vec<_> = sidebar
        .projects
        .iter()
        .map(|r| (&r.title[..], r.closed))
        .collect();
    assert_eq!(rows, vec![("分享会", true)]);
    // 第二天入日志，侧边栏里就没有了。
    clock.set("2026-12-19");
    core.notify_system_event(errand_core::SystemEvent::Tick)
        .unwrap();
    assert!(row(&core, &p).logged);
    assert!(core.sidebar().unwrap().projects.is_empty());
}

#[test]
fn in_immediate_mode_a_completed_project_leaves_the_sidebar_at_once() {
    let (core, _) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let p = project(&core, "分享会");
    complete(&core, &[&p]);
    assert!(row(&core, &p).logged);
    assert!(core.sidebar().unwrap().projects.is_empty());
}

#[test]
fn an_open_project_is_not_closed_in_the_sidebar() {
    let (core, _) = core();
    project(&core, "分享会");
    assert!(!core.sidebar().unwrap().projects[0].closed);
}

#[test]
fn a_logged_project_still_lists_its_closed_to_dos_on_its_page() {
    let (core, _) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let p = project(&core, "分享会");
    let h = heading(&core, &p, "当天");
    new_in(&core, "定时间", CreateTarget::Project(p.clone()));
    new_in(&core, "关掉无关的 app", CreateTarget::Heading(h.clone()));
    let canceled = new_in(&core, "订会议室", CreateTarget::Project(p.clone()));
    cancel(&core, &[&canceled]);
    // 有未完成的任务：一起完成（Things 的询问框）。
    run(
        &core,
        Command::Close {
            ids: vec![p.clone()],
            status: ItemStatus::Completed,
            remaining: Some(Remaining::CompleteAll),
        },
    );
    let page = project_page(&core, &p);
    assert_eq!(page[0].1, vec!["定时间", "订会议室"]);
    assert!(matches!(&page[1].0, SectionKind::Heading { id, .. } if *id == h));
    assert_eq!(page[1].1, vec!["关掉无关的 app"]);
    let rows: Vec<_> = core
        .view(&ViewKey::List(ListKey::Project(p.clone())))
        .unwrap()
        .rows()
        .map(|r| (r.status, r.logged))
        .collect();
    assert_eq!(
        rows,
        vec![
            (ItemStatus::Completed, true),
            (ItemStatus::Canceled, true),
            (ItemStatus::Completed, true)
        ]
    );
    // 重开项目：入了日志的任务不再列在打开的项目里（L3 的「显示已记录的项」另做）。
    run(
        &core,
        Command::Reopen {
            ids: vec![p.clone()],
        },
    );
    assert!(project_page(&core, &p)
        .iter()
        .all(|(_, rows)| rows.is_empty()));
}

#[test]
fn a_trashed_to_do_of_a_logged_project_is_not_on_its_page() {
    let (core, _) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let p = project(&core, "分享会");
    let t = new_in(&core, "定时间", CreateTarget::Project(p.clone()));
    complete(&core, &[&t]);
    delete(&core, &[&t]);
    complete(&core, &[&p]);
    assert!(project_page(&core, &p)[0].1.is_empty());
}

// ---- 复制项目（模板）----

/// 模板项目：某天、Template 标签、备注、两个分组、清单（一项已勾）、任务标签、一个已完成的任务和一个已归档的分组。
fn template(core: &errand_core::Core) -> (String, String) {
    let a = area(core, "工作");
    let t = tag(core, "Template");
    let p = run(
        core,
        Command::CreateProject {
            title: "新同事入职".into(),
            notes: "照着做".into(),
            area: Some(a.clone()),
        },
    )
    .created_id()
    .unwrap();
    add_tags(core, &p, &[&t]);
    set_when(core, &[&p], WhenInput::Someday);
    let first = new_in(core, "开账号", CreateTarget::Project(p.clone()));
    run(
        core,
        Command::Edit {
            id: first.clone(),
            title: None,
            notes: Some("邮箱和 VPN".into()),
        },
    );
    checklist(core, &first, &["邮箱", "VPN"]);
    let line = core.checklist(&first).unwrap()[0].id.clone();
    run(core, Command::ToggleChecklist { id: line });
    let urgent = tag(core, "急");
    add_tags(core, &first, &[&urgent]);
    let h1 = heading(core, &p, "第一天");
    new_in(core, "介绍团队", CreateTarget::Heading(h1));
    let h2 = heading(core, &p, "第一周");
    new_in(core, "安排导师", CreateTarget::Heading(h2));
    let done = new_in(core, "上次的回顾", CreateTarget::Project(p.clone()));
    complete(core, &[&done]);
    let old = heading(core, &p, "旧的");
    let in_old = new_in(core, "旧任务", CreateTarget::Heading(old.clone()));
    complete(core, &[&in_old]);
    run(
        core,
        Command::ArchiveHeading {
            id: old,
            remaining: None,
        },
    );
    (a, p)
}

#[test]
fn duplicating_a_project_copies_headings_to_dos_checklists_notes_and_tags() {
    let (core, _) = core();
    let (a, p) = template(&core);
    let seen = record(&core);
    let out = run(&core, Command::DuplicateProject { id: p.clone() });
    let copy = out.created_id().expect("copy id");
    assert_ne!(copy, p);
    let r = row(&core, &copy);
    assert_eq!(r.kind, ItemKind::Project);
    assert_eq!(r.title, "新同事入职");
    assert_eq!(r.notes, "照着做");
    assert_eq!(r.area_id.as_deref(), Some(a.as_str()));
    assert_eq!(r.when, When::Someday, "the copy stays in Someday");
    assert_eq!(r.tag_ids, row(&core, &p).tag_ids);
    assert_eq!(r.status, ItemStatus::Open);

    // 未完成的任务和没归档的分组：新 ID、同样的顺序；已完成的任务、已归档的分组不复制。
    let page = project_page(&core, &copy);
    let shape: Vec<(String, Vec<String>)> = page
        .iter()
        .map(|(k, rows)| {
            let name = match k {
                SectionKind::Heading { title, .. } => title.clone(),
                _ => String::new(),
            };
            (name, rows.clone())
        })
        .collect();
    assert_eq!(
        shape,
        vec![
            (String::new(), vec!["开账号".to_owned()]),
            ("第一天".to_owned(), vec!["介绍团队".to_owned()]),
            ("第一周".to_owned(), vec!["安排导师".to_owned()]),
        ]
    );
    let first = core
        .view(&ViewKey::List(ListKey::Project(copy.clone())))
        .unwrap()
        .rows()
        .next()
        .unwrap()
        .clone();
    let original_first = core
        .view(&ViewKey::List(ListKey::Project(p.clone())))
        .unwrap()
        .rows()
        .next()
        .unwrap()
        .clone();
    assert_ne!(first.id, original_first.id);
    assert_eq!(first.notes, "邮箱和 VPN");
    assert_eq!(first.tag_ids, original_first.tag_ids);
    assert_eq!(
        checklist_of(&core, &first.id),
        vec![("邮箱".to_owned(), false), ("VPN".to_owned(), false)],
        "checklist ticks are cleared in the copy"
    );
    // 复制的分组是新的，原项目的分组不变。
    let copied_headings = core.headings(&copy).unwrap();
    assert_eq!(copied_headings.len(), 2);
    assert!(core
        .headings(&p)
        .unwrap()
        .iter()
        .all(|h| copied_headings.iter().all(|c| c.id != h.id)));

    assert_eq!(
        seen.lock().unwrap().len(),
        1,
        "one command, one notification"
    );
    assert!(out.change().views.contains(&View::Someday));
    assert_eq!(core.history().undo_label(), Some("project.duplicate"));

    // 改副本不影响原件。
    run(
        &core,
        Command::Edit {
            id: first.id.clone(),
            title: Some("开账号（张三）".into()),
            notes: None,
        },
    );
    assert_eq!(row(&core, &original_first.id).title, "开账号");
}

#[test]
fn undoing_a_duplicate_removes_the_copy_entirely() {
    let (core, _) = core();
    let (_, p) = template(&core);
    let before_someday = titles(&core, &ViewKey::System(View::Someday));
    let copy = run(&core, Command::DuplicateProject { id: p.clone() })
        .created_id()
        .unwrap();
    undo(&core);
    assert_eq!(core.item(&copy).unwrap_err().code(), ErrorCode::NotFound);
    assert_eq!(
        titles(&core, &ViewKey::System(View::Someday)),
        before_someday
    );
    assert_eq!(
        core.search("新同事", SearchScope::QuickFind).unwrap().len(),
        1
    );
    run(&core, Command::Redo);
    assert_eq!(row(&core, &copy).title, "新同事入职");
    assert_eq!(project_page(&core, &copy).len(), 3);
}

#[test]
fn a_duplicated_project_can_be_cleared_from_someday_into_anytime() {
    let (core, _) = core();
    let (_, p) = template(&core);
    let copy = run(&core, Command::DuplicateProject { id: p })
        .created_id()
        .unwrap();
    set_when(&core, &[&copy], WhenInput::Anytime);
    assert!(core
        .sidebar()
        .unwrap()
        .projects
        .iter()
        .any(|r| r.id == copy));
}

#[test]
fn a_completed_project_duplicates_as_an_open_project() {
    let (core, _) = core();
    let p = project(&core, "分享会");
    new_in(&core, "定时间", CreateTarget::Project(p.clone()));
    run(
        &core,
        Command::Close {
            ids: vec![p.clone()],
            status: ItemStatus::Completed,
            remaining: Some(Remaining::CompleteAll),
        },
    );
    let copy = run(&core, Command::DuplicateProject { id: p })
        .created_id()
        .unwrap();
    assert_eq!(row(&core, &copy).status, ItemStatus::Open);
    // 原项目的任务都完成了：副本里没有任务。
    assert!(project_page(&core, &copy)[0].1.is_empty());
}

#[test]
fn repeating_projects_to_dos_and_trashed_projects_cannot_be_duplicated_as_projects() {
    let (core, _) = core();
    let p = project(&core, "周会");
    run(
        &core,
        Command::SetRepeat {
            id: p.clone(),
            spec: RepeatSpec {
                mode: RepeatMode::Schedule,
                rrule: "FREQ=WEEKLY".into(),
                anchor: None,
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    let todo = anytime(&core, "买牛奶");
    let gone = project(&core, "旧项目");
    delete(&core, &[&gone]);
    for id in [p, todo, gone] {
        let err = core.execute(Command::DuplicateProject { id }).unwrap_err();
        assert_eq!(err.code(), ErrorCode::InvalidArgument);
    }
    let err = core
        .execute(Command::DuplicateProject { id: "nope".into() })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
}

// ---- ⌘D 复制任务 ----

#[test]
fn duplicating_a_to_do_copies_checklist_notes_tags_dates_and_sits_right_below() {
    let (core, _) = core();
    let p = project(&core, "旅行");
    let h = heading(&core, &p, "出发前");
    let first = new_in(&core, "打包", CreateTarget::Heading(h.clone()));
    let next = new_in(&core, "订酒店", CreateTarget::Heading(h.clone()));
    run(
        &core,
        Command::Edit {
            id: first.clone(),
            title: None,
            notes: Some("看天气".into()),
        },
    );
    checklist(&core, &first, &["护照", "充电器"]);
    let line = core.checklist(&first).unwrap()[0].id.clone();
    run(&core, Command::ToggleChecklist { id: line });
    let t = tag(&core, "Template");
    add_tags(&core, &first, &[&t]);
    // L3：项目里以后的项（某天）排在现在的项后面；邻居也放进某天，排序只看复制的位置。
    set_when(&core, &[&first, &next], WhenInput::Someday);
    deadline(&core, &[&first], "2026-12-30");

    let out = run(
        &core,
        Command::Duplicate {
            ids: vec![first.clone()],
        },
    );
    let copy = out.created_id().unwrap();
    let r = row(&core, &copy);
    assert_eq!(r.title, "打包");
    assert_eq!(r.notes, "看天气");
    assert_eq!(r.tag_ids, vec![t.clone()]);
    assert_eq!(r.when, When::Someday);
    assert_eq!(r.deadline.as_deref(), Some("2026-12-30"));
    assert_eq!(r.heading_id.as_deref(), Some(h.as_str()));
    assert_eq!(
        checklist_of(&core, &copy),
        vec![("护照".to_owned(), false), ("充电器".to_owned(), false)]
    );
    let order: Vec<String> = core
        .view(&ViewKey::List(ListKey::Project(p.clone())))
        .unwrap()
        .rows()
        .map(|r| r.id.clone())
        .collect();
    assert_eq!(order, vec![first.clone(), copy.clone(), next]);
    assert_eq!(core.history().undo_label(), Some("todo.duplicate"));
    undo(&core);
    assert_eq!(core.item(&copy).unwrap_err().code(), ErrorCode::NotFound);
}

#[test]
fn duplicating_several_to_dos_is_one_undo_and_a_today_copy_sits_below_in_today() {
    let (core, _) = core();
    let a = new_in(&core, "跑步", CreateTarget::Today);
    let b = new_in(&core, "读书", CreateTarget::Today);
    new_in(&core, "写日记", CreateTarget::Today);
    let out = run(
        &core,
        Command::Duplicate {
            ids: vec![a.clone(), b.clone()],
        },
    );
    let today = titles(&core, &ViewKey::System(View::Today));
    assert_eq!(today, vec!["跑步", "跑步", "读书", "读书", "写日记"]);
    // 命令参数在前；今天里还没有排过的行被重排，也在通知里。
    assert_eq!(out.change().ids[..2], [a.clone(), b.clone()]);
    assert!(out.change().views.contains(&View::Today));
    undo(&core);
    assert_eq!(
        titles(&core, &ViewKey::System(View::Today)),
        vec!["跑步", "读书", "写日记"]
    );
}

#[test]
fn duplicating_a_closed_to_do_or_a_repeat_copy_gives_an_open_plain_to_do() {
    let (core, _) = core();
    let done = anytime(&core, "已完成的");
    complete(&core, &[&done]);
    let copy = run(&core, Command::Duplicate { ids: vec![done] })
        .created_id()
        .unwrap();
    assert_eq!(row(&core, &copy).status, ItemStatus::Open);
    assert!(!row(&core, &copy).logged);

    let tpl = anytime(&core, "浇花");
    run(
        &core,
        Command::SetRepeat {
            id: tpl.clone(),
            spec: RepeatSpec {
                mode: RepeatMode::Schedule,
                rrule: "FREQ=DAILY".into(),
                anchor: None,
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    // 模板本身不能复制（Things：Repeating to-dos cannot be duplicated）。
    let err = core
        .execute(Command::Duplicate {
            ids: vec![tpl.clone()],
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument);
    let occurrence = core
        .repeat_copies(&core.item(&tpl).unwrap().repeat.unwrap().rule_id)
        .unwrap()[0]
        .id
        .clone();
    let copy = run(
        &core,
        Command::Duplicate {
            ids: vec![occurrence],
        },
    )
    .created_id()
    .unwrap();
    assert!(row(&core, &copy).repeat.is_none());
}

/// N43：Things 的 Duplicate Items 接分组标题。新分组放在原分组下面，组里未关闭的项跟着复制。
#[test]
fn duplicating_a_heading_copies_its_open_items_and_sits_right_below() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let h1 = heading(&core, &p, "打包");
    let a = new_in(&core, "订纸箱", CreateTarget::Heading(h1.clone()));
    checklist(&core, &a, &["报价", "合同"]);
    let line = core.checklist(&a).unwrap()[0].id.clone();
    run(&core, Command::ToggleChecklist { id: line });
    let t = tag(&core, "急");
    add_tags(&core, &a, &[&t]);
    let done = new_in(&core, "已经订了", CreateTarget::Heading(h1.clone()));
    complete(&core, &[&done]);
    let h2 = heading(&core, &p, "搬走");
    let outside = new_in(&core, "订车", CreateTarget::Project(p.clone()));

    let copy = run(
        &core,
        Command::Duplicate {
            ids: vec![h1.clone()],
        },
    )
    .created_id()
    .expect("heading copy");
    assert_ne!(copy, h1);
    let headings = core.headings(&p).unwrap();
    assert_eq!(
        headings
            .iter()
            .map(|h| h.title.as_str())
            .collect::<Vec<_>>(),
        vec!["打包", "打包", "搬走"],
        "副本紧挨着原分组"
    );
    assert_eq!(headings[1].id, copy);
    // 组里未关闭的项复制一份，清单（勾选清空）、标签都在；已关闭的不复制。
    let copied = core
        .list_page(&ListQuery {
            key: PageKey::View(ViewKey::List(ListKey::Heading(copy.clone()))),
            tags: Vec::new(),
            hide_later: false,
        })
        .unwrap();
    let rows: Vec<_> = copied.sections.iter().flat_map(|s| s.rows.iter()).collect();
    assert_eq!(
        rows.iter().map(|r| r.title.as_str()).collect::<Vec<_>>(),
        vec!["订纸箱"]
    );
    let copy_item = rows[0].id.clone();
    assert_eq!(
        core.checklist(&copy_item)
            .unwrap()
            .iter()
            .map(|c| (c.title.as_str(), c.done))
            .collect::<Vec<_>>(),
        vec![("报价", false), ("合同", false)]
    );
    assert_eq!(core.item(&copy_item).unwrap().tag_ids, vec![t.clone()]);
    // 原分组、组外的项、另一个分组都不动。
    assert_eq!(core.item(&a).unwrap().title, "订纸箱");
    assert_eq!(core.item(&outside).unwrap().title, "订车");
    assert_eq!(core.headings(&p).unwrap()[2].id, h2);
    // 一步撤销：副本分组和里面的项一起消失。
    assert_eq!(core.history().undo_label(), Some("todo.duplicate"));
    undo(&core);
    assert_eq!(core.headings(&p).unwrap().len(), 2);
    assert_eq!(
        core.item(&copy_item).unwrap_err().code(),
        ErrorCode::NotFound
    );
}

/// 项目和分组标题混在一起复制（Things 的 Duplicate Items 一次几项）：一个撤销组。
#[test]
fn duplicating_a_project_and_a_heading_together_is_one_undo() {
    let (core, _) = core();
    let p = project(&core, "项目");
    let h = heading(&core, &p, "分组");
    new_in(&core, "组里的", CreateTarget::Heading(h.clone()));
    let other = project(&core, "另一个");
    run(
        &core,
        Command::Duplicate {
            ids: vec![other.clone(), h.clone()],
        },
    );
    assert_eq!(core.headings(&p).unwrap().len(), 2);
    assert_eq!(core.history().undo_label(), Some("todo.duplicate"));
    undo(&core);
    assert_eq!(core.headings(&p).unwrap().len(), 1);
    assert_eq!(
        core.sidebar()
            .unwrap()
            .projects
            .iter()
            .map(|p| p.title.as_str())
            .collect::<Vec<_>>(),
        vec!["项目", "另一个"]
    );
}

#[test]
fn duplicating_a_project_row_with_cmd_d_duplicates_the_whole_project() {
    let (core, _) = core();
    let (_, p) = template(&core);
    let copy = run(&core, Command::Duplicate { ids: vec![p] })
        .created_id()
        .unwrap();
    assert_eq!(row(&core, &copy).kind, ItemKind::Project);
    assert_eq!(project_page(&core, &copy).len(), 3);
}
