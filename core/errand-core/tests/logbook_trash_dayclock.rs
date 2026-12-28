//! 完成、取消与入日志（§2.3、T05、T22 基线）、垃圾箱（T21）、DayClock（design.md §4.2）。
//! 覆盖 UX07、UX08、UX13、UX14、UX15 与跨零点、跨时区、日期回拨。

mod support;

use errand_core::{
    ChangeSet, Command, Core, CreateTarget, ErrorCode, ItemStatus, ListKey, ListQuery, ListTarget,
    LogMode, ManualClock, PageKey, Section, SectionKind, SnapshotKind, SystemEvent, View, ViewKey,
    When, WhenInput,
};
use support::*;

fn today_count(core: &Core) -> usize {
    core.sidebar()
        .unwrap()
        .counts
        .into_iter()
        .find(|(v, _)| *v == View::Today)
        .unwrap()
        .1
}

fn logbook_ids(core: &Core) -> Vec<String> {
    core.view(&ViewKey::System(View::Logbook))
        .unwrap()
        .rows()
        .map(|r| r.id.clone())
        .collect()
}

/// UX13：三种入日志模式分别完成今天任务，切列表，睡眠至次日唤醒。
#[test]
fn ux13_three_log_modes_on_completion_and_next_day_wake() {
    for mode in [LogMode::Immediate, LogMode::NextDay, LogMode::Manual] {
        let (core, clock) = core();
        core.notify_system_event(SystemEvent::Launch).unwrap();
        core.set_log_mode(mode).unwrap();
        let id = new_in(&core, "今天的事", CreateTarget::Today);
        new_in(&core, "另一件", CreateTarget::Today);
        assert_eq!(today_count(&core), 2);
        complete(&core, &[&id]);
        assert_eq!(today_count(&core), 1, "{mode:?}: count drops at once");
        // 「切列表」：重新查询，结果是持久化的，不靠界面动画。
        let in_today = occurrences(&core, View::Today, &id) == 1;
        let logged = logbook_ids(&core).contains(&id);
        match mode {
            LogMode::Immediate => assert!(!in_today && logged, "immediate logs the same day"),
            LogMode::NextDay | LogMode::Manual => {
                assert!(in_today && !logged, "{mode:?}: stays struck through today");
            }
        }

        clock.set("2026-12-19");
        let report = core.notify_system_event(SystemEvent::Wake).unwrap();
        assert!(report.day_changed);
        let logged = logbook_ids(&core).contains(&id);
        match mode {
            LogMode::Immediate => assert!(logged && report.archived.is_empty()),
            LogMode::NextDay => {
                assert_eq!(report.archived, vec![id.clone()], "logged on the next day");
                assert!(logged);
            }
            LogMode::Manual => {
                assert!(!logged, "manual still waits");
                assert!(report.archived.is_empty());
                assert_eq!(row(&core, &id).status, ItemStatus::Completed);
                run(&core, Command::LogCompleted);
                let again = run(&core, Command::LogCompleted);
                assert!(again.unchanged(), "second manual archive has no effect");
                assert_eq!(
                    logbook_ids(&core).iter().filter(|x| **x == id).count(),
                    1,
                    "one entry in the logbook"
                );
            }
        }
    }
}

/// UX14：次日模式下取消今晚任务，切成立即模式，再手动归档并重开。
#[test]
fn ux14_switching_mode_does_not_rewrite_already_closed_items() {
    let (core, _) = core();
    let id = new_in(&core, "今晚的事", CreateTarget::Evening);
    set_reminder(&core, &id, "20:00");
    cancel(&core, &[&id]);
    core.set_log_mode(LogMode::Immediate).unwrap();
    let r = row(&core, &id);
    assert_eq!(r.status, ItemStatus::Canceled, "keeps its ×");
    assert!(!r.logged, "not retroactively logged");
    assert_eq!(
        occurrences(&core, View::Today, &id),
        1,
        "still on today's evening list"
    );

    run(&core, Command::LogCompleted);
    assert_eq!(
        views_of(&core, &id),
        vec![View::Logbook],
        "only in the logbook"
    );

    run(
        &core,
        Command::Reopen {
            ids: vec![id.clone()],
        },
    );
    let r = row(&core, &id);
    assert_eq!(r.status, ItemStatus::Open);
    assert!(!r.logged && r.closed_day.is_none());
    assert_eq!(views_of(&core, &id), vec![View::Today, View::Anytime]);
    assert_eq!(
        r.reminder_time.as_deref(),
        Some("20:00"),
        "reminder is valid again"
    );
    let today = core.view(&ViewKey::System(View::Today)).unwrap();
    assert_eq!(today.sections.last().unwrap().kind, SectionKind::Evening);
}

