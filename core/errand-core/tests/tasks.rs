//! 任务 CRUD、批量、期望版本冲突、排序（T03、T07、T08、T09、design.md §2.1、§3、§4.9）
//! 与 ui-design.md §11 的 UX01、UX05、UX06、UX09。

mod support;

use daybook_core::{
    Command, CoreError, CreateTarget, DayStep, ErrorCode, Expected, ItemStatus, ListKey,
    ListTarget, NewTodo, Nudge, OrderList, View, ViewKey, When, WhenInput,
};
use support::*;

fn today_titles(core: &daybook_core::Core) -> Vec<String> {
    titles(core, &ViewKey::System(View::Today))
}

#[test]
fn ux01_blank_new_todo_is_not_stored_and_takes_no_undo_step() {
    let (core, _) = core();
    let seen = record(&core);
    let outcome = run(
        &core,
        Command::Create(NewTodo {
            title: "   ".into(),
            ..NewTodo::default()
        }),
    );
    assert!(outcome.unchanged());
    assert_eq!(outcome.created_id(), None);
    assert!(core.query(View::Inbox).unwrap().is_empty());
    assert!(!core.history().can_undo(), "no undo step");
    assert!(seen.lock().unwrap().is_empty(), "no notification");
    assert_eq!(outcome.change().revision, 0, "revision not consumed");

    // 只填备注：保留备注，标题留空，由界面显示本地化的「无标题」占位。
    let id = run(
        &core,
        Command::Create(NewTodo {
            title: "  ".into(),
            notes: "记得带伞".into(),
            ..NewTodo::default()
        }),
    )
    .created_id()
    .unwrap();
    let r = row(&core, &id);
    assert_eq!(r.title, "", "placeholder is not written as the title");
    assert_eq!(r.notes, "记得带伞");
    assert!(core.history().can_undo());
}

#[test]
fn create_uses_the_lists_defaults() {
    let (core, _) = core();
    let a = area(&core, "工作");
    let p = project(&core, "发布");
    let h = heading(&core, &p, "测试");
    let cases = [
        (CreateTarget::Inbox, When::Inbox, vec![View::Inbox]),
        (
            CreateTarget::Today,
            When::On {
                date: D.into(),
                evening: false,
            },
            vec![View::Today, View::Anytime],
        ),
        (
            CreateTarget::Evening,
            When::On {
                date: D.into(),
                evening: true,
            },
            vec![View::Today, View::Anytime],
        ),
        (
            CreateTarget::Upcoming,
            When::On {
                date: "2026-12-19".into(),
                evening: false,
            },
            vec![View::Upcoming],
        ),
        (CreateTarget::Anytime, When::Anytime, vec![View::Anytime]),
        (CreateTarget::Someday, When::Someday, vec![View::Someday]),
        (
            CreateTarget::Area(a.clone()),
            When::Anytime,
            vec![View::Anytime],
        ),
        (
            CreateTarget::Project(p.clone()),
            When::Anytime,
            vec![View::Anytime],
        ),
        (
            CreateTarget::Heading(h.clone()),
            When::Anytime,
            vec![View::Anytime],
        ),
    ];
    for (target, when, views) in cases {
        let id = new_in(&core, "t", target.clone());
        assert_eq!(row(&core, &id).when, when, "{target:?}");
        assert_eq!(views_of(&core, &id), views, "{target:?}");
    }
    let in_heading = core
        .view(&ViewKey::List(ListKey::Heading(h.clone())))
        .unwrap();
    assert_eq!(in_heading.rows().count(), 1);
    assert_eq!(
        in_heading.rows().next().unwrap().project_id.as_deref(),
        Some(p.as_str())
    );
}

#[test]
fn create_below_the_selected_row_inserts_after_it() {
    let (core, _) = core();
    let a = inbox_todo(&core, "a");
    inbox_todo(&core, "b");
    run(
        &core,
        Command::Create(NewTodo {
            title: "a2".into(),
            target: CreateTarget::Inbox,
            after: Some(a.clone()),
            ..NewTodo::default()
        }),
    );
    assert_eq!(
        titles(&core, &ViewKey::System(View::Inbox)),
        vec!["a", "a2", "b"]
    );
}

