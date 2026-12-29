//! F1：随时、某天像 Things 一样按领域和项目分组（docs/things-reference/list-anytime.jpg、
//! list-someday.jpg）。先是不属于任何领域或项目的项，再按侧边栏顺序每个领域、每个项目一组。
//! 组内可以手动排序；拖到别的组等于移到那个领域或项目（同一个命令、一个撤销组）。

mod support;

use errand_core::{
    Command, ContainerKind, CreateTarget, ItemKind, ListKey, NewTodo, Nudge, OrderList,
    SectionKind, View, ViewKey, WhenInput,
};
use support::*;

/// (分组, 行标题)。分组写成 "" / "area:名字" / "project:名字"。
fn shape(core: &errand_core::Core, view: View) -> Vec<(String, Vec<String>)> {
    core.view(&ViewKey::System(view))
        .unwrap()
        .sections
        .into_iter()
        .map(|s| {
            let name = match s.kind {
                SectionKind::Plain => String::new(),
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
                // L3：某天里活动项目的组前面的标记（Things 的「Hide items from active projects」）。
                SectionKind::ActiveProjects => "active".into(),
                other => panic!("unexpected section {other:?}"),
            };
            (name, s.rows.into_iter().map(|r| r.title).collect())
        })
        .collect()
}

fn group(name: &str, rows: &[&str]) -> (String, Vec<String>) {
    (name.into(), rows.iter().map(|s| s.to_string()).collect())
}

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

/// Things 的样子：Family 领域、它的项目 Vacation in Rome，再是 Work 领域……
struct World {
    core: errand_core::Core,
    family: String,
    rome: String,
    haircut: String,
    plumber: String,
    colosseum: String,
    flights: String,
}

fn world() -> World {
    let (core, _) = core();
    let family = area(&core, "Family");
    let work = area(&core, "Work");
    // 先建 Work 的项目、再建 Family 的：分组顺序跟领域走，不跟创建顺序。
    let slides = project_in(&core, "Prepare Presentation", Some(&work));
    let rome = project_in(&core, "Vacation in Rome", Some(&family));
    project_in(&core, "Side Quest", None);
    let haircut = anytime(&core, "Get a haircut");
    let colosseum = new_in(
        &core,
        "Visit the Colosseum",
        CreateTarget::Project(rome.clone()),
    );
    let flights = new_in(&core, "Book flights", CreateTarget::Project(rome.clone()));
    let plumber = new_in(
        &core,
        "Call the plumber",
        CreateTarget::Area(family.clone()),
    );
    new_in(&core, "Outline", CreateTarget::Project(slides));
    new_in(&core, "Expenses", CreateTarget::Area(work.clone()));
    World {
        core,
        family,
        rome,
        haircut,
        plumber,
        colosseum,
        flights,
    }
}

#[test]
fn anytime_groups_by_area_and_project_in_sidebar_order() {
    let w = world();
    assert_eq!(
        shape(&w.core, View::Anytime),
        vec![
            // 项目不是一行，只由自己的分组标题代表（list-anytime.jpg 的 Family 组里只有它自己的任务）；
            // 没有任务的项目（Side Quest）在随时里不出现。
            group("", &["Get a haircut"]),
            group("area:Family", &["Call the plumber"]),
            group(
                "project:Vacation in Rome",
                &["Visit the Colosseum", "Book flights"]
            ),
            group("area:Work", &["Expenses"]),
            group("project:Prepare Presentation", &["Outline"]),
        ]
    );
}

#[test]
fn group_sections_carry_the_container_id() {
    let w = world();
    let sections = w
        .core
        .view(&ViewKey::System(View::Anytime))
        .unwrap()
        .sections;
    assert_eq!(
        sections[2].kind,
        SectionKind::Container {
            kind: ContainerKind::Project,
            id: w.rome.clone(),
            title: "Vacation in Rome".into(),
            evening: false,
        }
    );
    assert_eq!(
        sections[1].kind,
        SectionKind::Container {
            kind: ContainerKind::Area,
            id: w.family.clone(),
            title: "Family".into(),
            evening: false,
        }
    );
}

