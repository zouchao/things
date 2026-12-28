//! 命令目录（ui-design.md §7）：唯一来源的完整性，以及导出给平台层的 JSON 与目录一致。

use std::collections::HashSet;
use std::path::Path;

use errand_core::commands::{self, Milestone, Scope};
use errand_core::{
    Command, CreateTarget, DayStep, ItemStatus, ListTarget, NewTodo, Nudge, OrderList, RepeatMode,
    RepeatSpec, WhenInput,
};
use serde_json::{json, Value};

/// 核心的每个写命令变体各一个。`exhaustive` 里的 match 不带通配，
/// 新增变体时这里编译失败，提醒把它的 ID 登记进目录。
fn every_core_command() -> Vec<Command> {
    fn exhaustive(command: &Command) {
        match command {
            Command::CreateTodo { .. }
            | Command::Create(_)
            | Command::CreateProject { .. }
            | Command::CreateArea { .. }
            | Command::CreateHeading { .. }
            | Command::CreateHeadingAt { .. }
            | Command::Edit { .. }
            | Command::Complete { .. }
            | Command::Cancel { .. }
            | Command::Reopen { .. }
            | Command::LogCompleted
            | Command::SetWhen { .. }
            | Command::ShiftWhen { .. }
            | Command::SetDeadline { .. }
            | Command::ClearDeadline { .. }
            | Command::ShiftDeadline { .. }
            | Command::Move { .. }
            | Command::Reorder { .. }
            | Command::Nudge { .. }
            | Command::Delete { .. }
            | Command::Restore { .. }
            | Command::SetRepeat { .. }
            | Command::EditRepeat { .. }
            | Command::PauseRepeat { .. }
            | Command::ResumeRepeat { .. }
            | Command::StopRepeat { .. }
            | Command::CreateNextOccurrence { .. }
            | Command::SkipOccurrence { .. }
            | Command::CompleteOccurrence { .. }
            | Command::QuickEntry(_)
            | Command::JumpStart { .. }
            | Command::CreateTodos { .. }
            | Command::AddChecklist { .. }
            | Command::EditChecklist { .. }
            | Command::ToggleChecklist { .. }
            | Command::DeleteChecklist { .. }
            | Command::ReorderChecklist { .. }
            | Command::CreateTag { .. }
            | Command::RenameTag { .. }
            | Command::SetTagParent { .. }
            | Command::SetTagShortcut { .. }
            | Command::DeleteTag { .. }
            | Command::SetTags { .. }
            | Command::ToggleTag { .. }
            | Command::ReorderHeading { .. }
            | Command::RenameHeading { .. }
            | Command::ArchiveHeading { .. }
            | Command::RestoreHeading { .. }
            | Command::ConvertHeading { .. }
            | Command::ConvertTodo { .. }
            | Command::CreateNote(_)
            | Command::ConvertToNote { .. }
            | Command::ConvertToTodo { .. }
            | Command::Close { .. }
            | Command::EmptyTrash
            | Command::Undo
            | Command::Redo
            | Command::SetReminder { .. }
            | Command::ClearReminder { .. }
            | Command::MaterialiseOccurrence { .. }
            | Command::RescheduleRule { .. }
            | Command::CreateTagOn { .. }
            | Command::CreateProjectWith { .. }
            | Command::MoveHeading { .. }
            | Command::RenameArea { .. }
            | Command::DeleteArea { .. }
            | Command::ReorderArea { .. }
            | Command::ReorderProject { .. }
            | Command::DuplicateProject { .. }
            | Command::Duplicate { .. }
            | Command::DeleteForever { .. }
            | Command::SetCompletionDate { .. }
            | Command::SetCreationDate { .. } => {}
        }
    }
    let ids = Vec::new;
    let spec = || RepeatSpec {
        mode: RepeatMode::Schedule,
        rrule: String::new(),
        anchor: None,
        lead_days: None,
        reminder_time: None,
    };
    let steps = [
        DayStep::NextDay,
        DayStep::PrevDay,
        DayStep::NextWeek,
        DayStep::PrevWeek,
    ];
    let mut all = vec![
        Command::CreateTodo {
            title: String::new(),
        },
        Command::Create(NewTodo::default()),
        Command::CreateProject {
            title: String::new(),
            notes: String::new(),
            area: None,
        },
        Command::CreateArea {
            title: String::new(),
        },
        Command::CreateHeading {
            project: String::new(),
            title: String::new(),
        },
        Command::Edit {
            id: String::new(),
            title: None,
            notes: None,
        },
        Command::Complete { ids: ids() },
        Command::Cancel { ids: ids() },
        Command::Reopen { ids: ids() },
        Command::LogCompleted,
        Command::SetDeadline {
            ids: ids(),
            deadline: String::new(),
        },
        Command::ClearDeadline { ids: ids() },
        Command::Move {
            ids: ids(),
            to: ListTarget::Inbox,
        },
        Command::Reorder {
            ids: ids(),
            list: OrderList::Today,
            after: None,
            before: None,
        },
        Command::Delete { ids: ids() },
        Command::Restore {
            ids: ids(),
            to: None,
        },
        Command::SetRepeat {
            id: String::new(),
            spec: spec(),
        },
        Command::EditRepeat {
            id: String::new(),
            spec: spec(),
        },
        Command::PauseRepeat { ids: ids() },
        Command::ResumeRepeat {
            ids: ids(),
            next: None,
        },
        Command::StopRepeat { ids: ids() },
        Command::CreateNextOccurrence { id: String::new() },
        Command::SkipOccurrence {
            id: String::new(),
            date: String::new(),
        },
        Command::CompleteOccurrence {
            id: String::new(),
            date: String::new(),
        },
        Command::QuickEntry(Default::default()),
        Command::JumpStart {
            ids: ids(),
            text: String::new(),
        },
        Command::CreateTodos {
            text: String::new(),
            target: CreateTarget::Inbox,
            after: None,
        },
        Command::AddChecklist {
            item: String::new(),
            after: None,
            titles: Vec::new(),
        },
        Command::EditChecklist {
            id: String::new(),
            title: String::new(),
        },
        Command::ToggleChecklist { id: String::new() },
        Command::DeleteChecklist { id: String::new() },
        Command::ReorderChecklist {
            id: String::new(),
            after: None,
            before: None,
        },
        Command::CreateTag {
            title: String::new(),
            parent: None,
        },
        Command::RenameTag {
            id: String::new(),
            title: String::new(),
        },
        Command::SetTagParent {
            id: String::new(),
            parent: None,
        },
        Command::SetTagShortcut {
            id: String::new(),
            shortcut: None,
        },
        Command::DeleteTag { id: String::new() },
        Command::SetTags {
            ids: ids(),
            add: Vec::new(),
            remove: Vec::new(),
        },
        Command::ToggleTag {
            ids: ids(),
            tag: String::new(),
        },
        Command::ReorderHeading {
            id: String::new(),
            after: None,
            before: None,
        },
        Command::RenameHeading {
            id: String::new(),
            title: String::new(),
        },
        Command::ArchiveHeading {
            id: String::new(),
            remaining: None,
        },
        Command::RestoreHeading { id: String::new() },
        Command::ConvertHeading { id: String::new() },
        Command::ConvertTodo { ids: ids() },
        Command::CreateNote(NewTodo::default()),
        Command::ConvertToNote { ids: ids() },
        Command::ConvertToTodo { ids: ids() },
        Command::Close {
            ids: ids(),
            status: ItemStatus::Completed,
            remaining: None,
        },
        Command::Close {
            ids: ids(),
            status: ItemStatus::Canceled,
            remaining: None,
        },
        Command::EmptyTrash,
        Command::Undo,
        Command::Redo,
        Command::SetReminder {
            ids: ids(),
            time: String::new(),
        },
        Command::ClearReminder { ids: ids() },
        Command::MaterialiseOccurrence {
            id: String::new(),
            date: String::new(),
        },
        Command::RescheduleRule {
            ids: ids(),
            to: errand_core::RescheduleTo::Step(DayStep::NextDay),
        },
        Command::CreateTagOn {
            title: String::new(),
            ids: ids(),
        },
        Command::CreateProjectWith {
            title: String::new(),
            ids: ids(),
        },
        Command::CreateHeadingAt {
            project: String::new(),
            title: String::new(),
            before: None,
            ids: ids(),
        },
        Command::MoveHeading {
            id: String::new(),
            project: String::new(),
        },
        Command::RenameArea {
            id: String::new(),
            title: String::new(),
        },
        Command::DeleteArea { id: String::new() },
        Command::ReorderArea {
            id: String::new(),
            after: None,
            before: None,
        },
        Command::ReorderProject {
            id: String::new(),
            area: None,
            after: None,
            before: None,
        },
        Command::DuplicateProject { id: String::new() },
        Command::Duplicate { ids: ids() },
        Command::DeleteForever { ids: ids() },
        Command::SetCompletionDate {
            ids: ids(),
            at: 0,
            day: String::new(),
        },
        Command::SetCreationDate { ids: ids(), at: 0 },
    ];
    for when in [
        WhenInput::Today,
        WhenInput::Evening,
        WhenInput::Anytime,
        WhenInput::Someday,
        WhenInput::On(String::new()),
    ] {
        all.push(Command::SetWhen { ids: ids(), when });
    }
    for step in steps {
        all.push(Command::ShiftWhen { ids: ids(), step });
        all.push(Command::ShiftDeadline { ids: ids(), step });
    }
    for direction in [Nudge::Up, Nudge::Down, Nudge::Top, Nudge::Bottom] {
        all.push(Command::Nudge {
            ids: ids(),
            list: OrderList::Today,
            direction,
        });
    }
    all.iter().for_each(exhaustive);
    all
}

