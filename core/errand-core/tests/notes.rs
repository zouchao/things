//! N31：列表里的注（Things 右键菜单的 Convert to Note）。注是 `items` 的一种（`kind = 'note'`）：
//! 有标题、正文、When、标签和所属列表；没有完成状态、截止日、提醒、重复和清单，也从不算作任务。

mod support;

use errand_core::{
    Command, Core, CoreError, CreateTarget, DayStep, ErrorCode, ItemKind, ItemStatus, ListKey,
    ListQuery, ListTarget, NewTodo, OrderList, PageKey, Remaining, RepeatMode, RepeatSpec,
    SearchScope, SectionKind, View, ViewKey, When, WhenInput,
};
use support::*;

fn note(core: &Core, title: &str, target: CreateTarget) -> String {
    run(
        core,
        Command::CreateNote(NewTodo {
            title: title.into(),
            target,
            ..NewTodo::default()
        }),
    )
    .created_id()
    .expect("created")
}

fn to_note(core: &Core, list: &[&String]) -> Result<errand_core::Outcome, CoreError> {
    core.execute(Command::ConvertToNote { ids: ids(list) })
}

fn to_todo(core: &Core, list: &[&String]) -> Result<errand_core::Outcome, CoreError> {
    core.execute(Command::ConvertToTodo { ids: ids(list) })
}

fn refused(core: &Core, command: Command) {
    let name = command.id();
    let before = core.history();
    let err = core.execute(command).expect_err(name);
    assert_eq!(err.code(), ErrorCode::InvalidArgument, "{name}: {err}");
    assert_eq!(core.history(), before, "{name} left an undo step");
}

fn checklist(core: &Core, item: &str, titles: &[&str]) -> Vec<String> {
    run(
        core,
        Command::AddChecklist {
            item: item.into(),
            after: None,
            titles: titles.iter().map(|s| s.to_string()).collect(),
        },
    );
    core.checklist(item)
        .unwrap()
        .into_iter()
        .map(|c| c.id)
        .collect()
}

fn count(core: &Core, view: View) -> usize {
    core.sidebar()
        .unwrap()
        .counts
        .iter()
        .find(|(v, _)| *v == view)
        .unwrap()
        .1
}

fn project_key(p: &str) -> ViewKey {
    ViewKey::List(ListKey::Project(p.into()))
}

fn daily() -> RepeatSpec {
    RepeatSpec {
        mode: RepeatMode::Schedule,
        rrule: "FREQ=DAILY;INTERVAL=3".into(),
        anchor: None,
        lead_days: None,
        reminder_time: None,
    }
}

// MARK: 新建、编辑

#[test]
fn a_note_is_created_in_every_kind_of_list() {
    let (core, _) = core();
    let a = area(&core, "家");
    let p = project(&core, "搬家");
    let h = heading(&core, &p, "证件");
    for (target, views) in [
        (CreateTarget::Inbox, vec![View::Inbox]),
        (CreateTarget::Today, vec![View::Today, View::Anytime]),
        (CreateTarget::Evening, vec![View::Today, View::Anytime]),
        (CreateTarget::Upcoming, vec![View::Upcoming]),
        (CreateTarget::Anytime, vec![View::Anytime]),
        (CreateTarget::Someday, vec![View::Someday]),
        (CreateTarget::Area(a.clone()), vec![View::Anytime]),
        (CreateTarget::Project(p.clone()), vec![View::Anytime]),
        (CreateTarget::Heading(h.clone()), vec![View::Anytime]),
    ] {
        let n = note(&core, "门禁 1234", target.clone());
        assert_eq!(row(&core, &n).kind, ItemKind::Note, "{target:?}");
        assert_eq!(views_of(&core, &n), views, "{target:?}");
        assert_eq!(core.history().undo_label(), Some("note.create"));
    }
}

