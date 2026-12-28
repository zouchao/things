//! N34：「明天」（Things 的 Tomorrow：「everything scheduled for the next day」，文章 2803584）、
//! 任意一天的页（Errand 自己的扩展）和「笔记」页（也是 Errand 自己的）。
//! - 一天的页就是计划视图里那一天的行：同样的成员、同样的顺序、重复的预测行在真实行后面；
//!   不分组（Things 的 Tomorrow 是一张平的列表，项目名在行下面的灰字里）。
//! - 「明天」随日期走：午夜以后就是新的明天。
//! - 预测行不受计划视图的窗口（两个月）限制：再远的一天也有。
//! - 页面从明天开始：今天的日期就是「今天」，过去的日子没有页。

mod support;

use errand_core::quick_entry::UrlOutcome;
use errand_core::{
    Command, Core, CreateTarget, ListPage, ListQuery, NewTodo, OrderList, PageKey, RepeatMode,
    RepeatSpec, SectionKind, SystemEvent, View, ViewKey, WhenInput, WindowState,
};
use support::*;

fn page(core: &Core, key: PageKey, tag: Option<&str>) -> ListPage {
    core.list_page(&ListQuery {
        key,
        tags: tag.map(Into::into).into_iter().collect(),
        hide_later: false,
    })
    .unwrap()
}

fn on_day(core: &Core, d: &str) -> Vec<String> {
    names(&page(core, PageKey::On(d.into()), None))
}

fn tomorrow(core: &Core) -> Vec<String> {
    names(&page(core, PageKey::Tomorrow, None))
}

fn names(p: &ListPage) -> Vec<String> {
    p.rows().map(|r| r.title.clone()).collect()
}

fn note(core: &Core, title: &str, target: CreateTarget) -> String {
    run(
        core,
        Command::CreateNote(NewTodo {
            title: title.into(),
            target,
            ..NewTodo::default()
        }),
    )
    .created_id()
    .unwrap()
}

fn repeat(core: &Core, id: &str, rrule: &str, anchor: &str) {
    run(
        core,
        Command::SetRepeat {
            id: id.into(),
            spec: RepeatSpec {
                mode: RepeatMode::Schedule,
                rrule: rrule.into(),
                anchor: Some(anchor.into()),
                lead_days: None,
                reminder_time: None,
            },
        },
    );
}