#[test]
fn edit_changes_title_and_notes_and_is_one_undo_step() {
    let (core, _) = core();
    let id = inbox_todo(&core, "旧标题");
    let v1 = row(&core, &id).version;
    run(
        &core,
        Command::Edit {
            id: id.clone(),
            title: Some("新标题".into()),
            notes: Some("备注".into()),
        },
    );
    let r = row(&core, &id);
    assert_eq!((r.title.as_str(), r.notes.as_str()), ("新标题", "备注"));
    assert_eq!(r.version, v1 + 1);
    assert_eq!(
        core.search("新标题", daybook_core::SearchScope::QuickFind)
            .unwrap()
            .len(),
        1,
        "search projection follows edits"
    );
    undo(&core);
    assert_eq!(row(&core, &id).title, "旧标题");
    assert_eq!(row(&core, &id).notes, "");
}

#[test]
fn editing_to_the_same_value_changes_nothing() {
    let (core, _) = core();
    let id = inbox_todo(&core, "x");
    let before = core.history();
    let out = run(
        &core,
        Command::Edit {
            id: id.clone(),
            title: Some("x".into()),
            notes: None,
        },
    );
    assert!(out.unchanged());
    assert_eq!(core.history(), before);
    assert_eq!(row(&core, &id).version, 1);
}

#[test]
fn stale_expected_version_is_a_conflict_and_writes_nothing() {
    let (core, _) = core();
    let id = inbox_todo(&core, "x");
    let seen_by_window_a = row(&core, &id).version;
    // 另一个窗口先改了标题。
    run(
        &core,
        Command::Edit {
            id: id.clone(),
            title: Some("窗口 B".into()),
            notes: None,
        },
    );
    let err = core
        .execute_expecting(
            Command::Edit {
                id: id.clone(),
                title: Some("窗口 A".into()),
                notes: None,
            },
            &[Expected {
                id: id.clone(),
                version: seen_by_window_a,
            }],
        )
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::Conflict);
    assert!(!err.retryable());
    assert!(matches!(
        err,
        CoreError::VersionConflict {
            actual: 2,
            expected: 1,
            ..
        }
    ));
    assert_eq!(row(&core, &id).title, "窗口 B", "newer value kept");

    let current = row(&core, &id).version;
    core.execute_expecting(
        Command::Edit {
            id: id.clone(),
            title: Some("窗口 A".into()),
            notes: None,
        },
        &[Expected {
            id: id.clone(),
            version: current,
        }],
    )
    .expect("fresh version succeeds");
    assert_eq!(row(&core, &id).title, "窗口 A");
}

#[test]
fn batch_conflict_rolls_back_the_whole_batch() {
    let (core, _) = core();
    let a = anytime(&core, "a");
    let b = anytime(&core, "b");
    let va = row(&core, &a).version;
    run(
        &core,
        Command::Edit {
            id: b.clone(),
            title: Some("b'".into()),
            notes: None,
        },
    );
    let err = core
        .execute_expecting(
            Command::SetWhen {
                ids: ids(&[&a, &b]),
                when: WhenInput::Today,
            },
            &[
                Expected {
                    id: a.clone(),
                    version: va,
                },
                Expected {
                    id: b.clone(),
                    version: 1,
                },
            ],
        )
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::Conflict);
    assert_eq!(row(&core, &a).when, When::Anytime, "a untouched too");
}

