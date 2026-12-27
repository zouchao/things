//! 视图推导（requirements.md §2.2、design.md §4.1）：决策表逐行一个用例，表驱动。
//! 每个用例都走真实命令建数据、真实查询看结果，D = 2026-12-18。

mod support;

use errand_core::{
    Command, CreateTarget, ItemStatus, ListKey, ListTarget, SectionKind, View, ViewKey, WhenInput,
};
use support::*;

use View::*;

/// When 的取值。
#[derive(Clone, Copy)]
enum W {
    Unfiled,
    Anytime,
    Someday,
    Today,
    Past,
    Future,
}

/// Deadline 的取值。
#[derive(Clone, Copy)]
enum Dl {
    None,
    Past,
    Today,
    Future,
}

fn build(core: &errand_core::Core, when: W, dl: Dl) -> String {
    let id = match when {
        W::Unfiled => inbox_todo(core, "t"),
        _ => anytime(core, "t"),
    };
    match when {
        W::Someday => set_when(core, &[&id], WhenInput::Someday),
        W::Today => set_when(core, &[&id], WhenInput::Today),
        W::Past => on(core, &[&id], "2026-12-10"),
        W::Future => on(core, &[&id], "2026-12-21"),
        W::Unfiled | W::Anytime => {}
    }
    let d = match dl {
        Dl::None => None,
        Dl::Past => Some("2026-12-15"),
        Dl::Today => Some(D),
        Dl::Future => Some("2026-12-25"),
    };
    if let Some(d) = d {
        deadline(core, &[&id], d);
    }
    id
}

/// §2.2 决策表：(行名, When, Deadline, 期望的系统视图)。
#[test]
fn decision_table_rows() {
    let table: &[(&str, W, Dl, &[View])] = &[
        (
            "row1 unfiled, no deadline -> inbox",
            W::Unfiled,
            Dl::None,
            &[Inbox],
        ),
        (
            "row2 anytime, no deadline -> anytime",
            W::Anytime,
            Dl::None,
            &[Anytime],
        ),
        (
            "row3 anytime, deadline > D -> anytime + upcoming",
            W::Anytime,
            Dl::Future,
            &[Upcoming, Anytime],
        ),
        (
            "row4 start = D, no deadline -> today + anytime",
            W::Today,
            Dl::None,
            &[Today, Anytime],
        ),
        (
            "row4 start < D, deadline in past -> today + anytime",
            W::Past,
            Dl::Past,
            &[Today, Anytime],
        ),
        (
            "row4 start = D, deadline > D -> today + anytime",
            W::Today,
            Dl::Future,
            &[Today, Anytime],
        ),
        (
            "row5 start > D, no deadline -> upcoming",
            W::Future,
            Dl::None,
            &[Upcoming],
        ),
        (
            "row5 start > D, deadline > D -> upcoming",
            W::Future,
            Dl::Future,
            &[Upcoming],
        ),
        (
            "row6 anytime, deadline = D -> today + anytime",
            W::Anytime,
            Dl::Today,
            &[Today, Anytime],
        ),
        (
            "row6 anytime, deadline < D -> today + anytime",
            W::Anytime,
            Dl::Past,
            &[Today, Anytime],
        ),
        (
            "row7 someday, no deadline -> someday",
            W::Someday,
            Dl::None,
            &[Someday],
        ),
        (
            "row7 someday, deadline > D -> someday",
            W::Someday,
            Dl::Future,
            &[Someday],
        ),
        (
            "row8 start > D, deadline = D -> today only",
            W::Future,
            Dl::Today,
            &[Today],
        ),
        (
            "row8 start > D, deadline < D -> today only",
            W::Future,
            Dl::Past,
            &[Today],
        ),
        (
            "row8 someday, deadline <= D -> today only",
            W::Someday,
            Dl::Today,
            &[Today],
        ),
    ];
    for (name, when, dl, expected) in table {
        let (core, _) = core();
        let id = build(&core, *when, *dl);
        assert_eq!(views_of(&core, &id), expected.to_vec(), "{name}");
        for v in *expected {
            assert_eq!(occurrences(&core, *v, &id), 1, "{name}: one row in {v:?}");
        }
    }
}

