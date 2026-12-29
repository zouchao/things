//! N61：`to_command` 的逐变体守卫。**每个** `FfiCommand` 变体在这里构一个代表值，
//! 期望的核心 `Command`（变体判别＋每个字段的值）是手写的，不经过被测代码的任何转换。
//!
//! 表里的值刻意各不相同（`t` / `n` / `i1,i2` / `a` / `b`…），字段串位、映错都会被
//! `assert_eq!` 抓到——手写 match 漏臂会编译报错，但**字段映错不会**，这张表补的就是这一块。
//!
//! 覆盖完整性由 `to_command_variants()`（derive 生成的变体名清单）核对：加了变体而忘了
//! 在这里补一行，`table_covers_every_variant` 就红。

use super::*;

/// 代表值：标题 `t`、备注 `n`、批量 ID `i1`/`i2`、单项 ID `x`、相邻锚点 `a`/`b`。
fn ids() -> Vec<String> {
    vec!["i1".into(), "i2".into()]
}

fn s(v: &str) -> String {
    v.into()
}

fn some(v: &str) -> Option<String> {
    Some(s(v))
}

/// (FfiCommand 代表值, 期望的核心 Command)。同一个变体可以出现多行（Option 的两态、
/// 五类转换的不同分支），覆盖检查只看变体名的集合。
fn cases() -> Vec<(FfiCommand, Command)> {
    vec![
        // ---- 包进结构体 payload（wrap）＋ target.into() ----
        (
            FfiCommand::Create {
                title: s("t"),
                notes: s("n"),
                target: FfiCreateTarget::Heading { id: s("h") },
                after: some("a"),
            },
            Command::Create(NewTodo {
                title: s("t"),
                notes: s("n"),
                target: CreateTarget::Heading(s("h")),
                after: some("a"),
            }),
        ),
        (
            FfiCommand::CreateNote {
                title: s("t"),
                notes: s("n"),
                target: FfiCreateTarget::On {
                    date: s("2026-12-24"),
                },
                after: None,
            },
            Command::CreateNote(NewTodo {
                title: s("t"),
                notes: s("n"),
                target: CreateTarget::On(s("2026-12-24")),
                after: None,
            }),
        ),
        (
            FfiCommand::CreateProject {
                title: s("t"),
                notes: s("n"),
                area: some("ar"),
            },
            Command::CreateProject {
                title: s("t"),
                notes: s("n"),
                area: some("ar"),
            },
        ),
        (
            FfiCommand::CreateArea { title: s("t") },
            Command::CreateArea { title: s("t") },
        ),
        (
            FfiCommand::CreateHeading {
                project: s("p"),
                title: s("t"),
            },
            Command::CreateHeading {
                project: s("p"),
                title: s("t"),
            },
        ),
        (
            FfiCommand::CreateHeadingAt {
                project: s("p"),
                title: s("t"),
                before: some("b"),
                ids: ids(),
            },
            Command::CreateHeadingAt {
                project: s("p"),
                title: s("t"),
                before: some("b"),
                ids: ids(),
            },
        ),
        (
            FfiCommand::Edit {
                id: s("x"),
                title: some("t"),
                notes: some("n"),
            },
            Command::Edit {
                id: s("x"),
                title: some("t"),
                notes: some("n"),
            },
        ),
        (
            FfiCommand::Complete { ids: ids() },
            Command::Complete { ids: ids() },
        ),
        (
            FfiCommand::Cancel { ids: ids() },
            Command::Cancel { ids: ids() },
        ),
        (
            FfiCommand::Reopen { ids: ids() },
            Command::Reopen { ids: ids() },
        ),
        (FfiCommand::LogCompleted, Command::LogCompleted),
        // ---- into ----
        (
            FfiCommand::SetWhen {
                ids: ids(),
                when: FfiWhenInput::On {
                    date: s("2026-12-24"),
                },
            },
            Command::SetWhen {
                ids: ids(),
                when: WhenInput::On(s("2026-12-24")),
            },
        ),
        (
            FfiCommand::ShiftWhen {
                ids: ids(),
                step: FfiDayStep::PrevWeek,
            },
            Command::ShiftWhen {
                ids: ids(),
                step: DayStep::PrevWeek,
            },
        ),
        (
            FfiCommand::SetDeadline {
                ids: ids(),
                deadline: s("2026-12-24"),
            },
            Command::SetDeadline {
                ids: ids(),
                deadline: s("2026-12-24"),
            },
        ),
        (
            FfiCommand::ClearDeadline { ids: ids() },
            Command::ClearDeadline { ids: ids() },
        ),
        (
            FfiCommand::ShiftDeadline {
                ids: ids(),
                step: FfiDayStep::NextWeek,
            },
            Command::ShiftDeadline {
                ids: ids(),
                step: DayStep::NextWeek,
            },
        ),
        (
            FfiCommand::Move {
                ids: ids(),
                to: FfiListTarget::Project { id: s("p") },
            },
            Command::Move {
                ids: ids(),
                to: ListTarget::Project(s("p")),
            },
        ),
        // ---- try_fn（order_list）----
        (
            FfiCommand::Reorder {
                ids: ids(),
                list: FfiOrderList::On {
                    date: s("2026-12-24"),
                },
                after: some("a"),
                before: some("b"),
            },
            Command::Reorder {
                ids: ids(),
                list: OrderList::On(s("2026-12-24")),
                after: some("a"),
                before: some("b"),
            },
        ),
        (
            FfiCommand::Reorder {
                ids: ids(),
                list: FfiOrderList::AnytimeGroup {
                    group: Some(FfiListKey::Project { id: s("p") }),
                },
                after: None,
                before: None,
            },
            Command::Reorder {
                ids: ids(),
                list: OrderList::AnytimeGroup(Some(ListKey::Project(s("p")))),
                after: None,
                before: None,
            },
        ),
        (
            FfiCommand::Nudge {
                ids: ids(),
                list: FfiOrderList::SomedayGroup { group: None },
                direction: FfiNudge::Bottom,
            },
            Command::Nudge {
                ids: ids(),
                list: OrderList::SomedayGroup(None),
                direction: Nudge::Bottom,
            },
        ),
        (
            FfiCommand::Delete { ids: ids() },
            Command::Delete { ids: ids() },
        ),
        // ---- option_into：Some 与 None 两态 ----
        (
            FfiCommand::Restore {
                ids: ids(),
                to: Some(FfiListTarget::Heading { id: s("h") }),
            },
            Command::Restore {
                ids: ids(),
                to: Some(ListTarget::Heading(s("h"))),
            },
        ),
        (
            FfiCommand::Restore {
                ids: ids(),
                to: None,
            },
            Command::Restore {
                ids: ids(),
                to: None,
            },
        ),
        // ---- fn（repeat_spec）：两种 mode ----
        (
            FfiCommand::SetRepeat {
                id: s("x"),
                spec: FfiRepeatSpec {
                    mode: FfiRepeatMode::Schedule,
                    rrule: s("FREQ=WEEKLY;BYDAY=MO"),
                    anchor: some("2026-12-24"),
                    lead_days: Some(3),
                    reminder_time: some("09:00"),
                },
            },
            Command::SetRepeat {
                id: s("x"),
                spec: RepeatSpec {
                    mode: RepeatMode::Schedule,
                    rrule: s("FREQ=WEEKLY;BYDAY=MO"),
                    anchor: some("2026-12-24"),
                    lead_days: Some(3),
                    reminder_time: some("09:00"),
                },
            },
        ),
        (
            FfiCommand::EditRepeat {
                id: s("x"),
                spec: FfiRepeatSpec {
                    mode: FfiRepeatMode::AfterCompletion,
                    rrule: s("FREQ=MONTHLY"),
                    anchor: None,
                    lead_days: None,
                    reminder_time: None,
                },
            },
            Command::EditRepeat {
                id: s("x"),
                spec: RepeatSpec {
                    mode: RepeatMode::AfterCompletion,
                    rrule: s("FREQ=MONTHLY"),
                    anchor: None,
                    lead_days: None,
                    reminder_time: None,
                },
            },
        ),
        (
            FfiCommand::PauseRepeat { ids: ids() },
            Command::PauseRepeat { ids: ids() },
        ),
        (
            FfiCommand::ResumeRepeat {
                ids: ids(),
                next: some("2026-12-24"),
            },
            Command::ResumeRepeat {
                ids: ids(),
                next: some("2026-12-24"),
            },
        ),
        (
            FfiCommand::StopRepeat { ids: ids() },
            Command::StopRepeat { ids: ids() },
        ),
        (
            FfiCommand::CreateNextOccurrence { id: s("x") },
            Command::CreateNextOccurrence { id: s("x") },
        ),
        (
            FfiCommand::SkipOccurrence {
                id: s("x"),
                date: s("2026-12-24"),
            },
            Command::SkipOccurrence {
                id: s("x"),
                date: s("2026-12-24"),
            },
        ),
        (
            FfiCommand::CompleteOccurrence {
                id: s("x"),
                date: s("2026-12-24"),
            },
            Command::CompleteOccurrence {
                id: s("x"),
                date: s("2026-12-24"),
            },
        ),
        // ---- wrap = EntryInput：10 个字段同名直传 ----
        (
            FfiCommand::QuickEntry {
                title: s("t"),
                notes: s("n"),
                when: some("tomorrow"),
                deadline: some("2026-12-24"),
                list: some("p"),
                parse_title: true,
                ignored: vec![s("ig")],
                tags: vec![s("tag")],
                new_tags: vec![s("new")],
                checklist: vec![s("c1"), s("c2")],
            },
            Command::QuickEntry(EntryInput {
                title: s("t"),
                notes: s("n"),
                when: some("tomorrow"),
                deadline: some("2026-12-24"),
                list: some("p"),
                parse_title: true,
                ignored: vec![s("ig")],
                tags: vec![s("tag")],
                new_tags: vec![s("new")],
                checklist: vec![s("c1"), s("c2")],
            }),
        ),
        (
            FfiCommand::JumpStart {
                ids: ids(),
                text: s("2026-12-24 09:00"),
            },
            Command::JumpStart {
                ids: ids(),
                text: s("2026-12-24 09:00"),
            },
        ),
        (
            FfiCommand::CreateTodos {
                text: s("one\ntwo"),
                target: FfiCreateTarget::Area { id: s("ar") },
                after: some("a"),
            },
            Command::CreateTodos {
                text: s("one\ntwo"),
                target: CreateTarget::Area(s("ar")),
                after: some("a"),
            },
        ),
        (FfiCommand::Undo, Command::Undo),
        (FfiCommand::Redo, Command::Redo),
        (
            FfiCommand::AddChecklist {
                item: s("x"),
                after: some("a"),
                titles: vec![s("c1"), s("c2")],
            },
            Command::AddChecklist {
                item: s("x"),
                after: some("a"),
                titles: vec![s("c1"), s("c2")],
            },
        ),
        (
            FfiCommand::EditChecklist {
                id: s("x"),
                title: s("t"),
            },
            Command::EditChecklist {
                id: s("x"),
                title: s("t"),
            },
        ),
        (
            FfiCommand::ToggleChecklist { id: s("x") },
            Command::ToggleChecklist { id: s("x") },
        ),
        (
            FfiCommand::DeleteChecklist { id: s("x") },
            Command::DeleteChecklist { id: s("x") },
        ),
        (
            FfiCommand::ReorderChecklist {
                id: s("x"),
                after: some("a"),
                before: some("b"),
            },
            Command::ReorderChecklist {
                id: s("x"),
                after: some("a"),
                before: some("b"),
            },
        ),
        (
            FfiCommand::CreateTag {
                title: s("t"),
                parent: some("p"),
            },
            Command::CreateTag {
                title: s("t"),
                parent: some("p"),
            },
        ),
        (
            FfiCommand::RenameTag {
                id: s("x"),
                title: s("t"),
            },
            Command::RenameTag {
                id: s("x"),
                title: s("t"),
            },
        ),
        (
            FfiCommand::SetTagParent {
                id: s("x"),
                parent: some("p"),
            },
            Command::SetTagParent {
                id: s("x"),
                parent: some("p"),
            },
        ),
        (
            FfiCommand::SetTagShortcut {
                id: s("x"),
                shortcut: some("k"),
            },
            Command::SetTagShortcut {
                id: s("x"),
                shortcut: some("k"),
            },
        ),
        (
            FfiCommand::DeleteTag { id: s("x") },
            Command::DeleteTag { id: s("x") },
        ),
        (
            FfiCommand::SetTags {
                ids: ids(),
                add: vec![s("add")],
                remove: vec![s("rm")],
            },
            Command::SetTags {
                ids: ids(),
                add: vec![s("add")],
                remove: vec![s("rm")],
            },
        ),
        (
            FfiCommand::ToggleTag {
                ids: ids(),
                tag: s("tag"),
            },
            Command::ToggleTag {
                ids: ids(),
                tag: s("tag"),
            },
        ),
        (
            FfiCommand::ReorderHeading {
                id: s("x"),
                after: some("a"),
                before: some("b"),
            },
            Command::ReorderHeading {
                id: s("x"),
                after: some("a"),
                before: some("b"),
            },
        ),
        (
            FfiCommand::RenameHeading {
                id: s("x"),
                title: s("t"),
            },
            Command::RenameHeading {
                id: s("x"),
                title: s("t"),
            },
        ),
        (
            FfiCommand::ArchiveHeading {
                id: s("x"),
                remaining: Some(FfiRemaining::CancelAll),
            },
            Command::ArchiveHeading {
                id: s("x"),
                remaining: Some(Remaining::CancelAll),
            },
        ),
        (
            FfiCommand::ArchiveHeading {
                id: s("x"),
                remaining: None,
            },
            Command::ArchiveHeading {
                id: s("x"),
                remaining: None,
            },
        ),
        (
            FfiCommand::RestoreHeading { id: s("x") },
            Command::RestoreHeading { id: s("x") },
        ),
        (
            FfiCommand::ConvertHeading { id: s("x") },
            Command::ConvertHeading { id: s("x") },
        ),
        (
            FfiCommand::ConvertTodo { ids: ids() },
            Command::ConvertTodo { ids: ids() },
        ),
        (
            FfiCommand::ConvertToNote { ids: ids() },
            Command::ConvertToNote { ids: ids() },
        ),
        (
            FfiCommand::ConvertToTodo { ids: ids() },
            Command::ConvertToTodo { ids: ids() },
        ),
        (
            FfiCommand::Close {
                ids: ids(),
                status: FfiItemStatus::Canceled,
                remaining: Some(FfiRemaining::CompleteAll),
            },
            Command::Close {
                ids: ids(),
                status: ItemStatus::Canceled,
                remaining: Some(Remaining::CompleteAll),
            },
        ),
        (
            FfiCommand::Close {
                ids: ids(),
                status: FfiItemStatus::Completed,
                remaining: None,
            },
            Command::Close {
                ids: ids(),
                status: ItemStatus::Completed,
                remaining: None,
            },
        ),
        (FfiCommand::EmptyTrash, Command::EmptyTrash),
        (
            FfiCommand::SetReminder {
                ids: ids(),
                time: s("09:00"),
            },
            Command::SetReminder {
                ids: ids(),
                time: s("09:00"),
            },
        ),
        (
            FfiCommand::ClearReminder { ids: ids() },
            Command::ClearReminder { ids: ids() },
        ),
        (
            FfiCommand::MaterialiseOccurrence {
                id: s("x"),
                date: s("2026-12-24"),
            },
            Command::MaterialiseOccurrence {
                id: s("x"),
                date: s("2026-12-24"),
            },
        ),
        // ---- fn（reschedule_to）：三个分支 ----
        (
            FfiCommand::RescheduleRule {
                ids: ids(),
                to: FfiRescheduleTo::When {
                    when: FfiWhenInput::Evening,
                },
            },
            Command::RescheduleRule {
                ids: ids(),
                to: RescheduleTo::When(WhenInput::Evening),
            },
        ),
        (
            FfiCommand::RescheduleRule {
                ids: ids(),
                to: FfiRescheduleTo::Step {
                    step: FfiDayStep::NextDay,
                },
            },
            Command::RescheduleRule {
                ids: ids(),
                to: RescheduleTo::Step(DayStep::NextDay),
            },
        ),
        (
            FfiCommand::RescheduleRule {
                ids: ids(),
                to: FfiRescheduleTo::Text {
                    text: s("next monday"),
                },
            },
            Command::RescheduleRule {
                ids: ids(),
                to: RescheduleTo::Text(s("next monday")),
            },
        ),
        (
            FfiCommand::CreateTagOn {
                title: s("t"),
                ids: ids(),
            },
            Command::CreateTagOn {
                title: s("t"),
                ids: ids(),
            },
        ),
        (
            FfiCommand::CreateProjectWith {
                title: s("t"),
                ids: ids(),
            },
            Command::CreateProjectWith {
                title: s("t"),
                ids: ids(),
            },
        ),
        (
            FfiCommand::MoveHeading {
                id: s("x"),
                project: s("p"),
            },
            Command::MoveHeading {
                id: s("x"),
                project: s("p"),
            },
        ),
        (
            FfiCommand::RenameArea {
                id: s("x"),
                title: s("t"),
            },
            Command::RenameArea {
                id: s("x"),
                title: s("t"),
            },
        ),
        (
            FfiCommand::DeleteArea { id: s("x") },
            Command::DeleteArea { id: s("x") },
        ),
        (
            FfiCommand::ReorderArea {
                id: s("x"),
                after: some("a"),
                before: some("b"),
            },
            Command::ReorderArea {
                id: s("x"),
                after: some("a"),
                before: some("b"),
            },
        ),
        (
            FfiCommand::ReorderProject {
                id: s("x"),
                area: some("ar"),
                after: some("a"),
                before: some("b"),
            },
            Command::ReorderProject {
                id: s("x"),
                area: some("ar"),
                after: some("a"),
                before: some("b"),
            },
        ),
        (
            FfiCommand::DuplicateProject { id: s("x") },
            Command::DuplicateProject { id: s("x") },
        ),
        (
            FfiCommand::Duplicate { ids: ids() },
            Command::Duplicate { ids: ids() },
        ),
        (
            FfiCommand::DeleteForever { ids: ids() },
            Command::DeleteForever { ids: ids() },
        ),
        (
            FfiCommand::SetCompletionDate {
                ids: ids(),
                at: 1_766_000_000_000,
                day: s("2026-12-24"),
            },
            Command::SetCompletionDate {
                ids: ids(),
                at: 1_766_000_000_000,
                day: s("2026-12-24"),
            },
        ),
        (
            FfiCommand::SetCreationDate {
                ids: ids(),
                at: 1_766_000_000_000,
            },
            Command::SetCreationDate {
                ids: ids(),
                at: 1_766_000_000_000,
            },
        ),
    ]
}