#[test]
fn batch_with_a_missing_id_fails_as_a_whole() {
    let (core, _) = core();
    let a = anytime(&core, "a");
    let seen = record(&core);
    let err = core
        .execute(Command::SetWhen {
            ids: vec![a.clone(), "missing".into()],
            when: WhenInput::Someday,
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
    assert_eq!(row(&core, &a).when, When::Anytime);
    assert!(seen.lock().unwrap().is_empty());
    assert!(core.history().can_undo(), "only the create is on the stack");
    undo(&core);
    assert!(core.item(&a).is_err(), "the failed batch left no undo step");
}

#[test]
fn batch_when_is_one_undo_group() {
    let (core, _) = core();
    let a = anytime(&core, "a");
    let b = inbox_todo(&core, "b");
    let c = anytime(&core, "c");
    set_when(&core, &[&a, &b, &c], WhenInput::Someday);
    assert!([&a, &b, &c]
        .iter()
        .all(|id| row(&core, id).when == When::Someday));
    let out = undo(&core);
    assert_eq!(out.change().ids, vec![a.clone(), b.clone(), c.clone()]);
    assert_eq!(row(&core, &a).when, When::Anytime);
    assert_eq!(row(&core, &b).when, When::Inbox);
    assert_eq!(row(&core, &c).when, When::Anytime);
}

#[test]
fn invalid_calendar_dates_are_rejected() {
    let (core, _) = core();
    let a = anytime(&core, "a");
    for bad in ["2026-02-30", "2026-13-01", "tomorrow", ""] {
        let err = core
            .execute(Command::SetWhen {
                ids: vec![a.clone()],
                when: WhenInput::On(bad.into()),
            })
            .unwrap_err();
        assert_eq!(err.code(), ErrorCode::InvalidArgument, "{bad}");
        let err = core
            .execute(Command::SetDeadline {
                ids: vec![a.clone()],
                deadline: bad.into(),
            })
            .unwrap_err();
        assert_eq!(err.code(), ErrorCode::InvalidArgument, "{bad}");
    }
}

#[test]
fn shifting_start_and_deadline_by_day_and_week() {
    let (core, _) = core();
    let a = anytime(&core, "a");
    run(
        &core,
        Command::ShiftWhen {
            ids: vec![a.clone()],
            step: DayStep::NextDay,
        },
    );
    assert!(
        matches!(row(&core, &a).when, When::On { ref date, .. } if date == "2026-12-19"),
        "no start date counts from today"
    );
    run(
        &core,
        Command::ShiftWhen {
            ids: vec![a.clone()],
            step: DayStep::NextWeek,
        },
    );
    assert!(matches!(row(&core, &a).when, When::On { ref date, .. } if date == "2026-12-26"));
    run(
        &core,
        Command::ShiftWhen {
            ids: vec![a.clone()],
            step: DayStep::PrevDay,
        },
    );
    assert!(matches!(row(&core, &a).when, When::On { ref date, .. } if date == "2026-12-25"));
    run(
        &core,
        Command::ShiftDeadline {
            ids: vec![a.clone()],
            step: DayStep::NextWeek,
        },
    );
    assert_eq!(row(&core, &a).deadline.as_deref(), Some("2026-12-25"));
    run(
        &core,
        Command::ShiftDeadline {
            ids: vec![a.clone()],
            step: DayStep::PrevWeek,
        },
    );
    assert_eq!(row(&core, &a).deadline.as_deref(), Some(D));
}

#[test]
fn cancel_is_distinct_from_complete_and_reopen_clears_closing() {
    let (core, _) = core();
    let a = anytime(&core, "a");
    cancel(&core, &[&a]);
    let r = row(&core, &a);
    assert_eq!(r.status, ItemStatus::Canceled);
    assert_eq!(r.closed_day.as_deref(), Some(D));
    complete(&core, &[&a]);
    assert_eq!(
        row(&core, &a).status,
        ItemStatus::Canceled,
        "complete does not overwrite cancel"
    );
    run(
        &core,
        Command::Reopen {
            ids: vec![a.clone()],
        },
    );
    let r = row(&core, &a);
    assert_eq!(r.status, ItemStatus::Open);
    assert_eq!(r.closed_day, None);
    assert!(!r.logged);
}

#[test]
fn move_between_lists_and_back_to_the_inbox() {
    let (core, _) = core();
    let a = area(&core, "家");
    let p = project(&core, "装修");
    let h = heading(&core, &p, "厨房");
    let id = inbox_todo(&core, "买油漆");
    deadline(&core, &[&id], "2026-12-30");
    move_to(&core, &[&id], ListTarget::Heading(h.clone()));
    let r = row(&core, &id);
    assert_eq!(
        (r.project_id.as_deref(), r.heading_id.as_deref()),
        (Some(p.as_str()), Some(h.as_str()))
    );
    move_to(&core, &[&id], ListTarget::Area(a.clone()));
    let r = row(&core, &id);
    assert_eq!(
        (
            r.area_id.as_deref(),
            r.project_id.as_deref(),
            r.heading_id.as_deref()
        ),
        (Some(a.as_str()), None, None)
    );
    move_to(&core, &[&id], ListTarget::Inbox);
    let r = row(&core, &id);
    assert_eq!(r.when, When::Inbox);
    assert_eq!(r.area_id, None);
    assert_eq!(r.deadline.as_deref(), Some("2026-12-30"), "deadline kept");
}

#[test]
fn projects_cannot_go_into_projects_or_the_inbox() {
    let (core, _) = core();
    let p = project(&core, "p");
    let q = project(&core, "q");
    for to in [ListTarget::Inbox, ListTarget::Project(q.clone())] {
        let err = core
            .execute(Command::Move {
                ids: vec![p.clone()],
                to,
            })
            .unwrap_err();
        assert_eq!(err.code(), ErrorCode::InvalidArgument);
    }
    let a = area(&core, "a");
    move_to(&core, &[&p], ListTarget::Area(a.clone()));
    assert_eq!(row(&core, &p).area_id.as_deref(), Some(a.as_str()));
}

fn reorder(
    core: &daybook_core::Core,
    list: OrderList,
    moving: &[&String],
    after: Option<&String>,
    before: Option<&String>,
) {
    run(
        core,
        Command::Reorder {
            ids: ids(moving),
            list,
            after: after.cloned(),
            before: before.cloned(),
        },
    );
}

#[test]
fn reorder_takes_neighbour_ids_and_keeps_selection_order() {
    let (core, _) = core();
    let [a, b, c, d] = ["a", "b", "c", "d"].map(|t| inbox_todo(&core, t));
    reorder(&core, OrderList::Inbox, &[&d, &c], Some(&a), Some(&b));
    assert_eq!(
        titles(&core, &ViewKey::System(View::Inbox)),
        vec!["a", "d", "c", "b"]
    );
    reorder(&core, OrderList::Inbox, &[&b], None, Some(&a));
    assert_eq!(
        titles(&core, &ViewKey::System(View::Inbox)),
        vec!["b", "a", "d", "c"]
    );
    reorder(&core, OrderList::Inbox, &[&b], None, None);
    assert_eq!(
        titles(&core, &ViewKey::System(View::Inbox)),
        vec!["a", "d", "c", "b"],
        "no neighbours = end"
    );
    undo(&core);
    assert_eq!(
        titles(&core, &ViewKey::System(View::Inbox)),
        vec!["b", "a", "d", "c"]
    );
}

#[test]
fn reorder_with_stale_neighbours_is_a_conflict() {
    let (core, _) = core();
    let [a, b, c, d] = ["a", "b", "c", "d"].map(|t| inbox_todo(&core, t));
    // 界面的视图过期：它以为 a 和 d 相邻，其实中间还有 c（另一个窗口刚加的）。
    let err = core
        .execute(Command::Reorder {
            ids: vec![b.clone()],
            list: OrderList::Inbox,
            after: Some(a.clone()),
            before: Some(d.clone()),
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::Conflict);
    let err = core
        .execute(Command::Reorder {
            ids: vec![b.clone()],
            list: OrderList::Inbox,
            after: Some("not-in-list".into()),
            before: None,
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::Conflict);
    assert_eq!(
        titles(&core, &ViewKey::System(View::Inbox)),
        vec!["a", "b", "c", "d"]
    );
    let _ = c;
}

#[test]
fn many_inserts_in_one_gap_renumber_instead_of_losing_precision() {
    let (core, _) = core();
    let a = inbox_todo(&core, "a");
    let mut b = inbox_todo(&core, "b");
    for n in 0..60 {
        let x = inbox_todo(&core, &format!("x{n}"));
        reorder(&core, OrderList::Inbox, &[&x], Some(&a), Some(&b));
        b = x;
    }
    let got = titles(&core, &ViewKey::System(View::Inbox));
    assert_eq!(got.first().unwrap(), "a");
    assert_eq!(got[1], "x59");
    assert_eq!(got.last().unwrap(), "b");
    assert_eq!(got.len(), 62);
}

#[test]
fn today_order_is_independent_from_project_order() {
    let (core, _) = core();
    let p = project(&core, "p");
    let [a, b, c] = ["a", "b", "c"].map(|t| new_in(&core, t, CreateTarget::Project(p.clone())));
    set_when(&core, &[&a, &b, &c], WhenInput::Today);
    reorder(&core, OrderList::Today, &[&c], None, Some(&a));
    assert_eq!(today_titles(&core), vec!["c", "a", "b"]);
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Project(p.clone()))),
        vec!["a", "b", "c"],
        "UX11: today order does not change the project order"
    );
    reorder(&core, OrderList::Project(p.clone()), &[&a], Some(&c), None);
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Project(p))),
        vec!["b", "c", "a"]
    );
    assert_eq!(today_titles(&core), vec!["c", "a", "b"], "and vice versa");
}

