//! N27：把重复任务挪到别的日子（Things 3.23 的 Make Exception / Update Rule）。
//! 「只改这一次」是日期命令本身：预测行（`模板@期次`）先落实成副本再改期；「更新规则」是 `repeat.reschedule`。
//! 要不要问由 `reschedule_question` 判断：固定日程、挪到日程里没有的日子才问。

mod support;

use errand_core::{
    Command, Core, DayStep, ErrorCode, ItemRow, ManualClock, RepeatKind, RepeatMode, RepeatRule,
    RepeatSpec, RescheduleTo, SystemEvent, View, ViewKey, When, WhenInput,
};
use support::*;

/// 默认的今天：2026-12-18 周五。
fn repeating(rrule: &str) -> (Core, ManualClock, String) {
    repeating_from(D, rrule, None)
}

fn repeating_from(day: &str, rrule: &str, lead: Option<i64>) -> (Core, ManualClock, String) {
    let (core, clock) = core();
    clock.set(day);
    core.notify_system_event(SystemEvent::Launch).unwrap();
    let id = anytime(&core, "例会");
    set_repeat(&core, &id, RepeatMode::Schedule, rrule, lead);
    (core, clock, id)
}

fn set_repeat(core: &Core, id: &str, mode: RepeatMode, rrule: &str, lead_days: Option<i64>) {
    run(
        core,
        Command::SetRepeat {
            id: id.into(),
            spec: RepeatSpec {
                mode,
                rrule: rrule.into(),
                anchor: None,
                lead_days,
                reminder_time: None,
            },
        },
    );
}

fn at(template: &str, key: &str) -> String {
    format!("{template}@{key}")
}

fn to_day(day: &str) -> RescheduleTo {
    RescheduleTo::When(WhenInput::On(day.into()))
}

fn asks(core: &Core, id: &str, to: RescheduleTo) -> bool {
    core.reschedule_question(&[id.to_owned()], &to)
        .unwrap()
        .is_some()
}

fn update(core: &Core, id: &str, day: &str) {
    run(
        core,
        Command::RescheduleRule {
            ids: vec![id.into()],
            to: to_day(day),
        },
    );
}

fn start(r: &ItemRow) -> Option<String> {
    match &r.when {
        When::On { date, .. } => Some(date.clone()),
        _ => None,
    }
}

/// 计划里这条规则的行：(开始日, 种类)。
fn planned(core: &Core) -> Vec<(String, RepeatKind)> {
    core.view(&ViewKey::System(View::Upcoming))
        .unwrap()
        .rows()
        .filter_map(|r| Some((start(r)?, r.repeat.as_ref()?.kind)))
        .collect()
}

fn dates(core: &Core, n: usize) -> Vec<String> {
    planned(core).into_iter().take(n).map(|(d, _)| d).collect()
}

fn kinds(core: &Core, n: usize) -> Vec<RepeatKind> {
    planned(core).into_iter().take(n).map(|(_, k)| k).collect()
}

fn copies(core: &Core, template: &str) -> Vec<ItemRow> {
    core.repeat_copies(&core.repeat_rule(template).unwrap().id)
        .unwrap()
}

/// 规则、副本、计划的完整内容：撤销、重做前后逐字比较（版本号除外）。
fn snapshot(core: &Core, template: &str) -> (RepeatRule, Vec<ItemRow>, Vec<ItemRow>) {
    let plain = |mut r: ItemRow| {
        r.version = 0;
        r
    };
    (
        core.repeat_rule(template).unwrap(),
        copies(core, template).into_iter().map(plain).collect(),
        core.view(&ViewKey::System(View::Upcoming))
            .unwrap()
            .rows()
            .cloned()
            .map(plain)
            .collect(),
    )
}

/// 一次命令一个撤销组：撤销回到原样，重做回到改后的样子。
fn check_undo(core: &Core, template: &str, label: &str, change: impl FnOnce()) {
    let before = snapshot(core, template);
    change();
    assert_eq!(core.history().undo_label(), Some(label));
    let after = snapshot(core, template);
    assert_ne!(before, after, "the command changed something");
    undo(core);
    assert_eq!(snapshot(core, template), before, "undo restores exactly");
    run(core, Command::Redo);
    assert_eq!(snapshot(core, template), after, "redo restores exactly");
}

const F: RepeatKind = RepeatKind::Forecast;
const C: RepeatKind = RepeatKind::Copy;

// ---------- 只改这一次：日期命令作用于预测行 ----------

