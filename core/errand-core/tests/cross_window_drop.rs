//! N3：从另一个窗口把任务拖进这个列表、放在两行之间。界面发的是同一条 `Reorder`（和在列表里拖动一样）；
//! 不在这个列表里的任务先收进来（等于移动菜单或日期命令），再放到放下的位置。一条命令、一个撤销组。

mod support;

use errand_core::{
    Command, CreateTarget, ListKey, ListTarget, OrderList, View, ViewKey, When, WhenInput,
};
use support::*;

fn reorder(
    core: &errand_core::Core,
    ids: &[&String],
    list: OrderList,
    after: Option<&String>,
    before: Option<&String>,
) {
    run(
        core,
        Command::Reorder {
            ids: support::ids(ids),
            list,
            after: after.cloned(),
            before: before.cloned(),
        },
    );
}

fn project_titles(core: &errand_core::Core, p: &str) -> Vec<String> {
    titles(core, &ViewKey::List(ListKey::Project(p.into())))
}

#[test]
fn an_inbox_to_do_dropped_between_two_project_rows_moves_into_the_project_there() {
    let (core, _) = core();
    let p = project(&core, "P");
    let a = new_in(&core, "A", CreateTarget::Project(p.clone()));
    let b = new_in(&core, "B", CreateTarget::Project(p.clone()));
    let x = inbox_todo(&core, "X");
    reorder(
        &core,
        &[&x],
        OrderList::Project(p.clone()),
        Some(&a),
        Some(&b),
    );
    assert_eq!(project_titles(&core, &p), vec!["A", "X", "B"]);
    let r = row(&core, &x);
    assert_eq!(r.project_id.as_deref(), Some(p.as_str()));
    assert_eq!(
        r.when,
        When::Anytime,
        "same as Move: an inbox to-do filed into a project is no longer in the inbox"
    );
    assert!(!views_of(&core, &x).contains(&View::Inbox));
}

#[test]
fn a_to_do_from_another_project_dropped_under_a_heading_goes_under_that_heading() {
    let (core, _) = core();
    let p = project(&core, "P");
    let h = heading(&core, &p, "H");
    let a = new_in(&core, "A", CreateTarget::Heading(h.clone()));
    let q = project(&core, "Q");
    let x = new_in(&core, "X", CreateTarget::Project(q.clone()));
    reorder(&core, &[&x], OrderList::Heading(h.clone()), None, Some(&a));
    let r = row(&core, &x);
    assert_eq!(
        (r.project_id.as_deref(), r.heading_id.as_deref()),
        (Some(p.as_str()), Some(h.as_str()))
    );
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Heading(h.clone()))),
        vec!["X", "A"]
    );
    assert!(project_titles(&core, &q).is_empty());
}

#[test]
fn a_to_do_under_a_heading_dropped_into_another_project_leaves_the_heading() {
    let (core, _) = core();
    let p = project(&core, "P");
    let h = heading(&core, &p, "H");
    let x = new_in(&core, "X", CreateTarget::Heading(h.clone()));
    let q = project(&core, "Q");
    let a = new_in(&core, "A", CreateTarget::Project(q.clone()));
    reorder(&core, &[&x], OrderList::Project(q.clone()), Some(&a), None);
    let r = row(&core, &x);
    assert_eq!(
        (r.project_id.as_deref(), r.heading_id),
        (Some(q.as_str()), None)
    );
    assert_eq!(project_titles(&core, &q), vec!["A", "X"]);
}

#[test]
fn a_to_do_dropped_into_an_area_belongs_to_the_area_with_no_project() {
    let (core, _) = core();
    let area_id = area(&core, "Home");
    let a = new_in(&core, "A", CreateTarget::Area(area_id.clone()));
    let p = project(&core, "P");
    let x = new_in(&core, "X", CreateTarget::Project(p.clone()));
    reorder(
        &core,
        &[&x],
        OrderList::Area(area_id.clone()),
        None,
        Some(&a),
    );
    let r = row(&core, &x);
    assert_eq!(
        (r.area_id.as_deref(), r.project_id),
        (Some(area_id.as_str()), None)
    );
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Area(area_id))),
        vec!["X", "A"]
    );
}

