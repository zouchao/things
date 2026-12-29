//! 重复任务和项目（requirements.md §2.4、design.md §4.3）：模板与副本、两种模式、预测行、
//! DayClock 补生成、撤销。覆盖 UX16、UX17、UX18、UX19 和 C1 的退出条件：
//! 提前完成、积压、改期、撤销均不重生。

mod support;

use errand_core::{
    Command, ContainerKind, Core, CreateTarget, ErrorCode, ItemKind, ItemRow, ItemStatus, ListKey,
    LogMode, ManualClock, RepeatKind, RepeatMode, RepeatSpec, RepeatState, SectionKind,
    SystemEvent, View, ViewKey, When,
};
use support::*;

fn schedule(rrule: &str) -> RepeatSpec {
    RepeatSpec {
        mode: RepeatMode::Schedule,
        rrule: rrule.into(),
        anchor: None,
        lead_days: None,
        reminder_time: None,
    }
}

fn after_completion(rrule: &str) -> RepeatSpec {
    RepeatSpec {
        mode: RepeatMode::AfterCompletion,
        ..schedule(rrule)
    }
}

fn at(day: &str) -> (Core, ManualClock) {
    let (core, clock) = core();
    clock.set(day);
    core.notify_system_event(SystemEvent::Launch).unwrap();
    (core, clock)
}

fn set_repeat(core: &Core, id: &str, spec: RepeatSpec) {
    run(
        core,
        Command::SetRepeat {
            id: id.into(),
            spec,
        },
    );
}

/// 一个规则当前的副本（含已关闭、垃圾箱里的），按期次。
fn copies(core: &Core, template: &str) -> Vec<ItemRow> {
    let rule = core.repeat_rule(template).unwrap();
    let mut rows: Vec<ItemRow> = core.repeat_copies(&rule.id).unwrap().into_iter().collect();
    rows.sort_by_key(occurrence);
    rows
}

fn occurrence(r: &ItemRow) -> String {
    r.repeat
        .as_ref()
        .and_then(|x| x.occurrence_date.clone())
        .unwrap_or_default()
}

fn occurrence_dates(core: &Core, template: &str) -> Vec<String> {
    copies(core, template).iter().map(occurrence).collect()
}

fn start(r: &ItemRow) -> Option<String> {
    match &r.when {
        When::On { date, .. } => Some(date.clone()),
        _ => None,
    }
}

fn wake(core: &Core, clock: &ManualClock, day: &str) -> Vec<String> {
    clock.set(day);
    core.notify_system_event(SystemEvent::Wake)
        .unwrap()
        .generated
}

fn upcoming_rows(core: &Core) -> Vec<(SectionKind, ItemRow)> {
    core.view(&ViewKey::System(View::Upcoming))
        .unwrap()
        .sections
        .into_iter()
        .flat_map(|s| {
            let kind = s.kind.clone();
            s.rows.into_iter().map(move |r| (kind.clone(), r))
        })
        .collect()
}

fn forecasts(core: &Core) -> Vec<(String, Option<String>)> {
    upcoming_rows(core)
        .into_iter()
        .filter(|(_, r)| r.repeat.as_ref().map(|x| x.kind) == Some(RepeatKind::Forecast))
        .map(|(_, r)| (start(&r).unwrap(), r.deadline.clone()))
        .collect()
}

fn err(core: &Core, command: Command) -> ErrorCode {
    core.execute(command).unwrap_err().code()
}

// ---------- 模板与副本 ----------

#[test]
fn setting_a_repeat_turns_the_item_into_a_hidden_template() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "周报");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let t = row(&core, &id);
    assert_eq!(t.repeat.as_ref().unwrap().kind, RepeatKind::Template);
    assert_eq!(
        views_of(&core, &id),
        Vec::<View>::new(),
        "template is not a to-do"
    );
    let rule = core.repeat_rule(&id).unwrap();
    assert_eq!(rule.state, RepeatState::Active);
    assert_eq!(rule.template_id, id);
    assert_eq!(rule.next_date.as_deref(), Some("2026-12-21"));
    assert!(
        copies(&core, &id).is_empty(),
        "first Monday is in the future"
    );
    assert!(core.repeat_templates().unwrap().iter().any(|r| r.id == id));
}

#[test]
fn an_occurrence_due_today_is_generated_by_the_set_command_itself() {
    let (core, _clock) = at("2026-12-21");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let c = copies(&core, &id);
    assert_eq!(c.len(), 1);
    assert_eq!(start(&c[0]).as_deref(), Some("2026-12-21"));
    assert_eq!(c[0].repeat.as_ref().unwrap().kind, RepeatKind::Copy);
    assert_eq!(c[0].repeat.as_ref().unwrap().template_id, id);
    assert_eq!(c[0].title, "例会");
    assert_eq!(views_of(&core, &c[0].id), vec![View::Today, View::Anytime]);
    // 一次撤销：副本、规则和模板标识一起回退。
    undo(&core);
    assert_eq!(row(&core, &id).repeat, None);
    assert!(core.repeat_rule(&id).is_err());
    assert_eq!(core.item(&c[0].id).unwrap_err().code(), ErrorCode::NotFound);
    assert_eq!(views_of(&core, &id), vec![View::Anytime]);
}

#[test]
fn lead_days_make_the_repeat_day_the_deadline() {
    // §2.4：每月 15 日、提前 5 天 → 10 日出现、15 日截止。
    let (core, clock) = at("2026-12-18");
    let id = anytime(&core, "交房租");
    set_repeat(
        &core,
        &id,
        RepeatSpec {
            lead_days: Some(5),
            ..schedule("FREQ=MONTHLY;BYMONTHDAY=15")
        },
    );
    assert_eq!(
        core.repeat_rule(&id).unwrap().next_date.as_deref(),
        Some("2027-01-15")
    );
    assert!(wake(&core, &clock, "2027-01-09").is_empty());
    let made = wake(&core, &clock, "2027-01-10");
    assert_eq!(made.len(), 1);
    let c = row(&core, &made[0]);
    assert_eq!(start(&c).as_deref(), Some("2027-01-10"));
    assert_eq!(c.deadline.as_deref(), Some("2027-01-15"));
    assert_eq!(occurrence(&c), "2027-01-15");
}

#[test]
fn copies_carry_notes_checklist_and_container_but_not_ticks() {
    let (core, _clock) = at("2026-12-21");
    let p = project(&core, "家务");
    let id = new_in(&core, "换滤芯", CreateTarget::Project(p.clone()));
    run(
        &core,
        Command::Edit {
            id: id.clone(),
            title: None,
            notes: Some("型号 X".into()),
        },
    );
    run(
        &core,
        Command::AddChecklist {
            item: id.clone(),
            after: None,
            titles: vec!["拆旧".into()],
        },
    );
    let item = core.checklist(&id).unwrap()[0].id.clone();
    run(&core, Command::ToggleChecklist { id: item });
    set_repeat(&core, &id, schedule("FREQ=DAILY"));
    let c = &copies(&core, &id)[0];
    assert_eq!(c.notes, "型号 X");
    assert_eq!(c.project_id.as_deref(), Some(p.as_str()));
    let lines: Vec<(String, bool)> = core
        .checklist(&c.id)
        .unwrap()
        .into_iter()
        .map(|l| (l.title, l.done))
        .collect();
    assert_eq!(lines, vec![("拆旧".into(), false)]);
    assert_ne!(c.id, id);
}