#[test]
fn a_note_goes_below_the_selected_row_and_an_empty_one_is_not_saved() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let first = new_in(&core, "一", CreateTarget::Project(p.clone()));
    new_in(&core, "二", CreateTarget::Project(p.clone()));
    run(
        &core,
        Command::CreateNote(NewTodo {
            title: "说明".into(),
            notes: "正文".into(),
            target: CreateTarget::Project(p.clone()),
            after: Some(first),
        }),
    );
    assert_eq!(titles(&core, &project_key(&p)), ["一", "说明", "二"]);
    let blank = run(&core, Command::CreateNote(NewTodo::default()));
    assert!(blank.unchanged(), "blank title and text");
}

#[test]
fn editing_a_note_is_one_undo_step() {
    let (core, _) = core();
    let n = note(&core, "门禁", CreateTarget::Inbox);
    run(
        &core,
        Command::Edit {
            id: n.clone(),
            title: Some("门禁密码".into()),
            notes: Some("1234#".into()),
        },
    );
    let r = row(&core, &n);
    assert_eq!((r.title.as_str(), r.notes.as_str()), ("门禁密码", "1234#"));
    undo(&core);
    let r = row(&core, &n);
    assert_eq!((r.title.as_str(), r.notes.as_str()), ("门禁", ""));
    run(&core, Command::Redo);
    assert_eq!(row(&core, &n).notes, "1234#");
}