#[test]
fn dragging_into_tonight_and_back() {
    let (core, _) = core();
    let [a, b] = ["a", "b"].map(|t| new_in(&core, t, CreateTarget::Today));
    let c = anytime(&core, "c");
    reorder(&core, OrderList::Evening, &[&b], None, None);
    assert!(matches!(
        row(&core, &b).when,
        When::On { evening: true, .. }
    ));
    // 从随时直接拖进今天：开始日改为今天。
    reorder(&core, OrderList::Today, &[&c], None, Some(&a));
    assert_eq!(today_titles(&core), vec!["c", "a", "b"]);
    reorder(&core, OrderList::Today, &[&b], Some(&a), None);
    assert!(matches!(
        row(&core, &b).when,
        When::On { evening: false, .. }
    ));
    // 截止日带进今天的未来项拖动排序不改它的开始日。
    let f = anytime(&core, "f");
    on(&core, &[&f], "2026-12-28");
    deadline(&core, &[&f], D);
    reorder(&core, OrderList::Today, &[&f], None, Some(&c));
    assert!(matches!(row(&core, &f).when, When::On { ref date, .. } if date == "2026-12-28"));
}

#[test]
fn nudge_moves_a_block_one_step_or_to_the_ends() {
    let (core, _) = core();
    let [a, b, c, d] = ["a", "b", "c", "d"].map(|t| inbox_todo(&core, t));
    let inbox = || titles(&core, &ViewKey::System(View::Inbox));
    let nudge = |list: &[&String], direction| {
        run(
            &core,
            Command::Nudge {
                ids: ids(list),
                list: OrderList::Inbox,
                direction,
            },
        );
    };
    nudge(&[&b, &c], Nudge::Up);
    assert_eq!(inbox(), vec!["b", "c", "a", "d"]);
    nudge(&[&b, &c], Nudge::Down);
    assert_eq!(inbox(), vec!["a", "b", "c", "d"]);
    nudge(&[&d], Nudge::Top);
    assert_eq!(inbox(), vec!["d", "a", "b", "c"]);
    nudge(&[&d], Nudge::Bottom);
    assert_eq!(inbox(), vec!["a", "b", "c", "d"]);
    let before = core.history();
    let out = run(
        &core,
        Command::Nudge {
            ids: vec![a.clone()],
            list: OrderList::Inbox,
            direction: Nudge::Up,
        },
    );
    assert!(out.unchanged(), "already at the top");
    assert_eq!(core.history(), before);
}