#[test]
fn redating_an_occurrence_makes_its_copy_and_leaves_the_rule_alone() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    let rule = core.repeat_rule(&t).unwrap();
    let out = run(
        &core,
        Command::SetWhen {
            ids: vec![at(&t, "2026-12-21")],
            when: WhenInput::On("2026-12-22".into()),
        },
    );
    let copy = row(&core, &out.created_id().expect("the copy"));
    assert_eq!(start(&copy).as_deref(), Some("2026-12-22"));
    let info = copy.repeat.unwrap();
    assert_eq!(info.kind, C);
    assert_eq!(info.occurrence_date.as_deref(), Some("2026-12-21"));
    assert_eq!(core.repeat_rule(&t).unwrap(), rule);
    assert_eq!(dates(&core, 3), ["2026-12-22", "2026-12-28", "2027-01-04"]);
    assert_eq!(kinds(&core, 3), [C, F, F]);
    assert_eq!(
        out.change().ids,
        vec![copy.id],
        "no made-up id in the change"
    );
}

#[test]
fn every_date_command_redates_an_occurrence_in_one_undo_step() {
    let key = "2026-12-21";
    type Build = fn(Vec<String>) -> Command;
    let cases: [(Build, &str, Option<&str>); 5] = [
        (
            |ids| Command::SetWhen {
                ids,
                when: WhenInput::Today,
            },
            "when.today",
            Some("2026-12-18"),
        ),
        (
            |ids| Command::SetWhen {
                ids,
                when: WhenInput::Someday,
            },
            "when.someday",
            None,
        ),
        (
            |ids| Command::ShiftWhen {
                ids,
                step: DayStep::NextDay,
            },
            "when.next_day",
            Some("2026-12-22"),
        ),
        (
            |ids| Command::ShiftWhen {
                ids,
                step: DayStep::PrevWeek,
            },
            "when.prev_week",
            Some("2026-12-14"),
        ),
        (
            |ids| Command::JumpStart {
                ids,
                text: "2026-12-24 09:00".into(),
            },
            "when.jump_start",
            Some("2026-12-24"),
        ),
    ];
    for (command, label, day) in cases {
        let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
        check_undo(&core, &t, label, || {
            run(&core, command(vec![at(&t, key)]));
        });
        let made = copies(&core, &t);
        assert_eq!(made.len(), 1, "{label}");
        assert_eq!(start(&made[0]).as_deref(), day, "{label}");
    }
}

#[test]
fn redating_to_the_same_day_makes_no_copy() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    let out = run(
        &core,
        Command::SetWhen {
            ids: vec![at(&t, "2026-12-21")],
            when: WhenInput::On("2026-12-21".into()),
        },
    );
    assert!(out.unchanged());
    assert!(copies(&core, &t).is_empty());
}

#[test]
fn a_date_command_on_a_template_moves_its_next_occurrence() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    on(&core, &[&t], "2026-12-23");
    assert_eq!(dates(&core, 2), ["2026-12-23", "2026-12-28"]);
    assert_eq!(
        row(&core, &t).repeat.unwrap().kind,
        RepeatKind::Template,
        "the template itself has no date"
    );
}

#[test]
fn a_bad_occurrence_or_a_paused_template_is_refused_without_writing() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    let other = anytime(&core, "普通");
    let fails = |ids: Vec<String>| {
        core.execute(Command::SetWhen {
            ids,
            when: WhenInput::Today,
        })
        .unwrap_err()
        .code()
    };
    assert_eq!(
        fails(vec![other.clone(), at(&t, "2026-12-22")]),
        ErrorCode::InvalidArgument
    );
    assert_eq!(row(&core, &other).when, When::Anytime, "nothing written");
    run(
        &core,
        Command::PauseRepeat {
            ids: vec![t.clone()],
        },
    );
    assert_eq!(fails(vec![t.clone()]), ErrorCode::InvalidArgument);
}

// ---------- 要不要问 ----------