#[test]
fn editing_a_copy_changes_only_that_copy_and_editing_the_template_changes_future_copies() {
    let (core, clock) = at("2026-12-21");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let first = copies(&core, &id)[0].id.clone();
    run(
        &core,
        Command::Edit {
            id: first.clone(),
            title: Some("例会（改到 B 会议室）".into()),
            notes: None,
        },
    );
    assert_eq!(row(&core, &id).title, "例会", "template unchanged");
    run(
        &core,
        Command::Edit {
            id: id.clone(),
            title: Some("周例会".into()),
            notes: None,
        },
    );
    assert_eq!(
        row(&core, &first).title,
        "例会（改到 B 会议室）",
        "existing copy kept"
    );
    let made = wake(&core, &clock, "2026-12-28");
    assert_eq!(row(&core, &made[0]).title, "周例会");
}

#[test]
fn templates_reject_deadline_commands_and_tasks_under_repeating_projects_cannot_repeat() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "周报");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    for command in [
        Command::SetDeadline {
            ids: vec![id.clone()],
            deadline: "2026-12-30".into(),
        },
        Command::Cancel {
            ids: vec![id.clone()],
        },
        Command::SetRepeat {
            id: id.clone(),
            spec: schedule("FREQ=DAILY"),
        },
    ] {
        assert_eq!(err(&core, command), ErrorCode::InvalidArgument);
    }

    let p = project(&core, "月度复盘");
    let child = new_in(&core, "整理数据", CreateTarget::Project(p.clone()));
    set_repeat(&core, &p, schedule("FREQ=MONTHLY;BYMONTHDAY=1"));
    assert_eq!(
        err(
            &core,
            Command::SetRepeat {
                id: child.clone(),
                spec: schedule("FREQ=DAILY"),
            }
        ),
        ErrorCode::InvalidArgument,
        "no nested repeat under a repeating project"
    );
    // 模板项目不在侧栏，它下面的任务也不进活动列表。
    assert!(core.sidebar().unwrap().projects.iter().all(|x| x.id != p));
    assert_eq!(views_of(&core, &child), Vec::<View>::new());
    // 模板编辑器仍能读出模板子树。
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Project(p))),
        ["整理数据"]
    );
}

#[test]
fn a_repeating_project_copies_its_subtree_with_new_ids() {
    let (core, clock) = at("2026-12-18");
    let p = project(&core, "月度复盘");
    let h = heading(&core, &p, "准备");
    let a = new_in(&core, "整理数据", CreateTarget::Heading(h.clone()));
    let b = new_in(&core, "写总结", CreateTarget::Project(p.clone()));
    complete(&core, &[&b]);
    set_repeat(&core, &p, schedule("FREQ=MONTHLY;BYMONTHDAY=1"));
    let made = wake(&core, &clock, "2027-01-01");
    assert_eq!(made.len(), 1, "generated lists the copy, not its children");
    let copy = row(&core, &made[0]);
    assert_eq!(copy.kind, ItemKind::Project);
    let view = core
        .view(&ViewKey::List(ListKey::Project(copy.id.clone())))
        .unwrap();
    let rows: Vec<&ItemRow> = view.rows().collect();
    assert_eq!(rows.len(), 2);
    assert!(rows.iter().all(|r| r.id != a && r.id != b));
    assert!(
        rows.iter().all(|r| r.status == ItemStatus::Open),
        "ticks reset"
    );
    let headed = rows.iter().find(|r| r.title == "整理数据").unwrap();
    let new_heading = headed.heading_id.clone().unwrap();
    assert_ne!(new_heading, h, "headings are remapped to the copy");
    assert!(view.sections.iter().any(
        |s| matches!(&s.kind, SectionKind::Heading { id, title } if *id == new_heading && title == "准备")
    ));
    // 模板子树原样保留。
    assert_eq!(row(&core, &b).status, ItemStatus::Completed);
    assert_eq!(row(&core, &a).heading_id.as_deref(), Some(h.as_str()));
}

// ---------- 暂停、恢复、停止、跳过、创建下一份 ----------

#[test]
fn paused_rules_do_not_catch_up_and_resume_from_the_next_future_day() {
    let (core, clock) = at("2026-12-14");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    run(
        &core,
        Command::PauseRepeat {
            ids: vec![id.clone()],
        },
    );
    assert_eq!(core.repeat_rule(&id).unwrap().state, RepeatState::Paused);
    assert!(
        wake(&core, &clock, "2026-12-29").is_empty(),
        "no catch-up while paused"
    );
    assert!(forecasts(&core).is_empty());
    run(
        &core,
        Command::ResumeRepeat {
            ids: vec![id.clone()],
            next: None,
        },
    );
    let rule = core.repeat_rule(&id).unwrap();
    assert_eq!(rule.state, RepeatState::Active);
    assert_eq!(rule.next_date.as_deref(), Some("2027-01-04"));
    assert_eq!(
        occurrence_dates(&core, &id),
        ["2026-12-14"],
        "21 and 28 never come back"
    );
    assert_eq!(wake(&core, &clock, "2027-01-04").len(), 1);
}

#[test]
fn pause_resume_and_stop_work_on_a_selection_as_one_undo_step() {
    let (core, _clock) = at("2026-12-18");
    let a = anytime(&core, "A");
    let b = anytime(&core, "B");
    set_repeat(&core, &a, schedule("FREQ=DAILY"));
    set_repeat(&core, &b, schedule("FREQ=WEEKLY"));
    let copy_of_b = copies(&core, &b)[0].id.clone();
    // 选中副本也作用于它的规则。
    run(
        &core,
        Command::PauseRepeat {
            ids: vec![a.clone(), copy_of_b.clone()],
        },
    );
    assert_eq!(core.repeat_rule(&a).unwrap().state, RepeatState::Paused);
    assert_eq!(core.repeat_rule(&b).unwrap().state, RepeatState::Paused);
    undo(&core);
    assert_eq!(core.repeat_rule(&a).unwrap().state, RepeatState::Active);
    assert_eq!(core.repeat_rule(&b).unwrap().state, RepeatState::Active);
}

#[test]
fn stop_turns_the_template_into_a_plain_item_and_keeps_copies() {
    let (core, clock) = at("2026-12-21");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let first = copies(&core, &id)[0].id.clone();
    run(
        &core,
        Command::StopRepeat {
            ids: vec![id.clone()],
        },
    );
    let t = row(&core, &id);
    assert_eq!(t.repeat, None, "no longer a template");
    assert_eq!(views_of(&core, &id), vec![View::Anytime]);
    assert_eq!(row(&core, &first).status, ItemStatus::Open, "copy kept");
    assert!(wake(&core, &clock, "2026-12-28").is_empty());
    assert!(core.repeat_templates().unwrap().is_empty());
    undo(&core);
    assert_eq!(row(&core, &id).repeat.unwrap().kind, RepeatKind::Template);
}