/// 批量命令（带 `ids`）在目录里标成批量；单项命令不标。
#[test]
fn batch_flag_matches_the_command_shape() {
    for command in every_core_command() {
        let batch = matches!(
            command,
            Command::Complete { .. }
                | Command::Cancel { .. }
                | Command::Reopen { .. }
                | Command::SetWhen { .. }
                | Command::ShiftWhen { .. }
                | Command::SetDeadline { .. }
                | Command::ClearDeadline { .. }
                | Command::ShiftDeadline { .. }
                | Command::Move { .. }
                | Command::Reorder { .. }
                | Command::Nudge { .. }
                | Command::Delete { .. }
                | Command::Restore { .. }
                | Command::PauseRepeat { .. }
                | Command::ResumeRepeat { .. }
                | Command::StopRepeat { .. }
                | Command::JumpStart { .. }
                | Command::Close { .. }
                | Command::SetTags { .. }
                | Command::ToggleTag { .. }
                | Command::SetReminder { .. }
                | Command::ClearReminder { .. }
                | Command::Duplicate { .. }
                | Command::DeleteForever { .. }
                | Command::SetCompletionDate { .. }
                | Command::SetCreationDate { .. }
                | Command::ConvertTodo { .. }
                | Command::ConvertToNote { .. }
                | Command::ConvertToTodo { .. }
        );
        let spec = commands::find(command.id()).unwrap();
        assert_eq!(spec.batch, batch, "{}", spec.id);
    }
}

