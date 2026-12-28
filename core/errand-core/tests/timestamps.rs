//! N43：改完成时间和创建时间（Things 的 Edit Items › Completion Date / Creation Date）。
//!
//! 完成时间决定日志里的分组（§2.3 按关闭日分组，和 Things 一样），所以改它会把项挪到另一组；
//! 「是否已入日志」（`logged_at`）不变。创建时间不参与任何分组。

mod support;

use errand_core::{
    Command, Core, CreateTarget, ErrorCode, ItemStatus, LogMode, SectionKind, View, ViewKey,
};
use support::*;

/// 2026-12-01 12:00 UTC 附近的固定毫秒值；本地日由命令的 `day` 给。
const AT: i64 = 1_764_590_400_000;

fn set_completion(core: &Core, ids: &[&String], at: i64, day: &str) {
    run(
        core,
        Command::SetCompletionDate {
            ids: ids.iter().map(|s| (*s).clone()).collect(),
            at,
            day: day.into(),
        },
    );
}

fn set_creation(core: &Core, ids: &[&String], at: i64) {
    run(
        core,
        Command::SetCreationDate {
            ids: ids.iter().map(|s| (*s).clone()).collect(),
            at,
        },
    );
}

fn logbook_sections(core: &Core) -> Vec<SectionKind> {
    core.view(&ViewKey::System(View::Logbook))
        .unwrap()
        .sections
        .into_iter()
        .map(|s| s.kind)
        .collect()
}

#[test]
fn setting_the_completion_date_moves_the_item_to_that_days_logbook_group() {
    let (core, _) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let t = inbox_todo(&core, "报告");
    complete(&core, &[&t]);
    assert_eq!(
        logbook_sections(&core),
        vec![SectionKind::ClosedOn(D.into())]
    );

    set_completion(&core, &[&t], AT, "2026-12-01");
    let info = core.item_info(&t).unwrap();
    assert_eq!(info.closed_at, Some(AT));
    assert!(info.logged_at.is_some(), "已入日志的还是已入日志");
    assert_eq!(
        core.item(&t).unwrap().closed_day.as_deref(),
        Some("2026-12-01")
    );
    // 12-01 早于昨天：按月分组（和平时关闭在 12-01 的项一样）。
    assert_eq!(
        logbook_sections(&core),
        vec![SectionKind::Month("2026-12-01".into())]
    );
    // 改回今天：又回到「今天」那一组。
    set_completion(&core, &[&t], AT + 1, D);
    assert_eq!(
        logbook_sections(&core),
        vec![SectionKind::ClosedOn(D.into())]
    );
    assert_eq!(
        core.history().undo_label(),
        Some("todo.set_completion_date")
    );
    undo(&core);
    assert_eq!(
        logbook_sections(&core),
        vec![SectionKind::Month("2026-12-01".into())]
    );
}

#[test]
fn setting_the_completion_date_keeps_the_status_and_works_on_canceled_items() {
    let (core, _) = core();
    let t = inbox_todo(&core, "不做了");
    cancel(&core, &[&t]);
    set_completion(&core, &[&t], AT, "2026-11-20");
    let row = core.item(&t).unwrap();
    assert_eq!(row.status, ItemStatus::Canceled);
    assert_eq!(row.closed_day.as_deref(), Some("2026-11-20"));
    assert_eq!(core.item_info(&t).unwrap().closed_at, Some(AT));
}

#[test]
fn setting_the_completion_date_on_an_open_item_or_an_area_is_rejected() {
    let (core, _) = core();
    let open = inbox_todo(&core, "还没做");
    let done = inbox_todo(&core, "做完了");
    complete(&core, &[&done]);
    let err = core
        .execute(Command::SetCompletionDate {
            ids: vec![done.clone(), open.clone()],
            at: AT,
            day: "2026-12-01".into(),
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument);
    // 整组不写。
    assert_eq!(core.item(&done).unwrap().closed_day.as_deref(), Some(D));
    let a = area(&core, "家务");
    assert_eq!(
        core.execute(Command::SetCompletionDate {
            ids: vec![a],
            at: AT,
            day: "2026-12-01".into(),
        })
        .unwrap_err()
        .code(),
        ErrorCode::InvalidArgument
    );
    // 日子不合法也整组不写。
    assert_eq!(
        core.execute(Command::SetCompletionDate {
            ids: vec![done.clone()],
            at: AT,
            day: "12/01".into(),
        })
        .unwrap_err()
        .code(),
        ErrorCode::InvalidArgument
    );
    assert_eq!(core.item(&done).unwrap().closed_day.as_deref(), Some(D));
}

#[test]
fn setting_the_creation_date_changes_only_that_timestamp() {
    let (core, _) = core();
    let p = project(&core, "项目");
    let t = new_in(&core, "任务", CreateTarget::Project(p.clone()));
    let before = core.item_info(&t).unwrap();
    set_creation(&core, &[&t, &p], AT);
    for id in [&t, &p] {
        let info = core.item_info(id).unwrap();
        assert_eq!(info.created_at, AT);
        assert_eq!(info.status, ItemStatus::Open);
        assert!(info.updated_at >= before.updated_at);
    }
    // 分组、归属、顺序都不变。
    assert_eq!(
        core.item(&t).unwrap().project_id.as_deref(),
        Some(p.as_str())
    );
    assert_eq!(
        core.view(&ViewKey::System(View::Anytime))
            .unwrap()
            .rows()
            .count(),
        1
    );
    assert_eq!(core.history().undo_label(), Some("todo.set_creation_date"));
    undo(&core);
    assert_eq!(core.item_info(&t).unwrap().created_at, before.created_at);
}

#[test]
fn setting_the_creation_date_rejects_areas_and_unknown_ids() {
    let (core, _) = core();
    let t = inbox_todo(&core, "任务");
    let a = area(&core, "家务");
    let before = core.item_info(&t).unwrap().created_at;
    for bad in [a, "nope".to_string()] {
        assert!(core
            .execute(Command::SetCreationDate {
                ids: vec![t.clone(), bad],
                at: AT,
            })
            .is_err());
        assert_eq!(core.item_info(&t).unwrap().created_at, before);
    }
}
