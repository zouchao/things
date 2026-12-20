//! 提醒（T17、design.md §4.6）：`reminder.set` / `reminder.clear`、`repeat.materialise`，
//! 以及 ReminderPlanner 的期望集合、按容量就近填充、与系统预约做差、未覆盖与错过汇总。
//! 覆盖 UX05、UX06、UX07、UX14 的预约部分和 C4 的退出条件（拒绝权限、容量不足、重复预约）。

mod support;

use daybook_core::reminder::{PendingReminder, ReminderPlan, TimeZoneRules, TzTransition};
use daybook_core::{
    Command, Core, CreateTarget, ErrorCode, ListTarget, LogMode, RepeatMode, RepeatSpec,
    SystemEvent, View, When, WhenInput,
};
use support::*;

fn utc() -> TimeZoneRules {
    TimeZoneRules {
        offset_minutes: 0,
        transitions: Vec::new(),
    }
}

fn set_reminder(core: &Core, list: &[&String], time: &str) {
    run(
        core,
        Command::SetReminder {
            ids: ids(list),
            time: time.into(),
        },
    );
}

fn plan(core: &Core, now: &str, capacity: usize, pending: &[PendingReminder]) -> ReminderPlan {
    core.plan_reminders(now, &utc(), capacity, pending)
        .unwrap_or_else(|e| panic!("plan failed: {e}"))
}

/// 把计划交给一个假的「系统」：先取消再补，超过 `limit` 的新增被拒（像系统一样默默丢掉）。
fn apply(system: &mut Vec<PendingReminder>, plan: &ReminderPlan, limit: usize) {
    system.retain(|p| !plan.remove.contains(&p.key));
    for e in &plan.update {
        if let Some(p) = system.iter_mut().find(|p| p.key == e.key) {
            p.fire = e.fire.clone();
            p.title = e.title.clone();
        }
    }
    for e in &plan.add {
        if system.len() < limit {
            system.push(PendingReminder {
                key: e.key.clone(),
                fire: e.fire.clone(),
                title: e.title.clone(),
            });
        }
    }
}

fn keys(entries: &[daybook_core::reminder::ReminderEntry]) -> Vec<String> {
    entries
        .iter()
        .map(|e| format!("{}@{}", e.key, e.fire))
        .collect()
}

fn item_key(id: &str) -> String {
    format!("item:{id}")
}

// ---------- reminder.set / reminder.clear ----------

#[test]
fn setting_a_reminder_on_an_undated_item_schedules_it_for_today_in_one_undo_step() {
    let (core, _) = core();
    let a = inbox_todo(&core, "A");
    let b = anytime(&core, "B");
    let c = new_in(&core, "C", CreateTarget::Someday);
    set_reminder(&core, &[&a, &b, &c], "09:30");
    for id in [&a, &b, &c] {
        let r = row(&core, id);
        assert_eq!(r.reminder_time.as_deref(), Some("09:30"));
        assert!(
            matches!(r.when, When::On { ref date, evening: false } if date == D),
            "{:?}",
            r.when
        );
    }
    assert_eq!(core.history().undo_label(), Some("reminder.set"));
    undo(&core);
    assert_eq!(row(&core, &a).when, When::Inbox);
    assert_eq!(row(&core, &b).when, When::Anytime);
    assert_eq!(row(&core, &c).when, When::Someday);
    for id in [&a, &b, &c] {
        assert_eq!(row(&core, id).reminder_time, None);
    }
}

#[test]
fn setting_a_reminder_keeps_an_existing_date_and_evening() {
    let (core, _) = core();
    let a = new_in(&core, "A", CreateTarget::Evening);
    let b = anytime(&core, "B");
    on(&core, &[&b], "2026-12-24");
    set_reminder(&core, &[&a, &b], "20:00");
    assert_eq!(
        row(&core, &a).when,
        When::On {
            date: D.into(),
            evening: true
        }
    );
    assert_eq!(
        row(&core, &b).when,
        When::On {
            date: "2026-12-24".into(),
            evening: false
        }
    );
}