#[test]
fn skipping_one_occurrence_writes_an_exception_that_generation_respects() {
    let (core, clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    run(
        &core,
        Command::SkipOccurrence {
            id: id.clone(),
            date: "2026-12-21".into(),
        },
    );
    assert_eq!(
        forecasts(&core).first().map(|f| f.0.clone()).as_deref(),
        Some("2026-12-28"),
        "the skipped key is not forecast"
    );
    assert!(wake(&core, &clock, "2026-12-21").is_empty());
    assert_eq!(wake(&core, &clock, "2026-12-28").len(), 1);
    assert_eq!(occurrence_dates(&core, &id), ["2026-12-28"]);
    // 不是期次的日期不能跳过。
    assert_eq!(
        err(
            &core,
            Command::SkipOccurrence {
                id: id.clone(),
                date: "2027-01-05".into(),
            }
        ),
        ErrorCode::InvalidArgument
    );
}

#[test]
fn skip_is_undoable() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    run(
        &core,
        Command::SkipOccurrence {
            id: id.clone(),
            date: "2026-12-21".into(),
        },
    );
    undo(&core);
    assert_eq!(forecasts(&core)[0].0, "2026-12-21");
}

#[test]
fn create_next_materialises_the_nearest_occurrence_once() {
    let (core, clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let made = run(&core, Command::CreateNextOccurrence { id: id.clone() })
        .created_id()
        .unwrap();
    assert_eq!(occurrence(&row(&core, &made)), "2026-12-21");
    assert_eq!(start(&row(&core, &made)).as_deref(), Some("2026-12-21"));
    // 再创建一次就是下一期。
    let next = run(&core, Command::CreateNextOccurrence { id: id.clone() })
        .created_id()
        .unwrap();
    assert_eq!(occurrence(&row(&core, &next)), "2026-12-28");
    assert!(
        wake(&core, &clock, "2026-12-28").is_empty(),
        "already materialised"
    );
    assert_eq!(occurrence_dates(&core, &id), ["2026-12-21", "2026-12-28"]);
}

#[test]
fn count_and_until_end_the_series() {
    let (core, clock) = at("2026-12-18");
    let id = anytime(&core, "三次");
    set_repeat(&core, &id, schedule("FREQ=DAILY;COUNT=3"));
    wake(&core, &clock, "2026-12-25");
    assert_eq!(
        occurrence_dates(&core, &id),
        ["2026-12-18", "2026-12-19", "2026-12-20"]
    );
    assert_eq!(core.repeat_rule(&id).unwrap().next_date, None);

    let u = anytime(&core, "截至");
    set_repeat(&core, &u, schedule("FREQ=DAILY;UNTIL=20261226"));
    wake(&core, &clock, "2026-12-31");
    assert_eq!(occurrence_dates(&core, &u), ["2026-12-25", "2026-12-26"]);
}

#[test]
fn changing_the_rule_affects_only_future_occurrences() {
    let (core, clock) = at("2026-12-21");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    run(
        &core,
        Command::EditRepeat {
            id: id.clone(),
            spec: schedule("FREQ=WEEKLY;BYDAY=WE"),
        },
    );
    assert_eq!(
        occurrence_dates(&core, &id),
        ["2026-12-21"],
        "Monday copy kept"
    );
    assert_eq!(
        core.repeat_rule(&id).unwrap().next_date.as_deref(),
        Some("2026-12-23")
    );
    assert_eq!(wake(&core, &clock, "2026-12-23").len(), 1);
    undo_rule_edit_is_one_step(&core, &id);
}

fn undo_rule_edit_is_one_step(core: &Core, id: &str) {
    // DayClock 推进了游标：撤销改规则不覆盖系统写入，返回冲突。
    assert_eq!(err(core, Command::Undo), ErrorCode::Conflict);
    assert!(core.repeat_rule(id).unwrap().rrule.contains("BYDAY=WE"));
}

#[test]
fn invalid_specs_are_rejected_without_writing() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "x");
    for spec in [
        schedule("FREQ=HOURLY"),
        RepeatSpec {
            anchor: Some("2026-02-30".into()),
            ..schedule("FREQ=DAILY")
        },
        RepeatSpec {
            lead_days: Some(-1),
            ..schedule("FREQ=DAILY")
        },
        RepeatSpec {
            lead_days: Some(2),
            ..after_completion("FREQ=DAILY")
        },
        RepeatSpec {
            reminder_time: Some("25:00".into()),
            ..schedule("FREQ=DAILY")
        },
    ] {
        assert_eq!(
            err(
                &core,
                Command::SetRepeat {
                    id: id.clone(),
                    spec
                }
            ),
            ErrorCode::InvalidArgument
        );
    }
    assert_eq!(row(&core, &id).repeat, None);
    assert!(!core.history().can_undo() || core.history().undo_label() == Some("todo.create"));
}

// ---------- 预测行与提前完成 ----------

#[test]
fn upcoming_forecasts_future_occurrences_with_deadlines() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(
        &core,
        &id,
        RepeatSpec {
            lead_days: Some(0),
            ..schedule("FREQ=WEEKLY;BYDAY=MO")
        },
    );
    let f = forecasts(&core);
    assert_eq!(
        f.iter().take(3).cloned().collect::<Vec<_>>(),
        [
            ("2026-12-21".into(), Some("2026-12-21".into())),
            ("2026-12-28".into(), Some("2026-12-28".into())),
            ("2027-01-04".into(), Some("2027-01-04".into())),
        ]
    );
    // 窗口：计划视图显示到的最后一个月为止（今天所在月之后 2 个月）。
    assert_eq!(f.last().unwrap().0, "2027-02-22");
    let rows = upcoming_rows(&core);
    let (kind, first) = rows
        .iter()
        .find(|(_, r)| r.repeat.as_ref().map(|x| x.kind) == Some(RepeatKind::Forecast))
        .unwrap();
    assert_eq!(*kind, SectionKind::Day("2026-12-21".into()));
    let rep = first.repeat.as_ref().unwrap();
    assert_eq!(rep.template_id, id);
    assert_eq!(rep.occurrence_date.as_deref(), Some("2026-12-21"));
    assert_eq!(
        first.id,
        format!("{id}@2026-12-21"),
        "forecast ids are unique per key"
    );
    assert_eq!(first.title, "例会");
}

#[test]
fn materialised_and_skipped_keys_are_not_forecast_and_copies_show_as_copies() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let made = run(&core, Command::CreateNextOccurrence { id: id.clone() })
        .created_id()
        .unwrap();
    run(
        &core,
        Command::SkipOccurrence {
            id: id.clone(),
            date: "2026-12-28".into(),
        },
    );
    let f: Vec<String> = forecasts(&core).into_iter().map(|f| f.0).collect();
    assert_eq!(f[0], "2027-01-04");
    let rows = upcoming_rows(&core);
    let copy = rows.iter().find(|(_, r)| r.id == made).unwrap();
    assert_eq!(copy.0, SectionKind::Day("2026-12-21".into()));
    assert_eq!(copy.1.repeat.as_ref().unwrap().kind, RepeatKind::Copy);
    // 改期后的副本不留下原期次的预测行。
    on(&core, &[&made], "2026-12-23");
    let f: Vec<String> = forecasts(&core).into_iter().map(|f| f.0).collect();
    assert!(!f.contains(&"2026-12-21".to_string()));
}