fn tag(core: &Core, title: &str, items: &[&String]) -> String {
    let id = run(
        core,
        Command::CreateTag {
            title: title.into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    run(
        core,
        Command::SetTags {
            ids: ids(items),
            add: vec![id.clone()],
            remove: vec![],
        },
    );
    id
}

// MARK: 明天

#[test]
fn tomorrow_is_one_flat_list_of_what_upcoming_shows_under_that_day() {
    let (core, _) = core();
    let p = project(&core, "发布");
    let inside = new_in(&core, "项目里的", CreateTarget::Project(p.clone()));
    let loose = anytime(&core, "散的");
    let starts = project(&core, "明天开始的项目");
    let due = anytime(&core, "明天截止的随时项");
    let inbox_due = inbox_todo(&core, "明天截止的收件箱项");
    let memo = note(&core, "明天的笔记", CreateTarget::Upcoming);
    let later = anytime(&core, "后天的");
    let now = anytime(&core, "今天的");
    let someday = anytime(&core, "某天、明天截止");
    let dated_due = anytime(&core, "下周开始、明天截止");
    on(&core, &[&inside, &loose, &starts], "2026-12-19");
    on(&core, &[&later], "2026-12-20");
    on(&core, &[&dated_due], "2026-12-25");
    set_when(&core, &[&now], WhenInput::Today);
    set_when(&core, &[&someday], WhenInput::Someday);
    deadline(
        &core,
        &[&due, &inbox_due, &someday, &dated_due],
        "2026-12-19",
    );
    let _ = memo;
    let shown = page(&core, PageKey::Tomorrow, None);
    assert_eq!(shown.sections.len(), 1, "one flat list");
    assert_eq!(shown.sections[0].kind, SectionKind::Plain);
    assert_eq!(
        names(&shown),
        [
            "项目里的",
            "散的",
            "明天开始的项目",
            "明天截止的随时项",
            "明天截止的收件箱项",
            "明天的笔记",
        ]
    );
    // 行下面灰色的所属（Things 截图里 Tomorrow 每行下面的项目名）。
    let child = shown.rows().find(|r| r.id == inside).unwrap();
    assert_eq!(child.container_title.as_deref(), Some("发布"));

    // 和计划视图的那一组是同一批行。
    let upcoming = core.view(&ViewKey::System(View::Upcoming)).unwrap();
    let day = upcoming
        .sections
        .iter()
        .find(|s| s.kind == SectionKind::Day("2026-12-19".into()))
        .unwrap();
    assert_eq!(shown.sections[0].rows, day.rows);
}

#[test]
fn tomorrow_rolls_over_at_midnight() {
    let (core, clock) = core();
    let a = anytime(&core, "19 日的");
    let b = anytime(&core, "20 日的");
    on(&core, &[&a], "2026-12-19");
    on(&core, &[&b], "2026-12-20");
    assert_eq!(tomorrow(&core), ["19 日的"]);
    clock.set("2026-12-19");
    let seen = record(&core);
    core.notify_system_event(SystemEvent::Tick).unwrap();
    assert_eq!(tomorrow(&core), ["20 日的"]);
    assert_eq!(titles(&core, &ViewKey::System(View::Today)), ["19 日的"]);
    // 界面按「计划变了」重读明天：没有任何任务的午夜也要通知。
    assert!(seen
        .lock()
        .unwrap()
        .iter()
        .any(|c| c.views.contains(&View::Upcoming)));
}

#[test]
fn an_empty_day_still_has_its_plain_section() {
    let (core, _) = core();
    for key in [PageKey::Tomorrow, PageKey::On("2027-05-05".into())] {
        let p = page(&core, key, None);
        assert_eq!(p.sections.len(), 1, "the list creates at its end");
        assert_eq!(p.sections[0].kind, SectionKind::Plain);
        assert_eq!(p.rows().count(), 0);
    }
}

#[test]
fn items_ticked_off_stay_until_they_are_logged() {
    let (core, clock) = core();
    let a = anytime(&core, "提前做完了");
    on(&core, &[&a], "2026-12-20");
    complete(&core, &[&a]);
    assert_eq!(on_day(&core, "2026-12-20"), ["提前做完了"]);
    clock.set("2026-12-19");
    core.notify_system_event(SystemEvent::Tick).unwrap();
    assert!(on_day(&core, "2026-12-20").is_empty(), "logged at midnight");
}

#[test]
fn the_tag_filter_works_on_a_day() {
    let (core, _) = core();
    let a = anytime(&core, "办公室的");
    let b = anytime(&core, "家里的");
    let c = anytime(&core, "别的日子");
    on(&core, &[&a, &b], "2026-12-19");
    on(&core, &[&c], "2026-12-20");
    let office = tag(&core, "Office", &[&a]);
    let home = tag(&core, "Home", &[&c]);
    let all = page(&core, PageKey::Tomorrow, None);
    assert_eq!(
        all.tags,
        std::slice::from_ref(&office),
        "only this day's tags"
    );
    assert_eq!(
        names(&page(&core, PageKey::Tomorrow, Some(&office))),
        ["办公室的"]
    );
    let day = page(&core, PageKey::On("2026-12-20".into()), Some(&home));
    assert_eq!(names(&day), ["别的日子"]);
}

// MARK: 任意一天

#[test]
fn any_date_has_a_page_month_end_and_leap_day_included() {
    let (core, _) = core();
    for (title, d) in [
        ("年底", "2026-12-31"),
        ("元旦", "2027-01-01"),
        ("二月底", "2027-02-28"),
        ("三月初", "2027-03-01"),
        ("闰日", "2028-02-29"),
    ] {
        let id = anytime(&core, title);
        on(&core, &[&id], d);
        assert_eq!(on_day(&core, d), [title]);
    }
    let err = core
        .list_page(&ListQuery {
            key: PageKey::On("2027-02-29".into()),
            tags: Vec::new(),
            hide_later: false,
        })
        .unwrap_err();
    assert_eq!(err.code().as_str(), "invalid_argument", "no such day");
}

#[test]
fn forecasts_are_on_their_day_however_far_away() {
    let (core, _) = core();
    let monthly = anytime(&core, "月底对账");
    repeat(&core, &monthly, "FREQ=MONTHLY;BYMONTHDAY=-1", "2026-12-31");
    let leap = anytime(&core, "闰日纪念");
    repeat(
        &core,
        &leap,
        "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=29",
        "2028-02-29",
    );
    let real = anytime(&core, "真实的");
    on(&core, &[&real], "2026-12-31");
    let p = page(&core, PageKey::On("2026-12-31".into()), None);
    assert_eq!(names(&p), ["真实的", "月底对账"], "forecasts come last");
    let forecast = p.rows().last().unwrap();
    assert_eq!(forecast.id, format!("{monthly}@2026-12-31"));
    assert_eq!(on_day(&core, "2027-02-28"), ["月底对账"]);
    // 计划视图只预测到两个月后的月末；一天的页没有这个窗口。
    assert_eq!(on_day(&core, "2027-11-30"), ["月底对账"]);
    assert_eq!(on_day(&core, "2028-02-29"), ["月底对账", "闰日纪念"]);
    assert!(on_day(&core, "2027-11-29").is_empty());
}

#[test]
fn a_skipped_or_paused_occurrence_is_not_forecast() {
    let (core, _) = core();
    let daily = anytime(&core, "浇花");
    repeat(&core, &daily, "FREQ=DAILY", "2026-12-19");
    assert_eq!(tomorrow(&core), ["浇花"]);
    run(
        &core,
        Command::PauseRepeat {
            ids: vec![daily.clone()],
        },
    );
    assert!(tomorrow(&core).is_empty());
}

#[test]
fn there_is_nothing_on_today_or_past_days() {
    let (core, _) = core();
    let now = anytime(&core, "今天的");
    set_when(&core, &[&now], WhenInput::Today);
    let late = anytime(&core, "昨天开始的");
    on(&core, &[&late], "2026-12-17");
    // 这些都在「今天」里；界面和链接把今天的日期换成「今天」，见 `a_link_…`。
    assert!(on_day(&core, "2026-12-18").is_empty());
    assert!(on_day(&core, "2026-12-17").is_empty());
}

#[test]
fn creating_on_a_day_schedules_for_it() {
    let (core, _) = core();
    let id = new_in(&core, "跨年", CreateTarget::On("2026-12-31".into()));
    let memo = note(&core, "跨年笔记", CreateTarget::On("2026-12-31".into()));
    assert_eq!(on_day(&core, "2026-12-31"), ["跨年", "跨年笔记"]);
    assert_eq!(
        row(&core, &id).when,
        errand_core::When::On {
            date: "2026-12-31".into(),
            evening: false
        }
    );
    undo(&core);
    assert!(core.item(&memo).is_err(), "one undo step each");
    let err = core
        .execute(Command::Create(NewTodo {
            title: "x".into(),
            target: CreateTarget::On("2026-02-30".into()),
            ..NewTodo::default()
        }))
        .unwrap_err();
    assert_eq!(err.code().as_str(), "invalid_argument");
}

fn place(core: &Core, id: &str, day: &str, after: Option<&str>, before: Option<&str>) {
    run(
        core,
        Command::Reorder {
            ids: vec![id.into()],
            list: OrderList::On(day.into()),
            after: after.map(Into::into),
            before: before.map(Into::into),
        },
    );
}

/// Things 的 Tomorrow 里能拖动排序（发布说明 3.15.8「Improved drag & drop behavior in the Tomorrow list」）。
#[test]
fn a_day_can_be_put_in_order_and_upcoming_follows() {
    let (core, _) = core();
    let d = "2026-12-19";
    let make = |title: &str| new_in(&core, title, CreateTarget::On(d.into()));
    let (a, b, c) = (make("a"), make("b"), make("c"));
    let other = new_in(&core, "后天", CreateTarget::On("2026-12-20".into()));
    place(&core, &c, d, None, Some(&a));
    assert_eq!(tomorrow(&core), ["c", "a", "b"]);
    place(&core, &c, d, Some(&b), None);
    assert_eq!(tomorrow(&core), ["a", "b", "c"]);
    undo(&core);
    assert_eq!(tomorrow(&core), ["c", "a", "b"], "one undo step");
    let upcoming = core.view(&ViewKey::System(View::Upcoming)).unwrap();
    let day: Vec<_> = upcoming.sections[0].rows.iter().map(|r| &r.title).collect();
    assert_eq!(day, ["c", "a", "b"]);
    // 别的列表拖来的（和拖进今天一样）：改成这一天，就在放下的位置，一步撤销。
    set_when(&core, &[&other], WhenInput::Evening);
    place(&core, &other, d, Some(&c), Some(&a));
    assert_eq!(tomorrow(&core), ["c", "后天", "a", "b"]);
    assert_eq!(
        row(&core, &other).when,
        errand_core::When::On {
            date: d.into(),
            evening: false
        }
    );
    undo(&core);
    assert_eq!(tomorrow(&core), ["c", "a", "b"]);
    // 从计划里的另一天拖来的也一样。
    let later = new_in(&core, "下周", CreateTarget::On("2026-12-25".into()));
    place(&core, &later, d, None, Some(&c));
    assert_eq!(tomorrow(&core), ["下周", "c", "a", "b"]);
    assert_eq!(on_day(&core, "2026-12-25"), Vec::<String>::new());
    undo(&core);
    // 按截止日在这一天的行只排序，不改日期。
    let due = anytime(&core, "截止");
    deadline(&core, &[&due], d);
    place(&core, &due, d, None, Some(&c));
    assert_eq!(tomorrow(&core), ["截止", "c", "a", "b"]);
    assert_eq!(row(&core, &due).when, errand_core::When::Anytime);
}

#[test]
fn creating_below_the_selected_row_puts_it_there() {
    let (core, _) = core();
    let d = "2026-12-19";
    let a = new_in(&core, "a", CreateTarget::On(d.into()));
    new_in(&core, "b", CreateTarget::On(d.into()));
    run(
        &core,
        Command::Create(NewTodo {
            title: "新".into(),
            target: CreateTarget::On(d.into()),
            after: Some(a),
            ..NewTodo::default()
        }),
    );
    assert_eq!(tomorrow(&core), ["a", "新", "b"]);
}

// MARK: 链接和窗口恢复

fn show(core: &Core, id: &str) -> String {
    match core.open_url(&format!("errand://show?id={id}")).unwrap() {
        UrlOutcome::ShowView { view } => view,
        other => panic!("{other:?}"),
    }
}

#[test]
fn a_link_opens_tomorrow_a_day_or_the_notes() {
    let (core, clock) = core();
    assert_eq!(show(&core, "tomorrow"), "tomorrow");
    assert_eq!(show(&core, "notes"), "notes");
    assert_eq!(show(&core, "2027-01-01"), "day:2027-01-01");
    // 视图键的写法也认。
    assert_eq!(show(&core, "day:2027-01-01"), "day:2027-01-01");
    assert_eq!(
        core.open_url("errand://show?view=2027-01-01").unwrap(),
        UrlOutcome::ShowView {
            view: "day:2027-01-01".into()
        }
    );
    // 今天、明天的日期就是「今天」「明天」。
    assert_eq!(show(&core, "2026-12-18"), "today");
    assert_eq!(show(&core, "2026-12-19"), "tomorrow");
    clock.set("2026-12-31");
    assert_eq!(show(&core, "2027-01-01"), "tomorrow");
    clock.set("2027-01-01");
    assert_eq!(show(&core, "2027-01-01"), "today");
    // 过去的日子没有页：说明原因，不打开别的东西。
    let err = core.open_url("errand://show?id=2026-12-31").unwrap_err();
    assert_eq!(err.code().as_str(), "invalid_argument");
    assert!(err.to_string().contains("2026-12-31"), "{err}");
    for bad in ["2027-02-29", "day:nope"] {
        assert!(
            core.open_url(&format!("errand://show?id={bad}")).is_err(),
            "{bad}"
        );
    }
}

#[test]
fn a_window_on_a_day_comes_back_until_the_day_arrives() {
    let (core, clock) = core();
    let window = |view: &str| WindowState {
        view: view.into(),
        x: 1.0,
        y: 2.0,
        width: 800.0,
        height: 600.0,
        screen: None,
        sidebar_hidden: false,
        sidebar_width: 220.0,
    };
    core.save_window_layout(&[
        window("tomorrow"),
        window("notes"),
        window("day:2026-12-21"),
        window("day:2026-02-30"),
    ])
    .unwrap();
    let views = || -> Vec<String> {
        core.window_layout()
            .unwrap()
            .into_iter()
            .map(|w| w.view)
            .collect()
    };
    assert_eq!(views(), ["tomorrow", "notes", "day:2026-12-21", "today"]);
    // 前一天还是这一天的页（窗口停在这个日期上，不变成会往后走的「明天」）。
    clock.set("2026-12-20");
    assert_eq!(views()[2], "day:2026-12-21");
    // 到了这一天，它的任务都在「今天」里；过了也是。
    clock.set("2026-12-21");
    assert_eq!(views()[2], "today");
    clock.set("2026-12-30");
    assert_eq!(views()[2], "today");
}

// MARK: 快速查找里输入日期

fn go_to(core: &Core, text: &str) -> Option<(String, String)> {
    core.day_page(text, false).unwrap().map(|p| (p.day, p.view))
}

#[test]
fn typing_a_date_offers_its_page() {
    // 今天 2026-12-18（周五）。
    let (core, _) = core();
    for (text, day) in [
        ("12/31", "2026-12-31"),
        ("12-31", "2026-12-31"),
        ("2027-01-08", "2027-01-08"),
        ("jan 1", "2027-01-01"),
        ("1月1日", "2027-01-01"),
        ("周三", "2026-12-23"),
        ("next friday", "2026-12-25"),
        ("下周五", "2026-12-25"),
        ("friday", "2026-12-25"),
        ("fri", "2026-12-25"),
        ("in 3 days", "2026-12-21"),
        ("3天后", "2026-12-21"),
        ("3d", "2026-12-21"),
        ("后天", "2026-12-20"),
        ("feb 29 2028", "2028-02-29"),
        // 没写年份、今年的已经过了：明年的（和 When 输入框一样）。
        ("12/1", "2027-12-01"),
    ] {
        assert_eq!(
            go_to(&core, text),
            Some((day.into(), format!("day:{day}"))),
            "{text}"
        );
    }
    // 今天、明天的日期开的是「今天」「明天」。
    assert_eq!(
        go_to(&core, "12/18"),
        Some(("2026-12-18".into(), "today".into()))
    );
    assert_eq!(
        go_to(&core, "明天"),
        Some(("2026-12-19".into(), "tomorrow".into()))
    );
    // 区域设置里日在月前。
    assert_eq!(
        core.day_page("3/10", true).unwrap().unwrap().day,
        "2027-10-03"
    );
}

#[test]
fn ordinary_searches_do_not_offer_a_date() {
    let (core, _) = core();
    for text in [
        "",
        " ",
        "t",
        "to",
        "we",
        "m",
        "1",
        "12",
        "2027",
        "3pm",
        "8:30",
        "fri 3pm",
        "in",
        "next",
        "march",
        "someday",
        "anytime",
        "某天",
        "随时",
        "report",
        "周报",
        "2026-12-01",
        "周",
        "天",
    ] {
        assert_eq!(go_to(&core, text), None, "{text:?}");
    }
}

// MARK: 笔记

#[test]
fn the_notes_page_lists_every_active_note_by_container() {
    let (core, _) = core();
    let home = area(&core, "家");
    let p = project(&core, "搬家");
    let h = heading(&core, &p, "证件");
    let work = area(&core, "工作");
    let sleepy = project(&core, "以后再说");
    set_when(&core, &[&sleepy], WhenInput::Someday);
    note(&core, "领域里的", CreateTarget::Area(work.clone()));
    note(&core, "分组里的", CreateTarget::Heading(h.clone()));
    note(&core, "收件箱里的", CreateTarget::Inbox);
    note(&core, "项目里的", CreateTarget::Project(p.clone()));
    note(&core, "以后的", CreateTarget::On("2027-03-01".into()));
    note(&core, "某天的", CreateTarget::Someday);
    note(&core, "休眠项目里的", CreateTarget::Project(sleepy.clone()));
    note(&core, "今天的", CreateTarget::Today);
    let gone = note(&core, "扔掉的", CreateTarget::Anytime);
    delete(&core, &[&gone]);
    new_in(&core, "不是笔记", CreateTarget::Area(home));
    let shape: Vec<(SectionKind, Vec<String>)> = page(&core, PageKey::Notes, None)
        .sections
        .into_iter()
        .map(|s| (s.kind, s.rows.into_iter().map(|r| r.title).collect()))
        .collect();
    let group = |kind, id: &String, title: &str| SectionKind::Container {
        kind,
        id: id.clone(),
        title: title.into(),
        evening: false,
    };
    use errand_core::ContainerKind::{Area, Project};
    let s = |v: &[&str]| v.iter().map(|x| x.to_string()).collect::<Vec<_>>();
    assert_eq!(
        shape,
        [
            (
                SectionKind::Plain,
                s(&["收件箱里的", "以后的", "某天的", "今天的"])
            ),
            (group(Project, &p, "搬家"), s(&["分组里的", "项目里的"])),
            (group(Project, &sleepy, "以后再说"), s(&["休眠项目里的"])),
            (group(Area, &work, "工作"), s(&["领域里的"])),
        ]
    );
}

#[test]
fn notes_put_away_with_their_project_or_heading_are_not_on_the_notes_page() {
    let (core, _) = core();
    let closed = project(&core, "做完的项目");
    note(&core, "随项目收起", CreateTarget::Project(closed.clone()));
    let open = project(&core, "还在做");
    let h = heading(&core, &open, "归档的分组");
    note(&core, "随分组收起", CreateTarget::Heading(h.clone()));
    let trashed = project(&core, "扔掉的项目");
    note(
        &core,
        "随项目进垃圾箱",
        CreateTarget::Project(trashed.clone()),
    );
    let template = project(&core, "每周复盘");
    note(&core, "模板里的", CreateTarget::Project(template.clone()));
    repeat(&core, &template, "FREQ=WEEKLY", "2027-06-01");
    note(&core, "留着的", CreateTarget::Project(open));
    complete(&core, &[&closed]);
    run(
        &core,
        Command::ArchiveHeading {
            id: h,
            remaining: None,
        },
    );
    delete(&core, &[&trashed]);
    assert_eq!(names(&page(&core, PageKey::Notes, None)), ["留着的"]);
}

#[test]
fn the_notes_page_has_a_tag_filter_that_drops_empty_groups() {
    let (core, _) = core();
    let a = area(&core, "家");
    let n = note(&core, "有标签", CreateTarget::Inbox);
    note(&core, "没标签", CreateTarget::Area(a));
    let t = tag(&core, "参考", &[&n]);
    let all = page(&core, PageKey::Notes, None);
    assert_eq!(all.tags, std::slice::from_ref(&t));
    assert_eq!(all.sections.len(), 2);
    let only = page(&core, PageKey::Notes, Some(&t));
    assert_eq!(names(&only), ["有标签"]);
    assert_eq!(only.sections.len(), 1);
}
