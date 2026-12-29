//! N17：「有截止日期」列表（Things 的 Deadlines，docs/things-reference/deadlines-list-mac-user.png；
//! 文章 2803579「Deadlines shows all items with a deadline, in chronological order」，发布说明「all your
//! upcoming (or passed!) deadlines」）。
//! - 全部带截止日的任务和项目，按截止日；同一天按容器顺序。
//! - 分组：已过期（一组）→ 今天、之后 7 天逐日 → 之后 12 个月内按月 → 再往后按年。没有行的组不要。
//! - 成员和全应用标签页一样：入了日志的、垃圾箱里的、重复模板（发布说明：模板出现在 Deadlines 列表是
//!   bug）和预测行都不算；某天的、某天项目里的、开始日在以后的都算（截止日不看 When）。
//! - 列表页照样有标签筛选（截图顶部的 All / Podcast / Video）。

mod support;

use errand_core::{
    Command, CreateTarget, ItemKind, ListQuery, PageKey, RepeatMode, RepeatSpec, Section,
    SectionKind, WhenInput,
};
use support::*;

fn shape(sections: &[Section]) -> Vec<(SectionKind, Vec<String>)> {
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

fn strings(v: &[&str]) -> Vec<String> {
    v.iter().map(|s| s.to_string()).collect()
}

fn list(core: &errand_core::Core) -> Vec<(SectionKind, Vec<String>)> {
    shape(&core.deadlines().unwrap().sections)
}

fn day(d: &str) -> SectionKind {
    SectionKind::Day(d.into())
}

#[test]
fn groups_by_deadline_overdue_first_then_days_months_and_years() {
    // 今天 2026-12-18（周五）。
    let (core, _) = core();
    let make = |title: &str, due: &str| {
        let id = anytime(&core, title);
        deadline(&core, &[&id], due);
        id
    };
    make("下一年以后", "2028-02-01");
    make("三月", "2027-03-09");
    make("第七天", "2026-12-25");
    make("第八天", "2026-12-26");
    make("明天", "2026-12-19");
    make("今天", "2026-12-18");
    make("上周", "2026-12-11");
    make("昨天", "2026-12-17");
    make("十二个月内", "2027-11-30");
    make("十二个月后", "2027-12-01");
    assert_eq!(
        list(&core),
        vec![
            (SectionKind::Overdue, strings(&["上周", "昨天"])),
            (day("2026-12-18"), strings(&["今天"])),
            (day("2026-12-19"), strings(&["明天"])),
            (day("2026-12-25"), strings(&["第七天"])),
            (
                SectionKind::Month("2026-12-01".into()),
                strings(&["第八天"])
            ),
            (SectionKind::Month("2027-03-01".into()), strings(&["三月"])),
            (
                SectionKind::Month("2027-11-01".into()),
                strings(&["十二个月内"])
            ),
            (
                SectionKind::Year("2027-01-01".into()),
                strings(&["十二个月后"])
            ),
            (
                SectionKind::Year("2028-01-01".into()),
                strings(&["下一年以后"])
            ),
        ]
    );
}

#[test]
fn one_day_keeps_the_usual_order_and_items_without_deadlines_stay_out() {
    let (core, _) = core();
    let a = anytime(&core, "a");
    let b = anytime(&core, "b");
    let c = anytime(&core, "c");
    anytime(&core, "no deadline");
    deadline(&core, &[&c, &a], "2026-12-20");
    deadline(&core, &[&b], "2026-12-19");
    assert_eq!(
        list(&core),
        vec![
            (day("2026-12-19"), strings(&["b"])),
            (day("2026-12-20"), strings(&["a", "c"])),
        ]
    );
    // 手动排序（随时里把 c 拖到 a 前面）也改这里同一天里的顺序。
    run(
        &core,
        Command::Reorder {
            ids: vec![c.clone()],
            list: errand_core::OrderList::Anytime,
            after: None,
            before: Some(a.clone()),
        },
    );
    assert_eq!(list(&core)[1].1, strings(&["c", "a"]));
}

#[test]
fn projects_inbox_someday_and_later_items_are_included() {
    let (core, _) = core();
    let p = project(&core, "发布");
    let inside = new_in(&core, "项目里的任务", CreateTarget::Project(p.clone()));
    let inbox = inbox_todo(&core, "收件箱");
    let idea = anytime(&core, "某天");
    set_when(&core, &[&idea], WhenInput::Someday);
    let later = anytime(&core, "以后开始");
    on(&core, &[&later], "2027-01-10");
    // 某天的项目里的任务：休眠，但截止日还是截止日。
    let sleepy = project(&core, "休眠项目");
    set_when(&core, &[&sleepy], WhenInput::Someday);
    let asleep = new_in(&core, "休眠项目里的", CreateTarget::Project(sleepy.clone()));
    deadline(
        &core,
        &[&p, &inside, &inbox, &idea, &later, &asleep],
        "2026-12-21",
    );
    let rows: Vec<_> = core.deadlines().unwrap().rows().cloned().collect();
    let mut titles: Vec<_> = rows.iter().map(|r| r.title.clone()).collect();
    titles.sort();
    let mut want = strings(&[
        "发布",
        "项目里的任务",
        "收件箱",
        "某天",
        "以后开始",
        "休眠项目里的",
    ]);
    want.sort();
    assert_eq!(titles, want);
    let project_row = rows.iter().find(|r| r.id == p).unwrap();
    assert_eq!(project_row.kind, ItemKind::Project);
    // 行下面灰色的所属（截图的「SWM」「Things: 搞定」）：项目里的任务带项目名。
    let child = rows.iter().find(|r| r.id == inside).unwrap();
    assert_eq!(child.container_title.as_deref(), Some("发布"));
}

#[test]
fn logged_trashed_templates_and_forecasts_are_left_out() {
    let (core, clock) = core();
    let done = anytime(&core, "已完成");
    let gone = anytime(&core, "已删除");
    let p = project(&core, "删掉的项目");
    let child = new_in(&core, "删掉的项目里的", CreateTarget::Project(p.clone()));
    let template = anytime(&core, "每周");
    let ticked = anytime(&core, "刚勾掉");
    deadline(
        &core,
        &[&done, &gone, &p, &child, &template, &ticked],
        "2026-12-21",
    );
    run(
        &core,
        Command::SetRepeat {
            id: template.clone(),
            spec: RepeatSpec {
                mode: RepeatMode::Schedule,
                rrule: "FREQ=WEEKLY".into(),
                anchor: Some("2026-12-28".into()),
                lead_days: Some(2),
                reminder_time: None,
            },
        },
    );
    complete(&core, &[&done]);
    delete(&core, &[&gone, &p]);
    complete(&core, &[&ticked]);
    // 默认次日入日志：今天勾掉的还在（打了勾，和别的列表一样），明天入了日志就不在了。
    assert_eq!(
        list(&core),
        vec![(day("2026-12-21"), strings(&["已完成", "刚勾掉"]))]
    );
    clock.set("2026-12-19");
    core.notify_system_event(errand_core::SystemEvent::Tick)
        .unwrap();
    let titles: Vec<String> = core
        .deadlines()
        .unwrap()
        .rows()
        .map(|r| r.title.clone())
        .collect();
    assert!(
        !titles.iter().any(|t| t == "已完成" || t == "刚勾掉"),
        "{titles:?}"
    );
    assert!(
        !titles.iter().any(|t| t == "每周"),
        "no templates or forecasts: {titles:?}"
    );
}

#[test]
fn repeating_copies_are_listed_with_their_deadline() {
    let (core, clock) = core();
    let template = anytime(&core, "交周报");
    run(
        &core,
        Command::SetRepeat {
            id: template.clone(),
            spec: RepeatSpec {
                mode: RepeatMode::Schedule,
                rrule: "FREQ=WEEKLY".into(),
                anchor: Some("2026-12-21".into()),
                lead_days: Some(2),
                reminder_time: None,
            },
        },
    );
    // 12-19 出现，12-21 截止。
    clock.set("2026-12-19");
    core.notify_system_event(errand_core::SystemEvent::Tick)
        .unwrap();
    let rows: Vec<_> = core.deadlines().unwrap().rows().cloned().collect();
    assert_eq!(rows.len(), 1, "{rows:?}");
    assert_ne!(rows[0].id, template, "the copy, not the template");
    assert_eq!(rows[0].deadline.as_deref(), Some("2026-12-21"));
}

#[test]
fn templates_inside_projects_and_repeating_projects_stay_out() {
    let (core, _) = core();
    let p = project(&core, "家务");
    let chore = new_in(&core, "倒垃圾", CreateTarget::Project(p.clone()));
    let weekly = project(&core, "每周复盘");
    let step = new_in(&core, "复盘的一步", CreateTarget::Project(weekly.clone()));
    deadline(&core, &[&chore, &weekly, &step], "2026-12-21");
    let spec = RepeatSpec {
        mode: RepeatMode::Schedule,
        rrule: "FREQ=WEEKLY".into(),
        anchor: Some("2026-12-28".into()),
        lead_days: Some(2),
        reminder_time: None,
    };
    for id in [&chore, &weekly] {
        run(
            &core,
            Command::SetRepeat {
                id: id.clone(),
                spec: spec.clone(),
            },
        );
    }
    let titles: Vec<String> = core
        .deadlines()
        .unwrap()
        .rows()
        .map(|r| r.title.clone())
        .collect();
    assert!(titles.is_empty(), "{titles:?}");
}

#[test]
fn the_page_has_a_tag_filter_like_other_lists() {
    let (core, _) = core();
    let a = anytime(&core, "a");
    let b = anytime(&core, "b");
    let plain = anytime(&core, "untagged, no deadline");
    let other = anytime(&core, "another day");
    deadline(&core, &[&a, &b], "2026-12-19");
    deadline(&core, &[&other], "2026-12-17");
    let tag = run(
        &core,
        Command::CreateTag {
            title: "Video".into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    run(
        &core,
        Command::SetTags {
            ids: vec![b.clone(), plain.clone()],
            add: vec![tag.clone()],
            remove: vec![],
        },
    );
    let page = |t: Option<&str>| {
        core.list_page(&ListQuery {
            key: PageKey::Deadlines,
            tags: t.map(Into::into).into_iter().collect(),
            hide_later: false,
        })
        .unwrap()
    };
    let all = page(None);
    assert_eq!(all.tags, vec![tag.clone()]);
    assert_eq!(
        shape(&all.sections),
        vec![
            (SectionKind::Overdue, strings(&["another day"])),
            (day("2026-12-19"), strings(&["a", "b"]))
        ]
    );
    // 筛掉以后空了的组不要（和计划一样只有有行的组）。
    assert_eq!(
        shape(&page(Some(&tag)).sections),
        vec![(day("2026-12-19"), strings(&["b"]))]
    );
}

#[test]
fn the_url_scheme_and_window_restore_know_the_list() {
    let (core, _) = core();
    assert_eq!(
        core.open_url("errand://show?view=deadlines").unwrap(),
        errand_core::quick_entry::UrlOutcome::ShowView {
            view: "deadlines".into()
        }
    );
    core.save_window_layout(&[errand_core::WindowState {
        view: "deadlines".into(),
        x: 1.0,
        y: 2.0,
        width: 800.0,
        height: 600.0,
        screen: None,
        sidebar_hidden: false,
        sidebar_width: 220.0,
    }])
    .unwrap();
    assert_eq!(core.window_layout().unwrap()[0].view, "deadlines");
}
