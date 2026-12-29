//! C1 导出的重复接口：命令、行的重复身份、规则、预览与期次（C4 用）。只验证类型转换，
//! 业务规则由 errand-core/tests/repeat.rs 负责。

use std::sync::Arc;

use errand_ffi::{command_id, ErrandCore, FfiCommand, FfiError, FfiRepeatSpec, FfiRescheduleTo};

fn core() -> Arc<ErrandCore> {
    ErrandCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap()
}

fn spec(mode: &str, rrule: &str, lead_days: Option<i64>) -> FfiRepeatSpec {
    FfiRepeatSpec {
        mode: mode.into(),
        rrule: rrule.into(),
        anchor: None,
        lead_days,
        reminder_time: None,
    }
}

fn anytime(core: &ErrandCore, title: &str) -> String {
    core.execute(
        FfiCommand::Create {
            title: title.into(),
            notes: String::new(),
            target: "anytime".into(),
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
fn repeat_commands_map_to_stable_ids() {
    let s = || spec("schedule", "FREQ=DAILY", None);
    for (command, id) in [
        (
            FfiCommand::SetRepeat {
                id: "x".into(),
                spec: s(),
            },
            "repeat.set",
        ),
        (
            FfiCommand::EditRepeat {
                id: "x".into(),
                spec: s(),
            },
            "repeat.edit",
        ),
        (FfiCommand::PauseRepeat { ids: vec![] }, "repeat.pause"),
        (
            FfiCommand::ResumeRepeat {
                ids: vec![],
                next: None,
            },
            "repeat.resume",
        ),
        (FfiCommand::StopRepeat { ids: vec![] }, "repeat.stop"),
        (
            FfiCommand::CreateNextOccurrence { id: "x".into() },
            "repeat.create_next",
        ),
        (
            FfiCommand::SkipOccurrence {
                id: "x".into(),
                date: "2026-12-21".into(),
            },
            "repeat.skip",
        ),
        (
            FfiCommand::CompleteOccurrence {
                id: "x".into(),
                date: "2026-12-21".into(),
            },
            "repeat.complete_occurrence",
        ),
    ] {
        assert_eq!(command_id(command).unwrap(), id);
    }
    let bad = FfiCommand::SetRepeat {
        id: "x".into(),
        spec: spec("hourly", "FREQ=DAILY", None),
    };
    assert_eq!(code(command_id(bad).unwrap_err()), "invalid_argument");
}

#[test]
fn rows_carry_their_repeat_identity_and_forecasts_appear_in_upcoming() {
    let core = core();
    let t = anytime(&core, "例会");
    core.execute(
        FfiCommand::SetRepeat {
            id: t.clone(),
            spec: spec("schedule", "FREQ=WEEKLY;BYDAY=MO", Some(0)),
        },
        vec![],
    )
    .unwrap();
    let row = core.item(t.clone()).unwrap();
    assert_eq!(row.repeat_kind.as_deref(), Some("template"));
    assert_eq!(row.repeat_template_id.as_deref(), Some(t.as_str()));

    let rule = core.repeat_rule(t.clone()).unwrap();
    assert_eq!(rule.mode, "schedule");
    assert_eq!(rule.state, "active");
    assert_eq!(rule.rrule, "FREQ=WEEKLY;BYDAY=MO");
    assert_eq!(rule.lead_days, Some(0));
    assert_eq!(rule.next_date.as_deref(), Some("2026-12-21"));
    assert_eq!(core.repeat_templates().unwrap()[0].id, t);

    let forecast = core
        .view("upcoming".into())
        .unwrap()
        .into_iter()
        .flat_map(|s| s.rows)
        .find(|r| r.repeat_kind.as_deref() == Some("forecast"))
        .unwrap();
    assert_eq!(forecast.occurrence_date.as_deref(), Some("2026-12-21"));
    assert_eq!(forecast.deadline.as_deref(), Some("2026-12-21"));

    let made = core
        .execute(
            FfiCommand::CompleteOccurrence {
                id: t.clone(),
                date: "2026-12-21".into(),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let copy = core.item(made.clone()).unwrap();
    assert_eq!(copy.repeat_kind.as_deref(), Some("copy"));
    assert_eq!(copy.status, "completed");
    let copies = core.repeat_copies(rule.id.clone()).unwrap();
    assert_eq!(
        copies.iter().map(|c| c.id.clone()).collect::<Vec<_>>(),
        [made]
    );
}

#[test]
fn preview_and_occurrences_for_the_picker_and_reminders() {
    let core = core();
    let p = core
        .repeat_preview(spec("schedule", "FREQ=MONTHLY;BYMONTHDAY=15", Some(5)))
        .unwrap();
    assert_eq!(p.len(), 4);
    assert_eq!(p[0].appear, "2027-01-10");
    assert_eq!(p[0].deadline.as_deref(), Some("2027-01-15"));
    assert_eq!(p[0].occurrence_date, "2027-01-15");
    let a = core
        .repeat_preview(spec("after_completion", "FREQ=WEEKLY", None))
        .unwrap();
    assert_eq!(a.len(), 1);
    assert_eq!(a[0].appear, "2026-12-25");
    assert_eq!(
        code(
            core.repeat_preview(spec("schedule", "FREQ=NOPE", None))
                .unwrap_err()
        ),
        "invalid_argument"
    );

    let t = anytime(&core, "例会");
    core.execute(
        FfiCommand::SetRepeat {
            id: t.clone(),
            spec: FfiRepeatSpec {
                reminder_time: Some("09:30".into()),
                ..spec("schedule", "FREQ=WEEKLY;BYDAY=MO", None)
            },
        },
        vec![],
    )
    .unwrap();
    let o = core
        .occurrences_between("2026-12-18".into(), "2026-12-31".into())
        .unwrap();
    assert_eq!(o.len(), 2);
    assert_eq!(o[0].template_id, t);
    assert_eq!(o[0].occurrence_date, "2026-12-21");
    assert_eq!(o[0].reminder_time.as_deref(), Some("09:30"));
    assert_eq!(o[0].title, "例会");
}

#[test]
fn day_report_lists_generated_copies() {
    let core = core();
    core.notify_system_event("launch".into()).unwrap();
    let t = anytime(&core, "每天");
    core.execute(
        FfiCommand::SetRepeat {
            id: t,
            spec: spec("schedule", "FREQ=DAILY", None),
        },
        vec![],
    )
    .unwrap();
    core.set_today("2026-12-20".into()).unwrap();
    let report = core.notify_system_event("tick".into()).unwrap();
    assert_eq!(report.generated.len(), 2);
}

/// N27：改日期前先问；「更新规则」和「只改这一次」都能从预测行的 ID 发。
#[test]
fn rescheduling_asks_then_updates_the_rule_or_moves_one_copy() {
    let core = core();
    let t = anytime(&core, "例会");
    core.execute(
        FfiCommand::SetRepeat {
            id: t.clone(),
            spec: spec("schedule", "FREQ=WEEKLY;BYDAY=MO", None),
        },
        vec![],
    )
    .unwrap();
    let ids = vec![format!("{t}@2026-12-21")];
    let on = |day: &str| FfiRescheduleTo::When {
        when: "on".into(),
        date: Some(day.into()),
    };
    let q = core
        .reschedule_question(ids.clone(), on("2026-12-22"))
        .unwrap()
        .unwrap();
    assert_eq!((q.template_id.as_str(), q.title.as_str()), (&*t, "例会"));
    assert_eq!((&*q.from, &*q.to), ("2026-12-21", "2026-12-22"));
    assert_eq!(q.occurrence_after, "2026-12-22");
    for to in [
        on("2026-12-28"),
        FfiRescheduleTo::Step {
            step: "next_week".into(),
        },
        FfiRescheduleTo::Text {
            text: "someday".into(),
        },
    ] {
        assert_eq!(core.reschedule_question(ids.clone(), to).unwrap(), None);
    }

    let update = FfiCommand::RescheduleRule {
        ids: ids.clone(),
        to: FfiRescheduleTo::Step {
            step: "next_day".into(),
        },
    };
    assert_eq!(command_id(update.clone()).unwrap(), "repeat.reschedule");
    core.execute(update, vec![]).unwrap();
    assert_eq!(
        core.repeat_rule(t.clone()).unwrap().rrule,
        "FREQ=WEEKLY;BYDAY=TU"
    );
    core.execute(FfiCommand::Undo, vec![]).unwrap();
    let out = core
        .execute(
            FfiCommand::SetWhen {
                ids,
                when: "on".into(),
                date: Some("2026-12-22".into()),
            },
            vec![],
        )
        .unwrap();
    let copy = core.item(out.created_id.unwrap()).unwrap();
    assert_eq!(copy.start_date.as_deref(), Some("2026-12-22"));
    assert_eq!(core.repeat_rule(t).unwrap().rrule, "FREQ=WEEKLY;BYDAY=MO");
    let bad = FfiRescheduleTo::Step { step: "x".into() };
    assert_eq!(
        code(core.reschedule_question(vec![], bad).unwrap_err()),
        "invalid_argument"
    );
}

/// N56：预测行的单行读法（`模板ID@期次`）与计划视图里同一期逐字段相同；模板下一期的出现日
/// 与「重复」列表行首的日期块一致。只验证转换，数学由 errand-core/tests/repeat.rs 负责。
#[test]
fn item_or_forecast_and_next_appear_read_one_row() {
    let core = core();
    let t = anytime(&core, "交房租");
    core.execute(
        FfiCommand::SetRepeat {
            id: t.clone(),
            spec: FfiRepeatSpec {
                reminder_time: Some("09:00".into()),
                ..spec("schedule", "FREQ=MONTHLY;BYMONTHDAY=15", Some(5))
            },
        },
        vec![],
    )
    .unwrap();
    let fid = format!("{t}@2027-01-15");
    let plan = core
        .view("upcoming".into())
        .unwrap()
        .into_iter()
        .flat_map(|s| s.rows)
        .find(|r| r.id == fid)
        .unwrap();
    let got = core.item_or_forecast(fid.clone()).unwrap();
    assert_eq!(got, plan, "the whole row crosses the boundary unchanged");
    assert_eq!(got.start_bucket, "dated");
    assert_eq!(got.start_date.as_deref(), Some("2027-01-10"));
    assert_eq!(got.deadline.as_deref(), Some("2027-01-15"));
    assert_eq!(got.reminder_time.as_deref(), Some("09:00"));
    assert_eq!(got.repeat_kind.as_deref(), Some("forecast"));
    assert_eq!(got.occurrence_date.as_deref(), Some("2027-01-15"));
    // 非预测 ID 与 item() 相同（纯增量）。
    assert_eq!(
        core.item_or_forecast(t.clone()).unwrap(),
        core.item(t.clone()).unwrap()
    );
    let listed = core
        .repeating_list()
        .unwrap()
        .into_iter()
        .flat_map(|s| s.rows)
        .find(|r| r.id == t)
        .unwrap();
    assert_eq!(
        core.next_appear(t.clone()).unwrap().as_deref(),
        Some("2027-01-10")
    );
    assert_eq!(core.next_appear(t.clone()).unwrap(), listed.next_appear);
    assert_eq!(
        code(core.item_or_forecast(format!("{t}@nope")).unwrap_err()),
        "not_found"
    );
}
