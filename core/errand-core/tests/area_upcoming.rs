//! N8：领域页把以后的项分组，照 Things（用户的截图：领域「Review」里现在的项目，下面是带红色日历图标的
//! 「Upcoming」标题，标题下是开始日在以后的项目「18 Mar weekly」，最后是「Hide later items」）。
//! - 领域页：现在的项（`Plain`）→ `Upcoming`（开始日在以后的，按开始日，和计划视图一样）→ `Someday`。
//! - 空的组不出现；隐藏以后的项时两组整组不要；标签筛选照样筛它们。
//! - 项目页不变（以后的项排在各自分组标题的最后，见 list_looks.rs）。

mod support;

use errand_core::{
    Command, CreateTarget, ListKey, ListQuery, PageKey, SectionKind, ViewKey, WhenInput,
};
use support::*;

fn project_in(core: &errand_core::Core, title: &str, area: &str) -> String {
    run(
        core,
        Command::CreateProject {
            title: title.into(),
            notes: String::new(),
            area: Some(area.into()),
        },
    )
    .created_id()
    .unwrap()
}

fn page(
    core: &errand_core::Core,
    area: &str,
    tag: Option<&str>,
    hide: bool,
) -> errand_core::ListPage {
    core.list_page(&ListQuery {
        key: PageKey::View(ViewKey::List(ListKey::Area(area.into()))),
        tags: tag.map(Into::into).into_iter().collect(),
        hide_later: hide,
    })
    .unwrap()
}

/// 每组的 kind 和行标题。
fn shape(sections: &[errand_core::Section]) -> Vec<(SectionKind, Vec<String>)> {
    sections
        .iter()
        .map(|s| {
            (
                s.kind.clone(),
                s.rows.iter().map(|r| r.title.clone()).collect(),
            )
        })
        .collect()
}

fn strings(list: &[&str]) -> Vec<String> {
    list.iter().map(|s| s.to_string()).collect()
}

/// 截图那样的领域：现在的项目、两个开始日在以后的（建的顺序和日子相反）、一个某天的任务、一个现在的任务。
fn review(core: &errand_core::Core) -> (String, String, String, String) {
    let a = area(core, "Review");
    let weekly = project_in(core, "weekly", &a);
    set_when(core, &[&weekly], WhenInput::Today);
    let late = project_in(core, "monthly", &a);
    on(core, &[&late], "2027-03-18");
    let soon = new_in(core, "复盘", CreateTarget::Area(a.clone()));
    on(core, &[&soon], "2026-12-25");
    let idea = new_in(core, "年度回顾", CreateTarget::Area(a.clone()));
    set_when(core, &[&idea], WhenInput::Someday);
    new_in(core, "整理笔记", CreateTarget::Area(a.clone()));
    (a, late, soon, idea)
}

#[test]
fn an_area_groups_its_later_items_under_upcoming_then_someday() {
    let (core, _) = core();
    let (a, ..) = review(&core);
    let want = vec![
        (SectionKind::Plain, strings(&["weekly", "整理笔记"])),
        (SectionKind::Upcoming, strings(&["复盘", "monthly"])),
        (SectionKind::Someday, strings(&["年度回顾"])),
    ];
    assert_eq!(shape(&page(&core, &a, None, false).sections), want);
    // 视图查询（FFI 的 view）也是这样分的。
    let view = core.view(&ViewKey::List(ListKey::Area(a.clone()))).unwrap();
    assert_eq!(shape(&view.sections), want);
}