#[test]
fn notes_take_when_and_tags_and_move_between_lists() {
    let (core, _) = core();
    let a = area(&core, "家");
    let tag = run(
        &core,
        Command::CreateTag {
            title: "参考".into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    let n = note(&core, "门禁", CreateTarget::Inbox);
    on(&core, &[&n], "2026-12-20");
    assert_eq!(views_of(&core, &n), [View::Upcoming]);
    move_to(&core, &[&n], ListTarget::Area(a.clone()));
    run(
        &core,
        Command::SetTags {
            ids: vec![n.clone()],
            add: vec![tag.clone()],
            remove: vec![],
        },
    );
    let r = row(&core, &n);
    assert_eq!(r.area_id, Some(a));
    assert_eq!(r.tag_ids, [tag]);
    undo(&core);
    assert!(row(&core, &n).tag_ids.is_empty());
    undo(&core);
    assert_eq!(row(&core, &n).area_id, None);
}

#[test]
fn notes_are_reordered_with_the_to_dos_around_them() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let one = new_in(&core, "一", CreateTarget::Project(p.clone()));
    let two = new_in(&core, "二", CreateTarget::Project(p.clone()));
    let n = note(&core, "注", CreateTarget::Project(p.clone()));
    run(
        &core,
        Command::Reorder {
            ids: vec![n.clone()],
            list: OrderList::Project(p.clone()),
            after: Some(one),
            before: Some(two),
        },
    );
    assert_eq!(titles(&core, &project_key(&p)), ["一", "注", "二"]);
    undo(&core);
    assert_eq!(titles(&core, &project_key(&p)), ["一", "二", "注"]);
}

#[test]
fn a_note_goes_to_the_trash_and_comes_back_but_never_to_the_logbook() {
    let (core, _) = core();
    let n = note(&core, "门禁", CreateTarget::Anytime);
    delete(&core, &[&n]);
    assert_eq!(views_of(&core, &n), [View::Trash]);
    assert_eq!(core.sidebar().unwrap().trash_items, 1);
    run(
        &core,
        Command::Restore {
            ids: vec![n.clone()],
            to: None,
        },
    );
    assert_eq!(views_of(&core, &n), [View::Anytime]);
    run(&core, Command::LogCompleted);
    assert_eq!(views_of(&core, &n), [View::Anytime]);
    delete(&core, &[&n]);
    run(&core, Command::EmptyTrash);
    assert!(core.item(&n).is_err() || views_of(&core, &n).is_empty());
}

#[test]
fn duplicating_a_note_gives_a_note() {
    let (core, _) = core();
    let n = note(&core, "门禁", CreateTarget::Anytime);
    let copy = run(
        &core,
        Command::Duplicate {
            ids: vec![n.clone()],
        },
    )
    .created_id()
    .unwrap();
    assert_eq!(row(&core, &copy).kind, ItemKind::Note);
}

// MARK: 不能做的事

#[test]
fn commands_a_note_cannot_have_are_refused() {
    let (core, _) = core();
    let n = note(&core, "门禁", CreateTarget::Today);
    let one = || vec![n.clone()];
    for command in [
        Command::Complete { ids: one() },
        Command::Cancel { ids: one() },
        Command::Close {
            ids: one(),
            status: ItemStatus::Completed,
            remaining: None,
        },
        Command::SetDeadline {
            ids: one(),
            deadline: "2026-12-20".into(),
        },
        Command::ShiftDeadline {
            ids: one(),
            step: DayStep::NextDay,
        },
        Command::SetReminder {
            ids: one(),
            time: "09:00".into(),
        },
        Command::SetRepeat {
            id: n.clone(),
            spec: daily(),
        },
        Command::AddChecklist {
            item: n.clone(),
            after: None,
            titles: vec!["一".into()],
        },
        Command::ConvertTodo {
            ids: vec![n.clone()],
        },
        Command::ConvertToNote { ids: one() },
    ] {
        refused(&core, command);
    }
}

#[test]
fn a_mixed_selection_leaves_the_notes_alone() {
    let (core, _) = core();
    let n = note(&core, "门禁", CreateTarget::Today);
    let t = new_in(&core, "任务", CreateTarget::Today);
    let both = [&n, &t];
    deadline(&core, &both, "2026-12-20");
    run(
        &core,
        Command::SetReminder {
            ids: ids(&both),
            time: "09:00".into(),
        },
    );
    complete(&core, &both);
    let (note, todo) = (row(&core, &n), row(&core, &t));
    assert_eq!(todo.status, ItemStatus::Completed);
    assert_eq!(todo.deadline.as_deref(), Some("2026-12-20"));
    assert_eq!(todo.reminder_time.as_deref(), Some("09:00"));
    assert_eq!(note.status, ItemStatus::Open);
    assert_eq!((note.deadline, note.reminder_time), (None, None));
}

#[test]
fn jump_start_with_a_time_dates_the_note_without_a_reminder() {
    let (core, _) = core();
    let n = note(&core, "门禁", CreateTarget::Anytime);
    let t = anytime(&core, "任务");
    run(
        &core,
        Command::JumpStart {
            ids: ids(&[&n, &t]),
            text: "tomorrow 9am".into(),
        },
    );
    let (note, todo) = (row(&core, &n), row(&core, &t));
    assert_eq!(note.when, todo.when);
    assert!(todo.reminder_time.is_some());
    assert_eq!(note.reminder_time, None);
}

// MARK: 从不算作任务

#[test]
fn notes_are_never_counted_as_to_dos() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let h = heading(&core, &p, "证件");
    new_in(&core, "任务", CreateTarget::Heading(h.clone()));
    note(&core, "说明", CreateTarget::Heading(h.clone()));
    note(&core, "说明", CreateTarget::Project(p.clone()));
    note(&core, "说明", CreateTarget::Inbox);
    note(&core, "说明", CreateTarget::Today);
    assert_eq!(count(&core, View::Inbox), 0);
    assert_eq!(count(&core, View::Today), 0);
    assert_eq!(count(&core, View::Anytime), 1, "only the to-do");
    let side = core.sidebar().unwrap();
    let shown = side.projects.iter().find(|x| x.id == p).unwrap();
    assert_eq!((shown.open, shown.completed), (1, 0));
    let r = row(&core, &p);
    assert_eq!((r.project_open, r.project_completed), (1, 0));
    let headings = core.headings(&p).unwrap();
    assert_eq!((headings[0].open, headings[0].total), (1, 1));
    assert_eq!(core.open_children(std::slice::from_ref(&p)).unwrap(), 1);
}

