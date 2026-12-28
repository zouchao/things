//! 命令目录（ui-design.md §7）：所有命令的唯一来源。
//!
//! 每条命令只有稳定 ID、本地化资源键、作用域、批量与选中要求、所属需求和交付阶段。
//! 文案由平台层按资源键查本地化表（design.md §2 第 5 点），默认键位也由平台层定义：
//! macOS 的 ⌘ 和 Windows 的 Ctrl 选键规则不同（ui-design.md §7 规则 2）。

/// 焦点上下文，按 ui-design.md §7 规则 1 的分派顺序排列：前面的层先拿到按键。
/// 输入法组合不是命令作用域：组合期间平台层把按键全部交给输入法。
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Scope {
    /// 只在文本输入框（任务卡片、标题、备注）里生效。
    TextEditing,
    /// 只在最上层弹窗里生效。弹窗内的 Return / Esc / ↑↓ 由弹窗自己处理，
    /// 目前没有登记成命令；Jump Start 内的快捷键随 T19 加进来。
    Popover,
    /// 列表有焦点时生效，通常作用于选中项。
    List,
    /// 窗口内任何焦点都可用（文本编辑和弹窗不消费时）。
    Window,
}

impl Scope {
    pub fn as_str(&self) -> &'static str {
        match self {
            Scope::TextEditing => "text_editing",
            Scope::Popover => "popover",
            Scope::List => "list",
            Scope::Window => "window",
        }
    }
}

/// 快捷键帮助和菜单的分组，对应 ui-design.md §7 表的第一列。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Group {
    Create,
    Edit,
    Select,
    Move,
    Dates,
    Tags,
    Navigate,
    Window,
}

impl Group {
    pub fn as_str(&self) -> &'static str {
        match self {
            Group::Create => "create",
            Group::Edit => "edit",
            Group::Select => "select",
            Group::Move => "move",
            Group::Dates => "dates",
            Group::Tags => "tags",
            Group::Navigate => "navigate",
            Group::Window => "window",
        }
    }

    /// 分组标题的本地化资源键。
    pub fn resource_key(&self) -> String {
        format!("group.{}", self.as_str())
    }
}

/// 交付阶段（requirements.md §7）。不晚于 `CURRENT_MILESTONE` 的命令才启用。
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Milestone {
    M1,
    M2,
    M3,
    V1_1,
}

impl Milestone {
    pub fn as_str(&self) -> &'static str {
        match self {
            Milestone::M1 => "m1",
            Milestone::M2 => "m2",
            Milestone::M3 => "m3",
            Milestone::V1_1 => "v1.1",
        }
    }
}

/// 当前交付阶段。进入下一阶段时只改这里。
pub const CURRENT_MILESTONE: Milestone = Milestone::M2;

/// 下一阶段里已经做完、提前启用的命令。阶段开发期间做完一条就加一条，
/// 不必等整个阶段交付才出现在菜单里；`CURRENT_MILESTONE` 前移时清空这个列表。
/// 只能列下一阶段的命令（测试会检查）。
pub const DELIVERED_EARLY: &[&str] = &[];

/// 一条命令。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CommandSpec {
    /// 稳定命令 ID：菜单、快捷键、撤销标签、自定义绑定和契约样例都引用它，发布后不得改名。
    pub id: &'static str,
    /// 本地化资源键，固定为 `command.<id>`。
    pub resource_key: &'static str,
    pub group: Group,
    pub scope: Scope,
    /// 作用于全部选中项，一次撤销整体回退（ui-design.md §7 规则 1）。
    pub batch: bool,
    /// 没有选中项时禁用。
    pub requires_selection: bool,
    /// 所属需求（requirements.md §5）。
    pub requirement: &'static str,
    pub milestone: Milestone,
}

impl CommandSpec {
    /// 当期交付：平台层把它放进菜单、帮助面板并绑定默认键。
    pub fn is_enabled(&self) -> bool {
        self.milestone <= CURRENT_MILESTONE || DELIVERED_EARLY.contains(&self.id)
    }
}

macro_rules! commands {
    ($($id:literal, $group:ident, $scope:ident, $batch:literal, $sel:literal, $req:literal, $ms:ident;)*) => {
        &[$(CommandSpec {
            id: $id,
            resource_key: concat!("command.", $id),
            group: Group::$group,
            scope: Scope::$scope,
            batch: $batch,
            requires_selection: $sel,
            requirement: $req,
            milestone: Milestone::$ms,
        },)*]
    };
}