#[test]
fn a_fixed_schedule_asks_when_the_day_is_not_in_it() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO,WE");
    let mon = at(&t, "2026-12-21");
    assert!(asks(&core, &mon, to_day("2026-12-22")));
    assert!(asks(&core, &mon, RescheduleTo::When(WhenInput::Today)));
    assert!(asks(&core, &mon, RescheduleTo::When(WhenInput::Evening)));
    assert!(asks(&core, &mon, RescheduleTo::Step(DayStep::NextDay)));
    assert!(asks(&core, &mon, RescheduleTo::Text("tomorrow".into())));
    assert!(asks(&core, &t, to_day("2026-12-22")), "the template too");
    // 同一天、日程里本来就有的日子（Things iPhone 3.25.3）、没有日期：没有规则可改，不问。
    assert!(!asks(&core, &mon, to_day("2026-12-21")));
    assert!(!asks(&core, &mon, to_day("2026-12-23")));
    assert!(!asks(&core, &mon, RescheduleTo::Step(DayStep::NextWeek)));
    assert!(!asks(&core, &mon, RescheduleTo::When(WhenInput::Someday)));
    assert!(!asks(&core, &mon, RescheduleTo::When(WhenInput::Anytime)));

    let q = core
        .reschedule_question(std::slice::from_ref(&mon), &to_day("2026-12-22"))
        .unwrap()
        .unwrap();
    assert_eq!(q.template_id, t);
    assert_eq!(q.title, "例会");
    assert_eq!(q.from, "2026-12-21");
    assert_eq!(q.to, "2026-12-22");
    assert_eq!(q.occurrence_after, "2026-12-22");
}

#[test]
fn an_every_day_rule_and_plain_items_never_ask() {
    let (core, _, t) = repeating("FREQ=DAILY");
    let plain = anytime(&core, "普通");
    assert!(!asks(&core, &at(&t, "2026-12-20"), to_day("2026-12-25")));
    assert!(!asks(&core, &plain, to_day("2026-12-25")));
}

#[test]
fn a_generated_copy_never_asks() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=FR");
    let copy = copies(&core, &t)[0].id.clone();
    assert!(!asks(&core, &copy, to_day("2026-12-19")));
    on(&core, &[&copy], "2026-12-19");
    assert_eq!(dates(&core, 2), ["2026-12-19", "2026-12-25"]);
}

#[test]
fn after_completion_never_asks_and_the_template_moves_its_open_copy() {
    let (core, _) = core();
    let t = anytime(&core, "浇花");
    set_repeat(
        &core,
        &t,
        RepeatMode::AfterCompletion,
        "FREQ=DAILY;INTERVAL=7",
        None,
    );
    let copy = copies(&core, &t)[0].id.clone();
    for id in [&t, &copy] {
        assert!(!asks(&core, id, to_day("2026-12-20")));
    }
    let rule = core.repeat_rule(&t).unwrap();
    on(&core, &[&t], "2026-12-20");
    assert_eq!(start(&row(&core, &copy)).as_deref(), Some("2026-12-20"));
    assert_eq!(copies(&core, &t).len(), 1);
    assert_eq!(core.repeat_rule(&t).unwrap(), rule);
    let refused = core
        .execute(Command::RescheduleRule {
            ids: vec![t],
            to: to_day("2026-12-24"),
        })
        .unwrap_err();
    assert_eq!(refused.code(), ErrorCode::InvalidArgument);
}

/// 文章 2803564：「You can't, however, change the repeating schedule of a batch-selection.」
#[test]
fn several_repeating_rows_move_as_exceptions_without_asking() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    let plain = anytime(&core, "普通");
    let one = [plain.clone(), at(&t, "2026-12-21")];
    let two = [at(&t, "2026-12-21"), at(&t, "2026-12-28")];
    assert!(core
        .reschedule_question(&one, &to_day("2026-12-24"))
        .unwrap()
        .is_some());
    assert!(core
        .reschedule_question(&two, &to_day("2026-12-24"))
        .unwrap()
        .is_none());
    let refused = core
        .execute(Command::RescheduleRule {
            ids: two.to_vec(),
            to: to_day("2026-12-24"),
        })
        .unwrap_err();
    assert_eq!(refused.code(), ErrorCode::InvalidArgument);

    // 混选：普通的那项照常改期，重复的那项改规则，一个撤销组。
    check_undo(&core, &t, "repeat.reschedule", || {
        run(
            &core,
            Command::RescheduleRule {
                ids: one.to_vec(),
                to: to_day("2026-12-24"),
            },
        );
    });
    assert_eq!(start(&row(&core, &plain)).as_deref(), Some("2026-12-24"));
    undo(&core);
    assert_eq!(row(&core, &plain).when, When::Anytime);
}

// ---------- 更新规则：每种规则 ----------

/// 从 `today` 起设规则，把 `key` 这一期挪到 `to` 并更新规则：新规则的文字和之后的期次。
fn moved(today: &str, rrule: &str, key: &str, to: &str) -> (String, Vec<String>) {
    let (core, _, t) = repeating_from(today, rrule, None);
    check_undo(&core, &t, "repeat.reschedule", || {
        update(&core, &at(&t, key), to)
    });
    let rule = core.repeat_rule(&t).unwrap();
    assert_eq!(rule.next_date.as_deref(), Some(to));
    let next = errand_core::repeat_dates(&rule.rrule, &rule.anchor_date, None, 4).unwrap();
    (rule.rrule, next)
}