#[test]
fn a_project_holding_only_notes_completes_without_a_question_and_keeps_them() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let n = note(&core, "门禁", CreateTarget::Project(p.clone()));
    run(
        &core,
        Command::Close {
            ids: vec![p.clone()],
            status: ItemStatus::Completed,
            remaining: None,
        },
    );
    assert_eq!(row(&core, &n).status, ItemStatus::Open);
    assert!(views_of(&core, &n).is_empty(), "gone from Anytime");
    run(&core, Command::LogCompleted);
    assert!(views_of(&core, &n).is_empty(), "no Logbook row of its own");
    assert_eq!(titles(&core, &project_key(&p)), ["门禁"]);
    assert!(
        core.search("门禁", SearchScope::QuickFind)
            .unwrap()
            .is_empty(),
        "Quick Find leaves logged things out"
    );
    let full = core.search("门禁", SearchScope::Full).unwrap();
    assert_eq!(full.len(), 1);
    assert!(full[0].logged);
}

#[test]
fn archiving_a_heading_puts_its_notes_away_with_it() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let h = heading(&core, &p, "证件");
    let n = note(&core, "门禁", CreateTarget::Heading(h.clone()));
    let tag = run(
        &core,
        Command::CreateTagOn {
            title: "参考".into(),
            ids: vec![n.clone()],
        },
    )
    .created_id()
    .unwrap();
    let tagged = || {
        core.list_page(&ListQuery {
            key: PageKey::Tag(tag.clone()),
            tags: Vec::new(),
            hide_later: false,
        })
        .unwrap()
        .sections
        .iter()
        .map(|s| s.rows.len())
        .sum::<usize>()
    };
    assert_eq!(tagged(), 1);
    // 只有注的分组不用问剩下的任务怎么办。
    let seen = record(&core);
    run(
        &core,
        Command::ArchiveHeading {
            id: h.clone(),
            remaining: None,
        },
    );
    assert!(views_of(&core, &n).is_empty());
    assert!(
        seen.lock().unwrap()[0].views.contains(&View::Anytime),
        "Anytime has to reload"
    );
    assert_eq!(tagged(), 0);
    assert!(titles(&core, &project_key(&p)).is_empty());
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Heading(h.clone()))),
        ["门禁"]
    );
    assert!(core
        .search("门禁", SearchScope::QuickFind)
        .unwrap()
        .is_empty());
    run(&core, Command::RestoreHeading { id: h.clone() });
    assert_eq!(views_of(&core, &n), [View::Anytime]);
    // 还有任务时照旧要选。
    new_in(&core, "任务", CreateTarget::Heading(h.clone()));
    refused(
        &core,
        Command::ArchiveHeading {
            id: h.clone(),
            remaining: None,
        },
    );
    run(
        &core,
        Command::ArchiveHeading {
            id: h,
            remaining: Some(Remaining::CompleteAll),
        },
    );
    assert_eq!(row(&core, &n).status, ItemStatus::Open);
}

/// 归档和恢复分组只改分组那一行；里面的注换了视图，执行、撤销的通知都要带上（今天的列表和角标据此重查）。
#[test]
fn archiving_a_heading_tells_the_views_its_notes_were_in() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let h = heading(&core, &p, "证件");
    let n = note(&core, "门禁", CreateTarget::Heading(h.clone()));
    run(
        &core,
        Command::SetWhen {
            ids: ids(&[&n]),
            when: WhenInput::Today,
        },
    );
    assert_eq!(views_of(&core, &n), [View::Today, View::Anytime]);
    let seen = record(&core);
    let archive = Command::ArchiveHeading {
        id: h.clone(),
        remaining: None,
    };
    run(&core, archive);
    run(&core, Command::RestoreHeading { id: h });
    core.execute(Command::Undo).unwrap();
    core.execute(Command::Undo).unwrap();
    let seen = seen.lock().unwrap();
    assert_eq!(seen.len(), 4);
    for (change, step) in seen.iter().zip(["archive", "restore", "undo", "undo"]) {
        assert!(change.views.contains(&View::Today), "{step}: {change:?}");
        assert!(change.ids.contains(&n), "{step}: {change:?}");
    }
}