/// UX05：A 有 09:00 提醒，B 有 18:00，C 无；批量改到 12 月 21 日，各自保留时刻，一次撤销恢复。
/// 核心部分：提醒时刻跟着 When 保留、C 不加提醒、一次撤销。预约的取消与补上由 C4 的 ReminderPlanner 对账。
#[test]
fn ux05_batch_reschedule_keeps_each_reminder_time_and_undoes_once() {
    let (core, _) = core();
    let [a, b, c] = ["A", "B", "C"].map(|t| new_in(&core, t, CreateTarget::Today));
    set_reminder(&core, &a, "09:00");
    set_reminder(&core, &b, "18:00");
    on(&core, &[&a, &b, &c], "2026-12-21");
    assert_eq!(row(&core, &a).reminder_time.as_deref(), Some("09:00"));
    assert_eq!(row(&core, &b).reminder_time.as_deref(), Some("18:00"));
    assert_eq!(row(&core, &c).reminder_time, None, "C gets no reminder");
    for id in [&a, &b, &c] {
        assert!(matches!(row(&core, id).when, When::On { ref date, .. } if date == "2026-12-21"));
    }
    undo(&core);
    for id in [&a, &b, &c] {
        assert!(matches!(row(&core, id).when, When::On { ref date, .. } if date == D));
    }
    assert_eq!(row(&core, &a).reminder_time.as_deref(), Some("09:00"));
}