#[test]
fn weekly_moves_to_the_new_weekday() {
    let (rule, next) = moved(D, "FREQ=WEEKLY;BYDAY=MO", "2026-12-21", "2026-12-22");
    assert_eq!(rule, "FREQ=WEEKLY;BYDAY=TU");
    assert_eq!(
        next,
        ["2026-12-22", "2026-12-29", "2027-01-05", "2027-01-12"]
    );
}

#[test]
fn weekly_with_several_days_moves_only_that_day() {
    let (rule, next) = moved(D, "FREQ=WEEKLY;BYDAY=MO,WE,FR", "2026-12-21", "2026-12-22");
    assert_eq!(rule, "FREQ=WEEKLY;BYDAY=TU,WE,FR");
    assert_eq!(next[..3], ["2026-12-22", "2026-12-23", "2026-12-25"]);
}

#[test]
fn every_other_week_follows_the_new_week() {
    let (rule, next) = moved(
        D,
        "FREQ=WEEKLY;INTERVAL=2;BYDAY=FR",
        "2027-01-01",
        "2027-01-06",
    );
    assert_eq!(rule, "FREQ=WEEKLY;INTERVAL=2;BYDAY=WE");
    assert_eq!(next[..3], ["2027-01-06", "2027-01-20", "2027-02-03"]);
}

#[test]
fn every_n_days_counts_from_the_new_day() {
    let (rule, next) = moved(D, "FREQ=DAILY;INTERVAL=3", "2026-12-21", "2026-12-22");
    assert_eq!(rule, "FREQ=DAILY;INTERVAL=3");
    assert_eq!(next[..3], ["2026-12-22", "2026-12-25", "2026-12-28"]);
}

#[test]
fn monthly_moves_to_the_new_day_of_the_month() {
    let (rule, next) = moved(D, "FREQ=MONTHLY;BYMONTHDAY=20", "2026-12-20", "2026-12-22");
    assert_eq!(rule, "FREQ=MONTHLY;BYMONTHDAY=22");
    assert_eq!(next[..2], ["2026-12-22", "2027-01-22"]);
    // 不带 BYMONTHDAY：跟着锚点。
    let (_, next) = moved("2026-12-18", "FREQ=MONTHLY", "2027-01-18", "2027-01-20");
    assert_eq!(next[..2], ["2027-01-20", "2027-02-20"]);
}

#[test]
fn month_end_clamps_after_the_move_and_comes_back() {
    // 15 日挪到 1 月 31 日：以后每月 31 日，2 月落到 28 日，3 月又是 31 日。
    let (rule, next) = moved(
        "2027-01-10",
        "FREQ=MONTHLY;BYMONTHDAY=15",
        "2027-01-15",
        "2027-01-31",
    );
    assert_eq!(rule, "FREQ=MONTHLY;BYMONTHDAY=31");
    assert_eq!(
        next,
        ["2027-01-31", "2027-02-28", "2027-03-31", "2027-04-30"]
    );
    // 落到月末的那一期（31 日规则的 2 月 28 日）挪到 3 月 1 日：以后每月 1 日。
    let (rule, next) = moved(
        "2027-02-10",
        "FREQ=MONTHLY;BYMONTHDAY=31",
        "2027-02-28",
        "2027-03-01",
    );
    assert_eq!(rule, "FREQ=MONTHLY;BYMONTHDAY=1");
    assert_eq!(next[..2], ["2027-03-01", "2027-04-01"]);
    // 「最后一天」挪到前一天：以后每月那一天。
    let (rule, _) = moved(
        "2027-01-10",
        "FREQ=MONTHLY;BYMONTHDAY=-1",
        "2027-01-31",
        "2027-01-30",
    );
    assert_eq!(rule, "FREQ=MONTHLY;BYMONTHDAY=30");
}