/// 用户报告：昨天排期、还没做的任务留在今天视图里，在那里设 09:30 提醒，到点没有提醒。
/// 提醒挂在 When 日期上，日期还是昨天，提醒就成了「昨天 09:30」，永远不会触发。
/// 开始日已经过去时，提醒按今天算：设置提醒同时把日期移到今天（和没有日期时一样），一次撤销还原。
#[test]
fn setting_a_reminder_on_an_overdue_start_date_moves_it_to_today() {
    let (core, clock) = core();
    let a = anytime(&core, "学习英语");
    let b = anytime(&core, "以后的事");
    on(&core, &[&a], "2026-12-17");
    on(&core, &[&b], "2026-12-24");
    clock.set(D);
    assert!(
        titles(&core, &daybook_core::ViewKey::System(View::Today)).contains(&"学习英语".to_owned()),
        "an overdue start date is shown in Today"
    );
    set_reminder(&core, &[&a, &b], "09:30");
    assert_eq!(
        row(&core, &a).when,
        When::On {
            date: D.into(),
            evening: false
        },
        "the reminder fires today, where the item is shown"
    );
    assert_eq!(
        row(&core, &b).when,
        When::On {
            date: "2026-12-24".into(),
            evening: false
        },
        "a future date is kept"
    );
    let p = plan(&core, &format!("{D}T08:00"), 64, &[]);
    assert!(
        keys(&p.add).contains(&format!("{}@{D}T09:30", item_key(&a))),
        "the moved reminder is booked for today 09:30: {:?}",
        keys(&p.add)
    );
    undo(&core);
    assert_eq!(
        row(&core, &a).when,
        When::On {
            date: "2026-12-17".into(),
            evening: false
        }
    );
    assert_eq!(row(&core, &a).reminder_time, None);
}

#[test]
fn bad_times_and_missing_ids_write_nothing() {
    let (core, _) = core();
    let a = anytime(&core, "A");
    for bad in ["25:00", "9:00", "09:60", "", "0900"] {
        let e = core
            .execute(Command::SetReminder {
                ids: vec![a.clone()],
                time: bad.into(),
            })
            .unwrap_err();
        assert_eq!(e.code(), ErrorCode::InvalidArgument, "{bad}");
    }
    let e = core
        .execute(Command::SetReminder {
            ids: vec![a.clone(), "missing".into()],
            time: "09:00".into(),
        })
        .unwrap_err();
    assert_eq!(e.code(), ErrorCode::NotFound);
    assert_eq!(row(&core, &a).reminder_time, None);
    assert_eq!(row(&core, &a).when, When::Anytime, "batch rolled back");
}

#[test]
fn clearing_a_reminder_keeps_the_date() {
    let (core, _) = core();
    let a = new_in(&core, "A", CreateTarget::Today);
    set_reminder(&core, &[&a], "09:00");
    run(
        &core,
        Command::ClearReminder {
            ids: vec![a.clone()],
        },
    );
    let r = row(&core, &a);
    assert_eq!(r.reminder_time, None);
    assert!(matches!(r.when, When::On { .. }));
    let again = run(
        &core,
        Command::ClearReminder {
            ids: vec![a.clone()],
        },
    );
    assert!(again.unchanged(), "clearing twice is a no-op");
}

#[test]
fn a_repeating_template_takes_its_reminder_from_the_rule() {
    let (core, _) = core();
    let t = anytime(&core, "例会");
    run(
        &core,
        Command::SetRepeat {
            id: t.clone(),
            spec: weekly_monday(Some("09:30")),
        },
    );
    let e = core
        .execute(Command::SetReminder {
            ids: vec![t.clone()],
            time: "08:00".into(),
        })
        .unwrap_err();
    assert_eq!(e.code(), ErrorCode::InvalidArgument);
}

// ---------- 期望集合与差集 ----------

