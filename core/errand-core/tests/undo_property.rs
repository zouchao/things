//! 属性测试（design.md §7 第 2 条）：不超过 50 组随机可撤销命令 → 撤销全部 → 业务投影还原
//! （不比较版本、updated_at 和索引）。另测撤销后分叉清空重做，以及变更通知里的视图。

mod support;

use errand_core::{
    Command, Core, CreateTarget, DayStep, ListTarget, ManualClock, NewTodo, Nudge, OrderList, View,
    ViewKey, WhenInput,
};
use proptest::prelude::*;
use support::*;

/// 业务投影：每个系统视图和每个容器列表的 (分组, 行的业务字段)。
fn projection(core: &Core) -> Vec<String> {
    let mut keys: Vec<ViewKey> = View::ALL.iter().map(|v| ViewKey::System(*v)).collect();
    let sidebar = core.sidebar().unwrap();
    for a in &sidebar.areas {
        keys.push(ViewKey::List(errand_core::ListKey::Area(a.id.clone())));
    }
    let mut out = Vec::new();
    for key in keys {
        let result = core.view(&key).unwrap();
        for s in result.sections {
            for mut r in s.rows {
                r.version = 0;
                out.push(format!("{key:?} {:?} {r:?}", s.kind));
            }
        }
    }
    out.push(format!("{:?}", sidebar.counts));
    out
}

/// 一步随机操作：作用在已有任务的下标上，执行时取模，保证总能落到某个任务。
#[derive(Debug, Clone)]
enum Op {
    Create(u8, bool),
    Edit(u8),
    When(u8, u8),
    Shift(u8),
    Deadline(u8, u8),
    ClearDeadline(u8),
    Complete(u8, u8),
    Cancel(u8),
    Reopen(u8),
    Log,
    MoveArea(u8),
    MoveInbox(u8),
    Reorder(u8, u8),
    Nudge(u8),
    Delete(u8),
    Restore(u8),
    ToNote(u8),
    ToTodo(u8),
}

fn op() -> impl Strategy<Value = Op> {
    let i = any::<u8>();
    prop_oneof![
        (i, any::<bool>()).prop_map(|(a, b)| Op::Create(a, b)),
        i.prop_map(Op::Edit),
        (i, any::<u8>()).prop_map(|(a, b)| Op::When(a, b)),
        i.prop_map(Op::Shift),
        (i, any::<u8>()).prop_map(|(a, b)| Op::Deadline(a, b)),
        i.prop_map(Op::ClearDeadline),
        (i, i).prop_map(|(a, b)| Op::Complete(a, b)),
        i.prop_map(Op::Cancel),
        i.prop_map(Op::Reopen),
        Just(Op::Log),
        i.prop_map(Op::MoveArea),
        i.prop_map(Op::MoveInbox),
        (i, i).prop_map(|(a, b)| Op::Reorder(a, b)),
        i.prop_map(Op::Nudge),
        i.prop_map(Op::Delete),
        i.prop_map(Op::Restore),
        i.prop_map(Op::ToNote),
        i.prop_map(Op::ToTodo),
    ]
}

fn command(op: &Op, todos: &[String], area: &str) -> Option<Command> {
    let pick = |n: &u8| todos.get(*n as usize % todos.len().max(1)).cloned();
    let one = |n: &u8| pick(n).map(|id| vec![id]);
    Some(match op {
        Op::Create(n, evening) => Command::Create(NewTodo {
            title: format!("t{n}"),
            target: if *evening {
                CreateTarget::Evening
            } else {
                CreateTarget::Inbox
            },
            ..NewTodo::default()
        }),
        Op::Edit(n) => Command::Edit {
            id: pick(n)?,
            title: Some(format!("e{n}")),
            notes: Some(format!("n{n}")),
        },
        Op::When(n, k) => Command::SetWhen {
            ids: one(n)?,
            when: match k % 5 {
                0 => WhenInput::Today,
                1 => WhenInput::Evening,
                2 => WhenInput::Anytime,
                3 => WhenInput::Someday,
                _ => WhenInput::On(format!("2026-12-{:02}", 10 + k % 20)),
            },
        },
        Op::Shift(n) => Command::ShiftWhen {
            ids: one(n)?,
            step: DayStep::NextWeek,
        },
        Op::Deadline(n, k) => Command::SetDeadline {
            ids: one(n)?,
            deadline: format!("2026-12-{:02}", 10 + k % 20),
        },
        Op::ClearDeadline(n) => Command::ClearDeadline { ids: one(n)? },
        Op::Complete(a, b) => {
            let mut ids = vec![pick(a)?, pick(b)?];
            ids.dedup();
            Command::Complete { ids }
        }
        Op::Cancel(n) => Command::Cancel { ids: one(n)? },
        Op::Reopen(n) => Command::Reopen { ids: one(n)? },
        Op::Log => Command::LogCompleted,
        Op::MoveArea(n) => Command::Move {
            ids: one(n)?,
            to: ListTarget::Area(area.to_owned()),
        },
        Op::MoveInbox(n) => Command::Move {
            ids: one(n)?,
            to: ListTarget::Inbox,
        },
        Op::Reorder(a, b) => Command::Reorder {
            ids: one(a)?,
            list: OrderList::Inbox,
            after: None,
            before: pick(b),
        },
        Op::Nudge(n) => Command::Nudge {
            ids: one(n)?,
            list: OrderList::Inbox,
            direction: Nudge::Up,
        },
        Op::Delete(n) => Command::Delete { ids: one(n)? },
        Op::ToNote(n) => Command::ConvertToNote { ids: one(n)? },
        Op::ToTodo(n) => Command::ConvertToTodo { ids: one(n)? },
        Op::Restore(n) => Command::Restore {
            ids: one(n)?,
            to: Some(ListTarget::NoList),
        },
    })
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 64, ..ProptestConfig::default() })]

    #[test]
    fn undoing_every_group_restores_the_business_projection(ops in prop::collection::vec(op(), 1..80)) {
        let clock = ManualClock::new(D);
        let core = Core::open_in_memory(clock).unwrap();
        let area = area(&core, "领域");
        let seed: Vec<String> = (0..3).map(|n| inbox_todo(&core, &format!("s{n}"))).collect();
        let start = projection(&core);
        let mut todos = seed;
        let mut groups = 0;
        // 建领域和 3 个种子任务占了 4 组；随机组最多 46 个，全部撤销后种子仍在栈上（共 50 组上限）。
        for op in &ops {
            if groups == errand_core::UNDO_LIMIT - 4 {
                break;
            }
            let Some(cmd) = command(op, &todos, &area) else { continue };
            // 不合法的组合（例如恢复不在垃圾箱的项、排序邻居就是自己）会被拒绝：拒绝也是被测行为，
            // 它们不能留下撤销组。
            let before = core.history();
            match core.execute(cmd) {
                Ok(out) => {
                    if let Some(id) = out.created_id() {
                        todos.push(id);
                    }
                    if !out.unchanged() {
                        groups += 1;
                    } else {
                        prop_assert_eq!(core.history(), before);
                    }
                }
                Err(_) => prop_assert_eq!(core.history(), before),
            }
        }
        for _ in 0..groups {
            core.execute(Command::Undo).unwrap();
        }
        prop_assert_eq!(projection(&core), start);
        prop_assert!(core.history().can_undo());
        prop_assert!(groups == 0 || core.history().can_redo());
    }
}