/// 逐变体、逐字段核对：判别对了但某个字段串位/映错，这里就红。
#[test]
fn every_variant_maps_to_the_expected_command() {
    for (input, expected) in cases() {
        let got = to_command(input.clone()).unwrap_or_else(|e| panic!("{input:?} -> {e:?}"));
        assert_eq!(got, expected, "{input:?}");
    }
}

/// 排序列表非法（分组标题当分组、空 ID）时 `to_command` 直接把错误交出去，不构造 Command。
#[test]
fn fallible_conversions_propagate_their_error() {
    for list in [
        FfiOrderList::AnytimeGroup {
            group: Some(FfiListKey::Heading { id: s("h") }),
        },
        FfiOrderList::SomedayGroup {
            group: Some(FfiListKey::Project { id: String::new() }),
        },
    ] {
        for command in [
            FfiCommand::Reorder {
                ids: ids(),
                list: list.clone(),
                after: None,
                before: None,
            },
            FfiCommand::Nudge {
                ids: ids(),
                list: list.clone(),
                direction: FfiNudge::Up,
            },
        ] {
            let err = to_command(command.clone()).expect_err("should reject");
            let FfiError::Failed { code, .. } = err;
            assert_eq!(code, "invalid_argument", "{command:?}");
        }
    }
}