#[test]
fn row1_filing_into_an_area_or_project_without_a_date_makes_it_anytime() {
    let (core, _) = core();
    let a = area(&core, "家");
    let p = project(&core, "装修");
    let x = inbox_todo(&core, "x");
    let y = inbox_todo(&core, "y");
    move_to(&core, &[&x], ListTarget::Area(a.clone()));
    move_to(&core, &[&y], ListTarget::Project(p.clone()));
    assert_eq!(views_of(&core, &x), vec![Anytime]);
    assert_eq!(views_of(&core, &y), vec![Anytime]);
    assert_eq!(titles(&core, &ViewKey::List(ListKey::Area(a))), vec!["x"]);
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Project(p))),
        vec!["y"]
    );
}

#[test]
fn row3_upcoming_groups_an_anytime_deadline_by_its_deadline_with_flag() {
    let (core, _) = core();
    let id = build(&core, W::Anytime, Dl::Future);
    let upcoming = core.view(&ViewKey::System(Upcoming)).unwrap();
    let section = upcoming
        .sections
        .iter()
        .find(|s| s.rows.iter().any(|r| r.id == id))
        .unwrap();
    assert_eq!(section.kind, SectionKind::Day("2026-12-25".into()));
    let r = &section.rows[0];
    assert_eq!(r.deadline.as_deref(), Some("2026-12-25"), "deadline flag");
    assert!(!r.overdue);
}

#[test]
fn row4_only_a_past_deadline_is_overdue() {
    let (core, _) = core();
    let due_today = build(&core, W::Today, Dl::Today);
    let past = build(&core, W::Today, Dl::Past);
    assert!(!row(&core, &due_today).overdue, "due today is not overdue");
    assert!(row(&core, &past).overdue);
    assert_eq!(occurrences(&core, Today, &past), 1, "today shows one row");
}

#[test]
fn row5_future_start_groups_by_start_date_and_shows_once() {
    let (core, _) = core();
    let id = build(&core, W::Future, Dl::Future);
    let upcoming = core.view(&ViewKey::System(Upcoming)).unwrap();
    let hits: Vec<_> = upcoming
        .sections
        .iter()
        .filter(|s| s.rows.iter().any(|r| r.id == id))
        .map(|s| s.kind.clone())
        .collect();
    assert_eq!(hits, vec![SectionKind::Day("2026-12-21".into())]);
}

#[test]
fn row6_due_does_not_rewrite_the_original_when() {
    let (core, _) = core();
    let id = build(&core, W::Anytime, Dl::Today);
    assert_eq!(row(&core, &id).when, errand_core::When::Anytime);
}

#[test]
fn row8_due_overrides_dormancy_and_removing_the_deadline_restores_it() {
    let (core, _) = core();
    let id = build(&core, W::Future, Dl::Today);
    assert_eq!(views_of(&core, &id), vec![Today]);
    run(
        &core,
        Command::ClearDeadline {
            ids: vec![id.clone()],
        },
    );
    assert_eq!(views_of(&core, &id), vec![Upcoming], "back to its own When");
    let someday = build(&core, W::Someday, Dl::Today);
    run(
        &core,
        Command::ClearDeadline {
            ids: vec![someday.clone()],
        },
    );
    assert_eq!(views_of(&core, &someday), vec![Someday]);
}

#[test]
fn a_deadline_on_an_inbox_item_keeps_it_in_the_inbox_like_things() {
    // Things：只有移进列表或排了日期才离开收件箱（文章 4001304）；收件箱里可以有带截止日的项（3.15.9 发布说明）。
    let (core, _) = core();
    let id = inbox_todo(&core, "x");
    deadline(&core, &[&id], "2026-12-25");
    assert_eq!(row(&core, &id).when, errand_core::When::Inbox);
    assert_eq!(views_of(&core, &id), vec![Inbox, Upcoming]);
    deadline(&core, &[&id], D);
    assert_eq!(views_of(&core, &id), vec![Inbox, Today], "due: Today too");
    run(
        &core,
        Command::ClearDeadline {
            ids: vec![id.clone()],
        },
    );
    assert_eq!(views_of(&core, &id), vec![Inbox]);
}

#[test]
fn boundary_clearing_the_schedule_goes_to_anytime_not_the_inbox() {
    let (core, _) = core();
    let id = inbox_todo(&core, "x");
    on(&core, &[&id], "2026-12-21");
    set_when(&core, &[&id], WhenInput::Anytime);
    assert_eq!(views_of(&core, &id), vec![Anytime]);
}