#[test]
fn an_open_dated_reminder_is_added_then_kept() {
    let (core, _) = core();
    let a = new_in(&core, "牙医", CreateTarget::Today);
    set_reminder(&core, &[&a], "09:00");
    let p = plan(&core, "2026-12-18T08:00", 64, &[]);
    assert_eq!(keys(&p.add), [format!("item:{a}@2026-12-18T09:00")]);
    assert_eq!(p.add[0].title, "牙医");
    assert_eq!(p.add[0].fire_utc, "2026-12-18T09:00");
    assert!(p.remove.is_empty() && p.update.is_empty());
    assert_eq!((p.covered, p.uncovered_count), (0, 1), "not confirmed yet");

    let mut system = Vec::new();
    apply(&mut system, &p, 64);
    let p = plan(&core, "2026-12-18T08:01", 64, &system);
    assert!(p.add.is_empty() && p.remove.is_empty() && p.update.is_empty());
    assert_eq!((p.covered, p.uncovered_count), (1, 0));
    assert_eq!(p.earliest_uncovered, None);
}

#[test]
fn past_reminders_and_items_without_reminders_are_not_desired() {
    let (core, _) = core();
    let a = new_in(&core, "早上", CreateTarget::Today);
    let b = new_in(&core, "没有提醒", CreateTarget::Today);
    set_reminder(&core, &[&a], "07:00");
    let _ = b;
    let p = plan(&core, "2026-12-18T08:00", 64, &[]);
    assert!(p.add.is_empty());
    assert_eq!(p.uncovered_count, 0);
}

#[test]
fn foreign_identifiers_in_the_system_are_left_alone_and_stale_ones_removed() {
    let (core, _) = core();
    let pending = vec![
        PendingReminder {
            key: "someone.else".into(),
            fire: "2026-12-19T09:00".into(),
            title: "x".into(),
        },
        PendingReminder {
            key: "item:gone".into(),
            fire: "2026-12-19T09:00".into(),
            title: "x".into(),
        },
    ];
    let p = plan(&core, "2026-12-18T08:00", 64, &pending);
    assert_eq!(p.remove, ["item:gone"]);
}

/// 容量不足：按最近时间填满实测容量，其余算未覆盖并给出最早未覆盖时间（C4 退出条件）。
#[test]
fn capacity_is_filled_nearest_first_and_the_rest_is_reported() {
    let (core, _) = core();
    // 创建顺序与时间顺序相反，排序不能靠创建顺序。
    let late = new_in(&core, "后天", CreateTarget::Anytime);
    on(&core, &[&late], "2026-12-20");
    let mid = new_in(&core, "明天", CreateTarget::Anytime);
    on(&core, &[&mid], "2026-12-19");
    let soon = new_in(&core, "今天", CreateTarget::Today);
    set_reminder(&core, &[&late, &mid], "08:00");
    set_reminder(&core, &[&soon], "18:00");

    let p = plan(&core, "2026-12-18T09:00", 2, &[]);
    assert_eq!(
        keys(&p.add),
        [
            format!("item:{soon}@2026-12-18T18:00"),
            format!("item:{mid}@2026-12-19T08:00"),
        ]
    );
    assert_eq!(p.beyond_capacity, 1);
    assert_eq!(
        p.earliest_beyond_capacity.as_deref(),
        Some("2026-12-20T08:00")
    );
    let mut system = Vec::new();
    apply(&mut system, &p, 2);
    let p = plan(&core, "2026-12-18T09:01", 2, &system);
    assert_eq!((p.covered, p.uncovered_count), (2, 1));
    assert_eq!(p.earliest_uncovered.as_deref(), Some("2026-12-20T08:00"));

    // 新的更近的提醒挤掉最远的那个：先取消、再补。
    let now = new_in(&core, "马上", CreateTarget::Today);
    set_reminder(&core, &[&now], "10:00");
    let p = plan(&core, "2026-12-18T09:02", 2, &system);
    assert_eq!(keys(&p.add), [format!("item:{now}@2026-12-18T10:00")]);
    assert_eq!(p.remove, [item_key(&mid)]);
    apply(&mut system, &p, 2);
    let p = plan(&core, "2026-12-18T09:03", 2, &system);
    assert_eq!((p.covered, p.uncovered_count), (2, 2));
    assert_eq!(p.earliest_uncovered.as_deref(), Some("2026-12-19T08:00"));
}