// ---------------------------------------------------------------------------
// revert-check：派生之前的**手写 match 原样**（一个字没改，只把函数名加了 legacy_ 前缀）。
// 它调用的 helper（order_list / repeat_spec / reschedule_to）和几个 `From` 都没动过，
// 所以两条路的差别只有「match 是谁写的」。
// ---------------------------------------------------------------------------

fn legacy_to_command(command: FfiCommand) -> Result<Command, FfiError> {
    Ok(match command {
        FfiCommand::Create {
            title,
            notes,
            target,
            after,
        } => Command::Create(NewTodo {
            title,
            notes,
            target: target.into(),
            after,
        }),
        FfiCommand::CreateNote {
            title,
            notes,
            target,
            after,
        } => Command::CreateNote(NewTodo {
            title,
            notes,
            target: target.into(),
            after,
        }),
        FfiCommand::CreateProject { title, notes, area } => {
            Command::CreateProject { title, notes, area }
        }
        FfiCommand::CreateArea { title } => Command::CreateArea { title },
        FfiCommand::CreateHeading { project, title } => Command::CreateHeading { project, title },
        FfiCommand::CreateHeadingAt {
            project,
            title,
            before,
            ids,
        } => Command::CreateHeadingAt {
            project,
            title,
            before,
            ids,
        },
        FfiCommand::Edit { id, title, notes } => Command::Edit { id, title, notes },
        FfiCommand::Complete { ids } => Command::Complete { ids },
        FfiCommand::Cancel { ids } => Command::Cancel { ids },
        FfiCommand::Reopen { ids } => Command::Reopen { ids },
        FfiCommand::LogCompleted => Command::LogCompleted,
        FfiCommand::SetWhen { ids, when } => Command::SetWhen {
            ids,
            when: when.into(),
        },
        FfiCommand::ShiftWhen { ids, step } => Command::ShiftWhen {
            ids,
            step: step.into(),
        },
        FfiCommand::SetDeadline { ids, deadline } => Command::SetDeadline { ids, deadline },
        FfiCommand::ClearDeadline { ids } => Command::ClearDeadline { ids },
        FfiCommand::ShiftDeadline { ids, step } => Command::ShiftDeadline {
            ids,
            step: step.into(),
        },
        FfiCommand::Move { ids, to } => Command::Move { ids, to: to.into() },
        FfiCommand::Reorder {
            ids,
            list,
            after,
            before,
        } => Command::Reorder {
            ids,
            list: order_list(list)?,
            after,
            before,
        },
        FfiCommand::Nudge {
            ids,
            list,
            direction,
        } => Command::Nudge {
            ids,
            list: order_list(list)?,
            direction: direction.into(),
        },
        FfiCommand::Delete { ids } => Command::Delete { ids },
        FfiCommand::Restore { ids, to } => Command::Restore {
            ids,
            to: to.map(Into::into),
        },
        FfiCommand::SetRepeat { id, spec } => Command::SetRepeat {
            id,
            spec: repeat_spec(spec),
        },
        FfiCommand::EditRepeat { id, spec } => Command::EditRepeat {
            id,
            spec: repeat_spec(spec),
        },
        FfiCommand::PauseRepeat { ids } => Command::PauseRepeat { ids },
        FfiCommand::ResumeRepeat { ids, next } => Command::ResumeRepeat { ids, next },
        FfiCommand::StopRepeat { ids } => Command::StopRepeat { ids },
        FfiCommand::CreateNextOccurrence { id } => Command::CreateNextOccurrence { id },
        FfiCommand::SkipOccurrence { id, date } => Command::SkipOccurrence { id, date },
        FfiCommand::CompleteOccurrence { id, date } => Command::CompleteOccurrence { id, date },
        FfiCommand::QuickEntry {
            title,
            notes,
            when,
            deadline,
            list,
            parse_title,
            ignored,
            tags,
            new_tags,
            checklist,
        } => Command::QuickEntry(EntryInput {
            title,
            notes,
            when,
            deadline,
            list,
            parse_title,
            ignored,
            tags,
            new_tags,
            checklist,
        }),
        FfiCommand::JumpStart { ids, text } => Command::JumpStart { ids, text },
        FfiCommand::CreateTodos {
            text,
            target,
            after,
        } => Command::CreateTodos {
            text,
            target: target.into(),
            after,
        },
        FfiCommand::Undo => Command::Undo,
        FfiCommand::Redo => Command::Redo,
        FfiCommand::AddChecklist {
            item,
            after,
            titles,
        } => Command::AddChecklist {
            item,
            after,
            titles,
        },
        FfiCommand::EditChecklist { id, title } => Command::EditChecklist { id, title },
        FfiCommand::ToggleChecklist { id } => Command::ToggleChecklist { id },
        FfiCommand::DeleteChecklist { id } => Command::DeleteChecklist { id },
        FfiCommand::ReorderChecklist { id, after, before } => {
            Command::ReorderChecklist { id, after, before }
        }
        FfiCommand::CreateTag { title, parent } => Command::CreateTag { title, parent },
        FfiCommand::RenameTag { id, title } => Command::RenameTag { id, title },
        FfiCommand::SetTagParent { id, parent } => Command::SetTagParent { id, parent },
        FfiCommand::SetTagShortcut { id, shortcut } => Command::SetTagShortcut { id, shortcut },
        FfiCommand::DeleteTag { id } => Command::DeleteTag { id },
        FfiCommand::SetTags { ids, add, remove } => Command::SetTags { ids, add, remove },
        FfiCommand::ToggleTag { ids, tag } => Command::ToggleTag { ids, tag },
        FfiCommand::ReorderHeading { id, after, before } => {
            Command::ReorderHeading { id, after, before }
        }
        FfiCommand::RenameHeading { id, title } => Command::RenameHeading { id, title },
        FfiCommand::ArchiveHeading { id, remaining: r } => Command::ArchiveHeading {
            id,
            remaining: r.map(Into::into),
        },
        FfiCommand::RestoreHeading { id } => Command::RestoreHeading { id },
        FfiCommand::ConvertHeading { id } => Command::ConvertHeading { id },
        FfiCommand::ConvertTodo { ids } => Command::ConvertTodo { ids },
        FfiCommand::ConvertToNote { ids } => Command::ConvertToNote { ids },
        FfiCommand::ConvertToTodo { ids } => Command::ConvertToTodo { ids },
        FfiCommand::Close {
            ids,
            status,
            remaining: r,
        } => Command::Close {
            ids,
            status: status.into(),
            remaining: r.map(Into::into),
        },
        FfiCommand::EmptyTrash => Command::EmptyTrash,
        FfiCommand::SetReminder { ids, time } => Command::SetReminder { ids, time },
        FfiCommand::ClearReminder { ids } => Command::ClearReminder { ids },
        FfiCommand::MaterialiseOccurrence { id, date } => {
            Command::MaterialiseOccurrence { id, date }
        }
        FfiCommand::RescheduleRule { ids, to } => Command::RescheduleRule {
            ids,
            to: reschedule_to(to),
        },
        FfiCommand::CreateTagOn { title, ids } => Command::CreateTagOn { title, ids },
        FfiCommand::CreateProjectWith { title, ids } => Command::CreateProjectWith { title, ids },
        FfiCommand::MoveHeading { id, project } => Command::MoveHeading { id, project },
        FfiCommand::RenameArea { id, title } => Command::RenameArea { id, title },
        FfiCommand::DeleteArea { id } => Command::DeleteArea { id },
        FfiCommand::ReorderArea { id, after, before } => Command::ReorderArea { id, after, before },
        FfiCommand::ReorderProject {
            id,
            area,
            after,
            before,
        } => Command::ReorderProject {
            id,
            area,
            after,
            before,
        },
        FfiCommand::DuplicateProject { id } => Command::DuplicateProject { id },
        FfiCommand::Duplicate { ids } => Command::Duplicate { ids },
        FfiCommand::DeleteForever { ids } => Command::DeleteForever { ids },
        FfiCommand::SetCompletionDate { ids, at, day } => {
            Command::SetCompletionDate { ids, at, day }
        }
        FfiCommand::SetCreationDate { ids, at } => Command::SetCreationDate { ids, at },
    })
}