#[test]
fn upcoming_is_ordered_by_start_date_and_then_by_the_area_order() {
    let (core, _) = core();
    let a = area(&core, "a");
    let second = new_in(&core, "同一天 2", CreateTarget::Area(a.clone()));
    let later = new_in(&core, "更晚", CreateTarget::Area(a.clone()));
    let first = new_in(&core, "同一天 1", CreateTarget::Area(a.clone()));
    on(&core, &[&later], "2027-01-05");
    on(&core, &[&second, &first], "2026-12-20");
    // 同一天的按领域里的顺序：把「同一天 1」挪到最前面。
    run(
        &core,
        Command::Reorder {
            ids: vec![first.clone()],
            list: errand_core::OrderList::Area(a.clone()),
            after: None,
            before: Some(second.clone()),
        },
    );
    let page = page(&core, &a, None, false);
    assert_eq!(
        shape(&page.sections),
        vec![
            (SectionKind::Plain, vec![]),
            (
                SectionKind::Upcoming,
                strings(&["同一天 1", "同一天 2", "更晚"])
            ),
        ]
    );
}

#[test]
fn empty_later_groups_never_show() {
    let (core, _) = core();
    let a = area(&core, "a");
    new_in(&core, "现在", CreateTarget::Area(a.clone()));
    assert_eq!(
        shape(&page(&core, &a, None, false).sections),
        vec![(SectionKind::Plain, strings(&["现在"]))]
    );
    let idea = new_in(&core, "想法", CreateTarget::Area(a.clone()));
    set_when(&core, &[&idea], WhenInput::Someday);
    assert_eq!(
        shape(&page(&core, &a, None, false).sections),
        vec![
            (SectionKind::Plain, strings(&["现在"])),
            (SectionKind::Someday, strings(&["想法"])),
        ]
    );
}

#[test]
fn hiding_later_items_drops_the_upcoming_and_someday_groups() {
    let (core, _) = core();
    let (a, ..) = review(&core);
    let page = page(&core, &a, None, true);
    assert_eq!(
        shape(&page.sections),
        vec![(SectionKind::Plain, strings(&["weekly", "整理笔记"]))]
    );
    assert_eq!(page.hidden_later, 3);
}

#[test]
fn the_tag_filter_applies_to_the_later_groups() {
    let (core, _) = core();
    let (a, late, _soon, idea) = review(&core);
    let t = run(
        &core,
        Command::CreateTag {
            title: "月度".into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    run(
        &core,
        Command::SetTags {
            ids: vec![late.clone(), idea.clone()],
            add: vec![t.clone()],
            remove: vec![],
        },
    );
    let page = page(&core, &a, Some(&t), false);
    assert_eq!(
        shape(&page.sections),
        vec![
            (SectionKind::Plain, vec![]),
            (SectionKind::Upcoming, strings(&["monthly"])),
            (SectionKind::Someday, strings(&["年度回顾"])),
        ]
    );
    assert!(page.tags.contains(&t), "the bar lists tags of later rows");
}

#[test]
fn completed_scheduled_items_leave_the_upcoming_group() {
    let (core, _) = core();
    let a = area(&core, "a");
    let soon = new_in(&core, "复盘", CreateTarget::Area(a.clone()));
    on(&core, &[&soon], "2026-12-25");
    complete(&core, &[&soon]);
    // 默认次日入日志：今天仍在领域里，打了勾，和现在的项在一起；Upcoming 组没有了。
    assert_eq!(
        shape(&page(&core, &a, None, false).sections),
        vec![(SectionKind::Plain, strings(&["复盘"]))]
    );
}

#[test]
fn project_pages_keep_their_later_items_under_their_headings() {
    let (core, _) = core();
    let p = project(&core, "p");
    let later = new_in(&core, "以后", CreateTarget::Project(p.clone()));
    new_in(&core, "现在", CreateTarget::Project(p.clone()));
    on(&core, &[&later], "2026-12-30");
    let sections = core
        .list_page(&ListQuery {
            key: PageKey::View(ViewKey::List(ListKey::Project(p))),
            tags: Vec::new(),
            hide_later: false,
        })
        .unwrap()
        .sections;
    assert_eq!(
        shape(&sections),
        vec![(SectionKind::Plain, strings(&["现在", "以后"]))]
    );
}