#[test]
fn completing_records_the_mode_in_effect_at_that_moment() {
    let (core, clock) = core();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    let a = anytime(&core, "a");
    let b = anytime(&core, "b");
    complete(&core, &[&a]);
    core.set_log_mode(LogMode::Manual).unwrap();
    complete(&core, &[&b]);
    clock.set("2026-12-19");
    let report = core.notify_system_event(SystemEvent::Tick).unwrap();
    assert_eq!(report.archived, vec![a.clone()], "a closed under next-day");
    assert!(!row(&core, &b).logged, "b closed under manual");
}

// MARK: 日志的分组（N34c，Things）：今天、昨天，再往前按关闭的月份

/// (分组, 标题)：分组写成 "closed:<日子>" / "month:<该月 1 日>"。
fn sections(list: Vec<Section>) -> Vec<(String, Vec<String>)> {
    list.into_iter()
        .map(|s| {
            let name = match s.kind {
                SectionKind::ClosedOn(d) => format!("closed:{d}"),
                SectionKind::Month(d) => format!("month:{d}"),
                other => panic!("unexpected section {other:?}"),
            };
            (name, s.rows.into_iter().map(|r| r.title).collect())
        })
        .collect()
}

fn logbook(core: &Core) -> Vec<(String, Vec<String>)> {
    sections(core.view(&ViewKey::System(View::Logbook)).unwrap().sections)
}

fn group(name: &str, rows: &[&str]) -> (String, Vec<String>) {
    (name.into(), rows.iter().map(|r| r.to_string()).collect())
}

/// 时钟停在 `day`，完成一个新任务；关闭时间（毫秒）各不相同。
fn done_on(core: &Core, clock: &ManualClock, day: &str, title: &str) -> String {
    clock.set(day);
    let id = anytime(core, title);
    complete(core, &[&id]);
    std::thread::sleep(std::time::Duration::from_millis(2));
    id
}

#[test]
fn the_logbook_has_today_yesterday_and_then_months() {
    let (core, clock) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    assert!(logbook(&core).is_empty());
    for (day, title) in [
        ("2025-12-31", "last New Year's Eve"),
        ("2026-01-01", "New Year"),
        ("2026-11-30", "end of November"),
        ("2026-12-01", "first of December"),
        ("2026-12-16", "two days ago"),
        ("2026-12-17", "yesterday"),
        (D, "today, first"),
        (D, "today, last"),
    ] {
        done_on(&core, &clock, day, title);
    }
    let dropped = anytime(&core, "dropped");
    cancel(&core, &[&dropped]);
    assert_eq!(
        logbook(&core),
        vec![
            group(
                "closed:2026-12-18",
                &["dropped", "today, last", "today, first"]
            ),
            group("closed:2026-12-17", &["yesterday"]),
            group("month:2026-12-01", &["two days ago", "first of December"]),
            group("month:2026-11-01", &["end of November"]),
            group("month:2026-01-01", &["New Year"]),
            group("month:2025-12-01", &["last New Year's Eve"]),
        ]
    );
}

#[test]
fn yesterday_stays_yesterday_across_a_month_and_a_year() {
    let (core, clock) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    done_on(&core, &clock, "2026-12-30", "Wednesday");
    done_on(&core, &clock, "2026-12-31", "New Year's Eve");
    clock.set("2027-01-01");
    assert_eq!(
        logbook(&core),
        vec![
            group("closed:2026-12-31", &["New Year's Eve"]),
            group("month:2026-12-01", &["Wednesday"]),
        ],
        "no Today without anything done today"
    );
    clock.set("2027-01-02");
    assert_eq!(
        logbook(&core),
        vec![group("month:2026-12-01", &["New Year's Eve", "Wednesday"])]
    );
}