#[test]
fn every_core_command_id_is_in_the_catalog_and_enabled() {
    for command in every_core_command() {
        let spec = commands::find(command.id())
            .unwrap_or_else(|| panic!("`{}` missing from commands::catalog()", command.id()));
        // 当前阶段的命令必须已启用。下一阶段的命令可以先在核心里实现、暂不启用：
        // 它们在开发中，阶段交付时把 CURRENT_MILESTONE 前移，一起出现在菜单里。
        // 更往后阶段的命令不该已经有实现。
        assert!(
            implementable_now(spec.milestone),
            "`{}` belongs to {:?}, but the core already implements it while the current milestone is {:?}",
            spec.id,
            spec.milestone,
            commands::CURRENT_MILESTONE
        );
    }
}

/// 核心可以实现的阶段：当前阶段（已启用）或紧接着的下一阶段（开发中，未启用）。
fn implementable_now(milestone: Milestone) -> bool {
    milestone <= next_milestone(commands::CURRENT_MILESTONE)
}

fn next_milestone(m: Milestone) -> Milestone {
    match m {
        Milestone::M1 => Milestone::M2,
        Milestone::M2 => Milestone::M3,
        Milestone::M3 => Milestone::V1_1,
        Milestone::V1_1 => Milestone::V1_1,
    }
}

#[test]
fn only_the_current_and_next_milestone_may_be_implemented() {
    let current = commands::CURRENT_MILESTONE;
    let next = next_milestone(current);
    assert!(implementable_now(current), "current milestone");
    assert!(implementable_now(next), "next milestone is in development");
    if next != next_milestone(next) {
        assert!(
            !implementable_now(next_milestone(next)),
            "two milestones ahead must not be implemented yet"
        );
    }
}

