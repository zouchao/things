//! L3：列表的样子照 Things 3。
//! - 侧边栏的项目带截止日（sidebar-deadlines-mac.png）和是否某天；侧边栏另给以后的项目
//!   （移动菜单的「显示另外 N 个以后的项目」，move-mac-basics-sheet.jpg）。
//! - 项目、领域里以后的项排在现在的项后面（文章 4001304「inactive to-dos take a back seat beneath their
//!   active counterparts」）。
//! - 项目页最后是已归档（logged）的任务，`Logged` 组（project-completed-mac-dark.png 的「Hide logged items」）。
//! - 某天里活动项目的某天任务排在最后，前面一个 `ActiveProjects` 标记（someday-dashed-mac-dark.png 的
//!   「Hide items from active projects」）。

mod support;

use errand_core::{
    Command, ContainerKind, CreateTarget, ListKey, ListQuery, LogMode, PageKey, SectionKind, View,
    ViewKey, WhenInput,
};
use support::*;

fn project_in(core: &errand_core::Core, title: &str, area: Option<&String>) -> String {
    run(
        core,
        Command::CreateProject {
            title: title.into(),
            notes: String::new(),
            area: area.cloned(),
        },
    )
    .created_id()
    .unwrap()
}

fn page(core: &errand_core::Core, list: ListKey, hide: bool) -> errand_core::ListPage {
    core.list_page(&ListQuery {
        key: PageKey::View(ViewKey::List(list)),
        tags: Vec::new(),
        hide_later: hide,
    })
    .unwrap()
}

#[test]
fn sidebar_projects_carry_their_deadline_and_later_projects_are_listed_apart() {
    let (core, _) = core();
    let a = area(&core, "SWM");
    let gtd = project_in(&core, "Things: GTD", Some(&a));
    let roam = project_in(&core, "RoamCN", Some(&a));
    let idea = project_in(&core, "Idea", Some(&a));
    let soon = project_in(&core, "Soon", None);
    deadline(&core, &[&gtd], D);
    deadline(&core, &[&roam], "2026-12-22");
    set_when(&core, &[&idea], WhenInput::Someday);
    on(&core, &[&soon], "2026-12-30");

    let side = core.sidebar().unwrap();
    let find = |id: &str| side.projects.iter().find(|p| p.id == id).cloned();
    assert_eq!(find(&gtd).unwrap().deadline.as_deref(), Some(D));
    assert_eq!(find(&roam).unwrap().deadline.as_deref(), Some("2026-12-22"));
    assert!(!find(&gtd).unwrap().someday);
    assert!(
        find(&idea).is_none(),
        "dormant projects stay out of the sidebar"
    );
    // 以后的项目：按侧边栏顺序，带是否某天（移动菜单画虚线饼）。
    let later: Vec<(String, bool)> = side
        .later_projects
        .iter()
        .map(|p| (p.title.clone(), p.someday))
        .collect();
    assert_eq!(
        later,
        vec![("Soon".to_string(), false), ("Idea".to_string(), true)]
    );
    assert_eq!(side.later_projects[1].area_id.as_deref(), Some(a.as_str()));
}

#[test]
fn later_items_sit_beneath_the_active_ones_in_projects_and_areas() {
    let (core, _) = core();
    let p = project(&core, "p");
    let later = new_in(&core, "以后", CreateTarget::Project(p.clone()));
    let someday = new_in(&core, "某天", CreateTarget::Project(p.clone()));
    new_in(&core, "现在", CreateTarget::Project(p.clone()));
    on(&core, &[&later], "2026-12-30");
    set_when(&core, &[&someday], WhenInput::Someday);
    let got: Vec<String> = page(&core, ListKey::Project(p.clone()), false)
        .rows()
        .map(|r| r.title.clone())
        .collect();
    assert_eq!(got, vec!["现在", "以后", "某天"]);

    let a = area(&core, "a");
    let idea = new_in(&core, "想法", CreateTarget::Area(a.clone()));
    set_when(&core, &[&idea], WhenInput::Someday);
    new_in(&core, "做", CreateTarget::Area(a.clone()));
    let got: Vec<String> = page(&core, ListKey::Area(a), false)
        .rows()
        .map(|r| r.title.clone())
        .collect();
    assert_eq!(got, vec!["做", "想法"]);
}