#[test]
fn ties_at_the_same_minute_break_by_key_so_the_plan_is_stable() {
    let (core, _) = core();
    let a = new_in(&core, "A", CreateTarget::Today);
    let b = new_in(&core, "B", CreateTarget::Today);
    set_reminder(&core, &[&a, &b], "18:00");
    let mut want = [item_key(&a), item_key(&b)];
    want.sort();
    let p = plan(&core, "2026-12-18T09:00", 1, &[]);
    assert_eq!(p.add[0].key, want[0]);
}

#[test]
fn zero_capacity_means_everything_is_uncovered() {
    let (core, _) = core();
    let a = new_in(&core, "A", CreateTarget::Today);
    set_reminder(&core, &[&a], "18:00");
    let p = plan(&core, "2026-12-18T09:00", 0, &[]);
    assert!(p.add.is_empty());
    assert_eq!((p.beyond_capacity, p.uncovered_count), (1, 1));
}

/// 关闭即停止提醒，重开、撤销、恢复后对账补回（requirements §2.3、UX14）。
#[test]
fn closing_or_deleting_removes_and_reopen_undo_restore_bring_it_back() {
    let (core, _) = core();
    let a = new_in(&core, "A", CreateTarget::Today);
    set_reminder(&core, &[&a], "18:00");
    let want = format!("item:{a}@2026-12-18T18:00");
    let mut system = Vec::new();
    apply(&mut system, &plan(&core, "2026-12-18T09:00", 64, &[]), 64);

    for close in [
        Command::Complete {
            ids: vec![a.clone()],
        },
        Command::Cancel {
            ids: vec![a.clone()],
        },
        Command::Delete {
            ids: vec![a.clone()],
        },
    ] {
        let name = close.id();
        run(&core, close);
        let p = plan(&core, "2026-12-18T09:00", 64, &system);
        assert_eq!(p.remove, [item_key(&a)], "{name} stops it");
        apply(&mut system, &p, 64);
        undo(&core);
        let p = plan(&core, "2026-12-18T09:00", 64, &system);
        assert_eq!(
            keys(&p.add),
            std::slice::from_ref(&want),
            "undo of {name} restores it"
        );
        apply(&mut system, &p, 64);
    }

    // 重开与从垃圾箱恢复（不是撤销）也一样。
    run(
        &core,
        Command::Complete {
            ids: vec![a.clone()],
        },
    );
    let p = plan(&core, "2026-12-18T09:00", 64, &system);
    apply(&mut system, &p, 64);
    run(
        &core,
        Command::Reopen {
            ids: vec![a.clone()],
        },
    );
    assert_eq!(
        keys(&plan(&core, "2026-12-18T09:00", 64, &system).add),
        std::slice::from_ref(&want)
    );
    delete(&core, &[&a]);
    run(
        &core,
        Command::Restore {
            ids: vec![a.clone()],
            to: None,
        },
    );
    assert_eq!(
        keys(&plan(&core, "2026-12-18T09:00", 64, &system).add),
        [want]
    );
}

/// UX14：立即模式下关闭即入日志，日志里的项不提醒；重开后有效提醒回来。
#[test]
fn ux14_logged_items_do_not_remind_until_reopened() {
    let (core, _) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let a = new_in(&core, "今晚", CreateTarget::Evening);
    set_reminder(&core, &[&a], "20:00");
    run(
        &core,
        Command::Cancel {
            ids: vec![a.clone()],
        },
    );
    assert!(row(&core, &a).logged);
    assert!(plan(&core, "2026-12-18T09:00", 64, &[]).add.is_empty());
    run(
        &core,
        Command::Reopen {
            ids: vec![a.clone()],
        },
    );
    assert_eq!(
        keys(&plan(&core, "2026-12-18T09:00", 64, &[]).add),
        [format!("item:{a}@2026-12-18T20:00")]
    );
}