#[test]
fn monthly_nth_weekday_stays_an_nth_weekday() {
    let (rule, next) = moved(D, "FREQ=MONTHLY;BYDAY=3TU", "2027-01-19", "2027-01-20");
    assert_eq!(rule, "FREQ=MONTHLY;BYDAY=3WE");
    assert_eq!(next[..2], ["2027-01-20", "2027-02-17"]);
    // 第五个不是每个月都有：写成最后一个。
    let (rule, next) = moved(D, "FREQ=MONTHLY;BYDAY=4TU", "2027-01-26", "2027-01-29");
    assert_eq!(rule, "FREQ=MONTHLY;BYDAY=-1FR");
    assert_eq!(next[..2], ["2027-01-29", "2027-02-26"]);
    let (rule, _) = moved(D, "FREQ=MONTHLY;BYDAY=-1FR", "2027-02-26", "2027-02-25");
    assert_eq!(rule, "FREQ=MONTHLY;BYDAY=-1TH");
    let (rule, _) = moved(D, "FREQ=MONTHLY;BYDAY=-1FR", "2027-01-29", "2027-02-01");
    assert_eq!(rule, "FREQ=MONTHLY;BYDAY=1MO");
}

#[test]
fn the_last_workday_becomes_a_plain_day_of_the_month() {
    let (rule, _) = moved(
        D,
        "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
        "2026-12-31",
        "2026-12-30",
    );
    assert_eq!(rule, "FREQ=MONTHLY;BYMONTHDAY=30");
}

#[test]
fn only_the_matching_day_rule_of_several_changes() {
    let (rule, next) = moved(
        D,
        "FREQ=MONTHLY;BYMONTHDAY=1,15\nFREQ=MONTHLY;BYDAY=3TU",
        "2027-01-01",
        "2027-01-05",
    );
    assert_eq!(rule, "FREQ=MONTHLY;BYMONTHDAY=5,15\nFREQ=MONTHLY;BYDAY=3TU");
    assert_eq!(next[..3], ["2027-01-05", "2027-01-15", "2027-01-19"]);
}

#[test]
fn yearly_moves_month_and_day() {
    let (rule, next) = moved(
        D,
        "FREQ=YEARLY;BYMONTH=12;BYMONTHDAY=31",
        "2026-12-31",
        "2027-01-02",
    );
    assert_eq!(rule, "FREQ=YEARLY;BYMONTH=1;BYMONTHDAY=2");
    assert_eq!(next[..2], ["2027-01-02", "2028-01-02"]);
    let (rule, _) = moved(
        D,
        "FREQ=YEARLY;BYMONTH=3,9;BYMONTHDAY=15",
        "2027-03-15",
        "2027-03-20",
    );
    assert_eq!(
        rule,
        "FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=20\nFREQ=YEARLY;BYMONTH=9;BYMONTHDAY=15"
    );
}

#[test]
fn leap_day_rules_move_and_move_onto_the_leap_day() {
    // 2 月 29 日的规则在平年落到 2 月 28 日；把那一期挪到 3 月 1 日。
    let rule = "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=29";
    let (new, next) = moved("2027-02-01", rule, "2027-02-28", "2027-03-01");
    assert_eq!(new, "FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=1");
    assert_eq!(next[..2], ["2027-03-01", "2028-03-01"]);
    // 挪到 2028-02-29：以后每年 2 月 29 日，平年是 28 日。
    let rule = "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=20";
    let (new, next) = moved("2028-02-01", rule, "2028-02-20", "2028-02-29");
    assert_eq!(new, "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=29");
    assert_eq!(next[..2], ["2028-02-29", "2029-02-28"]);
}

// ---------- 更新规则：前面、中间的期次，提前天数，结束条件 ----------

#[test]
fn occurrences_before_the_moved_one_stay_where_they_were() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    check_undo(&core, &t, "repeat.reschedule", || {
        update(&core, &at(&t, "2027-01-04"), "2027-01-05")
    });
    assert_eq!(
        dates(&core, 4),
        ["2026-12-21", "2026-12-28", "2027-01-05", "2027-01-12"]
    );
    // 一条规则说不了两种日子：前面的落实成副本。
    assert_eq!(kinds(&core, 4), [C, C, F, F]);
}

#[test]
fn jumping_over_later_occurrences_takes_them_along() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    update(&core, &at(&t, "2026-12-21"), "2026-12-29");
    assert_eq!(dates(&core, 3), ["2026-12-29", "2027-01-05", "2027-01-12"]);
    // 几个星期几：别的星期几不动，跨过的那几期还在。
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO,WE");
    update(&core, &at(&t, "2026-12-21"), "2027-01-01");
    assert_eq!(
        dates(&core, 5),
        [
            "2026-12-23",
            "2026-12-30",
            "2027-01-01",
            "2027-01-06",
            "2027-01-08"
        ]
    );
}