#[test]
fn a_project_page_ends_with_its_logged_to_dos_newest_first() {
    let (core, clock) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let p = project(&core, "p");
    let open = new_in(&core, "还没做", CreateTarget::Project(p.clone()));
    let first = new_in(&core, "先做完", CreateTarget::Project(p.clone()));
    let second = new_in(&core, "后做完", CreateTarget::Project(p.clone()));
    complete(&core, &[&first]);
    clock.set("2026-12-19");
    complete(&core, &[&second]);
    let result = page(&core, ListKey::Project(p.clone()), false);
    let last = result.sections.last().unwrap();
    assert_eq!(last.kind, SectionKind::Logged);
    let logged: Vec<String> = last.rows.iter().map(|r| r.id.clone()).collect();
    assert_eq!(logged, vec![second.clone(), first.clone()]);
    let active: Vec<String> = result
        .sections
        .iter()
        .filter(|s| s.kind != SectionKind::Logged)
        .flat_map(|s| s.rows.iter().map(|r| r.id.clone()))
        .collect();
    assert_eq!(active, vec![open]);
    // 只有项目页有；没有归档的任务时没有这一组。
    let empty = project(&core, "空");
    assert!(page(&core, ListKey::Project(empty), false)
        .sections
        .iter()
        .all(|s| s.kind != SectionKind::Logged));
    // 视图查询（侧边栏、通知用的成员）不变：已归档的不是项目的成员。
    assert!(!titles(&core, &ViewKey::List(ListKey::Project(p))).contains(&"先做完".to_string()));
}

#[test]
fn someday_puts_items_from_active_projects_last_behind_a_marker() {
    let (core, _) = core();
    let templates = area(&core, "Project templates");
    let studying = area(&core, "Studying");
    let swim = project_in(&core, "游泳", Some(&templates));
    set_when(&core, &[&swim], WhenInput::Someday);
    let reading = project_in(&core, "reading list", Some(&studying));
    let book = new_in(
        &core,
        "Clean Architecture",
        CreateTarget::Project(reading.clone()),
    );
    set_when(&core, &[&book], WhenInput::Someday);
    let loose = anytime(&core, "试一下 Notion Boost");
    set_when(&core, &[&loose], WhenInput::Someday);
    let note = new_in(&core, "Living idea", CreateTarget::Area(studying.clone()));
    set_when(&core, &[&note], WhenInput::Someday);

    let sections = core.view(&ViewKey::System(View::Someday)).unwrap().sections;
    let shape: Vec<String> = sections
        .iter()
        .map(|s| match &s.kind {
            SectionKind::Plain => "plain".into(),
            SectionKind::Container {
                kind: ContainerKind::Area,
                title,
                ..
            } => format!("area:{title}"),
            SectionKind::Container {
                kind: ContainerKind::Project,
                title,
                ..
            } => format!("project:{title}"),
            SectionKind::ActiveProjects => "active".into(),
            other => panic!("{other:?}"),
        })
        .collect();
    assert_eq!(
        shape,
        vec![
            "plain",
            "area:Project templates",
            "area:Studying",
            "active",
            "project:reading list"
        ]
    );
    // 没有活动项目的某天任务：没有标记。
    set_when(&core, &[&book], WhenInput::Anytime);
    let sections = core.view(&ViewKey::System(View::Someday)).unwrap().sections;
    assert!(sections
        .iter()
        .all(|s| s.kind != SectionKind::ActiveProjects));
}