/// 23:59 完成，零点以后才归档：看关闭的那一天，不看归档的那一天。
#[test]
fn the_logbook_goes_by_the_closing_day_not_the_day_it_was_logged() {
    let clock = ManualClock::at("2026-11-30", "23:59");
    let core = Core::open_in_memory(clock.clone()).unwrap();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    let a = anytime(&core, "last minute");
    complete(&core, &[&a]);
    clock.set("2026-12-01");
    core.notify_system_event(SystemEvent::Tick).unwrap();
    assert_eq!(
        logbook(&core),
        vec![group("closed:2026-11-30", &["last minute"])]
    );
    clock.set("2026-12-02");
    assert_eq!(
        logbook(&core),
        vec![group("month:2026-11-01", &["last minute"])]
    );
}

/// 往西飞过一个时区：关闭日在「今天」之后。放在今天里，不会把同一个月分成两组。
#[test]
fn items_closed_on_a_day_that_has_not_come_yet_are_under_today() {
    let (core, clock) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    done_on(&core, &clock, "2026-12-10", "earlier");
    done_on(&core, &clock, D, "in Los Angeles");
    done_on(&core, &clock, "2026-12-19", "in Tokyo");
    clock.set(D);
    assert_eq!(
        logbook(&core),
        vec![
            group("closed:2026-12-18", &["in Tokyo", "in Los Angeles"]),
            group("month:2026-12-01", &["earlier"]),
        ]
    );
}

#[test]
fn a_tag_filter_leaves_no_empty_section_in_the_logbook() {
    let (core, clock) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let old = done_on(&core, &clock, "2026-10-03", "call the plumber");
    done_on(&core, &clock, "2026-11-03", "November");
    done_on(&core, &clock, "2026-12-17", "yesterday");
    done_on(&core, &clock, D, "today");
    let errand = run(
        &core,
        Command::CreateTagOn {
            title: "Errand".into(),
            ids: vec![old],
        },
    )
    .created_id()
    .unwrap();
    let page = |tag: Option<&String>| {
        core.list_page(&ListQuery {
            key: PageKey::View(ViewKey::System(View::Logbook)),
            tags: tag.cloned().into_iter().collect(),
            hide_later: false,
        })
        .unwrap()
    };
    assert_eq!(page(None).tags, vec![errand.clone()]);
    assert_eq!(sections(page(None).sections), logbook(&core));
    assert_eq!(
        sections(page(Some(&errand)).sections),
        vec![group("month:2026-10-01", &["call the plumber"])]
    );
}

/// 打开着的日志过零点：今天 → 昨天 → 月份。没有任何项变化，也要通知日志重查。
#[test]
fn midnight_tells_the_logbook_to_regroup() {
    let (core, clock) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    done_on(&core, &clock, D, "a");
    let seen = record(&core);
    clock.set("2026-12-19");
    let report = core.notify_system_event(SystemEvent::Tick).unwrap();
    assert!(report.archived.is_empty(), "logged long ago");
    let changes = seen.lock().unwrap();
    assert_eq!(changes.len(), 1);
    assert_eq!(
        changes[0].views,
        vec![View::Today, View::Upcoming, View::Logbook]
    );
}

/// 待归档项按关闭日计算原列表：昨天完成的今天项，次日（未归档前）不会因为新日期进入别的列表。
#[test]
fn pending_items_stay_frozen_on_their_closing_day() {
    let (core, clock) = core();
    core.set_log_mode(LogMode::Manual).unwrap();
    let id = anytime(&core, "a");
    on(&core, &[&id], "2026-12-20");
    deadline(&core, &[&id], D);
    complete(&core, &[&id]);
    assert_eq!(views_of(&core, &id), vec![View::Today]);
    clock.set("2026-12-20");
    assert_eq!(
        views_of(&core, &id),
        vec![View::Today],
        "still judged on 12-18: not moved to today+anytime by the start date"
    );
    assert!(
        !row(&core, &id).overdue,
        "not overdue relative to its closing day"
    );
}

#[test]
fn undoing_a_completion_reopens_and_undoing_log_completed_unlogs() {
    let (core, _) = core();
    let a = anytime(&core, "a");
    complete(&core, &[&a]);
    run(&core, Command::LogCompleted);
    undo(&core);
    assert!(!row(&core, &a).logged);
    assert_eq!(row(&core, &a).status, ItemStatus::Completed);
    undo(&core);
    assert_eq!(row(&core, &a).status, ItemStatus::Open);
}