#[test]
fn an_empty_anytime_still_has_the_plain_group() {
    let (core, _) = core();
    assert_eq!(shape(&core, View::Anytime), vec![group("", &[])]);
}

#[test]
fn someday_groups_the_same_way() {
    let w = world();
    set_when(&w.core, &[&w.flights, &w.plumber], WhenInput::Someday);
    let lone = anytime(&w.core, "Learn Italian");
    set_when(&w.core, &[&lone], WhenInput::Someday);
    assert_eq!(
        shape(&w.core, View::Someday),
        vec![
            group("", &["Learn Italian"]),
            group("area:Family", &["Call the plumber"]),
            group("active", &[]),
            group("project:Vacation in Rome", &["Book flights"]),
        ]
    );
}

#[test]
fn reordering_inside_a_group_only_touches_that_group() {
    let w = world();
    run(
        &w.core,
        Command::Reorder {
            ids: vec![w.flights.clone()],
            list: OrderList::AnytimeGroup(Some(ListKey::Project(w.rome.clone()))),
            after: None,
            before: Some(w.colosseum.clone()),
        },
    );
    assert_eq!(
        shape(&w.core, View::Anytime)[2],
        group(
            "project:Vacation in Rome",
            &["Book flights", "Visit the Colosseum"]
        )
    );
    // 项目里的顺序就是这一组的顺序（同一个 sort_order）。
    assert_eq!(
        titles(&w.core, &ViewKey::List(ListKey::Project(w.rome.clone()))),
        vec!["Book flights", "Visit the Colosseum"]
    );
}

#[test]
fn a_neighbour_from_another_group_is_a_conflict() {
    let w = world();
    let err = w
        .core
        .execute(Command::Reorder {
            ids: vec![w.flights.clone()],
            list: OrderList::AnytimeGroup(Some(ListKey::Project(w.rome.clone()))),
            after: Some(w.haircut.clone()),
            before: None,
        })
        .unwrap_err();
    assert_eq!(err.code().as_str(), "conflict");
}

#[test]
fn dropping_into_another_group_moves_the_item_there_in_one_undo_step() {
    let w = world();
    // 把「Get a haircut」拖到 Vacation in Rome 组的两行之间。
    run(
        &w.core,
        Command::Reorder {
            ids: vec![w.haircut.clone()],
            list: OrderList::AnytimeGroup(Some(ListKey::Project(w.rome.clone()))),
            after: Some(w.colosseum.clone()),
            before: Some(w.flights.clone()),
        },
    );
    assert_eq!(
        row(&w.core, &w.haircut).project_id.as_deref(),
        Some(w.rome.as_str())
    );
    assert_eq!(
        shape(&w.core, View::Anytime)[2],
        group(
            "project:Vacation in Rome",
            &["Visit the Colosseum", "Get a haircut", "Book flights"]
        )
    );
    undo(&w.core);
    assert_eq!(row(&w.core, &w.haircut).project_id, None);
    assert_eq!(shape(&w.core, View::Anytime)[0].1, vec!["Get a haircut"]);
}

#[test]
fn dropping_into_the_loose_group_takes_the_item_out_of_its_area() {
    let w = world();
    run(
        &w.core,
        Command::Reorder {
            ids: vec![w.plumber.clone()],
            list: OrderList::AnytimeGroup(None),
            after: Some(w.haircut.clone()),
            before: None,
        },
    );
    let r = row(&w.core, &w.plumber);
    assert_eq!((r.area_id, r.project_id), (None, None));
    assert_eq!(
        shape(&w.core, View::Anytime)[0].1,
        vec!["Get a haircut", "Call the plumber"]
    );
}

#[test]
fn dropping_a_someday_item_into_an_area_keeps_it_someday() {
    let w = world();
    let idea = anytime(&w.core, "Idea");
    set_when(&w.core, &[&idea, &w.plumber], WhenInput::Someday);
    run(
        &w.core,
        Command::Reorder {
            ids: vec![idea.clone()],
            list: OrderList::SomedayGroup(Some(ListKey::Area(w.family.clone()))),
            after: None,
            before: Some(w.plumber.clone()),
        },
    );
    assert_eq!(
        shape(&w.core, View::Someday),
        vec![
            group("", &[]),
            group("area:Family", &["Idea", "Call the plumber"])
        ]
    );
}