#[test]
fn moving_earlier_keeps_the_occurrences_in_between_once() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO,WE");
    update(&core, &at(&t, "2026-12-23"), "2026-12-20");
    assert_eq!(
        dates(&core, 4),
        ["2026-12-20", "2026-12-21", "2026-12-27", "2026-12-28"]
    );
}

#[test]
fn the_deadline_moves_with_the_rule_and_keeps_its_lead_days() {
    // 每月 28 日截止、提前 5 天出现：计划里是 23 日。挪到 25 日 → 截止日 30 日，仍提前 5 天。
    let (core, _, t) = repeating_from(D, "FREQ=MONTHLY;BYMONTHDAY=28", Some(5));
    let id = at(&t, "2026-12-28");
    let q = core
        .reschedule_question(std::slice::from_ref(&id), &to_day("2026-12-25"))
        .unwrap()
        .unwrap();
    assert_eq!(
        (q.from.as_str(), q.to.as_str()),
        ("2026-12-23", "2026-12-25")
    );
    assert_eq!(q.occurrence_after, "2026-12-30");
    update(&core, &id, "2026-12-25");
    let rule = core.repeat_rule(&t).unwrap();
    assert_eq!(rule.rrule, "FREQ=MONTHLY;BYMONTHDAY=30");
    assert_eq!(rule.lead_days, Some(5));
    let rows = core.view(&ViewKey::System(View::Upcoming)).unwrap();
    let first = rows.rows().next().unwrap();
    assert_eq!(start(first).as_deref(), Some("2026-12-25"));
    assert_eq!(first.deadline.as_deref(), Some("2026-12-30"));

    // 只改这一次：和普通任务改期一样，截止日不动。
    let (core, _, t) = repeating_from(D, "FREQ=MONTHLY;BYMONTHDAY=28", Some(5));
    on(&core, &[&at(&t, "2026-12-28")], "2026-12-25");
    let copy = &copies(&core, &t)[0];
    assert_eq!(copy.deadline.as_deref(), Some("2026-12-28"));
}

#[test]
fn moving_to_today_makes_the_copy_now() {
    let (core, clock, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    check_undo(&core, &t, "repeat.reschedule", || {
        run(
            &core,
            Command::RescheduleRule {
                ids: vec![at(&t, "2026-12-21")],
                to: RescheduleTo::When(WhenInput::Evening),
            },
        );
    });
    let made = copies(&core, &t);
    assert_eq!(made.len(), 1);
    assert_eq!(
        made[0].when,
        When::On {
            date: D.into(),
            evening: true
        }
    );
    assert_eq!(core.repeat_rule(&t).unwrap().rrule, "FREQ=WEEKLY;BYDAY=FR");
    clock.set("2026-12-25");
    let report = core.notify_system_event(SystemEvent::Wake).unwrap();
    assert_eq!(report.generated.len(), 1, "the next Friday, once");
}

/// 过去的日子不能当规则的起点：只能是这一次的例外，不问。
#[test]
fn a_day_in_the_past_never_asks() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    let id = at(&t, "2026-12-21");
    let back = RescheduleTo::Step(DayStep::PrevWeek);
    assert!(!asks(&core, &id, back.clone()));
    let history = core.history();
    let e = core.execute(Command::RescheduleRule {
        ids: vec![id.clone()],
        to: to_day("2026-12-16"),
    });
    assert_eq!(e.unwrap_err().code(), ErrorCode::InvalidArgument);
    assert_eq!(core.history(), history);
    run(
        &core,
        Command::ShiftWhen {
            ids: vec![id],
            step: DayStep::PrevWeek,
        },
    );
    assert_eq!(start(&copies(&core, &t)[0]).as_deref(), Some("2026-12-14"));
}

/// 2 月里 30 号、31 号都落在 28 日：是同一期，两条都换成新的日子。
#[test]
fn days_that_fall_on_the_same_date_move_together() {
    let (_, rows) = moved(
        "2027-02-10",
        "FREQ=MONTHLY;BYMONTHDAY=30,31",
        "2027-02-28",
        "2027-02-26",
    );
    assert_eq!(rows[..3], ["2027-02-26", "2027-03-26", "2027-04-26"]);
}

#[test]
fn a_time_typed_with_the_day_goes_to_the_rule() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    run(
        &core,
        Command::RescheduleRule {
            ids: vec![at(&t, "2026-12-21")],
            to: RescheduleTo::Text("2026-12-22 09:30".into()),
        },
    );
    let rule = core.repeat_rule(&t).unwrap();
    assert_eq!(rule.rrule, "FREQ=WEEKLY;BYDAY=TU");
    assert_eq!(rule.reminder_time.as_deref(), Some("09:30"));
}