/// UX06：带提醒和截止日的今晚任务清除 When 或改成某天：取消提醒、清除今晚、保留截止日。
/// 「提示将移除提醒、取消不写入」是界面确认（B3），核心保证确认后的结果，取消就不发命令。
#[test]
fn ux06_clearing_when_or_someday_drops_reminder_and_evening_keeps_deadline() {
    for target in [WhenInput::Anytime, WhenInput::Someday] {
        let (core, _) = core();
        let id = new_in(&core, "t", CreateTarget::Evening);
        set_reminder(&core, &id, "20:00");
        deadline(&core, &[&id], "2026-12-24");
        set_when(&core, &[&id], target.clone());
        let r = row(&core, &id);
        assert_eq!(r.reminder_time, None, "{target:?}");
        assert!(!matches!(r.when, When::On { evening: true, .. }));
        assert_eq!(r.deadline.as_deref(), Some("2026-12-24"));
    }
}

/// UX09 的核心部分：批量命令整组成功或整组回滚，只改用户操作的字段（日期不变）。
/// 标签（T16）是 M2，这里用截止日做同样的验证：A 有截止日、B 没有，批量改 When 后两者的截止日不变。
#[test]
fn ux09_batch_only_touches_the_field_the_user_changed() {
    let (core, _) = core();
    let a = anytime(&core, "A");
    let b = anytime(&core, "B");
    deadline(&core, &[&a], "2026-12-24");
    on(&core, &[&b], "2026-12-20");
    run(
        &core,
        Command::SetDeadline {
            ids: ids(&[&a, &b]),
            deadline: "2026-12-30".into(),
        },
    );
    assert!(
        matches!(row(&core, &b).when, When::On { ref date, .. } if date == "2026-12-20"),
        "dates unchanged"
    );
    assert_eq!(row(&core, &a).when, When::Anytime);
    let err = core
        .execute(Command::SetDeadline {
            ids: vec![a.clone(), "gone".into()],
            deadline: "2027-01-05".into(),
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
    assert_eq!(
        row(&core, &a).deadline.as_deref(),
        Some("2026-12-30"),
        "any failure rolls back the group"
    );
}

/// J2（T30）：项目备注和任务备注同一条 `todo.save_close`，原样存 Markdown 纯文本（不转义、不解析），
/// 一步撤销，继续搜索按纯文本找到项目。
#[test]
fn project_notes_store_markdown_verbatim_and_undo_in_one_step() {
    let (core, _) = core();
    let p = project(&core, "罗马度假");
    assert_eq!(
        row(&core, &p).notes,
        "",
        "a new project starts with empty notes"
    );
    let md = "# 行程\n- [ ] 订机票\n- [x] **护照**\n\n```\nlet a = \"x\" -- y\n```\n::别忘了:: [地图](https://maps.example)";
    run(
        &core,
        Command::Edit {
            id: p.clone(),
            title: None,
            notes: Some(md.into()),
        },
    );
    let r = row(&core, &p);
    assert_eq!(r.notes, md, "stored as typed, syntax and all");
    assert_eq!(r.title, "罗马度假", "the title is untouched");
    let hits = core
        .search("护照", daybook_core::SearchScope::Full)
        .unwrap();
    assert_eq!(
        hits.iter().map(|h| h.id.clone()).collect::<Vec<_>>(),
        vec![p.clone()],
        "continue search finds the project by the plain text of its notes"
    );
    undo(&core);
    assert_eq!(row(&core, &p).notes, "");
}