#[test]
fn completing_a_forecast_row_materialises_and_completes_it_atomically() {
    let (core, clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let seen = record(&core);
    let made = run(
        &core,
        Command::CompleteOccurrence {
            id: id.clone(),
            date: "2026-12-28".into(),
        },
    )
    .created_id()
    .unwrap();
    let c = row(&core, &made);
    assert_eq!(c.status, ItemStatus::Completed);
    assert_eq!(occurrence(&c), "2026-12-28");
    let change = seen.lock().unwrap().last().cloned().unwrap();
    assert!(change.views.contains(&View::Upcoming));
    // 同一期次再完成一次：取出已有副本，不生成第二份。
    let again = core
        .execute(Command::CompleteOccurrence {
            id: id.clone(),
            date: "2026-12-28".into(),
        })
        .unwrap();
    assert!(again.unchanged());
    wake(&core, &clock, "2026-12-28");
    assert_eq!(occurrence_dates(&core, &id), ["2026-12-21", "2026-12-28"]);
    // 一次撤销回退「建副本 + 完成」。
    let (core2, _c2) = at("2026-12-18");
    let id2 = anytime(&core2, "例会");
    set_repeat(&core2, &id2, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let made2 = run(
        &core2,
        Command::CompleteOccurrence {
            id: id2.clone(),
            date: "2026-12-28".into(),
        },
    )
    .created_id()
    .unwrap();
    undo(&core2);
    assert_eq!(core2.item(&made2).unwrap_err().code(), ErrorCode::NotFound);
    assert!(forecasts(&core2).iter().any(|f| f.0 == "2026-12-28"));
}

#[test]
fn completing_the_template_completes_the_nearest_occurrence() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    complete(&core, &[&id]);
    assert_eq!(
        row(&core, &id).status,
        ItemStatus::Open,
        "template itself stays open"
    );
    let c = copies(&core, &id);
    assert_eq!(c.len(), 1);
    assert_eq!(occurrence(&c[0]), "2026-12-21");
    assert_eq!(c[0].status, ItemStatus::Completed);
    complete(&core, &[&id]);
    assert_eq!(occurrence_dates(&core, &id), ["2026-12-21", "2026-12-28"]);
}

#[test]
fn checking_a_scheduled_copy_in_upcoming_completes_that_occurrence_early() {
    let (core, clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let made = run(&core, Command::CreateNextOccurrence { id: id.clone() })
        .created_id()
        .unwrap();
    complete(&core, &[&made]);
    assert!(wake(&core, &clock, "2026-12-21").is_empty());
}

#[test]
fn occurrences_between_lists_unmaterialised_keys_for_reminders() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(
        &core,
        &id,
        RepeatSpec {
            reminder_time: Some("09:30".into()),
            ..schedule("FREQ=WEEKLY;BYDAY=MO")
        },
    );
    run(
        &core,
        Command::SkipOccurrence {
            id: id.clone(),
            date: "2026-12-21".into(),
        },
    );
    let o = core
        .occurrences_between("2026-12-18", "2027-01-10")
        .unwrap();
    let keys: Vec<&str> = o.iter().map(|x| x.occurrence_date.as_str()).collect();
    assert_eq!(keys, ["2026-12-28", "2027-01-04"]);
    assert_eq!(o[0].template_id, id);
    assert_eq!(o[0].appear, "2026-12-28");
    assert_eq!(o[0].reminder_time.as_deref(), Some("09:30"));
}

#[test]
fn preview_lists_the_next_four_occurrences_or_the_after_completion_hypothesis() {
    let (core, _clock) = at("2026-12-18");
    let p = core
        .repeat_preview(&RepeatSpec {
            lead_days: Some(5),
            ..schedule("FREQ=MONTHLY;BYMONTHDAY=15")
        })
        .unwrap();
    let got: Vec<(&str, Option<&str>)> = p
        .iter()
        .map(|o| (o.appear.as_str(), o.deadline.as_deref()))
        .collect();
    assert_eq!(
        got,
        [
            ("2027-01-10", Some("2027-01-15")),
            ("2027-02-10", Some("2027-02-15")),
            ("2027-03-10", Some("2027-03-15")),
            ("2027-04-10", Some("2027-04-15")),
        ]
    );
    let a = core
        .repeat_preview(&after_completion("FREQ=MONTHLY;INTERVAL=3"))
        .unwrap();
    assert_eq!(
        a.len(),
        1,
        "after completion previews one: done today → next"
    );
    assert_eq!(a[0].appear, "2027-03-18");
    assert_eq!(
        core.repeat_preview(&schedule("FREQ=NOPE"))
            .unwrap_err()
            .code(),
        ErrorCode::InvalidArgument
    );
}

// ---------- 完成后模式 ----------

#[test]
fn after_completion_creates_the_first_copy_today_and_the_next_from_the_close_day() {
    let (core, clock) = at("2026-12-18");
    let id = anytime(&core, "换滤芯");
    set_repeat(&core, &id, after_completion("FREQ=MONTHLY;INTERVAL=3"));
    let c = copies(&core, &id);
    assert_eq!(c.len(), 1);
    assert_eq!(start(&c[0]).as_deref(), Some("2026-12-18"));
    assert_eq!(core.repeat_rule(&id).unwrap().state, RepeatState::Waiting);
    assert!(
        forecasts(&core).is_empty(),
        "after-completion has nothing to forecast"
    );
    clock.set("2027-01-05");
    complete(&core, &[&c[0].id]);
    let c = copies(&core, &id);
    assert_eq!(c.len(), 2);
    assert_eq!(start(&c[1]).as_deref(), Some("2027-04-05"));
    assert_eq!(c[1].status, ItemStatus::Open);
    // DayClock 不为完成后模式生成任何东西。
    assert!(wake(&core, &clock, "2027-04-05").is_empty());
}

#[test]
fn canceling_an_after_completion_copy_pauses_until_resumed_with_a_chosen_day() {
    let (core, clock) = at("2026-12-18");
    let id = anytime(&core, "换滤芯");
    set_repeat(&core, &id, after_completion("FREQ=WEEKLY"));
    let first = copies(&core, &id)[0].id.clone();
    cancel(&core, &[&first]);
    assert_eq!(core.repeat_rule(&id).unwrap().state, RepeatState::Paused);
    assert_eq!(copies(&core, &id).len(), 1, "cancel is not completion");
    clock.set("2026-12-30");
    run(
        &core,
        Command::ResumeRepeat {
            ids: vec![id.clone()],
            next: Some("2027-01-02".into()),
        },
    );
    let c = copies(&core, &id);
    assert_eq!(c.len(), 2);
    assert_eq!(start(&c[1]).as_deref(), Some("2027-01-02"));
    assert_eq!(core.repeat_rule(&id).unwrap().state, RepeatState::Waiting);
}

/// UX18：完成后 7 天重复，18 日完成，撤销，再于 20 日完成。
#[test]
fn ux18_undoing_an_after_completion_close_rolls_back_the_next_copy() {
    for mode in [LogMode::NextDay, LogMode::Immediate] {
        let (core, clock) = at("2026-12-18");
        core.set_log_mode(mode).unwrap();
        let id = anytime(&core, "浇花");
        set_repeat(&core, &id, after_completion("FREQ=DAILY;INTERVAL=7"));
        let first = copies(&core, &id)[0].id.clone();
        complete(&core, &[&first]);
        assert_eq!(occurrence_dates(&core, &id), ["2026-12-18", "2026-12-25"]);
        undo(&core);
        assert_eq!(
            occurrence_dates(&core, &id),
            ["2026-12-18"],
            "{mode:?}: 25 is gone"
        );
        assert_eq!(row(&core, &first).status, ItemStatus::Open);
        assert_eq!(core.repeat_rule(&id).unwrap().state, RepeatState::Waiting);
        clock.set("2026-12-19");
        core.notify_system_event(SystemEvent::Tick).unwrap();
        clock.set("2026-12-20");
        core.notify_system_event(SystemEvent::Wake).unwrap();
        complete(&core, &[&first]);
        clock.set("2026-12-21");
        core.notify_system_event(SystemEvent::Tick).unwrap();
        let c = copies(&core, &id);
        assert_eq!(
            occurrence_dates(&core, &id),
            ["2026-12-18", "2026-12-27"],
            "{mode:?}"
        );
        assert_eq!(start(&c[1]).as_deref(), Some("2026-12-27"));
        let open: Vec<&ItemRow> = c.iter().filter(|r| r.status == ItemStatus::Open).collect();
        assert_eq!(open.len(), 1, "only the 27th is open");
    }
}

#[test]
fn undo_of_an_after_completion_close_conflicts_if_the_next_copy_was_edited() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let clock = ManualClock::new("2026-12-18");
    let core = Core::open(&path, clock.clone()).unwrap();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    let id = anytime(&core, "浇花");
    set_repeat(&core, &id, after_completion("FREQ=WEEKLY"));
    let first = copies(&core, &id)[0].id.clone();
    complete(&core, &[&first]);
    let next = copies(&core, &id)[1].id.clone();
    // 另一个连接（另一个窗口、CLI）改了新副本：这次修改在本连接的撤销栈之外。
    let other = Core::open(&path, clock).unwrap();
    set_reminder(&other, &next, "08:00");
    assert_eq!(err(&core, Command::Undo), ErrorCode::Conflict);
    assert_eq!(copies(&core, &id).len(), 2, "nothing discarded");
}