#[test]
fn count_and_until_still_end_the_series() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO;COUNT=4");
    update(&core, &at(&t, "2026-12-28"), "2026-12-29");
    assert_eq!(
        dates(&core, 9),
        ["2026-12-21", "2026-12-29", "2027-01-05", "2027-01-12"],
        "still four in all"
    );
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO,WE;COUNT=4");
    update(&core, &at(&t, "2026-12-23"), "2026-12-20");
    assert_eq!(
        dates(&core, 9),
        ["2026-12-20", "2026-12-21", "2026-12-27", "2026-12-28"],
        "the kept Monday counts once"
    );
    // 最后一期挪过了结束日：结束日跟着它，不会凭空消失。
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO;UNTIL=20261228");
    update(&core, &at(&t, "2026-12-28"), "2026-12-30");
    assert_eq!(dates(&core, 9), ["2026-12-21", "2026-12-30"]);
}

#[test]
fn the_moved_occurrence_is_kept_when_its_new_day_already_has_a_copy() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=TU");
    let made = run(
        &core,
        Command::MaterialiseOccurrence {
            id: t.clone(),
            date: "2026-12-22".into(),
        },
    );
    // 规则改成周一：22 日这个期次键已经有副本了。
    update(&core, &at(&t, "2026-12-29"), "2026-12-28");
    update(&core, &at(&t, "2026-12-28"), "2026-12-22");
    assert_eq!(
        dates(&core, 3),
        ["2026-12-22", "2026-12-22", "2026-12-29"],
        "both stay"
    );
    assert_eq!(
        row(&core, &made.created_id().unwrap()).status,
        errand_core::ItemStatus::Open
    );
}

#[test]
fn a_repeating_project_occurrence_moves_with_its_to_dos() {
    let (core, _) = core();
    let p = project(&core, "月度复盘");
    new_in(
        &core,
        "整理数据",
        errand_core::CreateTarget::Project(p.clone()),
    );
    set_repeat(
        &core,
        &p,
        RepeatMode::Schedule,
        "FREQ=MONTHLY;BYMONTHDAY=1",
        None,
    );
    assert!(asks(&core, &at(&p, "2027-01-01"), to_day("2027-01-04")));
    let out = run(
        &core,
        Command::SetWhen {
            ids: vec![at(&p, "2027-01-01")],
            when: WhenInput::On("2027-01-04".into()),
        },
    );
    let copy = out.created_id().unwrap();
    assert_eq!(
        titles(&core, &ViewKey::List(errand_core::ListKey::Project(copy))),
        ["整理数据"]
    );
}