/// UX05：批量改期保留各自时刻，C 不加提醒；旧预约更新，一次撤销恢复原日期和预约。
#[test]
fn ux05_batch_reschedule_updates_each_fire_time_and_one_undo_restores() {
    let (core, _) = core();
    let [a, b, c] = ["A", "B", "C"].map(|t| new_in(&core, t, CreateTarget::Today));
    set_reminder(&core, &[&a], "09:00");
    set_reminder(&core, &[&b], "18:00");
    let mut system = Vec::new();
    apply(&mut system, &plan(&core, "2026-12-18T08:00", 64, &[]), 64);
    assert_eq!(system.len(), 2);

    on(&core, &[&a, &b, &c], "2026-12-21");
    let p = plan(&core, "2026-12-18T08:00", 64, &system);
    let mut got = keys(&p.update);
    got.sort();
    let mut want = vec![
        format!("item:{a}@2026-12-21T09:00"),
        format!("item:{b}@2026-12-21T18:00"),
    ];
    want.sort();
    assert_eq!(got, want);
    assert!(p.add.is_empty() && p.remove.is_empty(), "C gets none");
    assert_eq!(
        (p.covered, p.uncovered_count),
        (0, 2),
        "the old booking at the old time does not cover the new date"
    );
    apply(&mut system, &p, 64);

    undo(&core);
    let p = plan(&core, "2026-12-18T08:00", 64, &system);
    let mut got = keys(&p.update);
    got.sort();
    let mut want = vec![
        format!("item:{a}@2026-12-18T09:00"),
        format!("item:{b}@2026-12-18T18:00"),
    ];
    want.sort();
    assert_eq!(got, want);
}

/// UX06：清除 When 或改成某天：取消预约。
#[test]
fn ux06_clearing_when_or_someday_cancels_the_booking() {
    for target in [WhenInput::Anytime, WhenInput::Someday] {
        let (core, _) = core();
        let a = new_in(&core, "A", CreateTarget::Evening);
        set_reminder(&core, &[&a], "20:00");
        deadline(&core, &[&a], "2026-12-24");
        let mut system = Vec::new();
        apply(&mut system, &plan(&core, "2026-12-18T08:00", 64, &[]), 64);
        set_when(&core, &[&a], target.clone());
        let p = plan(&core, "2026-12-18T08:00", 64, &system);
        assert_eq!(p.remove, [item_key(&a)], "{target:?}");
        assert_eq!(row(&core, &a).reminder_time, None);
    }
    // 移回收件箱同样清除。
    let (core, _) = core();
    let a = new_in(&core, "A", CreateTarget::Today);
    set_reminder(&core, &[&a], "20:00");
    move_to(&core, &[&a], ListTarget::Inbox);
    assert_eq!(row(&core, &a).reminder_time, None);
}

/// UX07：删除项目，子任务的提醒停止；撤销后回来。
#[test]
fn ux07_trashing_a_project_stops_its_childrens_reminders_and_undo_restores() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let t = new_in(&core, "退押金", CreateTarget::Project(p.clone()));
    set_reminder(&core, &[&t], "09:00");
    let mut system = Vec::new();
    apply(&mut system, &plan(&core, "2026-12-18T08:00", 64, &[]), 64);
    delete(&core, &[&p]);
    let plan1 = plan(&core, "2026-12-18T08:00", 64, &system);
    assert_eq!(plan1.remove, [item_key(&t)]);
    apply(&mut system, &plan1, 64);
    undo(&core);
    assert_eq!(
        keys(&plan(&core, "2026-12-18T08:00", 64, &system).add),
        [format!("item:{t}@2026-12-18T09:00")]
    );
    // 完成项目同样让子任务停止提醒。
    run(
        &core,
        Command::Close {
            ids: vec![p.clone()],
            status: daybook_core::ItemStatus::Completed,
            remaining: Some(daybook_core::Remaining::CompleteAll),
        },
    );
    assert!(plan(&core, "2026-12-18T08:00", 64, &[]).add.is_empty());
}

