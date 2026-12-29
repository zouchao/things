//! N57 Stage 2b：方法参数类型化。`search` / `search_page` 的 scope、`set_log_mode` 的 mode、
//! `notify_system_event` 的 event、`parse_date_candidates` 的 mode、`checklist_lines_from_paste`
//! 的 target 都改成封闭枚举，每个变体在这里核对到正确的核心枚举。
//!
//! 「web」「never」「reboot」「later」「elsewhere」这些不认识的字符串现在写不出来，
//! 对应的运行时 invalid_argument 路径删掉了。

use std::sync::Arc;

use errand_ffi::{
    checklist_lines_from_paste, ErrandCore, FfiCandidateMode, FfiCommand, FfiCreateTarget,
    FfiLogMode, FfiPasteTarget, FfiSearchScope, FfiSystemEvent,
};

const TODAY: &str = "2026-12-18";

fn core() -> Arc<ErrandCore> {
    ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap()
}

fn create(core: &ErrandCore, title: &str, notes: &str) -> String {
    core.execute(
        FfiCommand::Create {
            title: title.into(),
            notes: notes.into(),
            target: FfiCreateTarget::Inbox,
            after: None,
        },
        vec![],
    )
    .unwrap()
    .created_id
    .unwrap()
}

#[test]
fn typed_search_scope_picks_titles_or_everything() {
    let core = core();
    let a = create(&core, "Buy milk", "from the corner shop");
    // 标题命中：两个范围都找得到。
    for scope in [FfiSearchScope::QuickFind, FfiSearchScope::Full] {
        let hits = core.search("milk".into(), scope).unwrap();
        assert_eq!(
            hits.iter().map(|h| h.id.clone()).collect::<Vec<_>>(),
            vec![a.clone()]
        );
    }
    // 只在备注里命中：只有继续搜索找得到。
    assert!(core
        .search("corner".into(), FfiSearchScope::QuickFind)
        .unwrap()
        .is_empty());
    let full = core.search("corner".into(), FfiSearchScope::Full).unwrap();
    assert_eq!(full[0].id, a);
    assert!(!full[0].in_title);
    // search_page 用同一套范围。
    assert!(core
        .search_page("corner".into(), FfiSearchScope::QuickFind, vec![])
        .unwrap()
        .hits
        .is_empty());
    assert_eq!(
        core.search_page("corner".into(), FfiSearchScope::Full, vec![])
            .unwrap()
            .hits
            .len(),
        1
    );
}

#[test]
fn typed_log_mode_sets_every_mode() {
    let core = core();
    for (mode, want) in [
        (FfiLogMode::Immediate, "immediate"),
        (FfiLogMode::NextDay, "next_day"),
        (FfiLogMode::Manual, "manual"),
    ] {
        core.set_log_mode(mode).unwrap();
        assert_eq!(core.log_mode().unwrap(), want);
    }
}

#[test]
fn typed_system_event_reaches_every_event() {
    let core = core();
    let a = core
        .execute(
            FfiCommand::Create {
                title: "今天".into(),
                notes: String::new(),
                target: FfiCreateTarget::Today,
                after: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let launch = core.notify_system_event(FfiSystemEvent::Launch).unwrap();
    assert_eq!(launch.today, TODAY);
    // 第一次运行没有「上次处理到的日子」，也算跨日。
    assert_eq!(launch.previous_day, None);
    assert!(launch.day_changed);
    // 唤醒与时区变化都要界面重新对账提醒。
    for event in [FfiSystemEvent::Wake, FfiSystemEvent::TimeZoneChanged] {
        assert!(core.notify_system_event(event).unwrap().reconcile_reminders);
    }
    // 默认的 next_day 模式：关闭项等跨日的 Tick 补归档。
    core.execute(
        FfiCommand::Complete {
            ids: vec![a.clone()],
        },
        vec![],
    )
    .unwrap();
    core.set_today("2026-12-19".into()).unwrap();
    let tick = core.notify_system_event(FfiSystemEvent::Tick).unwrap();
    assert!(tick.day_changed);
    assert_eq!(tick.previous_day.as_deref(), Some(TODAY));
    assert_eq!(tick.today, "2026-12-19");
    assert_eq!(tick.archived, vec![a]);
    // 同一天的 Tick 不重复处理。
    assert!(
        !core
            .notify_system_event(FfiSystemEvent::Tick)
            .unwrap()
            .day_changed
    );
}

#[test]
fn typed_candidate_mode_keeps_or_drops_the_time() {
    let core = core();
    let when = core
        .parse_date_candidates("tues 8am".into(), FfiCandidateMode::When, false)
        .unwrap();
    assert_eq!(when[0].time.as_deref(), Some("08:00"));
    assert!(!when[0].time_ignored);
    let deadline = core
        .parse_date_candidates("tues 8am".into(), FfiCandidateMode::Deadline, false)
        .unwrap();
    assert_eq!(deadline[0].time, None);
    assert!(deadline[0].time_ignored);
    // 两种模式给同一个日子。
    assert_eq!(when[0].day, deadline[0].day);
}

#[test]
fn typed_paste_target_picks_checklist_or_notes() {
    // 清单里每行一项；备注里只有带列表符号的多行才转换。
    assert_eq!(
        checklist_lines_from_paste("衣服\n电脑".into(), FfiPasteTarget::Checklist).unwrap(),
        Some(vec!["衣服".to_string(), "电脑".to_string()])
    );
    assert_eq!(
        checklist_lines_from_paste("衣服\n电脑".into(), FfiPasteTarget::Notes).unwrap(),
        None
    );
    assert_eq!(
        checklist_lines_from_paste("- 衣服\n- 电脑".into(), FfiPasteTarget::Notes).unwrap(),
        Some(vec!["衣服".to_string(), "电脑".to_string()])
    );
}