#[test]
fn nudging_stays_inside_the_group() {
    let w = world();
    run(
        &w.core,
        Command::Nudge {
            ids: vec![w.colosseum.clone()],
            list: OrderList::AnytimeGroup(Some(ListKey::Project(w.rome.clone()))),
            direction: Nudge::Up,
        },
    );
    // 已在组顶：不动，也不越过组的边界。
    assert_eq!(
        shape(&w.core, View::Anytime)[2].1,
        vec!["Visit the Colosseum", "Book flights"]
    );
}

#[test]
fn creating_below_a_row_joins_that_rows_group() {
    let w = world();
    let id = run(
        &w.core,
        Command::Create(NewTodo {
            title: "Pack sunscreen".into(),
            target: CreateTarget::Anytime,
            after: Some(w.colosseum.clone()),
            ..NewTodo::default()
        }),
    )
    .created_id()
    .unwrap();
    assert_eq!(
        row(&w.core, &id).project_id.as_deref(),
        Some(w.rome.as_str())
    );
    assert_eq!(
        shape(&w.core, View::Anytime)[2].1,
        vec!["Visit the Colosseum", "Pack sunscreen", "Book flights"]
    );
    // 在领域组的任务下面新建：进这个领域。
    let id = run(
        &w.core,
        Command::Create(NewTodo {
            title: "Renew passport".into(),
            target: CreateTarget::Anytime,
            after: Some(w.plumber.clone()),
            ..NewTodo::default()
        }),
    )
    .created_id()
    .unwrap();
    let r = row(&w.core, &id);
    assert_eq!(
        (r.area_id.as_deref(), r.project_id),
        (Some(w.family.as_str()), None)
    );
    assert_eq!(
        shape(&w.core, View::Anytime)[1].1,
        vec!["Call the plumber", "Renew passport"]
    );
}

#[test]
fn rows_keep_their_container_title_for_aggregated_lists() {
    let w = world();
    set_when(&w.core, &[&w.colosseum], WhenInput::Today);
    let today = w.core.view(&ViewKey::System(View::Today)).unwrap();
    assert_eq!(today.sections.len(), 1);
    assert_eq!(
        today.sections[0].rows[0].container_title.as_deref(),
        Some("Vacation in Rome")
    );
}

#[test]
fn projects_are_group_headers_not_rows_but_stay_members() {
    let w = world();
    let anytime = w.core.view(&ViewKey::System(View::Anytime)).unwrap();
    assert!(
        anytime.rows().all(|r| r.kind != ItemKind::Project),
        "no project rows in grouped Anytime"
    );
    // 呈现以外不变：侧栏、成员推导里项目照旧属于随时（只看分组标题也能找到它）。
    assert_eq!(views_of(&w.core, &w.rome), vec![View::Anytime]);
    let counts = w.core.sidebar().unwrap().projects;
    assert!(counts.iter().any(|p| p.id == w.rome && p.open == 2));
}

#[test]
fn a_dormant_someday_project_is_a_row_in_its_area_like_things() {
    // list-someday.jpg：Family 组里「Create Photo Book」是项目行（饼图 + 数量），它的任务跟着休眠。
    let w = world();
    set_when(&w.core, &[&w.rome], WhenInput::Someday);
    assert_eq!(
        shape(&w.core, View::Someday),
        vec![group("", &[]), group("area:Family", &["Vacation in Rome"])]
    );
    // 某天里有自己任务分组的项目（项目本身随时、任务是某天）：只有分组标题。
    let w = world();
    set_when(&w.core, &[&w.flights], WhenInput::Someday);
    assert_eq!(
        shape(&w.core, View::Someday),
        vec![
            group("", &[]),
            group("active", &[]),
            group("project:Vacation in Rome", &["Book flights"])
        ]
    );
}