#[test]
fn renaming_updates_the_booked_title() {
    let (core, _) = core();
    let a = new_in(&core, "旧名", CreateTarget::Today);
    set_reminder(&core, &[&a], "18:00");
    let mut system = Vec::new();
    apply(&mut system, &plan(&core, "2026-12-18T08:00", 64, &[]), 64);
    run(
        &core,
        Command::Edit {
            id: a.clone(),
            title: Some("新名".into()),
            notes: None,
        },
    );
    let p = plan(&core, "2026-12-18T08:00", 64, &system);
    assert_eq!(p.update.len(), 1);
    assert_eq!(p.update[0].title, "新名");
    assert_eq!(p.covered, 1, "fire time still matches, so it is covered");
}

// ---------- 重复期次 ----------

fn weekly_monday(reminder: Option<&str>) -> RepeatSpec {
    RepeatSpec {
        mode: RepeatMode::Schedule,
        rrule: "FREQ=WEEKLY;BYDAY=MO".into(),
        anchor: None,
        lead_days: None,
        reminder_time: reminder.map(Into::into),
    }
}

/// 未来期次用稳定的期次键预约；副本落实后，键由 occurrence: 换成 item:，时刻不变（C1 §6）。
#[test]
fn future_occurrences_are_booked_and_the_key_moves_to_the_copy_when_it_is_generated() {
    let (core, clock) = core();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    let t = anytime(&core, "例会");
    run(
        &core,
        Command::SetRepeat {
            id: t.clone(),
            spec: weekly_monday(Some("09:30")),
        },
    );
    let rule = core.repeat_rule(&t).unwrap().id;
    let p = plan(&core, "2026-12-18T08:00", 3, &[]);
    assert_eq!(
        keys(&p.add),
        [
            format!("occurrence:{rule}:2026-12-21@2026-12-21T09:30"),
            format!("occurrence:{rule}:2026-12-28@2026-12-28T09:30"),
            format!("occurrence:{rule}:2027-01-04@2027-01-04T09:30"),
        ]
    );
    assert!(p.beyond_capacity > 0, "a weekly rule has more than three");
    let target = &p.add[0];
    assert_eq!(target.template_id.as_deref(), Some(t.as_str()));
    assert_eq!(target.occurrence_date.as_deref(), Some("2026-12-21"));
    assert_eq!(target.item_id, None);
    let mut system = Vec::new();
    apply(&mut system, &p, 3);

    clock.set("2026-12-21");
    let report = core.notify_system_event(SystemEvent::Tick).unwrap();
    let copy = report.generated[0].clone();
    let p = plan(&core, "2026-12-21T08:00", 3, &system);
    assert_eq!(p.remove, [format!("occurrence:{rule}:2026-12-21")]);
    assert_eq!(keys(&p.add), [format!("item:{copy}@2026-12-21T09:30")]);
    assert_eq!(p.add[0].item_id.as_deref(), Some(copy.as_str()));
}

#[test]
fn skipped_paused_and_reminderless_rules_are_not_booked() {
    let (core, _) = core();
    let t = anytime(&core, "例会");
    run(
        &core,
        Command::SetRepeat {
            id: t.clone(),
            spec: weekly_monday(Some("09:30")),
        },
    );
    run(
        &core,
        Command::SkipOccurrence {
            id: t.clone(),
            date: "2026-12-21".into(),
        },
    );
    let p = plan(&core, "2026-12-18T08:00", 1, &[]);
    assert!(p.add[0].key.ends_with(":2026-12-28"));
    run(
        &core,
        Command::PauseRepeat {
            ids: vec![t.clone()],
        },
    );
    assert!(plan(&core, "2026-12-18T08:00", 64, &[]).add.is_empty());

    let u = anytime(&core, "无提醒");
    run(
        &core,
        Command::SetRepeat {
            id: u,
            spec: weekly_monday(None),
        },
    );
    assert!(plan(&core, "2026-12-18T08:00", 64, &[]).add.is_empty());
}