// ---------- 固定日程的积压与退出条件 ----------

/// UX17：每周一固定重复，12 月 14 日未完成，离线到 28 日，重复唤醒。
#[test]
fn ux17_backlog_is_caught_up_in_order_and_rescheduling_does_not_regenerate() {
    let (core, clock) = at("2026-12-14");
    let id = anytime(&core, "周一例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    assert_eq!(occurrence_dates(&core, &id), ["2026-12-14"]);
    let made = wake(&core, &clock, "2026-12-28");
    assert_eq!(made.len(), 2);
    assert_eq!(
        occurrence_dates(&core, &id),
        ["2026-12-14", "2026-12-21", "2026-12-28"]
    );
    for _ in 0..3 {
        assert!(core
            .notify_system_event(SystemEvent::Wake)
            .unwrap()
            .generated
            .is_empty());
        assert!(core
            .notify_system_event(SystemEvent::Launch)
            .unwrap()
            .generated
            .is_empty());
    }
    let c = copies(&core, &id);
    let template_before = row(&core, &id);
    on(&core, &[&c[1].id], "2027-01-06");
    assert_eq!(row(&core, &id), template_before, "template unchanged");
    assert_eq!(occurrence(&row(&core, &c[1].id)), "2026-12-21", "key stays");
    clock.set("2026-12-29");
    core.notify_system_event(SystemEvent::Tick).unwrap();
    assert_eq!(
        occurrence_dates(&core, &id),
        ["2026-12-14", "2026-12-21", "2026-12-28"]
    );
    // 三份都在今天（14、28）或计划（改到 1 月 6 日的 21 日那份）。
    assert_eq!(occurrences(&core, View::Today, &c[0].id), 1);
    assert_eq!(views_of(&core, &c[1].id), vec![View::Upcoming]);
}

/// UX16：每月 15 日截止、提前 5 天；次日归档，1 月 8 日提前完成 1 月期次，10 日重启两次。
#[test]
fn ux16_early_completion_is_not_regenerated_on_restart() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.db");
    let clock = ManualClock::new("2026-12-18");
    let core = Core::open(&path, clock.clone()).unwrap();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    core.set_log_mode(LogMode::NextDay).unwrap();
    let id = anytime(&core, "交房租");
    set_repeat(
        &core,
        &id,
        RepeatSpec {
            lead_days: Some(5),
            ..schedule("FREQ=MONTHLY;BYMONTHDAY=15")
        },
    );
    clock.set("2027-01-08");
    core.notify_system_event(SystemEvent::Tick).unwrap();
    let f = forecasts(&core);
    assert_eq!(f[0], ("2027-01-10".into(), Some("2027-01-15".into())));
    let made = run(
        &core,
        Command::CompleteOccurrence {
            id: id.clone(),
            date: "2027-01-15".into(),
        },
    )
    .created_id()
    .unwrap();
    drop(core);

    clock.set("2027-01-10");
    for _ in 0..2 {
        let core = Core::open(&path, clock.clone()).unwrap();
        let report = core.notify_system_event(SystemEvent::Launch).unwrap();
        assert!(
            report.generated.is_empty(),
            "10th does not regenerate January"
        );
        let logbook: Vec<ItemRow> = core
            .view(&ViewKey::System(View::Logbook))
            .unwrap()
            .rows()
            .cloned()
            .collect();
        assert_eq!(logbook.len(), 1, "January appears once in the logbook");
        assert_eq!(logbook[0].id, made);
        assert_eq!(
            core.repeat_rule(&id).unwrap().next_date.as_deref(),
            Some("2027-02-15")
        );
        let f = forecasts(&core);
        assert_eq!(f[0], ("2027-02-10".into(), Some("2027-02-15".into())));
    }
    let core = Core::open(&path, clock.clone()).unwrap();
    clock.set("2027-02-10");
    let made = core
        .notify_system_event(SystemEvent::Tick)
        .unwrap()
        .generated;
    assert_eq!(made.len(), 1);
    let c = row(&core, &made[0]);
    assert_eq!(start(&c).as_deref(), Some("2027-02-10"));
    assert_eq!(c.deadline.as_deref(), Some("2027-02-15"));
}