#[test]
fn boundary_start_after_deadline_keeps_both_values() {
    let (core, _) = core();
    let id = anytime(&core, "x");
    deadline(&core, &[&id], "2026-12-20");
    on(&core, &[&id], "2026-12-22");
    let r = row(&core, &id);
    assert_eq!(r.deadline.as_deref(), Some("2026-12-20"));
    assert!(matches!(r.when, errand_core::When::On { ref date, .. } if date == "2026-12-22"));
}

#[test]
fn boundary_evening_groups_only_on_its_own_day() {
    let (core, clock) = core();
    let id = anytime(&core, "x");
    set_when(&core, &[&id], WhenInput::Evening);
    let today = core.view(&ViewKey::System(Today)).unwrap();
    assert_eq!(today.sections.last().unwrap().kind, SectionKind::Evening);
    assert_eq!(today.sections.last().unwrap().rows[0].id, id);
    clock.set("2026-12-19");
    let today = core.view(&ViewKey::System(Today)).unwrap();
    assert_eq!(today.sections.len(), 1, "no evening group the next day");
    assert_eq!(today.sections[0].kind, SectionKind::Plain);
    assert_eq!(today.sections[0].rows[0].id, id);
}

/// 休眠项目（开始日在未来或某天）：侧栏隐藏；未独立排期的子项跟着休眠；
/// 子项独立到期或开始日已到仍进今天。
#[test]
fn dormant_project_children_follow_it_unless_scheduled_or_due() {
    let (core, _) = core();
    let p = project(&core, "以后的项目");
    let plain = new_in(&core, "跟随", CreateTarget::Project(p.clone()));
    let due = new_in(&core, "到期", CreateTarget::Project(p.clone()));
    let started = new_in(&core, "已开始", CreateTarget::Project(p.clone()));
    deadline(&core, &[&due], D);
    set_when(&core, &[&started], WhenInput::Today);
    on(&core, &[&p], "2026-12-25");

    assert_eq!(
        views_of(&core, &plain),
        Vec::<View>::new(),
        "follows dormancy"
    );
    assert_eq!(views_of(&core, &due), vec![Today], "own deadline still due");
    assert_eq!(views_of(&core, &started), vec![Today, Anytime]);
    assert!(
        !core.sidebar().unwrap().projects.iter().any(|x| x.id == p),
        "dormant project hidden from the sidebar"
    );
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Project(p.clone()))).len(),
        3,
        "the project list still shows all its to-dos"
    );

    set_when(&core, &[&p], WhenInput::Someday);
    assert!(
        views_of(&core, &plain).is_empty(),
        "someday project is dormant too"
    );
    set_when(&core, &[&p], WhenInput::Anytime);
    assert_eq!(
        views_of(&core, &plain),
        vec![Anytime],
        "wakes with the project"
    );
}

#[test]
fn project_reaching_its_start_day_enters_today_without_dating_children() {
    let (core, clock) = core();
    let p = project(&core, "下周开工");
    let child = new_in(&core, "子项", CreateTarget::Project(p.clone()));
    on(&core, &[&p], "2026-12-21");
    clock.set("2026-12-21");
    assert_eq!(views_of(&core, &p), vec![Today, Anytime]);
    assert_eq!(views_of(&core, &child), vec![Anytime]);
    assert_eq!(row(&core, &child).when, errand_core::When::Anytime);
}

#[test]
fn closed_or_trashed_project_contributes_no_active_children() {
    let (core, _) = core();
    let p = project(&core, "完成的项目");
    let child = new_in(&core, "子项", CreateTarget::Project(p.clone()));
    complete(&core, &[&p]);
    assert!(
        !views_of(&core, &child).contains(&Anytime),
        "closed project hides its open children from active lists"
    );
    let q = project(&core, "回收的项目");
    let c2 = new_in(&core, "子项2", CreateTarget::Project(q.clone()));
    delete(&core, &[&q]);
    assert_eq!(views_of(&core, &c2), Vec::<View>::new());
    assert_eq!(views_of(&core, &q), vec![Trash]);
}

#[test]
fn priority_trash_then_logbook_then_table() {
    let (core, _) = core();
    let id = build(&core, W::Today, Dl::Past);
    complete(&core, &[&id]);
    run(&core, Command::LogCompleted);
    assert_eq!(views_of(&core, &id), vec![Logbook]);
    delete(&core, &[&id]);
    assert_eq!(views_of(&core, &id), vec![Trash], "trash wins over logbook");
}