/// 计划里的预测行没有自己的数据行：从今天、某天撤回时，通知里也要有计划视图，否则它不回来。
#[test]
fn undo_and_redo_tell_upcoming_even_when_the_copy_was_elsewhere() {
    let (core, _, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    for when in [WhenInput::Today, WhenInput::Someday] {
        let ids = vec![at(&t, "2026-12-21")];
        for command in [
            Command::SetWhen { ids, when },
            Command::Undo,
            Command::Redo,
            Command::Undo,
        ] {
            let out = run(&core, command.clone());
            assert!(out.change().views.contains(&View::Upcoming), "{command:?}");
        }
    }
}

/// 后面一期已经提前完成、另一期已经跳过：规则挪了以后，对应的那两期不再出现。
#[test]
fn later_occurrences_already_done_or_skipped_do_not_come_back() {
    let (core, clock, t) = repeating("FREQ=WEEKLY;BYDAY=MO");
    run(
        &core,
        Command::CompleteOccurrence {
            id: t.clone(),
            date: "2026-12-28".into(),
        },
    );
    run(
        &core,
        Command::SkipOccurrence {
            id: t.clone(),
            date: "2027-01-04".into(),
        },
    );
    check_undo(&core, &t, "repeat.reschedule", || {
        update(&core, &at(&t, "2026-12-21"), "2026-12-22")
    });
    let forecasts: Vec<String> = planned(&core)
        .into_iter()
        .filter(|(_, k)| *k == F)
        .map(|(d, _)| d)
        .collect();
    assert_eq!(forecasts[..2], ["2026-12-22", "2027-01-12"]);
    clock.set("2027-01-12");
    let made = core.notify_system_event(SystemEvent::Wake).unwrap();
    assert_eq!(made.generated.len(), 2, "Dec 22 and Jan 12");
}

mod any_rule {
    use super::*;
    use proptest::prelude::*;

    fn rules() -> impl Strategy<Value = String> {
        let days = prop::sample::subsequence(vec!["MO", "TU", "WE", "TH", "FR", "SA", "SU"], 1..4);
        let dates = prop::sample::subsequence(vec!["1", "10", "15", "29", "30", "31", "-1"], 1..3);
        let nth = (
            prop::sample::select(vec![1, 2, 3, 4, 5, -1]),
            prop::sample::select(vec!["MO", "WE", "FR", "SU"]),
        );
        let months = prop::sample::subsequence(vec!["1", "2", "3", "6", "12"], 1..3);
        prop_oneof![
            (2..9i64).prop_map(|n| format!("FREQ=DAILY;INTERVAL={n}")),
            (1..4i64, days)
                .prop_map(|(n, d)| format!("FREQ=WEEKLY;INTERVAL={n};BYDAY={}", d.join(","))),
            (1..4i64, dates.clone())
                .prop_map(|(n, d)| format!("FREQ=MONTHLY;INTERVAL={n};BYMONTHDAY={}", d.join(","))),
            nth.prop_map(|(n, d)| format!("FREQ=MONTHLY;BYDAY={n}{d}")),
            Just("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1".to_owned()),
            (months, dates).prop_map(|(m, d)| format!(
                "FREQ=YEARLY;BYMONTH={};BYMONTHDAY={}",
                m.join(","),
                d.join(",")
            )),
        ]
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(300))]

        /// 任何规则、任何一期、任何新日子：挪的那一期恰好在新日子出现一次，之前的一期都没动，
        /// 改后的规则认这一天（再挪到同一天不问），一次撤销完全恢复。
        #[test]
        fn the_moved_occurrence_lands_once_and_earlier_ones_stay(
            rule in rules(),
            begin in 0..800i64,
            nth in 0..3usize,
            by in prop_oneof![-20..0i64, 1..40i64],
            lead in prop_oneof![Just(None), (0..6i64).prop_map(Some)],
        ) {
            let today = day(begin);
            let (core, _, t) = repeating_from(&today, &rule, lead);
            let o = core.occurrences_between(&today, &day(begin + 4000)).unwrap();
            prop_assume!(o.len() > nth);
            let (key, from) = (o[nth].occurrence_date.clone(), o[nth].appear.clone());
            let to = shift(&from, by);
            let id = at(&t, &key);
            if !asks(&core, &id, to_day(&to)) {
                return Ok(());
            }
            let before = snapshot(&core, &t);
            let shown = |core: &Core| -> Vec<String> {
                let mut all: Vec<String> = copies(core, &t).iter().filter_map(start).collect();
                all.extend(core.occurrences_between(&today, &day(begin + 4000)).unwrap()
                    .into_iter().map(|o| o.appear));
                all.sort();
                all
            };
            let was = shown(&core);
            update(&core, &id, &to);
            let now = shown(&core);
            prop_assert_eq!(now.iter().filter(|d| **d == to).count(), 1, "{} once in {:?}", to, &now[..now.len().min(8)]);
            let first = from.clone().min(to.clone());
            let earlier = |all: &[String]| all.iter().filter(|d| **d < first).cloned().collect::<Vec<_>>();
            prop_assert_eq!(earlier(&now), earlier(&was));
            prop_assert!(!now.contains(&from) || was.iter().filter(|d| **d == from).count() > 1 || by < 0, "{} left behind", from);
            undo(&core);
            prop_assert_eq!(snapshot(&core, &t), before);
        }
    }

    /// `day` 往后数 `by` 天（逐日走，不依赖核心自己的历法）。
    fn shift(day: &str, by: i64) -> String {
        let part = |r: std::ops::Range<usize>| day[r].parse::<i64>().unwrap();
        let (mut y, mut m, mut d) = (part(0..4), part(5..7), part(8..10));
        let len = |y: i64, m: i64| match m {
            2 if y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) => 29,
            2 => 28,
            4 | 6 | 9 | 11 => 30,
            _ => 31,
        };
        for _ in 0..by.abs() {
            d += by.signum();
            if d > len(y, m) {
                (m, d) = (m + 1, 1);
                if m > 12 {
                    (y, m) = (y + 1, 1);
                }
            } else if d < 1 {
                m -= 1;
                if m < 1 {
                    (y, m) = (y - 1, 12);
                }
                d = len(y, m);
            }
        }
        format!("{y:04}-{m:02}-{d:02}")
    }

    fn day(n: i64) -> String {
        shift(D, n)
    }
}