/// 顺序即帮助面板和菜单的顺序，与 ui-design.md §7 表一致。
/// 列：ID、分组、作用域、批量、需要选中、需求、阶段。
static CATALOG: &[CommandSpec] = commands![
    "todo.create", Create, Window, false, false, "T03", M1;
    "todo.create_below", Create, List, false, false, "T03", M1;
    "note.create", Create, Window, false, false, "T03", M2;
    "checklist.add", Create, TextEditing, false, false, "T15", M2;
    "repeat.new_todo", Create, Window, false, false, "T14", M2;
    "project.create", Create, Window, false, false, "T07", M1;
    "area.create", Create, Window, false, false, "T07", M1;
    "project.duplicate", Create, List, false, false, "T07", M2;
    "heading.create", Create, List, false, false, "T07", M1;
    "heading.create_from_selection", Create, List, true, true, "T07", M1;
    "quick_add.show", Create, Window, false, false, "T18", M2;
    "quick_add.autofill", Create, Window, false, false, "T18", M2;

    "todo.open", Edit, List, false, true, "T03", M1;
    "todo.save_close", Edit, TextEditing, false, false, "T03", M1;
    "todo.duplicate", Edit, List, true, true, "T03", M1;
    "todo.get_info", Edit, List, false, true, "T03", M2;
    "todo.convert", Edit, List, true, true, "T07", M2;
    "todo.convert_to_note", Edit, List, true, true, "T03", M2;
    "note.convert_to_todo", Edit, List, true, true, "T03", M2;
    "edit.copy", Edit, List, true, true, "T26", M2;
    "edit.copy_text", Edit, List, true, true, "T26", M2;
    "edit.copy_json", Edit, List, true, true, "T26", M2;
    "edit.copy_link", Edit, List, true, true, "T25", M2;
    "edit.paste", Edit, List, false, false, "T26", M2;
    "todo.complete", Edit, List, true, true, "T03", M1;
    "todo.cancel", Edit, List, true, true, "T03", M1;
    "todo.reopen", Edit, List, true, true, "T05", M1;
    "todo.log_completed", Edit, Window, false, false, "T05", M1;
    "todo.delete", Edit, List, true, true, "T03", M1;
    "todo.delete_forever", Edit, List, true, true, "T21", M2;
    "todo.restore", Edit, List, true, true, "T21", M1;
    "trash.empty", Edit, Window, false, false, "T21", M2;
    "todo.set_completion_date", Edit, List, true, true, "T05", M2;
    "todo.set_creation_date", Edit, List, true, true, "T03", M2;
    "edit.undo", Edit, Window, false, false, "T10", M1;
    "edit.redo", Edit, Window, false, false, "T10", M1;
    "checklist.edit", Edit, TextEditing, false, false, "T15", M2;
    "checklist.toggle", Edit, TextEditing, false, false, "T15", M2;
    "checklist.delete", Edit, TextEditing, false, false, "T15", M2;
    "checklist.reorder", Edit, TextEditing, false, false, "T15", M2;
    "heading.rename", Edit, List, false, false, "T07", M2;
    "heading.archive", Edit, List, false, false, "T07", M2;
    "heading.restore", Edit, List, false, false, "T07", M2;
    "heading.convert", Edit, List, false, false, "T07", M2;
    "area.rename", Edit, Window, false, false, "T07", M2;
    "area.delete", Edit, Window, false, false, "T07", M2;

    "select.first", Select, List, false, false, "T09", M1;
    "select.last", Select, List, false, false, "T09", M1;
    "select.extend_up", Select, List, false, false, "T09", M1;
    "select.extend_down", Select, List, false, false, "T09", M1;
    "select.extend_top", Select, List, false, false, "T09", M1;
    "select.extend_bottom", Select, List, false, false, "T09", M1;
    "select.all", Select, List, false, false, "T09", M1;

    "todo.move", Move, List, true, true, "T26b", M1;
    "todo.move_copied_here", Move, List, false, false, "T08", M2;
    "todo.reorder", Move, List, true, true, "T08", M1;
    "todo.move_up", Move, List, true, true, "T08", M1;
    "todo.move_down", Move, List, true, true, "T08", M1;
    "todo.move_top", Move, List, true, true, "T08", M1;
    "todo.move_bottom", Move, List, true, true, "T08", M1;
    "heading.reorder", Move, List, false, false, "T07", M2;
    "heading.move", Move, List, false, false, "T07", M2;
    "area.reorder", Move, Window, false, false, "T07", M2;
    "project.reorder", Move, Window, false, false, "T07", M2;
    "todo.remove_from_project", Move, List, true, true, "T26b", M2;

    "when.jump_start", Dates, List, true, true, "T04", M1;
    "when.today", Dates, List, true, true, "T04", M1;
    "when.evening", Dates, List, true, true, "T05", M1;
    "when.anytime", Dates, List, true, true, "T04", M1;
    "when.someday", Dates, List, true, true, "T04", M1;
    "when.set", Dates, List, true, true, "T06", M1;
    "when.next_day", Dates, List, true, true, "T04", M1;
    "when.prev_day", Dates, List, true, true, "T04", M1;
    "when.next_week", Dates, List, true, true, "T04", M1;
    "when.prev_week", Dates, List, true, true, "T04", M1;
    "deadline.set", Dates, List, true, true, "T04", M1;
    "deadline.clear", Dates, List, true, true, "T04", M1;
    "deadline.next_day", Dates, List, true, true, "T04", M1;
    "deadline.prev_day", Dates, List, true, true, "T04", M1;
    "deadline.next_week", Dates, List, true, true, "T04", M1;
    "deadline.prev_week", Dates, List, true, true, "T04", M1;
    "repeat.set", Dates, List, false, true, "T14", M2;
    "repeat.edit", Dates, List, false, true, "T14", M2;
    "repeat.pause", Dates, List, true, true, "T14", M2;
    "repeat.resume", Dates, List, true, true, "T14", M2;
    "repeat.stop", Dates, List, true, true, "T14", M2;
    "repeat.create_next", Dates, List, false, true, "T14", M2;
    "repeat.skip", Dates, List, false, true, "T14", M2;
    "repeat.complete_occurrence", Dates, List, false, true, "T14", M2;
    "repeat.materialise", Dates, List, false, false, "T17", M2;
    "repeat.reschedule", Dates, List, false, false, "T14", M2;
    "reminder.set", Dates, List, true, true, "T17", M2;
    "reminder.clear", Dates, List, true, true, "T17", M2;

    "tags.edit", Tags, List, true, true, "T16", M2;
    "tags.window", Tags, Window, false, false, "T16", M2;
    "tags.toggle", Tags, List, true, true, "T16", M2;
    "tags.clear", Tags, List, true, true, "T16", M2;
    "tags.filter", Tags, Window, false, false, "T16", M2;
    "tags.clear_filter", Tags, Window, false, false, "T16", M2;
    "tag.create", Tags, Window, false, false, "T16", M2;
    "tag.rename", Tags, Window, false, false, "T16", M2;
    "tag.set_parent", Tags, Window, false, false, "T16", M2;
    "tag.set_shortcut", Tags, Window, false, false, "T16", M2;
    "tag.delete", Tags, Window, false, false, "T16", M2;

    "nav.quick_find", Navigate, Window, false, false, "T20b", M1;
    "search.continue", Navigate, Window, false, false, "T20", M2;
    "nav.popover", Navigate, Window, false, false, "T26c", M2;
    "nav.inbox", Navigate, Window, false, false, "T02", M1;
    "nav.today", Navigate, Window, false, false, "T02", M1;
    "nav.upcoming", Navigate, Window, false, false, "T02", M1;
    "nav.anytime", Navigate, Window, false, false, "T02", M1;
    "nav.someday", Navigate, Window, false, false, "T02", M1;
    "nav.logbook", Navigate, Window, false, false, "T02", M1;
    "nav.trash", Navigate, Window, false, false, "T02", M1;
    "nav.tomorrow", Navigate, Window, false, false, "T20b", M1;
    "nav.deadlines", Navigate, Window, false, false, "T20b", M1;
    "nav.repeating", Navigate, Window, false, false, "T20b", M1;
    "nav.all_projects", Navigate, Window, false, false, "T20b", M1;
    "nav.logged_projects", Navigate, Window, false, false, "T20b", M1;
    "nav.notes", Navigate, Window, false, false, "T20b", M1;
    "nav.reveal", Navigate, List, false, true, "T02", M1;
    "nav.enter", Navigate, List, false, true, "T02", M1;
    "nav.back", Navigate, Window, false, false, "T02", M1;
    "nav.sidebar_prev", Navigate, Window, false, false, "T02", M1;
    "nav.sidebar_next", Navigate, Window, false, false, "T02", M1;
    "nav.open_in_new_window", Navigate, List, false, true, "T29", M2;

    "window.new", Window, Window, false, false, "T29", M2;
    "window.print", Window, Window, false, false, "T32", M2;
    "window.toggle_sidebar", Window, Window, false, false, "T26c", M2;
    "window.toggle_toolbar", Window, Window, false, false, "T13", M1;
    "view.toggle_later", Window, Window, false, false, "T26d", M2;
    "app.settings", Window, Window, false, false, "T13", M1;
    "help.shortcuts", Window, Window, false, false, "T13", M1;
];

/// 全部命令，含后续阶段登记的。
pub fn catalog() -> &'static [CommandSpec] {
    CATALOG
}

pub fn find(id: &str) -> Option<&'static CommandSpec> {
    CATALOG.iter().find(|spec| spec.id == id)
}