/// ⇧⌘Y 的变更必须列出被归档项离开的视图和列表（B3 契约：ChangeSet 覆盖变更前后），
/// 否则只按视图刷新的界面会留下已经进了日志的划线项。
#[test]
fn log_completed_names_the_views_and_lists_items_leave() {
    let (core, _) = core();
    core.set_log_mode(LogMode::Manual).unwrap();
    let p = project(&core, "P");
    let a = new_in(&core, "a", CreateTarget::Project(p.clone()));
    set_when(&core, &[&a], WhenInput::Today);
    complete(&core, &[&a]);
    let seen = record(&core);

    run(&core, Command::LogCompleted);

    let changes = seen.lock().unwrap();
    let change = changes.last().expect("a change");
    assert_eq!(change.ids, vec![a.clone()]);
    assert_eq!(
        change.views,
        vec![View::Today, View::Anytime, View::Logbook],
        "views before and after archiving"
    );
    assert_eq!(change.lists, vec![ListKey::Project(p)]);
}

/// UX07：删除含两个任务和一个分组的项目。界面先用 `delete_preview` 显示受影响数量，取消不写入；
/// 确认后项目及子树整体回收，撤销还原原顺序、归属和提醒。
#[test]
fn ux07_delete_project_subtree_preview_trash_and_undo() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let h = heading(&core, &p, "打包");
    let t1 = new_in(&core, "装箱", CreateTarget::Heading(h.clone()));
    let t2 = new_in(&core, "退押金", CreateTarget::Project(p.clone()));
    set_when(&core, &[&t2], WhenInput::Today);
    set_reminder(&core, &t2, "09:00");
    let before_rows = core
        .view(&ViewKey::List(ListKey::Project(p.clone())))
        .unwrap();

    let preview = core.delete_preview(std::slice::from_ref(&p)).unwrap();
    assert_eq!((preview.items, preview.headings), (3, 1));
    // 用户取消：什么都没写。
    assert_eq!(views_of(&core, &t2), vec![View::Today, View::Anytime]);

    let seen = record(&core);
    delete(&core, &[&p]);
    assert_eq!(views_of(&core, &p), vec![View::Trash]);
    assert!(views_of(&core, &t1).is_empty() && views_of(&core, &t2).is_empty());
    assert!(!core.sidebar().unwrap().projects.iter().any(|x| x.id == p));
    let change: ChangeSet = seen.lock().unwrap()[0].clone();
    assert!(change.views.contains(&View::Today) && change.views.contains(&View::Trash));
    assert!(change.lists.contains(&ListKey::Project(p.clone())));

    undo(&core);
    let after_rows = core
        .view(&ViewKey::List(ListKey::Project(p.clone())))
        .unwrap();
    assert_eq!(
        after_rows, before_rows,
        "order, headings and ownership restored"
    );
    assert_eq!(row(&core, &t2).reminder_time.as_deref(), Some("09:00"));
    assert_eq!(views_of(&core, &t2), vec![View::Today, View::Anytime]);
}

/// UX08：独立回收的任务，原项目或分组已不存在，点击恢复。
#[test]
fn ux08_restore_when_the_original_home_is_gone() {
    let (core, _) = core();
    let p = project(&core, "旧项目");
    let h = heading(&core, &p, "旧分组");
    let id = new_in(&core, "孤儿", CreateTarget::Heading(h.clone()));
    deadline(&core, &[&id], "2026-12-24");
    run(
        &core,
        Command::Edit {
            id: id.clone(),
            title: None,
            notes: Some("备注保留".into()),
        },
    );
    delete(&core, &[&id]);
    delete(&core, &[&p]);

    let err = core
        .execute(Command::Restore {
            ids: vec![id.clone()],
            to: None,
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::RestoreTargetMissing);
    assert!(
        matches!(&err, errand_core::CoreError::RestoreTargetMissing { ids } if *ids == vec![id.clone()])
    );
    // 用户取消：仍在垃圾箱。
    assert_eq!(views_of(&core, &id), vec![View::Trash]);

    // 选「无项目」：清除失效引用，保留日期与备注。
    run(
        &core,
        Command::Restore {
            ids: vec![id.clone()],
            to: Some(ListTarget::NoList),
        },
    );
    let r = row(&core, &id);
    assert_eq!((r.project_id, r.heading_id), (None, None));
    assert_eq!(r.deadline.as_deref(), Some("2026-12-24"));
    assert_eq!(r.notes, "备注保留");
    assert_eq!(views_of(&core, &id), vec![View::Upcoming, View::Anytime]);
}

#[test]
fn restore_returns_to_the_original_home_by_default() {
    let (core, _) = core();
    let p = project(&core, "p");
    let id = new_in(&core, "t", CreateTarget::Project(p.clone()));
    delete(&core, &[&id]);
    assert_eq!(
        row(&core, &id).project_id.as_deref(),
        Some(p.as_str()),
        "home kept in the trash"
    );
    run(
        &core,
        Command::Restore {
            ids: vec![id.clone()],
            to: None,
        },
    );
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Project(p))),
        vec!["t"]
    );
    let err = core
        .execute(Command::Restore {
            ids: vec![id.clone()],
            to: None,
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument, "not in the trash");
}

