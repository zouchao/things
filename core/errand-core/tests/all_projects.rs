//! K3：「所有项目」（Quick Find 的 All Projects，docs/things-reference/all-projects-mac.jpg）。
//! 未关闭的项目按侧边栏顺序：不在领域里的在最前面（没有标题），再每个领域一组；每组先是现在的项目，
//! 以后的（某天、开始日在以后）收在组末的「显示另外 N 个以后的项目」后面；最后是已关闭的项目
//! （「显示已归档项目」，也是 Quick Find 的 Logged Projects）。项目行带进度：已完成 / 未完成的任务，
//! 不含已取消、回收的（T07）。

mod support;

use daybook_core::{Command, CreateTarget, SectionKind, WhenInput};
use support::*;

fn project_in(core: &daybook_core::Core, title: &str, area: Option<&String>) -> String {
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

/// (分组, 行标题)：分组写成 "" / "area:名字" / "later:" / "later:领域名" / "logged"。
fn shape(core: &daybook_core::Core) -> Vec<(String, Vec<String>)> {
    let areas: Vec<(String, String)> = core
        .sidebar()
        .unwrap()
        .areas
        .into_iter()
        .map(|a| (a.id, a.title))
        .collect();
    let area_title = |id: &str| areas.iter().find(|(a, _)| a == id).unwrap().1.clone();
    core.all_projects()
        .unwrap()
        .sections
        .into_iter()
        .map(|s| {
            let name = match s.kind {
                SectionKind::Plain => String::new(),
                SectionKind::Container { title, .. } => format!("area:{title}"),
                SectionKind::Later { area } => {
                    format!(
                        "later:{}",
                        area.as_deref().map(area_title).unwrap_or_default()
                    )
                }
                SectionKind::Logged => "logged".into(),
                other => panic!("unexpected section {other:?}"),
            };
            (name, s.rows.into_iter().map(|r| r.title).collect())
        })
        .collect()
}

fn group(name: &str, rows: &[&str]) -> (String, Vec<String>) {
    (name.into(), rows.iter().map(|s| s.to_string()).collect())
}

#[test]
fn active_projects_grouped_by_area_in_sidebar_order_with_later_and_logged_at_the_end() {
    let (core, clock) = core();
    let family = area(&core, "Family");
    let work = area(&core, "Work");
    let hobbies = area(&core, "Hobbies");
    let _empty = area(&core, "Empty");
    // 先建 Work 的项目：分组跟侧边栏的领域顺序走，不跟创建顺序。
    project_in(&core, "Prepare Presentation", Some(&work));
    project_in(&core, "Vacation in Rome", Some(&family));
    let bike = project_in(&core, "Buy a New Bike", Some(&family));
    let party = project_in(&core, "Throw Party for Eve", Some(&family));
    let photo = project_in(&core, "Photo Book", Some(&family));
    let laptop = project_in(&core, "Set Up Laptop", Some(&work));
    project_in(&core, "Side Quest", None);
    let novel = project_in(&core, "Write a Novel", None);
    let italian = project_in(&core, "Learn Italian", Some(&hobbies));
    let done = project_in(&core, "Old Launch", Some(&work));
    let gone = project_in(&core, "Dropped", None);
    set_when(&core, &[&photo, &novel, &italian], WhenInput::Someday);
    on(&core, &[&laptop], "2027-01-05");
    // 自己有开始日、已经到了的项目还是现在的项目。
    on(&core, &[&party], D);
    complete(&core, &[&done]);
    // 第二天取消：关闭时间不同，已归档的按关闭时间倒序。
    clock.set("2026-12-19");
    cancel(&core, &[&gone]);
    let _ = bike;

    assert_eq!(
        shape(&core),
        vec![
            group("", &["Side Quest"]),
            group("later:", &["Write a Novel"]),
            group(
                "area:Family",
                &["Vacation in Rome", "Buy a New Bike", "Throw Party for Eve"]
            ),
            group("later:Family", &["Photo Book"]),
            group("area:Work", &["Prepare Presentation"]),
            group("later:Work", &["Set Up Laptop"]),
            // 只有以后的项目的领域也有标题（Things 一样）。
            group("area:Hobbies", &[]),
            group("later:Hobbies", &["Learn Italian"]),
            // 没有项目的领域不出现；关闭的项目按关闭时间倒序。
            group("logged", &["Dropped", "Old Launch"]),
        ]
    );
}

#[test]
fn rows_carry_progress_open_count_and_notes() {
    let (core, _) = core();
    let p = project(&core, "Vacation in Rome");
    let todos: Vec<String> = (0..5)
        .map(|n| new_in(&core, &format!("t{n}"), CreateTarget::Project(p.clone())))
        .collect();
    complete(&core, &[&todos[0], &todos[1]]);
    // 已取消、回收的不算进度（T07）；已归档到日志的完成项照样算。
    cancel(&core, &[&todos[2]]);
    delete(&core, &[&todos[3]]);
    run(&core, Command::LogCompleted);
    run(
        &core,
        Command::Edit {
            id: p.clone(),
            title: None,
            notes: Some("Antonia and Paolo".into()),
        },
    );
    let plain = project(&core, "No Notes");

    let result = core.all_projects().unwrap();
    let rows: Vec<_> = result.rows().collect();
    let rome = rows.iter().find(|r| r.id == p).unwrap();
    assert_eq!((rome.project_open, rome.project_completed), (1, 2));
    assert_eq!(rome.kind, "project");
    assert!(
        !rome.notes.is_empty(),
        "has_notes comes from the notes text"
    );
    let bare = rows.iter().find(|r| r.id == plain).unwrap();
    assert_eq!((bare.project_open, bare.project_completed), (0, 0));
    assert!(bare.notes.is_empty());
}

#[test]
fn trashed_template_and_empty_lists_are_left_out() {
    let (core, _) = core();
    assert!(
        core.all_projects().unwrap().sections.is_empty(),
        "nothing to show, not even empty groups"
    );
    let a = area(&core, "Family");
    let p = project_in(&core, "Trashed", Some(&a));
    delete(&core, &[&p]);
    assert!(core.all_projects().unwrap().sections.is_empty());
}

#[test]
fn matches_the_sidebar_progress() {
    // 侧边栏的饼和这里的饼是同一个口径。
    let (core, _) = core();
    let p = project(&core, "P");
    let a = new_in(&core, "a", CreateTarget::Project(p.clone()));
    new_in(&core, "b", CreateTarget::Project(p.clone()));
    complete(&core, &[&a]);
    let side = core.sidebar().unwrap().projects;
    let side = side.iter().find(|x| x.id == p).unwrap();
    let result = core.all_projects().unwrap();
    let row = result.rows().find(|r| r.id == p).unwrap();
    assert_eq!(
        (row.project_open, row.project_completed),
        (side.open, side.completed)
    );
}

#[test]
fn url_scheme_can_show_all_and_logged_projects() {
    let (core, _) = core();
    for view in ["all_projects", "logged_projects"] {
        let out = core
            .open_url(&format!("daybook://show?view={view}"))
            .unwrap();
        assert_eq!(
            out,
            daybook_core::quick_entry::UrlOutcome::ShowView { view: view.into() }
        );
    }
}