#[test]
fn ids_and_resource_keys_are_unique_and_follow_the_naming_rule() {
    let mut ids = HashSet::new();
    let mut keys = HashSet::new();
    for spec in commands::catalog() {
        assert!(ids.insert(spec.id), "duplicate id {}", spec.id);
        assert!(
            keys.insert(spec.resource_key),
            "duplicate key {}",
            spec.resource_key
        );
        assert_eq!(spec.resource_key, format!("command.{}", spec.id));
        let (domain, action) = spec.id.split_once('.').expect("id is domain.action");
        let ok = |s: &str| {
            !s.is_empty()
                && s.chars()
                    .all(|c| c.is_ascii_lowercase() || c == '_' || c.is_ascii_digit())
        };
        assert!(
            ok(domain) && ok(action),
            "id {} is lowercase snake case",
            spec.id
        );
    }
}

#[test]
fn every_command_names_its_requirement() {
    for spec in commands::catalog() {
        let r = spec.requirement;
        let digits: String = r.chars().skip(1).take(2).collect();
        let rest: String = r.chars().skip(3).collect();
        assert!(
            r.starts_with('T') && digits.len() == 2 && digits.chars().all(|c| c.is_ascii_digit()),
            "{}: requirement `{r}` looks like T13 or T20b",
            spec.id
        );
        assert!(rest.len() <= 1 && rest.chars().all(|c| c.is_ascii_lowercase()));
    }
}

#[test]
fn batch_commands_act_on_a_selection() {
    for spec in commands::catalog() {
        if spec.batch {
            assert!(
                spec.requires_selection,
                "{} is batch but needs no selection",
                spec.id
            );
        }
    }
}

/// T13 的 M1 范围：新建、编辑、排期、截止、移动、完成、删除，加上导航和快速查找。
#[test]
fn m1_keyboard_loop_is_enabled() {
    let m1 = [
        "todo.create",
        "todo.create_below",
        "todo.open",
        "todo.save_close",
        "when.jump_start",
        "when.today",
        "deadline.set",
        "todo.move",
        "todo.complete",
        "todo.cancel",
        "todo.delete",
        "edit.undo",
        "edit.redo",
        "nav.inbox",
        "nav.trash",
        "nav.quick_find",
        // N34：Things 前往菜单的 Tomorrow，和 Errand 自己的「笔记」。
        "nav.tomorrow",
        "nav.notes",
    ];
    for id in m1 {
        let spec = commands::find(id).unwrap_or_else(|| panic!("{id} missing"));
        assert!(spec.is_enabled(), "{id} is M1");
    }
}

#[test]
fn later_commands_are_registered_but_not_enabled() {
    // 当前阶段（M2）的命令已启用；后续阶段的命令登记在目录里但不启用，除非提前交付。
    // 多窗口（T29）原定 V1.1，M2 交付（Things 的 New Window 按钮与 ⌃⌘N）。
    for (id, milestone, enabled) in [
        ("tags.edit", Milestone::M2, true),
        ("window.new", Milestone::M2, true),
    ] {
        let spec = commands::find(id).unwrap_or_else(|| panic!("{id} missing"));
        assert_eq!(spec.milestone, milestone, "{id}");
        let early = commands::DELIVERED_EARLY.contains(&id);
        assert_eq!(spec.is_enabled(), enabled || early, "{id}");
    }
    assert!(commands::find("no.such").is_none());
}

#[test]
fn scopes_follow_the_dispatch_layers() {
    assert_eq!(commands::find("todo.complete").unwrap().scope, Scope::List);
    assert_eq!(
        commands::find("nav.quick_find").unwrap().scope,
        Scope::Window
    );
    assert_eq!(
        commands::find("todo.save_close").unwrap().scope,
        Scope::TextEditing
    );
}

/// I4：文件 › 新建重复任务（Things 的 File › New Repeating To-Do）：新建一项并打开重复对话框，
/// 不需要选中项，放在「新建」分组（文件菜单）。
#[test]
fn new_repeating_todo_is_a_create_command() {
    let spec = commands::find("repeat.new_todo").expect("repeat.new_todo");
    assert_eq!(spec.group.as_str(), "create");
    assert_eq!(spec.scope, Scope::Window);
    assert!(!spec.requires_selection && !spec.batch);
    assert!(spec.is_enabled());
}

/// N26、N30：显示简介…（Things 的 Items › Get Info）一次一项；拷贝为纯文本、JSON、链接（Edit › Copy As）可以几项一起。
#[test]
fn get_info_takes_one_item_and_copy_as_takes_several() {
    for (id, batch) in [
        ("todo.get_info", false),
        ("edit.copy_text", true),
        ("edit.copy_json", true),
        ("edit.copy_link", true),
    ] {
        let spec = commands::find(id).unwrap_or_else(|| panic!("{id} missing"));
        assert_eq!(spec.group.as_str(), "edit", "{id}");
        assert_eq!(
            (spec.scope, spec.batch, spec.requires_selection),
            (Scope::List, batch, true),
            "{id}"
        );
        assert!(spec.is_enabled(), "{id}");
    }
}