// MARK: 搜索

#[test]
fn search_finds_notes_by_title_and_text() {
    let (core, _) = core();
    let n = note(&core, "门禁密码", CreateTarget::Inbox);
    run(
        &core,
        Command::Edit {
            id: n.clone(),
            title: None,
            notes: Some("正门按一二三四".into()),
        },
    );
    let quick = core.search("门禁密码", SearchScope::QuickFind).unwrap();
    assert_eq!(quick.len(), 1);
    assert_eq!(
        (quick[0].id.as_str(), quick[0].kind.as_str()),
        (n.as_str(), "note")
    );
    assert!(core
        .search("一二三", SearchScope::QuickFind)
        .unwrap()
        .is_empty());
    let full = core.search("一二三", SearchScope::Full).unwrap();
    assert_eq!(full.len(), 1);
    assert_eq!(full[0].snippet.as_ref().unwrap().text, "正门按一二三四");
    // 转换后只有一条结果，种类跟着变；撤销也一样。
    to_todo(&core, &[&n]).unwrap();
    let hits = core.search("门禁密码", SearchScope::QuickFind).unwrap();
    assert_eq!(
        hits.iter().map(|h| h.kind.as_str()).collect::<Vec<_>>(),
        ["todo"]
    );
    undo(&core);
    let hits = core.search("门禁密码", SearchScope::QuickFind).unwrap();
    assert_eq!(
        hits.iter().map(|h| h.kind.as_str()).collect::<Vec<_>>(),
        ["note"]
    );
}

#[test]
fn quick_find_counts_notes_toward_the_to_do_limit() {
    let (core, _) = core();
    for n in 0..30 {
        note(&core, &format!("门禁密码 {n}"), CreateTarget::Inbox);
    }
    let notes = core
        .search("门禁密码", SearchScope::QuickFind)
        .unwrap()
        .len();
    for n in 0..30 {
        inbox_todo(&core, &format!("门禁密码 {n}"));
    }
    let both = core
        .search("门禁密码", SearchScope::QuickFind)
        .unwrap()
        .len();
    assert!(notes < 30, "{notes}");
    assert_eq!(both, notes);
}

#[test]
fn the_search_page_filters_notes_by_tag() {
    let (core, _) = core();
    let n = note(&core, "门禁密码", CreateTarget::Inbox);
    let tag = run(
        &core,
        Command::CreateTagOn {
            title: "参考".into(),
            ids: vec![n.clone()],
        },
    )
    .created_id()
    .unwrap();
    let page = core
        .search_page("门禁密码", SearchScope::Full, std::slice::from_ref(&tag))
        .unwrap();
    assert_eq!(page.tags, [tag]);
    assert_eq!(page.hits.len(), 1);
}

// MARK: 转换