/// §2.3 最后一句：垃圾箱优先；恢复时重新判断是否已到归档日。
#[test]
fn restoring_a_next_day_item_after_its_day_logs_it() {
    let (core, clock) = core();
    let id = anytime(&core, "a");
    complete(&core, &[&id]);
    delete(&core, &[&id]);
    clock.set("2026-12-20");
    core.notify_system_event(SystemEvent::Tick).unwrap();
    assert_eq!(views_of(&core, &id), vec![View::Trash]);
    run(
        &core,
        Command::Restore {
            ids: vec![id.clone()],
            to: None,
        },
    );
    assert_eq!(views_of(&core, &id), vec![View::Logbook]);
}

/// UX15：随时项只设 12 月 25 日截止，再设 21 日开始，推进到 21 日。
#[test]
fn ux15_deadline_then_start_then_the_day_arrives() {
    let (core, clock) = core();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    let id = anytime(&core, "交报告");
    deadline(&core, &[&id], "2026-12-25");
    assert_eq!(views_of(&core, &id), vec![View::Upcoming, View::Anytime]);
    let group = |core: &Core| -> Vec<SectionKind> {
        core.view(&ViewKey::System(View::Upcoming))
            .unwrap()
            .sections
            .into_iter()
            .filter(|s| s.rows.iter().any(|r| r.id == id))
            .map(|s| s.kind)
            .collect()
    };
    assert_eq!(group(&core), vec![SectionKind::Day("2026-12-25".into())]);
    assert_eq!(
        occurrences(&core, View::Upcoming, &id),
        1,
        "one row, with the flag"
    );

    on(&core, &[&id], "2026-12-21");
    assert_eq!(
        views_of(&core, &id),
        vec![View::Upcoming],
        "only in upcoming now"
    );
    assert_eq!(group(&core), vec![SectionKind::Day("2026-12-21".into())]);
    assert_eq!(occurrences(&core, View::Upcoming, &id), 1);

    clock.set("2026-12-21");
    let seen = record(&core);
    core.notify_system_event(SystemEvent::Tick).unwrap();
    assert_eq!(views_of(&core, &id), vec![View::Today, View::Anytime]);
    assert_eq!(occurrences(&core, View::Today, &id), 1, "no duplicate");
    let change = seen.lock().unwrap()[0].clone();
    assert!(change.ids.contains(&id));
    assert_eq!(
        change.views,
        vec![View::Today, View::Upcoming, View::Anytime, View::Logbook]
    );
}

#[test]
fn day_clock_crossing_midnight_notifies_once_and_ticks_are_quiet() {
    let (core, clock) = core();
    let first = core.notify_system_event(SystemEvent::Launch).unwrap();
    assert_eq!(first.previous_day, None);
    let seen = record(&core);
    let quiet = core.notify_system_event(SystemEvent::Tick).unwrap();
    assert!(!quiet.day_changed && !quiet.reconcile_reminders);
    assert!(seen.lock().unwrap().is_empty(), "same-day ticks do nothing");

    let id = anytime(&core, "a");
    complete(&core, &[&id]);
    clock.set("2026-12-19");
    let report = core.notify_system_event(SystemEvent::Tick).unwrap();
    assert_eq!(report.previous_day.as_deref(), Some(D));
    assert!(report.day_changed && report.reconcile_reminders);
    assert_eq!(report.archived, vec![id.clone()]);
    assert!(report.generated.is_empty(), "repeat generation is M2");
    let changes = seen.lock().unwrap().clone();
    let day_change = changes.last().unwrap();
    assert!(day_change.views.contains(&View::Logbook) && day_change.views.contains(&View::Anytime));
    let again = core.notify_system_event(SystemEvent::Tick).unwrap();
    assert!(!again.day_changed && again.archived.is_empty());
    assert_eq!(
        seen.lock().unwrap().len(),
        changes.len(),
        "no second notification"
    );
    assert!(core.history().redo_label().is_none());
    assert_eq!(
        core.history().undo_label(),
        Some("todo.complete"),
        "system archiving is not a user undo step"
    );
}