/// 点击预测期次的通知：先按键落实副本（不完成），再定位（design.md §4.6）。
#[test]
fn materialise_creates_the_copy_for_that_key_once_and_undoes() {
    let (core, _) = core();
    let t = anytime(&core, "例会");
    run(
        &core,
        Command::SetRepeat {
            id: t.clone(),
            spec: weekly_monday(Some("09:30")),
        },
    );
    let out = run(
        &core,
        Command::MaterialiseOccurrence {
            id: t.clone(),
            date: "2026-12-28".into(),
        },
    );
    let copy = out.created_id().expect("copy id");
    let r = row(&core, &copy);
    assert_eq!(r.status, daybook_core::ItemStatus::Open, "not completed");
    assert_eq!(r.reminder_time.as_deref(), Some("09:30"));
    assert_eq!(
        r.repeat.as_ref().unwrap().occurrence_date.as_deref(),
        Some("2026-12-28")
    );
    assert_eq!(views_of(&core, &copy), vec![View::Upcoming]);
    assert_eq!(core.history().undo_label(), Some("repeat.materialise"));
    let again = core
        .execute(Command::MaterialiseOccurrence {
            id: t.clone(),
            date: "2026-12-28".into(),
        })
        .unwrap_err();
    assert_eq!(again.code(), ErrorCode::InvalidArgument, "no second copy");
    let not_a_key = core
        .execute(Command::MaterialiseOccurrence {
            id: t.clone(),
            date: "2026-12-29".into(),
        })
        .unwrap_err();
    assert_eq!(not_a_key.code(), ErrorCode::InvalidArgument);

    // 键已交给副本：计划里是 item:，不再有这个期次。
    let rule = core.repeat_rule(&t).unwrap().id;
    let p = plan(&core, "2026-12-18T08:00", 64, &[]);
    assert!(p.add.iter().any(|e| e.key == item_key(&copy)));
    assert!(!p
        .add
        .iter()
        .any(|e| e.key == format!("occurrence:{rule}:2026-12-28")));

    undo(&core);
    assert!(core.item(&copy).is_err(), "undo removes the copy");
    assert!(plan(&core, "2026-12-18T08:00", 64, &[])
        .add
        .iter()
        .any(|e| e.key == format!("occurrence:{rule}:2026-12-28")));
}

// ---------- 错过与时区 ----------

/// 拒绝权限：什么都没交给系统，到点后下一次对账汇总一次，之后不再重复（C4 退出条件）。
#[test]
fn missed_reminders_are_summarised_once() {
    let (core, _) = core();
    let a = new_in(&core, "A", CreateTarget::Today);
    let b = new_in(&core, "B", CreateTarget::Today);
    set_reminder(&core, &[&a], "09:00");
    set_reminder(&core, &[&b], "09:30");
    let first = plan(&core, "2026-12-18T08:00", 64, &[]);
    assert_eq!(first.missed_count, 0, "the first reconcile has no history");
    assert_eq!(first.uncovered_count, 2);

    let p = plan(&core, "2026-12-18T10:00", 64, &[]);
    assert_eq!(p.missed_count, 2);
    assert_eq!(p.earliest_missed.as_deref(), Some("2026-12-18T09:00"));
    assert!(
        p.add.is_empty(),
        "missed ones are never re-fired one by one"
    );
    let p = plan(&core, "2026-12-18T10:05", 64, &[]);
    assert_eq!(p.missed_count, 0, "only once");
}

#[test]
fn reminders_the_system_held_are_not_reported_as_missed() {
    let (core, _) = core();
    let a = new_in(&core, "A", CreateTarget::Today);
    set_reminder(&core, &[&a], "09:00");
    let mut system = Vec::new();
    apply(&mut system, &plan(&core, "2026-12-18T08:00", 64, &[]), 64);
    plan(&core, "2026-12-18T08:01", 64, &system);
    // 应用退出期间系统按时弹出并移走了这条预约。
    let p = plan(&core, "2026-12-18T11:00", 64, &[]);
    assert_eq!(p.missed_count, 0);
}