#[test]
fn converting_keeps_the_row_in_place_and_undo_brings_everything_back() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let h = heading(&core, &p, "证件");
    new_in(&core, "前", CreateTarget::Heading(h.clone()));
    let t = new_in(&core, "门禁", CreateTarget::Heading(h.clone()));
    new_in(&core, "后", CreateTarget::Heading(h.clone()));
    let tag = run(
        &core,
        Command::CreateTagOn {
            title: "参考".into(),
            ids: vec![t.clone()],
        },
    )
    .created_id()
    .unwrap();
    on(&core, &[&t], "2026-12-20");
    set_reminder(&core, &t, "09:30");
    deadline(&core, &[&t], "2026-12-31");
    run(
        &core,
        Command::Edit {
            id: t.clone(),
            title: None,
            notes: Some("正门".into()),
        },
    );
    let lines = checklist(&core, &t, &["按井号", "输密码"]);
    run(
        &core,
        Command::ToggleChecklist {
            id: lines[0].clone(),
        },
    );
    let mut before = row(&core, &t);

    let out = to_note(&core, &[&t]).unwrap();
    assert_eq!(out.change().ids, ids(&[&t]));
    assert_eq!(core.history().undo_label(), Some("todo.convert_to_note"));
    let n = row(&core, &t);
    assert_eq!(n.kind, ItemKind::Note);
    assert_eq!(n.title, "门禁");
    assert_eq!(n.tag_ids, [tag]);
    assert_eq!(n.when, before.when);
    assert_eq!((n.project_id, n.heading_id), (Some(p), Some(h.clone())));
    assert_eq!((n.deadline, n.reminder_time), (None, None));
    assert_eq!(n.notes, "正门\n- [x] 按井号\n- [ ] 输密码");
    assert_eq!(n.checklist_total, 0);
    assert!(core.checklist(&t).unwrap().is_empty());
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Heading(h))),
        ["前", "门禁", "后"]
    );

    undo(&core);
    let mut after = row(&core, &t);
    (before.version, after.version) = (0, 0);
    assert_eq!(after, before);
    assert_eq!(core.checklist(&t).unwrap().len(), 2);
    run(&core, Command::Redo);
    assert_eq!(row(&core, &t).kind, ItemKind::Note);
}

#[test]
fn the_checklist_becomes_the_text_when_the_to_do_had_none() {
    let (core, _) = core();
    let t = inbox_todo(&core, "门禁");
    checklist(&core, &t, &["按井号"]);
    to_note(&core, &[&t]).unwrap();
    assert_eq!(row(&core, &t).notes, "- [ ] 按井号");
}

#[test]
fn a_note_becomes_an_open_to_do_where_it_is() {
    let (core, _) = core();
    let one = inbox_todo(&core, "一");
    let n = note(&core, "门禁", CreateTarget::Inbox);
    inbox_todo(&core, "二");
    let seen = record(&core);
    to_todo(&core, &[&n]).unwrap();
    let r = row(&core, &n);
    assert_eq!((r.kind.as_str(), r.status), ("todo", ItemStatus::Open));
    assert_eq!(r.when, When::Inbox);
    assert_eq!(
        titles(&core, &ViewKey::System(View::Inbox)),
        ["一", "门禁", "二"]
    );
    assert_eq!(count(&core, View::Inbox), 3);
    assert_eq!(seen.lock().unwrap()[0].views, [View::Inbox]);
    assert_eq!(core.history().undo_label(), Some("note.convert_to_todo"));
    undo(&core);
    assert_eq!(row(&core, &n).kind, ItemKind::Note);
    assert_eq!(count(&core, View::Inbox), 2);
    // 任务不是注：反过来的命令拒绝它。
    refused(&core, Command::ConvertToTodo { ids: vec![one] });
}

#[test]
fn several_to_dos_convert_in_one_step_or_not_at_all() {
    let (core, _) = core();
    let one = inbox_todo(&core, "一");
    let two = inbox_todo(&core, "二");
    let p = project(&core, "搬家");
    refused(
        &core,
        Command::ConvertToNote {
            ids: ids(&[&one, &p]),
        },
    );
    assert_eq!(row(&core, &one).kind, ItemKind::Todo);
    to_note(&core, &[&one, &two]).unwrap();
    assert_eq!(row(&core, &two).kind, ItemKind::Note);
    undo(&core);
    assert_eq!(
        (row(&core, &one).kind, row(&core, &two).kind),
        (ItemKind::Todo, ItemKind::Todo)
    );
}

#[test]
fn closed_trashed_and_repeating_to_dos_are_not_converted() {
    let (core, _) = core();
    let done = anytime(&core, "做完了");
    complete(&core, &[&done]);
    let gone = anytime(&core, "删掉了");
    delete(&core, &[&gone]);
    let every = anytime(&core, "每天");
    run(
        &core,
        Command::SetRepeat {
            id: every.clone(),
            spec: daily(),
        },
    );
    let copy = core
        .query(View::Today)
        .unwrap()
        .into_iter()
        .find(|r| r.title == "每天")
        .map(|r| r.id);
    for id in [Some(done), Some(gone), Some(every), copy]
        .into_iter()
        .flatten()
    {
        refused(&core, Command::ConvertToNote { ids: vec![id] });
    }
    let n = note(&core, "门禁", CreateTarget::Anytime);
    delete(&core, &[&n]);
    refused(&core, Command::ConvertToTodo { ids: vec![n] });
}