/// UX19 经过真实生成：1 月 31 日固定每月，2 月 28 日之后回到 3 月 31 日；
/// 2024 年 2 月 29 日每年，2028 年回到 2 月 29 日。
#[test]
fn ux19_month_end_and_leap_day_through_generation() {
    let (core, clock) = at("2027-01-31");
    let m = anytime(&core, "月末对账");
    set_repeat(&core, &m, schedule("FREQ=MONTHLY"));
    wake(&core, &clock, "2027-03-31");
    assert_eq!(
        occurrence_dates(&core, &m),
        ["2027-01-31", "2027-02-28", "2027-03-31"]
    );
    let y = anytime(&core, "闰日");
    set_repeat(
        &core,
        &y,
        RepeatSpec {
            anchor: Some("2024-02-29".into()),
            ..schedule("FREQ=YEARLY")
        },
    );
    assert_eq!(
        core.repeat_rule(&y).unwrap().next_date.as_deref(),
        Some("2028-02-29"),
        "2027-02-28 is already past on 2027-03-31"
    );
    wake(&core, &clock, "2028-02-29");
    assert_eq!(occurrence_dates(&core, &y), ["2028-02-29"]);
}

/// 退出条件「撤销不重生」：撤销完成、撤销删除之后重跑 DayClock，不生成第二份。
#[test]
fn undoing_complete_or_delete_of_a_copy_never_regenerates_it() {
    let (core, clock) = at("2026-12-21");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let c = copies(&core, &id)[0].id.clone();
    complete(&core, &[&c]);
    undo(&core);
    delete(&core, &[&c]);
    assert!(core
        .notify_system_event(SystemEvent::Launch)
        .unwrap()
        .generated
        .is_empty());
    undo(&core);
    clock.set("2026-12-22");
    assert!(core
        .notify_system_event(SystemEvent::Tick)
        .unwrap()
        .generated
        .is_empty());
    assert_eq!(occurrence_dates(&core, &id), ["2026-12-21"]);
    // 永久删除后墓碑仍占着期次键：不复活，也不生成新的一份。
    core.debug_tombstone(&c).unwrap();
    assert!(core
        .notify_system_event(SystemEvent::Wake)
        .unwrap()
        .generated
        .is_empty());
    assert!(occurrence_dates(&core, &id).is_empty());
}