/// N35：文件 › 打印…（Things 的 File › Print）：打印当前列表，不需要选中项；焦点在哪里都能用，所以是窗口层。
#[test]
fn print_is_a_window_command_that_needs_no_selection() {
    let spec = commands::find("window.print").expect("window.print");
    assert_eq!(spec.group.as_str(), "window");
    assert_eq!(spec.scope, Scope::Window);
    assert!(!spec.requires_selection && !spec.batch);
    assert_eq!(spec.requirement, "T32");
    assert!(spec.is_enabled());
}

/// N43：快捷指令补齐的三条命令。彻底删除是批量的破坏性命令（和 `todo.delete` 同组同作用域）；
/// 改完成 / 创建时间也是批量的编辑命令。三条都当期启用，所以会出现在快捷键帮助面板里。
#[test]
fn the_shortcuts_gap_commands_are_registered_and_enabled() {
    for id in [
        "todo.delete_forever",
        "todo.set_completion_date",
        "todo.set_creation_date",
    ] {
        let spec = commands::find(id).unwrap_or_else(|| panic!("{id} missing"));
        assert_eq!(spec.group.as_str(), "edit", "{id}");
        assert_eq!(spec.scope, Scope::List, "{id}");
        assert!(spec.batch && spec.requires_selection, "{id}");
        assert!(spec.is_enabled(), "{id}");
    }
    assert_eq!(
        commands::find("todo.delete_forever").unwrap().requirement,
        "T21"
    );
}

fn catalog_json() -> Value {
    let commands: Vec<Value> = commands::catalog()
        .iter()
        .map(|s| {
            json!({
                "id": s.id,
                "resource_key": s.resource_key,
                "group": s.group.as_str(),
                "scope": s.scope.as_str(),
                "batch": s.batch,
                "requires_selection": s.requires_selection,
                "requirement": s.requirement,
                "milestone": s.milestone.as_str(),
                "enabled": s.is_enabled(),
            })
        })
        .collect();
    json!({
        "description": "Generated from errand-core/src/commands.rs by tests/commands.rs. Do not edit; run ERRAND_UPDATE_FIXTURES=1 cargo test --test commands.",
        "current_milestone": commands::CURRENT_MILESTONE.as_str(),
        "commands": commands,
    })
}

/// 平台层（Swift 资源、将来的 C#）读这份导出；FFI 导出目录之前它是跨语言的唯一副本。
#[test]
fn exported_catalog_fixture_matches_the_catalog() {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../fixtures/commands/catalog.json");
    let expected = serde_json::to_string_pretty(&catalog_json()).unwrap() + "\n";
    if std::env::var_os("ERRAND_UPDATE_FIXTURES").is_some() {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, &expected).unwrap();
    }
    let actual = std::fs::read_to_string(&path).unwrap_or_default();
    assert!(
        actual == expected,
        "{} is stale; run ERRAND_UPDATE_FIXTURES=1 cargo test --test commands",
        path.display()
    );
}

/// 提前交付：下一阶段的命令做完一条就启用一条，不必等整个阶段交付。
#[test]
fn delivered_early_commands_are_enabled_before_their_milestone() {
    for id in commands::DELIVERED_EARLY {
        let spec = commands::find(id)
            .unwrap_or_else(|| panic!("DELIVERED_EARLY lists `{id}`, which is not in the catalog"));
        assert!(
            spec.milestone > commands::CURRENT_MILESTONE,
            "`{id}` is already in the current milestone; remove it from DELIVERED_EARLY"
        );
        assert!(
            spec.milestone <= next_milestone(commands::CURRENT_MILESTONE),
            "`{id}` is more than one milestone ahead and cannot be delivered early"
        );
        assert!(spec.is_enabled(), "`{id}` is listed as delivered early");
    }
}

#[test]
fn next_milestone_commands_not_delivered_early_stay_disabled() {
    let next = next_milestone(commands::CURRENT_MILESTONE);
    for spec in commands::catalog() {
        if spec.milestone == next && !commands::DELIVERED_EARLY.contains(&spec.id) {
            assert!(!spec.is_enabled(), "`{}` is not delivered yet", spec.id);
        }
    }
}