#[test]
fn upcoming_shows_only_days_and_months_that_have_items() {
    let (core, _) = core();
    let near = anytime(&core, "近");
    let week = anytime(&core, "第七天");
    let far = anytime(&core, "远");
    on(&core, &[&near], "2026-12-21");
    on(&core, &[&week], "2026-12-25");
    on(&core, &[&far], "2027-03-09");
    let kinds: Vec<SectionKind> = core
        .view(&ViewKey::System(Upcoming))
        .unwrap()
        .sections
        .into_iter()
        .map(|s| s.kind)
        .collect();
    assert_eq!(
        kinds,
        vec![
            SectionKind::Day("2026-12-21".into()),
            SectionKind::Day("2026-12-25".into()),
            SectionKind::Month("2027-03-01".into()),
        ],
        "day 7 is still daily, day 8 starts the months; days and months without items are not shown (Things)"
    );
}

#[test]
fn upcoming_is_empty_without_items() {
    let (core, _) = core();
    let sections = core.view(&ViewKey::System(Upcoming)).unwrap().sections;
    assert!(sections.is_empty(), "{sections:?}");
}

#[test]
fn todays_count_only_counts_open_items() {
    let (core, _) = core();
    let a = anytime(&core, "a");
    let b = anytime(&core, "b");
    set_when(&core, &[&a, &b], WhenInput::Today);
    complete(&core, &[&a]);
    let count = core
        .sidebar()
        .unwrap()
        .counts
        .into_iter()
        .find(|(v, _)| *v == Today)
        .unwrap()
        .1;
    assert_eq!(count, 1);
    assert_eq!(
        occurrences(&core, Today, &a),
        1,
        "closed item stays visible today"
    );
    assert_eq!(row(&core, &a).status, ItemStatus::Completed);
}

/// H2：侧边栏今天的红色数字 = 今天里截止日期是今天或已过期、还没完成的任务（Things）。
#[test]
fn sidebar_counts_today_items_due_today_or_overdue() {
    let (core, clock) = core();
    let due_today = build(&core, W::Today, Dl::Today);
    let overdue = build(&core, W::Anytime, Dl::Past);
    let _later = build(&core, W::Today, Dl::Future);
    let _plain = build(&core, W::Today, Dl::None);
    let _not_today = build(&core, W::Anytime, Dl::Future);
    let done = build(&core, W::Today, Dl::Today);
    complete(&core, &[&done]);
    let sidebar = core.sidebar().unwrap();
    let today = sidebar.counts.iter().find(|(v, _)| *v == Today).unwrap().1;
    assert_eq!(today, 4, "due today, overdue, later deadline, plain");
    assert_eq!(
        sidebar.today_due, 2,
        "only the open ones due today or overdue"
    );
    assert!(occurrences(&core, Today, &due_today) == 1 && occurrences(&core, Today, &overdue) == 1);
    // 第二天：截止日期是 12-25 的还没到，不算
    clock.set("2026-12-19");
    assert_eq!(core.sidebar().unwrap().today_due, 2);
    clock.set("2026-12-25");
    assert_eq!(
        core.sidebar().unwrap().today_due,
        4,
        "both 12-25 deadlines are due; the anytime one enters Today"
    );
}

/// N36：今天的两个数字也数今天里的项目（Things：「The badge on the app icon only takes into account
/// to-dos and projects」）；项目里没有排到今天的任务不算。
#[test]
fn sidebar_counts_the_projects_in_today() {
    let (core, clock) = core();
    let p = project(&core, "搬家");
    new_in(&core, "打包", CreateTarget::Project(p.clone()));
    on(&core, &[&p], "2026-12-18");
    let today = |core: &errand_core::Core| {
        let s = core.sidebar().unwrap();
        let n = s.counts.iter().find(|(v, _)| *v == Today).unwrap().1;
        (n, s.today_due)
    };
    assert_eq!(today(&core), (1, 0), "the project row, not its child");
    deadline(&core, &[&p], "2026-12-19");
    assert_eq!(today(&core), (1, 0));
    clock.set("2026-12-19");
    assert_eq!(today(&core), (1, 1), "the project itself is due");
    complete(&core, &[&p]);
    assert_eq!(today(&core), (0, 0), "closed projects no longer count");
}