#[test]
fn missed_state_survives_a_restart_of_the_core() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("daybook.sqlite");
    let clock = daybook_core::ManualClock::new(D);
    {
        let core = Core::open(&path, clock.clone()).unwrap();
        let a = new_in(&core, "A", CreateTarget::Today);
        set_reminder(&core, &[&a], "09:00");
        plan(&core, "2026-12-18T08:00", 64, &[]);
    }
    let core = Core::open(&path, clock).unwrap();
    assert_eq!(plan(&core, "2026-12-18T12:00", 64, &[]).missed_count, 1);
}

fn europe() -> TimeZoneRules {
    // UTC+1，2027-03-28 01:00Z 起 UTC+2，2027-10-31 01:00Z 起回到 UTC+1。
    TimeZoneRules {
        offset_minutes: 60,
        transitions: vec![
            TzTransition {
                utc: "2027-03-28T01:00".into(),
                offset_minutes: 120,
            },
            TzTransition {
                utc: "2027-10-31T01:00".into(),
                offset_minutes: 60,
            },
        ],
    }
}

/// 夏令时缺失的 02:30 顺延到首个有效分钟 03:00；重叠的 02:30 只取第一次（design.md §4.6）。
#[test]
fn dst_gap_moves_to_the_first_valid_minute_and_overlap_fires_once() {
    let (core, _) = core();
    let spring = anytime(&core, "春");
    on(&core, &[&spring], "2027-03-28");
    let autumn = anytime(&core, "秋");
    on(&core, &[&autumn], "2027-10-31");
    let normal = anytime(&core, "夏");
    on(&core, &[&normal], "2027-07-01");
    set_reminder(&core, &[&spring, &autumn, &normal], "02:30");
    let p = core
        .plan_reminders("2026-12-18T08:00", &europe(), 64, &[])
        .unwrap();
    let got: Vec<(String, String, String)> = p
        .add
        .iter()
        .map(|e| (e.title.clone(), e.fire.clone(), e.fire_utc.clone()))
        .collect();
    assert_eq!(
        got,
        [
            (
                "春".into(),
                "2027-03-28T03:00".into(),
                "2027-03-28T01:00".into()
            ),
            (
                "夏".into(),
                "2027-07-01T02:30".into(),
                "2027-07-01T00:30".into()
            ),
            (
                "秋".into(),
                "2027-10-31T02:30".into(),
                "2027-10-31T00:30".into()
            ),
        ]
    );
}

#[test]
fn now_is_read_in_the_given_zone() {
    let (core, _) = core();
    let a = new_in(&core, "A", CreateTarget::Today);
    set_reminder(&core, &[&a], "09:00");
    // 本地 08:30（UTC+1）还没到 09:00：要预约。
    let tz = TimeZoneRules {
        offset_minutes: 60,
        transitions: Vec::new(),
    };
    let p = core
        .plan_reminders("2026-12-18T08:30", &tz, 64, &[])
        .unwrap();
    assert_eq!(p.add.len(), 1);
    assert_eq!(p.add[0].fire_utc, "2026-12-18T08:00");
}

#[test]
fn bad_plan_input_is_an_invalid_argument() {
    let (core, _) = core();
    for now in ["2026-12-18", "2026-12-18T24:00", "2026-02-30T08:00", "x"] {
        let e = core.plan_reminders(now, &utc(), 64, &[]).unwrap_err();
        assert_eq!(e.code(), ErrorCode::InvalidArgument, "{now}");
    }
    let bad_tz = TimeZoneRules {
        offset_minutes: 0,
        transitions: vec![TzTransition {
            utc: "soon".into(),
            offset_minutes: 60,
        }],
    };
    let e = core
        .plan_reminders("2026-12-18T08:00", &bad_tz, 64, &[])
        .unwrap_err();
    assert_eq!(e.code(), ErrorCode::InvalidArgument);
}

#[test]
fn planning_takes_no_undo_step_and_sends_no_change() {
    let (core, _) = core();
    let a = new_in(&core, "A", CreateTarget::Today);
    set_reminder(&core, &[&a], "09:00");
    let before = core.history();
    let seen = record(&core);
    plan(&core, "2026-12-18T08:00", 64, &[]);
    assert_eq!(core.history(), before);
    assert!(seen.lock().unwrap().is_empty());
}