#[test]
fn day_clock_without_a_launch_still_archives_on_first_use() {
    let (core, clock) = core();
    let id = anytime(&core, "a");
    complete(&core, &[&id]);
    clock.set("2026-12-20");
    let report = core.notify_system_event(SystemEvent::Launch).unwrap();
    assert_eq!(report.archived, vec![id]);
}

/// 跨时区：日期是本地日历日，时区变化只改变「今天」，不改写任何存下的日期。
/// 东京 2026-12-19 早上飞到洛杉矶，本地日回到 2026-12-18。
#[test]
fn time_zone_change_moves_today_but_never_the_stored_dates() {
    let clock = ManualClock::new("2026-12-19");
    let core = Core::open_in_memory(clock.clone()).unwrap();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    let id = anytime(&core, "开会");
    on(&core, &[&id], "2026-12-19");
    deadline(&core, &[&id], "2026-12-20");
    let done = anytime(&core, "已完成");
    complete(&core, &[&done]);
    assert_eq!(views_of(&core, &id), vec![View::Today, View::Anytime]);

    clock.set("2026-12-18");
    let report = core
        .notify_system_event(SystemEvent::TimeZoneChanged)
        .unwrap();
    assert!(report.reconcile_reminders);
    assert!(report.clock_went_back);
    let r = row(&core, &id);
    assert!(
        matches!(r.when, When::On { ref date, .. } if date == "2026-12-19"),
        "start date did not drift"
    );
    assert_eq!(r.deadline.as_deref(), Some("2026-12-20"));
    assert_eq!(row(&core, &done).closed_day.as_deref(), Some("2026-12-19"));
    assert_eq!(
        views_of(&core, &id),
        vec![View::Upcoming],
        "tomorrow again in the new zone"
    );

    // 时区变了但本地日没变：不跨日，仍然要求对账提醒。
    let same = core
        .notify_system_event(SystemEvent::TimeZoneChanged)
        .unwrap();
    assert!(!same.day_changed && same.reconcile_reminders);
}

/// 日期回拨：已归档的记录不撤销，也不重复归档；之后再往前走只归档新的到期项。
#[test]
fn clock_going_back_does_not_unarchive_or_double_archive() {
    let (core, clock) = core();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    let a = anytime(&core, "a");
    complete(&core, &[&a]);
    clock.set("2026-12-19");
    assert_eq!(
        core.notify_system_event(SystemEvent::Tick)
            .unwrap()
            .archived,
        vec![a.clone()]
    );
    let b = anytime(&core, "b");
    complete(&core, &[&b]);
    assert_eq!(row(&core, &b).closed_day.as_deref(), Some("2026-12-19"));

    clock.set("2026-12-17");
    let back = core.notify_system_event(SystemEvent::Tick).unwrap();
    assert!(back.clock_went_back && back.day_changed);
    assert!(back.archived.is_empty());
    assert!(row(&core, &a).logged, "archive kept");
    assert!(
        !row(&core, &b).logged,
        "b closed on the 19th is not due yet"
    );

    clock.set("2026-12-20");
    let forward = core.notify_system_event(SystemEvent::Tick).unwrap();
    assert_eq!(forward.archived, vec![b.clone()]);
    assert_eq!(logbook_ids(&core).len(), 2);
}

#[test]
fn day_clock_takes_the_daily_snapshot_on_launch_and_day_change() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let clock = ManualClock::new(D);
    let core = Core::open(&path, clock.clone()).unwrap();
    anytime(&core, "a");
    let first = core.notify_system_event(SystemEvent::Launch).unwrap();
    assert_eq!(
        first.snapshot.as_ref().unwrap().local_day.as_deref(),
        Some(D)
    );
    assert!(
        core.notify_system_event(SystemEvent::Wake)
            .unwrap()
            .snapshot
            .is_none(),
        "once a day"
    );
    clock.set("2026-12-19");
    let next = core.notify_system_event(SystemEvent::Tick).unwrap();
    assert_eq!(
        next.snapshot.as_ref().unwrap().local_day.as_deref(),
        Some("2026-12-19")
    );
    let daily = core
        .snapshots()
        .unwrap()
        .into_iter()
        .filter(|s| s.kind == SnapshotKind::Daily)
        .count();
    assert_eq!(daily, 2);
}