/// 错误也参加对照：FfiError 没有 PartialEq，比它的三个字段。
fn outcome(r: Result<Command, FfiError>) -> Result<Command, (String, String, bool)> {
    r.map_err(
        |FfiError::Failed {
             code,
             message,
             retryable,
         }| (code, message, retryable),
    )
}

/// 派生出来的 match 与手写 match 在每一个代表值上逐字段相同（含错误路径）。
#[test]
fn generated_matches_the_handwritten_match() {
    let mut inputs: Vec<FfiCommand> = cases().into_iter().map(|(input, _)| input).collect();
    // 排序列表的失败路径也要对照：错误码、文案、retryable 都一样。
    for list in [
        FfiOrderList::AnytimeGroup {
            group: Some(FfiListKey::Heading { id: s("h") }),
        },
        FfiOrderList::SomedayGroup {
            group: Some(FfiListKey::Area { id: String::new() }),
        },
        FfiOrderList::Heading { id: s("h") },
        FfiOrderList::Today,
    ] {
        inputs.push(FfiCommand::Reorder {
            ids: ids(),
            list: list.clone(),
            after: some("a"),
            before: None,
        });
        inputs.push(FfiCommand::Nudge {
            ids: ids(),
            list,
            direction: FfiNudge::Top,
        });
    }
    for input in inputs {
        assert_eq!(
            outcome(to_command(input.clone())),
            outcome(legacy_to_command(input.clone())),
            "{input:?}"
        );
    }
}

/// 表里覆盖了枚举的每一个变体：加了 FfiCommand 变体而忘了补表，这里就红。
/// 变体名清单由 derive 生成，和表两边独立。
#[test]
fn table_covers_every_variant() {
    let mut covered: Vec<String> = cases()
        .iter()
        .map(|(input, _)| {
            format!("{input:?}")
                .split_whitespace()
                .next()
                .expect("debug name")
                .to_string()
        })
        .collect();
    covered.sort();
    covered.dedup();
    let mut declared: Vec<String> = TO_COMMAND_VARIANTS.iter().map(|s| s.to_string()).collect();
    declared.sort();
    assert_eq!(covered, declared, "守卫表与 FfiCommand 的变体集合不一致");
}