#[test]
fn a_project_to_do_dropped_into_the_inbox_moves_to_the_inbox() {
    let (core, _) = core();
    let p = project(&core, "P");
    let x = new_in(&core, "X", CreateTarget::Project(p.clone()));
    on(&core, &[&x], "2026-12-20");
    let i = inbox_todo(&core, "I");
    reorder(&core, &[&x], OrderList::Inbox, Some(&i), None);
    let r = row(&core, &x);
    assert_eq!(
        (r.project_id, r.when),
        (None, When::Inbox),
        "same as Move to Inbox: no list, no date"
    );
    assert_eq!(titles(&core, &ViewKey::System(View::Inbox)), vec!["I", "X"]);
}

#[test]
fn dropping_into_anytime_or_someday_sets_that_state() {
    let (core, _) = core();
    let x = inbox_todo(&core, "X");
    let y = inbox_todo(&core, "Y");
    let a = anytime(&core, "A");
    reorder(&core, &[&x], OrderList::AnytimeGroup(None), None, Some(&a));
    assert_eq!(row(&core, &x).when, When::Anytime);
    assert_eq!(
        titles(&core, &ViewKey::System(View::Anytime)),
        vec!["X", "A"]
    );
    reorder(&core, &[&y], OrderList::SomedayGroup(None), None, None);
    assert_eq!(row(&core, &y).when, When::Someday);
    assert_eq!(views_of(&core, &y), vec![View::Someday]);
}

#[test]
fn a_dated_to_do_dropped_into_anytime_loses_its_date() {
    let (core, _) = core();
    let x = anytime(&core, "X");
    on(&core, &[&x], "2026-12-25");
    reorder(&core, &[&x], OrderList::AnytimeGroup(None), None, None);
    assert_eq!(row(&core, &x).when, When::Anytime);
}

#[test]
fn a_today_to_do_dropped_into_anytime_stays_in_today() {
    // Things：今天的任务本来就在随时里，拖进随时不改日期。
    let (core, _) = core();
    let x = anytime(&core, "X");
    set_when(&core, &[&x], WhenInput::Today);
    reorder(&core, &[&x], OrderList::AnytimeGroup(None), None, None);
    assert!(views_of(&core, &x).contains(&View::Today));
}

#[test]
fn dropping_into_today_and_this_evening_sets_the_date() {
    let (core, _) = core();
    let t = anytime(&core, "T");
    set_when(&core, &[&t], WhenInput::Today);
    let x = inbox_todo(&core, "X");
    let y = anytime(&core, "Y");
    set_when(&core, &[&y], WhenInput::Someday);
    reorder(&core, &[&x], OrderList::Today, None, Some(&t));
    reorder(&core, &[&y], OrderList::Evening, None, None);
    assert_eq!(
        titles(&core, &ViewKey::System(View::Today)),
        vec!["X", "T", "Y"]
    );
    let evening = |id: &str| matches!(row(&core, id).when, When::On { evening: true, .. });
    assert!(!evening(&x));
    assert!(evening(&y));
    assert!(!views_of(&core, &x).contains(&View::Inbox));
}

#[test]
fn several_to_dos_from_different_lists_land_together_in_one_undo_step() {
    let (core, _) = core();
    let p = project(&core, "P");
    let a = new_in(&core, "A", CreateTarget::Project(p.clone()));
    let b = new_in(&core, "B", CreateTarget::Project(p.clone()));
    let x = inbox_todo(&core, "X");
    let q = project(&core, "Q");
    let y = new_in(&core, "Y", CreateTarget::Project(q.clone()));
    set_when(&core, &[&y], WhenInput::Today);
    reorder(
        &core,
        &[&x, &y],
        OrderList::Project(p.clone()),
        Some(&a),
        Some(&b),
    );
    assert_eq!(project_titles(&core, &p), vec!["A", "X", "Y", "B"]);
    assert!(
        views_of(&core, &y).contains(&View::Today),
        "moving into a project keeps the date, like Move"
    );

    undo(&core);
    assert_eq!(project_titles(&core, &p), vec!["A", "B"]);
    assert_eq!(row(&core, &x).when, When::Inbox);
    assert_eq!(row(&core, &y).project_id.as_deref(), Some(q.as_str()));
}

#[test]
fn a_project_cannot_be_dropped_into_the_inbox_or_a_project() {
    let (core, _) = core();
    let p = project(&core, "P");
    let q = project(&core, "Q");
    for list in [OrderList::Inbox, OrderList::Project(q.clone())] {
        let err = core
            .execute(Command::Reorder {
                ids: vec![p.clone()],
                list,
                after: None,
                before: None,
            })
            .unwrap_err();
        assert_eq!(err.code().as_str(), "invalid_argument");
    }
    move_to(&core, &[&p], ListTarget::NoList);
}
