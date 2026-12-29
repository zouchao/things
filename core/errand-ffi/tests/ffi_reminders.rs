//! C4 导出的提醒接口：命令、`plan_reminders` 与计划结构。只验证类型转换，
//! 业务规则由 errand-core/tests/reminders.rs 负责。

use std::sync::Arc;

use errand_ffi::{
    command_id, ErrandCore, FfiCommand, FfiCreateTarget, FfiError, FfiItemStatus,
    FfiPendingReminder, FfiRepeatMode, FfiRepeatSpec, FfiTimeZone, FfiTzTransition, FfiWhenInput,
};

fn core() -> Arc<ErrandCore> {
    ErrandCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap()
}

fn utc() -> FfiTimeZone {
    FfiTimeZone {
        offset_minutes: 0,
        transitions: vec![],
    }
}

fn today(core: &ErrandCore, title: &str) -> String {
    core.execute(
        FfiCommand::Create {
            title: title.into(),
            notes: String::new(),
            target: FfiCreateTarget::Today,
            after: None,
        },
        vec![],
    )
    .unwrap()
    .created_id
    .unwrap()
}

fn code(err: FfiError) -> String {
    match err {
        FfiError::Failed { code, .. } => code,
    }
}

#[test]
fn reminder_commands_map_to_stable_ids() {
    for (command, id) in [
        (
            FfiCommand::SetReminder {
                ids: vec![],
                time: "09:00".into(),
            },
            "reminder.set",
        ),
        (FfiCommand::ClearReminder { ids: vec![] }, "reminder.clear"),
        (
            FfiCommand::MaterialiseOccurrence {
                id: "x".into(),
                date: "2026-12-21".into(),
            },
            "repeat.materialise",
        ),
    ] {
        assert_eq!(command_id(command).unwrap(), id);
    }
}

#[test]
fn plan_adds_then_confirms_and_reports_uncovered() {
    let core = core();
    let a = today(&core, "牙医");
    let b = today(&core, "晚饭");
    core.execute(
        FfiCommand::SetReminder {
            ids: vec![a.clone()],
            time: "10:00".into(),
        },
        vec![],
    )
    .unwrap();
    core.execute(
        FfiCommand::SetReminder {
            ids: vec![b.clone()],
            time: "18:00".into(),
        },
        vec![],
    )
    .unwrap();
    assert_eq!(
        core.item(a.clone()).unwrap().reminder_time.as_deref(),
        Some("10:00")
    );

    let p = core
        .plan_reminders("2026-12-18T09:00".into(), utc(), 1, vec![])
        .unwrap();
    assert_eq!(p.add.len(), 1);
    let e = &p.add[0];
    assert_eq!(e.key, format!("item:{a}"));
    assert_eq!(e.item_id.as_deref(), Some(a.as_str()));
    assert_eq!(
        (e.fire.as_str(), e.title.as_str()),
        ("2026-12-18T10:00", "牙医")
    );
    assert_eq!(p.target.len(), 1);
    assert_eq!(
        (p.desired_count, p.beyond_capacity, p.uncovered_count),
        (2, 1, 2)
    );
    assert_eq!(
        p.earliest_beyond_capacity.as_deref(),
        Some("2026-12-18T18:00")
    );
    assert_eq!(p.earliest_uncovered.as_deref(), Some("2026-12-18T10:00"));

    let pending = vec![FfiPendingReminder {
        key: e.key.clone(),
        fire: e.fire.clone(),
        title: e.title.clone(),
    }];
    let p = core
        .plan_reminders("2026-12-18T09:01".into(), utc(), 1, pending)
        .unwrap();
    assert!(p.add.is_empty() && p.remove.is_empty() && p.update.is_empty());
    assert_eq!((p.covered, p.uncovered_count), (1, 1));
    assert_eq!(p.earliest_uncovered.as_deref(), Some("2026-12-18T18:00"));
}

#[test]
fn time_zone_transitions_cross_the_boundary() {
    let core = core();
    let a = today(&core, "春");
    core.execute(
        FfiCommand::SetWhen {
            ids: vec![a.clone()],
            when: FfiWhenInput::On {
                date: "2027-03-28".into(),
            },
        },
        vec![],
    )
    .unwrap();
    core.execute(
        FfiCommand::SetReminder {
            ids: vec![a],
            time: "02:30".into(),
        },
        vec![],
    )
    .unwrap();
    let tz = FfiTimeZone {
        offset_minutes: 60,
        transitions: vec![FfiTzTransition {
            utc: "2027-03-28T01:00".into(),
            offset_minutes: 120,
        }],
    };
    let p = core
        .plan_reminders("2026-12-18T09:00".into(), tz, 64, vec![])
        .unwrap();
    assert_eq!(p.add[0].fire, "2027-03-28T03:00");
}

#[test]
fn materialise_returns_the_copy_and_occurrence_entries_carry_the_key() {
    let core = core();
    let t = core
        .execute(
            FfiCommand::Create {
                title: "例会".into(),
                notes: String::new(),
                target: FfiCreateTarget::Anytime,
                after: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    core.execute(
        FfiCommand::SetRepeat {
            id: t.clone(),
            spec: FfiRepeatSpec {
                mode: FfiRepeatMode::Schedule,
                rrule: "FREQ=WEEKLY;BYDAY=MO".into(),
                anchor: None,
                lead_days: None,
                reminder_time: Some("09:30".into()),
            },
        },
        vec![],
    )
    .unwrap();
    let p = core
        .plan_reminders("2026-12-18T09:00".into(), utc(), 1, vec![])
        .unwrap();
    let e = &p.add[0];
    assert!(e.key.starts_with("occurrence:"));
    assert_eq!(e.template_id.as_deref(), Some(t.as_str()));
    assert_eq!(e.occurrence_date.as_deref(), Some("2026-12-21"));
    assert_eq!(e.item_id, None);

    let out = core
        .execute(
            FfiCommand::MaterialiseOccurrence {
                id: t.clone(),
                date: "2026-12-21".into(),
            },
            vec![],
        )
        .unwrap();
    let copy = out.created_id.unwrap();
    assert_eq!(core.item(copy).unwrap().status, FfiItemStatus::Open);
}

#[test]
fn bad_input_is_an_invalid_argument() {
    let core = core();
    assert_eq!(
        code(
            core.plan_reminders("tomorrow".into(), utc(), 64, vec![])
                .unwrap_err()
        ),
        "invalid_argument"
    );
    assert_eq!(
        code(
            core.execute(
                FfiCommand::SetReminder {
                    ids: vec![],
                    time: "7pm".into()
                },
                vec![]
            )
            .unwrap_err()
        ),
        "invalid_argument"
    );
}