/// N36：收件箱里到期或已过期的未完成任务数（Things 收件箱的红色数字）。这些任务同时在今天里，
/// 所以它也是收件箱和今天的交集：「今天 + 收件箱」的角标减掉它，同一项不数两遍。
#[test]
fn sidebar_counts_inbox_items_due_today_or_overdue() {
    let (core, clock) = core();
    let due = build(&core, W::Unfiled, Dl::Today);
    let _overdue = build(&core, W::Unfiled, Dl::Past);
    let _later = build(&core, W::Unfiled, Dl::Future);
    let _plain = build(&core, W::Unfiled, Dl::None);
    let _elsewhere = build(&core, W::Anytime, Dl::Today);
    assert_eq!(core.sidebar().unwrap().inbox_due, 2);
    complete(&core, &[&due]);
    assert_eq!(core.sidebar().unwrap().inbox_due, 1);
    clock.set("2026-12-25");
    assert_eq!(core.sidebar().unwrap().inbox_due, 2);
}

/// H2：项目作为一行出现（某天里休眠的项目）时带上进度，和侧边栏的进度环同一个口径：
/// 不含已取消、回收的任务；任务行的这两个数是 0。
#[test]
fn project_rows_carry_their_progress() {
    let (core, _) = core();
    let p = project(&core, "以后的项目");
    let a = new_in(&core, "a", CreateTarget::Project(p.clone()));
    let b = new_in(&core, "b", CreateTarget::Project(p.clone()));
    let c = new_in(&core, "c", CreateTarget::Project(p.clone()));
    let _d = new_in(&core, "d", CreateTarget::Project(p.clone()));
    let e = new_in(&core, "e", CreateTarget::Project(p.clone()));
    complete(&core, &[&a]);
    cancel(&core, &[&b]);
    run(
        &core,
        Command::Delete {
            ids: vec![e.clone()],
        },
    );
    set_when(&core, &[&p], WhenInput::Someday);
    let rows = core.view(&ViewKey::System(Someday)).unwrap();
    let row = rows
        .rows()
        .find(|r| r.id == p)
        .expect("dormant project row in Someday");
    assert_eq!(
        (row.project_completed, row.project_open),
        (1, 2),
        "c and d open, a done; b canceled, e trashed"
    );
    let task = core.item(&c).unwrap();
    assert_eq!((task.project_completed, task.project_open), (0, 0));
}

#[test]
fn project_view_groups_by_heading_in_heading_order() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let h1 = heading(&core, &p, "打包");
    let h2 = heading(&core, &p, "清洁");
    new_in(&core, "零散", CreateTarget::Project(p.clone()));
    new_in(&core, "装箱", CreateTarget::Heading(h1.clone()));
    new_in(&core, "擦窗", CreateTarget::Heading(h2.clone()));
    let result = core.view(&ViewKey::List(ListKey::Project(p))).unwrap();
    let shape: Vec<(SectionKind, Vec<String>)> = result
        .sections
        .into_iter()
        .map(|s| (s.kind, s.rows.into_iter().map(|r| r.title).collect()))
        .collect();
    assert_eq!(
        shape,
        vec![
            (SectionKind::Plain, vec!["零散".into()]),
            (
                SectionKind::Heading {
                    id: h1.clone(),
                    title: "打包".into()
                },
                vec!["装箱".into()]
            ),
            (
                SectionKind::Heading {
                    id: h2.clone(),
                    title: "清洁".into()
                },
                vec!["擦窗".into()]
            ),
        ]
    );
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Heading(h1))),
        vec!["装箱"]
    );
}

#[test]
fn unknown_list_is_not_found() {
    let (core, _) = core();
    let err = core
        .view(&ViewKey::List(ListKey::Project("nope".into())))
        .unwrap_err();
    assert_eq!(err.code().as_str(), "not_found");
}

/// 聚合视图（今天、随时等）在行尾显示所属项目或领域的名字（B3 契约的 `containerTitle`）。
#[test]
fn rows_carry_their_container_title() {
    let (core, _) = core();
    let a = area(&core, "家");
    let p = project(&core, "装修");
    let in_project = new_in(&core, "买油漆", CreateTarget::Project(p));
    let in_area = new_in(&core, "交水费", CreateTarget::Area(a));
    let loose = anytime(&core, "散件");
    assert_eq!(
        row(&core, &in_project).container_title.as_deref(),
        Some("装修")
    );
    assert_eq!(row(&core, &in_area).container_title.as_deref(), Some("家"));
    assert_eq!(row(&core, &loose).container_title, None);
}