/// 超过 50 组时最早的组被淘汰：撤销 50 次后再撤销是空栈，投影停在第 1 组之后的状态。
#[test]
fn only_the_last_fifty_groups_can_be_undone() {
    let (core, _) = core();
    let id = inbox_todo(&core, "t");
    run(
        &core,
        Command::Edit {
            id: id.clone(),
            title: Some("v0".into()),
            notes: None,
        },
    );
    let after_first = projection(&core);
    for n in 1..=50 {
        run(
            &core,
            Command::Edit {
                id: id.clone(),
                title: Some(format!("v{n}")),
                notes: None,
            },
        );
    }
    for _ in 0..50 {
        undo(&core);
    }
    assert_eq!(projection(&core), after_first);
    assert_eq!(
        core.execute(Command::Undo).unwrap_err().code(),
        errand_core::ErrorCode::NothingToUndo
    );
}

/// 撤销后分叉：新的修改清空重做栈。
#[test]
fn a_new_change_after_undo_drops_the_redo_branch() {
    let (core, _) = core();
    let id = inbox_todo(&core, "t");
    set_when(&core, &[&id], WhenInput::Someday);
    undo(&core);
    assert!(core.history().can_redo());
    set_when(&core, &[&id], WhenInput::Today);
    assert!(!core.history().can_redo());
    assert_eq!(
        core.execute(Command::Redo).unwrap_err().code(),
        errand_core::ErrorCode::NothingToRedo
    );
}

/// B1 §6 第 3 条：变更通知按真正受影响的视图，撤销/重做也一样。
#[test]
fn change_sets_name_the_views_items_left_and_entered() {
    let (core, _) = core();
    let id = inbox_todo(&core, "t");
    let out = run(
        &core,
        Command::SetWhen {
            ids: vec![id.clone()],
            when: WhenInput::Someday,
        },
    );
    assert_eq!(out.change().views, vec![View::Inbox, View::Someday]);
    let out = undo(&core);
    assert_eq!(out.change().views, vec![View::Inbox, View::Someday]);
    let out = run(&core, Command::Redo);
    assert_eq!(out.change().views, vec![View::Inbox, View::Someday]);

    let out = run(
        &core,
        Command::SetWhen {
            ids: vec![id.clone()],
            when: WhenInput::Today,
        },
    );
    assert_eq!(
        out.change().views,
        vec![View::Today, View::Anytime, View::Someday]
    );
    let out = run(
        &core,
        Command::Complete {
            ids: vec![id.clone()],
        },
    );
    assert_eq!(
        out.change().views,
        vec![View::Today, View::Anytime],
        "count and strike-through"
    );
    let a = area(&core, "家");
    let out = run(
        &core,
        Command::Move {
            ids: vec![id.clone()],
            to: ListTarget::Area(a.clone()),
        },
    );
    assert_eq!(out.change().lists, vec![errand_core::ListKey::Area(a)]);
    let out = run(
        &core,
        Command::Delete {
            ids: vec![id.clone()],
        },
    );
    assert!(out.change().views.contains(&View::Trash));
    let out = run(
        &core,
        Command::Create(NewTodo {
            title: "x".into(),
            ..NewTodo::default()
        }),
    );
    assert_eq!(
        out.change().views,
        vec![View::Inbox],
        "A0 contract: create reports inbox"
    );
}