#[test]
fn copies_of_a_repeating_project_keep_its_notes() {
    let (core, _) = core();
    let p = project(&core, "周会");
    note(&core, "会议号 123", CreateTarget::Project(p.clone()));
    new_in(&core, "写纪要", CreateTarget::Project(p.clone()));
    run(
        &core,
        Command::SetRepeat {
            id: p.clone(),
            spec: daily(),
        },
    );
    let made = run(&core, Command::CreateNextOccurrence { id: p.clone() })
        .created_id()
        .expect("a copy");
    let kinds: Vec<(String, &str)> = core
        .view(&project_key(&made))
        .unwrap()
        .rows()
        .map(|r| (r.title.clone(), r.kind.as_str()))
        .collect();
    assert_eq!(
        kinds,
        [
            ("会议号 123".to_owned(), "note"),
            ("写纪要".to_owned(), "todo")
        ]
    );
}

#[test]
fn a_note_in_someday_and_upcoming_sits_with_the_to_dos() {
    let (core, _) = core();
    let n = note(&core, "门禁", CreateTarget::Anytime);
    set_when(&core, &[&n], WhenInput::Someday);
    assert_eq!(views_of(&core, &n), [View::Someday]);
    on(&core, &[&n], "2026-12-20");
    let upcoming = core.view(&ViewKey::System(View::Upcoming)).unwrap();
    assert_eq!(
        upcoming.sections[0].kind,
        SectionKind::Day("2026-12-20".into())
    );
}

#[test]
fn copying_a_project_leaves_the_notes_of_archived_headings_behind() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let h = heading(&core, &p, "旧");
    note(&core, "旧门禁", CreateTarget::Heading(h.clone()));
    note(&core, "新门禁", CreateTarget::Project(p.clone()));
    run(
        &core,
        Command::ArchiveHeading {
            id: h,
            remaining: None,
        },
    );
    let copy = run(&core, Command::DuplicateProject { id: p.clone() })
        .created_id()
        .unwrap();
    assert_eq!(titles(&core, &project_key(&copy)), ["新门禁"]);
    run(
        &core,
        Command::SetRepeat {
            id: p.clone(),
            spec: daily(),
        },
    );
    let made = run(&core, Command::CreateNextOccurrence { id: p })
        .created_id()
        .unwrap();
    assert_eq!(titles(&core, &project_key(&made)), ["新门禁"]);
}

#[test]
fn notes_of_a_logged_project_leave_the_tag_page() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let n = note(&core, "门禁", CreateTarget::Project(p.clone()));
    let tag = run(
        &core,
        Command::CreateTagOn {
            title: "参考".into(),
            ids: vec![n],
        },
    )
    .created_id()
    .unwrap();
    complete(&core, &[&p]);
    run(&core, Command::LogCompleted);
    let page = core
        .list_page(&ListQuery {
            key: PageKey::Tag(tag),
            tags: Vec::new(),
            hide_later: false,
        })
        .unwrap();
    assert!(page.sections.iter().all(|s| s.rows.is_empty()));
}

#[test]
fn to_dos_inside_a_repeating_project_convert() {
    let (core, _) = core();
    let p = project(&core, "周会");
    let t = new_in(&core, "会议号", CreateTarget::Project(p.clone()));
    run(
        &core,
        Command::SetRepeat {
            id: p,
            spec: daily(),
        },
    );
    to_note(&core, &[&t]).unwrap();
    assert_eq!(row(&core, &t).kind, ItemKind::Note);
}