#[test]
fn a_trashed_template_stops_generating_until_restored() {
    let (core, clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    delete(&core, &[&id]);
    assert!(forecasts(&core).is_empty());
    assert!(wake(&core, &clock, "2026-12-21").is_empty());
    run(
        &core,
        Command::Restore {
            ids: vec![id.clone()],
            to: None,
        },
    );
    // 恢复后从未过去的出现日继续，不补回收期间的期次。
    assert!(wake(&core, &clock, "2026-12-22").is_empty());
    assert_eq!(wake(&core, &clock, "2026-12-28").len(), 1);
}

#[test]
fn dayclock_generation_is_not_an_undo_step_and_is_searchable() {
    let (core, clock) = at("2026-12-18");
    let id = anytime(&core, "独特标题甲乙");
    set_repeat(&core, &id, schedule("FREQ=DAILY"));
    let label = core.history().undo_label().map(str::to_owned);
    let made = wake(&core, &clock, "2026-12-19");
    assert_eq!(made.len(), 1);
    assert_eq!(core.history().undo_label().map(str::to_owned), label);
    let hits = core
        .search("独特标题甲乙", errand_core::SearchScope::QuickFind)
        .unwrap();
    assert!(hits.iter().any(|h| h.id == made[0]));
}

// ---------- I4：「重复」列表（Quick Find 的 repeating，Things 的 Repeating 列表） ----------

fn next_appear(r: &ItemRow) -> Option<String> {
    r.repeat.as_ref().and_then(|x| x.next_appear.clone())
}

/// 分组像随时：先是不属于领域和项目的模板，再按侧栏顺序的领域、项目；组内按下一次出现排序；
/// 暂停的和等待中的（完成后模式等当前副本完成）在最后的「已暂停」组。
#[test]
fn the_repeating_list_groups_like_anytime_orders_by_next_occurrence_and_puts_paused_last() {
    let (core, _clock) = at("2026-12-21"); // 周一
    let family = area(&core, "家庭");
    let work = project(&core, "工作");
    let loose_late = anytime(&core, "交房租");
    let loose_soon = anytime(&core, "倒垃圾");
    let checkup = new_in(&core, "体检", CreateTarget::Area(family.clone()));
    let passport = new_in(&core, "换护照", CreateTarget::Area(family.clone()));
    let recap = new_in(&core, "写月报", CreateTarget::Project(work.clone()));
    let paused = anytime(&core, "浇花");
    let waiting = anytime(&core, "理发");
    let plain = anytime(&core, "不重复");
    set_repeat(&core, &loose_late, schedule("FREQ=MONTHLY;BYMONTHDAY=1"));
    set_repeat(&core, &loose_soon, schedule("FREQ=WEEKLY;BYDAY=TH"));
    set_repeat(
        &core,
        &checkup,
        schedule("FREQ=YEARLY;BYMONTH=9;BYMONTHDAY=2"),
    );
    set_repeat(&core, &passport, schedule("FREQ=MONTHLY;BYMONTHDAY=9"));
    let mut lead = schedule("FREQ=MONTHLY;BYMONTHDAY=15");
    lead.lead_days = Some(10);
    set_repeat(&core, &recap, lead);
    set_repeat(&core, &paused, schedule("FREQ=DAILY"));
    run(
        &core,
        Command::PauseRepeat {
            ids: vec![paused.clone()],
        },
    );
    set_repeat(&core, &waiting, after_completion("FREQ=WEEKLY"));

    let list = core.repeating_list().unwrap();
    let shape: Vec<(SectionKind, Vec<String>)> = list
        .sections
        .iter()
        .map(|s| {
            (
                s.kind.clone(),
                s.rows.iter().map(|r| r.title.clone()).collect(),
            )
        })
        .collect();
    assert_eq!(
        shape,
        vec![
            (SectionKind::Plain, vec!["倒垃圾".into(), "交房租".into()]),
            (
                SectionKind::Container {
                    kind: ContainerKind::Project,
                    id: work.clone(),
                    title: "工作".into(),
                    evening: false,
                },
                vec!["写月报".into()]
            ),
            (
                SectionKind::Container {
                    kind: ContainerKind::Area,
                    id: family.clone(),
                    title: "家庭".into(),
                    evening: false,
                },
                vec!["换护照".into(), "体检".into()]
            ),
            (SectionKind::Paused, vec!["浇花".into(), "理发".into()]),
        ],
        "plain, then groups in sidebar order (loose projects before areas), paused last"
    );
    let rows: Vec<&ItemRow> = list.rows().collect();
    assert!(rows.iter().all(|r| r.id != plain), "only templates");
    assert!(rows
        .iter()
        .all(|r| r.repeat.as_ref().unwrap().kind == RepeatKind::Template));
    let by_title = |t: &str| rows.iter().find(|r| r.title == t).unwrap();
    assert_eq!(
        next_appear(by_title("倒垃圾")).as_deref(),
        Some("2026-12-24")
    );
    assert_eq!(
        next_appear(by_title("交房租")).as_deref(),
        Some("2027-01-01")
    );
    // 提前 10 天：15 日截止，5 日出现；12 月 15 日已过，下一次是 1 月 5 日。
    assert_eq!(
        next_appear(by_title("写月报")).as_deref(),
        Some("2027-01-05")
    );
    assert_eq!(
        next_appear(by_title("换护照")).as_deref(),
        Some("2027-01-09")
    );
    assert_eq!(next_appear(by_title("体检")).as_deref(), Some("2027-09-02"));
    // 完成后模式：首份今天就出现了，没有排好的下一次。
    assert_eq!(next_appear(by_title("理发")), None);
}

/// 落实过的期次（提前完成）不再是「下一次」；模板回收后不在列表里；停止后也不在。
#[test]
fn the_next_occurrence_skips_consumed_keys_and_trashed_or_stopped_templates_leave_the_list() {
    let (core, _clock) = at("2026-12-21");
    let a = anytime(&core, "周会");
    let b = anytime(&core, "月报");
    let c = anytime(&core, "复盘");
    set_repeat(&core, &a, schedule("FREQ=WEEKLY;BYDAY=TH"));
    set_repeat(&core, &b, schedule("FREQ=MONTHLY;BYMONTHDAY=1"));
    set_repeat(&core, &c, schedule("FREQ=MONTHLY;BYMONTHDAY=2"));
    run(
        &core,
        Command::CompleteOccurrence {
            id: a.clone(),
            date: "2026-12-24".into(),
        },
    );
    let list = core.repeating_list().unwrap();
    let weekly = list.rows().find(|r| r.id == a).unwrap();
    assert_eq!(next_appear(weekly).as_deref(), Some("2026-12-31"));
    delete(&core, &[&b]);
    run(
        &core,
        Command::StopRepeat {
            ids: vec![c.clone()],
        },
    );
    let ids: Vec<String> = core
        .repeating_list()
        .unwrap()
        .rows()
        .map(|r| r.id.clone())
        .collect();
    assert_eq!(ids, vec![a]);
}

/// N13 对照 Things（文章 2803564「Templates and their copies appear in the Repeating list」；
/// 博客 2026-08「The list will show the repeating to-dos themselves, and also any upcoming copies they've generated」）：
/// 提前生成的、排在以后的副本也在「重复」列表里，和模板一样按日期排在所属的组里；
/// 今天的、已完成的副本，以及停止了的规则的副本不在。
#[test]
fn the_repeating_list_also_shows_upcoming_copies_by_date() {
    let (core, _clock) = at("2026-12-21"); // 周一
    let family = area(&core, "家庭");
    let weekly = anytime(&core, "倒垃圾");
    let monthly = new_in(&core, "交水费", CreateTarget::Area(family.clone()));
    let daily = anytime(&core, "浇花");
    let stopped = anytime(&core, "旧习惯");
    set_repeat(&core, &weekly, schedule("FREQ=WEEKLY;BYDAY=TH"));
    set_repeat(&core, &monthly, schedule("FREQ=MONTHLY;BYMONTHDAY=9"));
    set_repeat(&core, &daily, schedule("FREQ=DAILY"));
    set_repeat(&core, &stopped, schedule("FREQ=WEEKLY;BYDAY=FR"));
    let next = |id: &String| {
        run(&core, Command::CreateNextOccurrence { id: id.clone() })
            .created_id()
            .expect("copy")
    };
    let thursday = next(&weekly);
    let ninth = next(&monthly);
    let friday = next(&stopped);
    run(
        &core,
        Command::StopRepeat {
            ids: vec![stopped.clone()],
        },
    );
    let today_copy = copies(&core, &daily).remove(0).id;

    let list = core.repeating_list().unwrap();
    let shape: Vec<Vec<String>> = list
        .sections
        .iter()
        .map(|s| s.rows.iter().map(|r| r.id.clone()).collect())
        .collect();
    assert_eq!(
        shape,
        vec![
            // 浇花明天出现；倒垃圾的副本 24 日，模板的下一次是 31 日。
            vec![daily.clone(), thursday.clone(), weekly.clone()],
            vec![ninth.clone(), monthly.clone()],
        ],
        "copies sit with the templates in date order"
    );
    let rows: Vec<&ItemRow> = list.rows().collect();
    let copy = rows.iter().find(|r| r.id == thursday).unwrap();
    assert_eq!(copy.repeat.as_ref().unwrap().kind, RepeatKind::Copy);
    assert_eq!(
        next_appear(copy).as_deref(),
        Some("2026-12-24"),
        "the copy's date for the chip"
    );
    assert!(
        rows.iter().all(|r| r.id != today_copy),
        "today's copy is in Today, not upcoming"
    );
    assert!(
        rows.iter().all(|r| r.id != friday),
        "a stopped rule's copies are ordinary to-dos now"
    );

    run(
        &core,
        Command::Complete {
            ids: vec![thursday.clone()],
        },
    );
    assert!(
        core.repeating_list()
            .unwrap()
            .rows()
            .all(|r| r.id != thursday),
        "closed copies leave"
    );
}

/// L4 对照 Things（文章 2803564「Add reminders」）：模板上设的提醒，每份副本出现那天都带着同一个时刻；
/// 改规则里的提醒只影响以后的副本，已生成的不变。
#[test]
fn copies_take_the_reminder_from_the_template_and_edits_apply_to_later_copies() {
    let (core, clock) = at("2026-12-18");
    let id = anytime(&core, "吃药");
    set_repeat(
        &core,
        &id,
        RepeatSpec {
            reminder_time: Some("08:30".into()),
            ..schedule("FREQ=WEEKLY;BYDAY=MO")
        },
    );
    let first = wake(&core, &clock, "2026-12-21");
    assert_eq!(first.len(), 1);
    assert_eq!(
        row(&core, &first[0]).reminder_time.as_deref(),
        Some("08:30")
    );
    run(
        &core,
        Command::EditRepeat {
            id: id.clone(),
            spec: RepeatSpec {
                reminder_time: Some("07:00".into()),
                ..schedule("FREQ=WEEKLY;BYDAY=MO")
            },
        },
    );
    let next = wake(&core, &clock, "2026-12-28");
    assert_eq!(next.len(), 1);
    assert_eq!(row(&core, &next[0]).reminder_time.as_deref(), Some("07:00"));
    assert_eq!(
        row(&core, &first[0]).reminder_time.as_deref(),
        Some("08:30"),
        "the copy already made keeps its own reminder"
    );
}

/// L4 对照 Things（文章 2803564 Q&A）：副本已经有模板管着，不能再设重复。核心拒绝，不只是菜单置灰。
#[test]
fn a_copy_cannot_be_made_to_repeat() {
    let (core, _clock) = at("2026-12-21");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let copy = copies(&core, &id).remove(0);
    assert_eq!(
        err(
            &core,
            Command::SetRepeat {
                id: copy.id.clone(),
                spec: schedule("FREQ=DAILY"),
            }
        ),
        ErrorCode::InvalidArgument
    );
    assert_eq!(
        row(&core, &copy.id).repeat.as_ref().unwrap().kind,
        RepeatKind::Copy
    );
}

// ---------- 预测行的单行读法（N56） ----------

/// 「重复」列表里模板那一行（行首的日期块就是 `next_appear`）。
fn repeating_row(core: &Core, id: &str) -> ItemRow {
    core.repeating_list()
        .unwrap()
        .sections
        .into_iter()
        .flat_map(|s| s.rows)
        .find(|r| r.id == id)
        .expect("template is in the repeating list")
}

fn listed_next_appear(core: &Core, id: &str) -> Option<String> {
    repeating_row(core, id).repeat.and_then(|r| r.next_appear)
}

/// N56：单行读法合成的预测行与计划视图里同一期的行**逐字段**相同——lead-day/deadline/reminder
/// 只有 `RuleRow::appear`/`deadline` 一处数学。
#[test]
fn item_or_forecast_matches_the_plan_row_field_for_field() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "交房租");
    set_repeat(
        &core,
        &id,
        RepeatSpec {
            lead_days: Some(5),
            reminder_time: Some("09:00".into()),
            ..schedule("FREQ=MONTHLY;BYMONTHDAY=15")
        },
    );
    let key = "2027-01-15";
    let fid = format!("{id}@{key}");
    let plan = upcoming_rows(&core)
        .into_iter()
        .map(|(_, r)| r)
        .find(|r| r.id == fid)
        .expect("the plan forecasts this occurrence");
    let got = core.item_or_forecast(&fid).unwrap();
    assert_eq!(got, plan, "one source of the forecast maths");
    // 数学本身：出现日 = 期次 − 提前天数，截止日 = 期次，提醒来自规则。
    assert_eq!(start(&got).as_deref(), Some("2027-01-10"));
    assert_eq!(got.deadline.as_deref(), Some(key));
    assert_eq!(got.reminder_time.as_deref(), Some("09:00"));
    // 另一条走同一套 RuleRow 数学的公开读法（C4 排提醒）给同样的三个值。
    let occ = core
        .occurrences_between("2027-01-01", "2027-01-31")
        .unwrap()
        .into_iter()
        .find(|o| o.template_id == id)
        .expect("the occurrence is pending");
    assert_eq!(start(&got).as_deref(), Some(occ.appear.as_str()));
    assert_eq!(got.deadline, occ.deadline);
    assert_eq!(got.reminder_time, occ.reminder_time);
}