#[test]
fn day_clock_state_survives_a_restart() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let clock = ManualClock::new(D);
    {
        let core = Core::open(&path, clock.clone()).unwrap();
        core.notify_system_event(SystemEvent::Launch).unwrap();
        let a = anytime(&core, "a");
        complete(&core, &[&a]);
    }
    clock.set("2026-12-19");
    let core = Core::open(&path, clock).unwrap();
    let report = core.notify_system_event(SystemEvent::Launch).unwrap();
    assert_eq!(report.previous_day.as_deref(), Some(D));
    assert_eq!(
        report.archived.len(),
        1,
        "archived on the first launch of the next day"
    );
}

fn trash_items(core: &Core) -> usize {
    core.sidebar().unwrap().trash_items
}

/// N16：侧边栏的垃圾箱只在里面有东西时显示。`trash_items` 是垃圾箱视图的行数：
/// 未完成、已完成的任务和项目都算；跟着项目进去的子项和分组标题不单算。
#[test]
fn sidebar_counts_everything_in_the_trash_through_empty_restore_undo_and_redo() {
    let (core, _) = core();
    assert_eq!(trash_items(&core), 0, "a new library has an empty trash");
    let done = anytime(&core, "已完成");
    complete(&core, &[&done]);
    let p = project(&core, "搬家");
    heading(&core, &p, "打包");
    new_in(&core, "装箱", CreateTarget::Project(p.clone()));
    assert_eq!(trash_items(&core), 0);

    delete(&core, &[&done]);
    assert_eq!(trash_items(&core), 1, "a completed to-do counts");
    delete(&core, &[&p]);
    assert_eq!(
        trash_items(&core),
        2,
        "the project is one row; its children and headings ride along"
    );
    assert_eq!(
        trash_items(&core),
        titles(&core, &ViewKey::System(View::Trash)).len(),
        "same as the Trash list"
    );

    run(&core, Command::EmptyTrash);
    assert_eq!(trash_items(&core), 0, "empty trash");
    undo(&core);
    assert_eq!(trash_items(&core), 2, "undo empty trash");
    run(&core, Command::Redo);
    assert_eq!(trash_items(&core), 0, "redo empty trash");
    undo(&core);

    run(
        &core,
        Command::Restore {
            ids: vec![done.clone(), p.clone()],
            to: None,
        },
    );
    assert_eq!(trash_items(&core), 0, "restoring the last item");
    undo(&core);
    assert_eq!(trash_items(&core), 2);
    undo(&core);
    undo(&core);
    assert_eq!(trash_items(&core), 0, "undoing both deletes");
    run(&core, Command::Redo);
    assert_eq!(trash_items(&core), 1, "redo brings it back");
}

/// N39：日志上面的「立即移入日志」按钮只在有关闭的项还等在列表里时出现。
#[test]
fn has_unlogged_says_whether_closed_items_still_wait_in_their_lists() {
    let (core, clock) = core();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    assert!(!core.has_unlogged().unwrap(), "empty library");
    let a = anytime(&core, "a");
    assert!(!core.has_unlogged().unwrap(), "open items do not wait");

    complete(&core, &[&a]);
    assert!(core.has_unlogged().unwrap(), "daily: waits until midnight");
    run(&core, Command::LogCompleted);
    assert!(!core.has_unlogged().unwrap(), "logged");
    undo(&core);
    assert!(core.has_unlogged().unwrap(), "undo puts it back");
    clock.set("2026-12-19");
    core.notify_system_event(SystemEvent::Tick).unwrap();
    assert!(!core.has_unlogged().unwrap(), "logged at midnight");

    core.set_log_mode(LogMode::Manual).unwrap();
    let b = anytime(&core, "b");
    cancel(&core, &[&b]);
    assert!(
        core.has_unlogged().unwrap(),
        "canceled items wait too, a manual one across days"
    );
    delete(&core, &[&b]);
    assert!(
        !core.has_unlogged().unwrap(),
        "in the Trash it waits in no list"
    );

    let p = project(&core, "P");
    let c = new_in(&core, "c", CreateTarget::Project(p.clone()));
    complete(&core, &[&c]);
    assert!(core.has_unlogged().unwrap());
    delete(&core, &[&p]);
    assert!(
        !core.has_unlogged().unwrap(),
        "nor inside a project in the Trash"
    );
}