/// 没有提前天数：出现日就是期次，没有截止日；身份是这一期的预测行。
#[test]
fn item_or_forecast_without_lead_days_has_no_deadline() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let got = core.item_or_forecast(&format!("{id}@2026-12-21")).unwrap();
    assert_eq!(start(&got).as_deref(), Some("2026-12-21"));
    assert_eq!(got.deadline, None);
    assert_eq!(got.status, ItemStatus::Open);
    assert_eq!(got.title, "例会");
    let rep = got.repeat.as_ref().unwrap();
    assert_eq!(rep.kind, RepeatKind::Forecast);
    assert_eq!(rep.template_id, id);
    assert_eq!(rep.rule_id, core.repeat_rule(&id).unwrap().id);
    assert_eq!(rep.occurrence_date.as_deref(), Some("2026-12-21"));
}

/// 普通项、模板、副本：新读法与 `item()` 逐字段一致（纯增量，不改既有语义）。
#[test]
fn item_or_forecast_delegates_plain_ids_to_item() {
    let (core, _clock) = at("2026-12-21");
    let plain = inbox_todo(&core, "买牛奶");
    let template = anytime(&core, "例会");
    set_repeat(&core, &template, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let copy = copies(&core, &template).remove(0).id;
    for id in [plain, template, copy] {
        assert_eq!(
            core.item_or_forecast(&id).unwrap(),
            core.item(&id).unwrap(),
            "{id}"
        );
    }
}

/// 期次不是日子、模板不存在、模板没有规则、模板已彻底删除：都照 `item()` 的约定报 `not_found`。
#[test]
fn item_or_forecast_rejects_ids_it_cannot_synthesise() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, schedule("FREQ=WEEKLY;BYDAY=MO"));
    let plain = anytime(&core, "没有规则");
    let gone = anytime(&core, "删掉的");
    set_repeat(&core, &gone, schedule("FREQ=WEEKLY;BYDAY=MO"));
    run(
        &core,
        Command::DeleteForever {
            ids: vec![gone.clone()],
        },
    );
    for bad in [
        format!("{id}@not-a-day"),
        format!("{id}@2026-13-45"),
        "missing@2026-12-21".to_string(),
        format!("{plain}@2026-12-21"),
        format!("{gone}@2026-12-21"),
    ] {
        assert_eq!(
            core.item_or_forecast(&bad).unwrap_err().code(),
            ErrorCode::NotFound,
            "{bad}"
        );
    }
}

/// N56：模板下一期的出现日＝「重复」列表行首的日期块，落实或跳过期次后往后走一期
/// （不是规则游标 `next_date`）。
#[test]
fn next_appear_is_the_repeating_lists_date_block() {
    let (core, _clock) = at("2026-12-18");
    let id = anytime(&core, "交房租");
    set_repeat(
        &core,
        &id,
        RepeatSpec {
            lead_days: Some(5),
            ..schedule("FREQ=MONTHLY;BYMONTHDAY=15")
        },
    );
    assert_eq!(
        core.next_appear(&id).unwrap().as_deref(),
        Some("2027-01-10")
    );
    assert_eq!(
        core.next_appear(&id).unwrap(),
        listed_next_appear(&core, &id)
    );
    run(&core, Command::CreateNextOccurrence { id: id.clone() });
    assert_eq!(
        core.next_appear(&id).unwrap().as_deref(),
        Some("2027-02-10")
    );
    assert_eq!(
        core.next_appear(&id).unwrap(),
        listed_next_appear(&core, &id)
    );
    run(
        &core,
        Command::SkipOccurrence {
            id: id.clone(),
            date: "2027-02-15".into(),
        },
    );
    assert_eq!(
        core.next_appear(&id).unwrap().as_deref(),
        Some("2027-03-10")
    );
    assert_eq!(
        core.next_appear(&id).unwrap(),
        listed_next_appear(&core, &id)
    );
}

/// 没有下一期可显示时为空：普通项、完成后模式（等当前副本）、停掉的规则。
#[test]
fn next_appear_is_none_without_an_upcoming_occurrence() {
    let (core, _clock) = at("2026-12-18");
    let plain = anytime(&core, "买牛奶");
    assert_eq!(core.next_appear(&plain).unwrap(), None);
    let waiting = anytime(&core, "完成后");
    set_repeat(&core, &waiting, after_completion("FREQ=DAILY;INTERVAL=3"));
    assert_eq!(core.next_appear(&waiting).unwrap(), None);
    assert_eq!(
        core.next_appear(&waiting).unwrap(),
        listed_next_appear(&core, &waiting)
    );
    let stopped = anytime(&core, "停掉的");
    set_repeat(&core, &stopped, schedule("FREQ=WEEKLY;BYDAY=MO"));
    run(
        &core,
        Command::StopRepeat {
            ids: vec![stopped.clone()],
        },
    );
    assert_eq!(core.next_appear(&stopped).unwrap(), None);
}
