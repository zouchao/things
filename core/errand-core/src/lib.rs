//! Errand 核心：领域模型、命令、视图查询。
//! 界面层（Swift / C#）只通过这里导出的命令、查询和变更通知与数据交互。

mod backup;
mod clock;
pub mod commands;
mod containers;
mod copy_as;
mod date;
mod day_clock;
mod domain;
mod error;
mod find;
mod migrations;
pub mod nlp_date;
mod ops;
mod ordering;
mod organize;
mod queries;
pub mod quick_entry;
pub mod reminder;
mod repeat;
mod search;
pub mod seed;
mod store;
mod undo;
mod views;
mod window_state;

pub use backup::{backup_dir_for, SnapshotInfo, SnapshotKind, APP_VERSION, SNAPSHOT_KEEP};
#[doc(hidden)]
pub use backup::{fail_next_restore, RestoreFailpoint};
pub use clock::{Clock, FixedClock, ManualClock};
pub use day_clock::{DayReport, SystemEvent};
pub use domain::{
    AreaRow, ContainerKind, CreateTarget, DayStep, DeletePreview, Expected, ItemInfo, ItemKind,
    ItemRow, ItemStatus, ListKey, ListTarget, LogMode, NewTodo, Nudge, OrderList, ProjectRow,
    Section, SectionKind, Sidebar, ViewKey, ViewResult, When, WhenInput,
};
pub use domain::{
    ChecklistRow, DayPage, HeadingRow, ListPage, ListQuery, PageKey, PasteTarget, Remaining,
    SearchPage, TagRow, TagState,
};
pub use error::{CoreError, ErrorCode};
pub use find::{FindKind, FindQuery, FindSort, FindStart, ReminderRange, StampRange, FIND_LIMIT};
pub use migrations::{SCHEMA_VERSION, SYNCED_TABLES};
pub use organize::checklist_lines_from_paste;
pub use repeat::{
    repeat_dates, Occurrence, RepeatInfo, RepeatKind, RepeatMode, RepeatPreview, RepeatRule,
    RepeatSpec, RepeatState, RescheduleQuestion, RescheduleTo,
};
pub use search::{
    highlight_ranges, normalize_for_search, SearchHit, SearchHitKind, SearchScope, Snippet,
    TextRange, NORMALIZATION_VERSION,
};
pub use undo::{History, UNDO_LIMIT};
pub use window_state::{WindowState, DEVICE_LOCAL_TABLES, FALLBACK_VIEW};

use store::Store;

/// 写命令。每个变体对应一个稳定的命令 ID（见 `Command::id`）。
#[derive(Debug, Clone, PartialEq)]
///
/// 带 `ids` 的命令都是批量命令：整组成功或整组回滚，一次撤销整体回退。
/// 任一 ID 不存在时返回 `not_found`，不留部分结果。
pub enum Command {
    /// 收件箱新建（A0 契约）。
    CreateTodo {
        title: String,
    },
    /// 在指定列表新建，属性取该列表的默认值；可插在选中行下方。
    /// 标题和备注都只有空白时不入库、不占撤销（UX01）。
    Create(NewTodo),
    CreateProject {
        title: String,
        notes: String,
        area: Option<String>,
    },
    CreateArea {
        title: String,
    },
    CreateHeading {
        project: String,
        title: String,
    },
    /// 原地新建分组标题（N4，Things 的 ⇧⌘N / ⌥⇧⌘N）：名字回车时才建，放在 `before` 这个分组前面
    /// （`None` 放在最后），再把 `ids` 移进去；一个命令、一个撤销组。命令 ID 同 `CreateHeading`。
    /// 空名字返回 `invalid_argument`，什么都不写。
    CreateHeadingAt {
        project: String,
        title: String,
        before: Option<String>,
        ids: Vec<String>,
    },
    /// 改标题或备注；`None` 的字段不变。
    Edit {
        id: String,
        title: Option<String>,
        notes: Option<String>,
    },
    Complete {
        ids: Vec<String>,
    },
    Cancel {
        ids: Vec<String>,
    },
    /// 重开：清除关闭与归档字段，重新推导列表。
    Reopen {
        ids: Vec<String>,
    },
    /// ⇧⌘Y：把已关闭未归档的项全部移入日志，重复执行无副作用。
    LogCompleted,
    /// 今天 / 今晚 / 随时（含清除排期）/ 某天 / 具体日期；计划视图拖到某天、某月也用它。
    SetWhen {
        ids: Vec<String>,
        when: WhenInput,
    },
    /// 开始日期 ±1 天 / ±1 周；没有开始日期的从今天算。
    ShiftWhen {
        ids: Vec<String>,
        step: DayStep,
    },
    SetDeadline {
        ids: Vec<String>,
        deadline: String,
    },
    ClearDeadline {
        ids: Vec<String>,
    },
    /// 截止日期 ±1 天 / ±1 周；没有截止日期的从今天算。
    ShiftDeadline {
        ids: Vec<String>,
        step: DayStep,
    },
    /// 移动到收件箱、无项目、领域、项目或分组标题，放在末尾。
    Move {
        ids: Vec<String>,
        to: ListTarget,
    },
    /// 拖拽排序：放在相邻两行 `after` 与 `before` 之间，界面不计算排序值。
    /// 邻居不在列表里或已不相邻时返回 `conflict`（界面的视图已过期）。
    Reorder {
        ids: Vec<String>,
        list: OrderList,
        after: Option<String>,
        before: Option<String>,
    },
    /// 键盘挪一格或挪到两端。
    Nudge {
        ids: Vec<String>,
        list: OrderList,
        direction: Nudge,
    },
    /// 移到垃圾箱，保留原归属。项目连同子树一起不可见。
    Delete {
        ids: Vec<String>,
    },
    /// 从垃圾箱恢复。`to` 为 `None` 时回原归属；原归属已不存在时返回
    /// `restore_target_missing`，界面让用户选择后带上 `to` 重发（UX08）。
    Restore {
        ids: Vec<String>,
        to: Option<ListTarget>,
    },
    /// 设置重复：任务或项目变成模板（不再是普通待办），按规则生成副本（requirements §2.4）。
    SetRepeat {
        id: String,
        spec: RepeatSpec,
    },
    /// 改规则（模板或副本均可指向规则）：只影响未生成的期次，已有副本不变。不能批量。
    EditRepeat {
        id: String,
        spec: RepeatSpec,
    },
    /// 暂停：期间不补生成。
    PauseRepeat {
        ids: Vec<String>,
    },
    /// 恢复：固定日程从未过去的出现日继续；完成后模式（取消后暂停）在 `next`（默认今天）生成下一份。
    ResumeRepeat {
        ids: Vec<String>,
        next: Option<String>,
    },
    /// 停止：模板转普通项，保留已有副本与规则历史。
    StopRepeat {
        ids: Vec<String>,
    },
    /// 创建下一份：落实最近一个尚未生成的期次。
    CreateNextOccurrence {
        id: String,
    },
    /// 跳过单次：写独立例外，这个期次不再生成、不再预测。
    SkipOccurrence {
        id: String,
        date: String,
    },
    /// 提前完成一个期次（勾选计划视图里的预测行）：按期次键取出或建立副本并完成，一个原子命令。
    CompleteOccurrence {
        id: String,
        date: String,
    },
    /// 快速添加、URL scheme、CLI 的新建（C2）：标题里的自然语言日期、`when`、`deadline`、`list`
    /// 都由核心解析，四个入口得到同样的任务字段。任何一项不合法都不写。
    QuickEntry(quick_entry::EntryInput),
    /// Jump Start 输入框（ui-design §5.3）：整段文字是日期，带时间时同时设置提醒。
    JumpStart {
        ids: Vec<String>,
        text: String,
    },
    /// 列表中粘贴多行（T26 前半句）：每行一个任务，归属当前列表；一个命令、一个撤销组。
    CreateTodos {
        text: String,
        target: CreateTarget,
        after: Option<String>,
    },
    /// 新增清单项（T15）：插在 `after` 之后，`None` 放到末尾。多项是粘贴多行，一个撤销组（§5.19）。
    AddChecklist {
        item: String,
        after: Option<String>,
        titles: Vec<String>,
    },
    EditChecklist {
        id: String,
        title: String,
    },
    /// 勾选或取消勾选；不影响主任务的状态。
    ToggleChecklist {
        id: String,
    },
    DeleteChecklist {
        id: String,
    },
    /// 放在相邻两项之间；两个都不传放到末尾。
    ReorderChecklist {
        id: String,
        after: Option<String>,
        before: Option<String>,
    },
    /// 新建标签（T16），最多嵌套一层。
    CreateTag {
        title: String,
        parent: Option<String>,
    },
    RenameTag {
        id: String,
        title: String,
    },
    SetTagParent {
        id: String,
        parent: Option<String>,
    },
    /// 标签快捷键：单个字符，⌃ + 它开关选中项的这个标签。
    SetTagShortcut {
        id: String,
        shortcut: Option<String>,
    },
    /// 删除标签及其子标签，打过的项去掉这些标签。
    DeleteTag {
        id: String,
    },
    /// 多选加减标签（UX09）：只动列出的标签，任一失败整组回滚。
    SetTags {
        ids: Vec<String>,
        add: Vec<String>,
        remove: Vec<String>,
    },
    /// ⌃ + 标签快捷键：全部选中项都有时去掉，否则给全部加上。
    ToggleTag {
        ids: Vec<String>,
        tag: String,
    },
    /// 整组拖动分组标题：只改 `headings.sort_order`（design.md §4.9）。
    ReorderHeading {
        id: String,
        after: Option<String>,
        before: Option<String>,
    },
    RenameHeading {
        id: String,
        title: String,
    },
    /// 归档分组及其任务。还有未关闭的任务时必须带 `remaining`，否则返回 `invalid_argument`。
    ArchiveHeading {
        id: String,
        remaining: Option<Remaining>,
    },
    RestoreHeading {
        id: String,
    },
    /// 转换为项目（保留所属领域），返回新项目 ID。
    ConvertHeading {
        id: String,
    },
    /// 任务转换为项目（N12，Things 的 Convert to Project…）：同一个 ID 原地变成项目，标题、备注、标签、
    /// 日期、提醒、截止日都留着；项目里的任务变成那个项目所在领域里的项目，收件箱里的放到随时。
    /// 清单项按顺序变成项目里的任务，勾过的是已完成的任务。返回这个 ID。
    /// 可以一次几个（N33）：各自变成一个项目，一个撤销组，返回第一个的 ID。
    /// 有一个是重复模板、副本、重复项目里的任务、已关闭或回收的任务时返回 `invalid_argument`，一个都不转。
    ConvertTodo {
        ids: Vec<String>,
    },
    /// 新建一条注（N31，Things 列表里的注）：目标和 `after` 同新建任务。注有标题、正文、When、标签和
    /// 所属列表，没有完成状态、截止日、提醒、重复和清单，从不算作任务。
    CreateNote(NewTodo),
    /// 任务转换为注（N31，Things 的 Convert to Note）：同一个 ID 留在原位，标题、备注、标签、When 都在；
    /// 截止日、提醒去掉，清单接在备注后面（`- [ ]` / `- [x]`）。项目、重复的、已关闭、回收的返回
    /// `invalid_argument`，整组不改。
    ConvertToNote {
        ids: Vec<String>,
    },
    /// 注变回未完成的任务（N31），留在原位；正文不拆回清单。
    ConvertToTodo {
        ids: Vec<String>,
    },
    /// 完成或取消，带上项目剩余子项的处理（requirements.md §2.3 末尾）：先用
    /// `Core::open_children` 查数量，有剩余时必须带 `remaining`。命令 ID 同 `Complete` / `Cancel`。
    Close {
        ids: Vec<String>,
        status: ItemStatus,
        remaining: Option<Remaining>,
    },
    /// 清空垃圾箱：永久删除（墓碑）。界面先用 `empty_trash_preview` 确认。
    EmptyTrash,
    /// 撤销最近一组用户修改。
    Undo,
    /// 重做最近一次撤销。
    Redo,
    /// 提醒（T17、ui-design §5.8）：批量设置 `HH:MM`。没有 When 日期的项同时安排到今天（同一撤销组），
    /// 已有日期和今晚不变。模板的提醒随重复规则（`repeat.edit`），这里拒绝。
    SetReminder {
        ids: Vec<String>,
        time: String,
    },
    /// 去掉提醒，When 不变。
    ClearReminder {
        ids: Vec<String>,
    },
    /// 按期次键落实副本但不完成（点击预测期次的通知，design.md §4.6），返回副本 ID。
    /// 期次已落实或已跳过时返回 `invalid_argument`，同一期次只有一份。
    MaterialiseOccurrence {
        id: String,
        date: String,
    },
    /// 「更新规则」（N27，Things 3.23 的 Update Rule）：选中的那一期（预测行 `模板@期次` 或模板）挪到新的日子，
    /// 以后的跟着走，之前的留在原来的日子；提前天数不变，截止日跟着走。选中的其他项照常改日期，一个撤销组。
    /// `reschedule_question` 为空时没有规则可改，返回 `invalid_argument`。
    /// 「只改这一次」是日期命令（`when.*`）本身：先落实那一期的副本再改期。
    RescheduleRule {
        ids: Vec<String>,
        to: RescheduleTo,
    },
    /// 在标签编辑器里输入新名字回车（G2）：新建标签并加到这些项上，一个命令、一个撤销组。
    /// 命令 ID 同 `CreateTag`。任一 ID 不存在时整组不写。
    CreateTagOn {
        title: String,
        ids: Vec<String>,
    },
    /// 移动弹窗里没有匹配时的「新建项目“…”」（I2，Things）：新建不属于领域的项目，把这些项移进去，
    /// 一个命令、一个撤销组。命令 ID 同 `CreateProject`。任一 ID 不存在或不能移入项目时整组不写。
    CreateProjectWith {
        title: String,
        ids: Vec<String>,
    },
    /// 分组标题 ··· 菜单的「移动」（I2，Things）：分组连同它的任务移到另一个项目的末尾，一个撤销组。
    /// 返回分组在新项目里的 ID（分组和项目是复合外键，换项目即换一行）。移回自己的项目什么都不改。
    MoveHeading {
        id: String,
        project: String,
    },
    /// 领域改名（L2）：去掉首尾空白，空标题返回 `invalid_argument`。
    RenameArea {
        id: String,
        title: String,
    },
    /// 删除领域（L2）：它的项目（连同子项）和直接的任务进垃圾箱，领域本身不再显示。一次撤销全部回来。
    /// 界面先用 `delete_preview(&[领域 ID])` 说明数量。从垃圾箱恢复时原归属不在，走 UX08 选新归属。
    DeleteArea {
        id: String,
    },
    /// 侧边栏里拖动领域（N6，article 2803582：拖动领域时它的项目跟着走）：放在相邻两个领域之间，
    /// 两个都不传放到最后。只改领域的 `sort_order`。
    ReorderArea {
        id: String,
        after: Option<String>,
        before: Option<String>,
    },
    /// 侧边栏里拖动项目（N6）：在 `area`（`None` 是不属于领域的那一组）的侧边栏项目里排序；
    /// 和项目现在的领域不同时先移进去，一个命令、一个撤销组。邻居不在这一组或不相邻返回冲突。
    ReorderProject {
        id: String,
        area: Option<String>,
        after: Option<String>,
        before: Option<String>,
    },
    /// 复制项目（L2，Things 的 More → Duplicate Project，模板就靠它）：分组、未关闭的任务、清单（勾选清空）、
    /// 备注、标签都复制，日期照旧。返回副本 ID。重复项目、回收的项目、不是项目返回 `invalid_argument`。
    DuplicateProject {
        id: String,
    },
    /// ⌘D（L2）：每一项复制一份放在它下面（同样带清单、备注、标签和日期），项目行等于复制项目。
    /// 分组标题（N43）复制一份放在它下面，组里未关闭的任务跟着复制。
    /// 返回第一份副本的 ID；重复模板返回 `invalid_argument`。
    Duplicate {
        ids: Vec<String>,
    },
    /// 彻底删除这几项（N43，Things 的 Delete Items › Delete Immediately）：和 `EmptyTrash` 一样打墓碑，
    /// 但只动列出的项。项目连同它的子项、分组标题连同组里的项一起删；领域忽略（Things 一样）。
    /// 一个撤销组，和 `EmptyTrash` 相同。任一 ID 不存在返回 `not_found`，整组不写。
    DeleteForever {
        ids: Vec<String>,
    },
    /// 改完成（或取消）的时间（N43，Things 的 Edit Items › Completion Date）：只改已关闭项的时间戳，
    /// 未关闭的项返回 `invalid_argument`（要完成用 `Close`）。`day` 是 `at` 对应的本地日历日——
    /// 时区只有平台层知道，核心照存；日志按关闭日分组，所以这一项会挪到新的那一组。
    /// `logged_at`（是否已入日志）不变。
    SetCompletionDate {
        ids: Vec<String>,
        at: i64,
        day: String,
    },
    /// 改创建时间（N43，Things 的 Edit Items › Creation Date）：只改 `created_at`，不影响任何分组。
    SetCreationDate {
        ids: Vec<String>,
        at: i64,
    },
}

impl Command {
    /// 稳定命令 ID：菜单、快捷键、撤销标签和契约样例都引用它，发布后不得改名。
    pub fn id(&self) -> &'static str {
        match self {
            Command::CreateTodo { .. } | Command::Create(_) => "todo.create",
            Command::CreateProject { .. } => "project.create",
            Command::CreateArea { .. } => "area.create",
            Command::CreateHeading { .. } | Command::CreateHeadingAt { .. } => "heading.create",
            Command::Edit { .. } => "todo.save_close",
            Command::Complete { .. } => "todo.complete",
            Command::Cancel { .. } => "todo.cancel",
            Command::Reopen { .. } => "todo.reopen",
            Command::LogCompleted => "todo.log_completed",
            Command::SetWhen { when, .. } => match when {
                WhenInput::Today => "when.today",
                WhenInput::Evening => "when.evening",
                WhenInput::Anytime => "when.anytime",
                WhenInput::Someday => "when.someday",
                WhenInput::On(_) => "when.set",
            },
            Command::ShiftWhen { step, .. } => match step {
                DayStep::NextDay => "when.next_day",
                DayStep::PrevDay => "when.prev_day",
                DayStep::NextWeek => "when.next_week",
                DayStep::PrevWeek => "when.prev_week",
            },
            Command::SetDeadline { .. } => "deadline.set",
            Command::ClearDeadline { .. } => "deadline.clear",
            Command::ShiftDeadline { step, .. } => match step {
                DayStep::NextDay => "deadline.next_day",
                DayStep::PrevDay => "deadline.prev_day",
                DayStep::NextWeek => "deadline.next_week",
                DayStep::PrevWeek => "deadline.prev_week",
            },
            Command::Move { .. } => "todo.move",
            Command::Reorder { .. } => "todo.reorder",
            Command::Nudge { direction, .. } => match direction {
                Nudge::Up => "todo.move_up",
                Nudge::Down => "todo.move_down",
                Nudge::Top => "todo.move_top",
                Nudge::Bottom => "todo.move_bottom",
            },
            Command::Delete { .. } => "todo.delete",
            Command::Restore { .. } => "todo.restore",
            Command::SetRepeat { .. } => "repeat.set",
            Command::EditRepeat { .. } => "repeat.edit",
            Command::PauseRepeat { .. } => "repeat.pause",
            Command::ResumeRepeat { .. } => "repeat.resume",
            Command::StopRepeat { .. } => "repeat.stop",
            Command::CreateNextOccurrence { .. } => "repeat.create_next",
            Command::SkipOccurrence { .. } => "repeat.skip",
            Command::CompleteOccurrence { .. } => "repeat.complete_occurrence",
            Command::QuickEntry(_) => "todo.create",
            Command::JumpStart { .. } => "when.jump_start",
            Command::CreateTodos { .. } => "edit.paste",
            Command::AddChecklist { .. } => "checklist.add",
            Command::EditChecklist { .. } => "checklist.edit",
            Command::ToggleChecklist { .. } => "checklist.toggle",
            Command::DeleteChecklist { .. } => "checklist.delete",
            Command::ReorderChecklist { .. } => "checklist.reorder",
            Command::CreateTag { .. } => "tag.create",
            Command::RenameTag { .. } => "tag.rename",
            Command::SetTagParent { .. } => "tag.set_parent",
            Command::SetTagShortcut { .. } => "tag.set_shortcut",
            Command::DeleteTag { .. } => "tag.delete",
            Command::SetTags { .. } => "tags.edit",
            Command::ToggleTag { .. } => "tags.toggle",
            Command::ReorderHeading { .. } => "heading.reorder",
            Command::RenameHeading { .. } => "heading.rename",
            Command::ArchiveHeading { .. } => "heading.archive",
            Command::RestoreHeading { .. } => "heading.restore",
            Command::ConvertHeading { .. } => "heading.convert",
            Command::ConvertTodo { .. } => "todo.convert",
            Command::CreateNote(_) => "note.create",
            Command::ConvertToNote { .. } => "todo.convert_to_note",
            Command::ConvertToTodo { .. } => "note.convert_to_todo",
            Command::Close { status, .. } => match status {
                ItemStatus::Canceled => "todo.cancel",
                _ => "todo.complete",
            },
            Command::EmptyTrash => "trash.empty",
            Command::Undo => "edit.undo",
            Command::Redo => "edit.redo",
            Command::SetReminder { .. } => "reminder.set",
            Command::ClearReminder { .. } => "reminder.clear",
            Command::MaterialiseOccurrence { .. } => "repeat.materialise",
            Command::RescheduleRule { .. } => "repeat.reschedule",
            Command::CreateTagOn { .. } => "tag.create",
            Command::CreateProjectWith { .. } => "project.create",
            Command::MoveHeading { .. } => "heading.move",
            Command::RenameArea { .. } => "area.rename",
            Command::DeleteArea { .. } => "area.delete",
            Command::ReorderArea { .. } => "area.reorder",
            Command::ReorderProject { .. } => "project.reorder",
            Command::DuplicateProject { .. } => "project.duplicate",
            Command::Duplicate { .. } => "todo.duplicate",
            Command::DeleteForever { .. } => "todo.delete_forever",
            Command::SetCompletionDate { .. } => "todo.set_completion_date",
            Command::SetCreationDate { .. } => "todo.set_creation_date",
        }
    }
}

/// 业务状态（A0 契约）：取消按已关闭报告为 `Completed`；区分取消用 `ItemRow.status`。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Open,
    Completed,
}

/// 提交成功后发出的变更：界面层据此刷新受影响的视图。
#[derive(Debug, Clone, PartialEq, Default)]
pub struct ChangeSet {
    pub revision: u64,
    pub ids: Vec<String>,
    /// 成员、顺序或分组可能变化的系统视图，按 `View::ALL` 的顺序；界面只需重查这些。
    pub views: Vec<View>,
    /// 同上，领域、项目、分组标题列表。
    pub lists: Vec<ListKey>,
}

impl ChangeSet {
    /// 除了 `views`/`lists`，界面还要顺带刷新的派生列表（N59：规则从 Swift 绑定搬进核心）。
    /// 按内容推导，所以提交、撤销/重做、恢复、导入、跨日几条通知路径一样生效。
    pub fn derived(&self) -> Vec<DerivedView> {
        views::derived(&self.views, &self.lists)
    }
}

/// 命令执行结果。
#[derive(Debug, Clone, PartialEq)]
pub struct Outcome {
    created: Option<String>,
    unchanged: bool,
    change: ChangeSet,
}

impl Outcome {
    /// 创建类命令返回新对象的 ID。
    pub fn created_id(&self) -> Option<String> {
        self.created.clone()
    }

    pub fn change(&self) -> &ChangeSet {
        &self.change
    }

    /// 命令没有改动任何东西：没有提交、没有进撤销栈、没有通知。
    pub fn unchanged(&self) -> bool {
        self.unchanged
    }
}

/// 系统视图。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum View {
    Inbox,
    Today,
    Upcoming,
    Anytime,
    Someday,
    Logbook,
    Trash,
}

impl View {
    /// 侧边栏顺序（⌘1…⌘7）。
    pub const ALL: [View; 7] = [
        View::Inbox,
        View::Today,
        View::Upcoming,
        View::Anytime,
        View::Someday,
        View::Logbook,
        View::Trash,
    ];

    /// 稳定视图名，用于契约样例与界面层的视图键。
    pub fn as_str(&self) -> &'static str {
        match self {
            View::Inbox => "inbox",
            View::Today => "today",
            View::Upcoming => "upcoming",
            View::Anytime => "anytime",
            View::Someday => "someday",
            View::Logbook => "logbook",
            View::Trash => "trash",
        }
    }

    pub fn parse(name: &str) -> Option<View> {
        View::ALL.into_iter().find(|v| v.as_str() == name)
    }
}

/// 派生视图（K3）：「重复」「明天」「所有项目」没有自己的系统视图键，界面靠通知里的
/// 视图与容器列表推出来（规则见 `views::derived`）。不是 `View` 的变体：核心不按它们查询成员，
/// 侧边栏顺序、`View::ALL`、契约样例都不变。顺序固定：重复 → 明天 → 所有项目。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum DerivedView {
    Repeating,
    Tomorrow,
    AllProjects,
}

impl DerivedView {
    /// 特殊列表键，与 `views::is_special_list` 认的字符串一致。
    pub fn as_str(&self) -> &'static str {
        match self {
            DerivedView::Repeating => "repeating",
            DerivedView::Tomorrow => "tomorrow",
            DerivedView::AllProjects => "all_projects",
        }
    }
}

/// 视图中的一行。
#[derive(Debug, Clone, PartialEq)]
pub struct TodoRow {
    pub id: String,
    pub title: String,
    pub status: Status,
    /// 关闭时的本地日期；未关闭为 `None`。
    pub closed_day: Option<String>,
}

/// 批量导入的一个项目。
#[derive(Debug, Clone, PartialEq)]
pub struct ImportProject {
    pub title: String,
    pub notes: String,
}

/// 批量导入的一个任务；`project` 是同批 `projects` 的下标，`None` 进收件箱。
#[derive(Debug, Clone, PartialEq)]
pub struct ImportTodo {
    pub title: String,
    pub notes: String,
    pub checklist: Vec<String>,
    pub project: Option<usize>,
}

/// 一次事务写入的一批数据：基准种子与将来的导入共用。
#[derive(Debug, Clone, PartialEq, Default)]
pub struct ImportBatch {
    pub projects: Vec<ImportProject>,
    pub todos: Vec<ImportTodo>,
}

/// 变更订阅者：每次提交成功后调用一次，失败的命令不调用。
pub type Listener = Box<dyn Fn(&ChangeSet) + Send>;

pub struct Core {
    store: Store,
    clock: Box<dyn Clock>,
    listeners: std::sync::Mutex<Vec<Listener>>,
}

impl Core {
    pub fn open_in_memory(clock: impl Clock + 'static) -> Result<Self, CoreError> {
        Ok(Self {
            store: Store::open_in_memory()?,
            clock: Box::new(clock),
            listeners: Default::default(),
        })
    }

    /// 打开（或新建）磁盘库：WAL、外键、有限 busy_timeout。
    pub fn open(path: &std::path::Path, clock: impl Clock + 'static) -> Result<Self, CoreError> {
        Ok(Self {
            store: Store::open(path)?,
            clock: Box::new(clock),
            listeners: Default::default(),
        })
    }

    /// 只读打开一个已经存在的库（N42）：查询照常，写命令返回存储错误。不迁移、不新建、不改文件。
    /// 桌面小组件的扩展进程用它读共享容器里的副本；库的结构不是这个版本正好认得的时报错。
    pub fn open_read_only(
        path: &std::path::Path,
        clock: impl Clock + 'static,
    ) -> Result<Self, CoreError> {
        Ok(Self {
            store: Store::open_read_only(path)?,
            clock: Box::new(clock),
            listeners: Default::default(),
        })
    }

    /// 把当前库完整地写一份到 `to`（N42：小组件的共享容器）。原库照常读写，副本是写下这一刻的样子。
    pub fn write_copy(&self, to: &std::path::Path) -> Result<(), CoreError> {
        backup::write_copy(self.store.conn(), to)
    }

    /// 这次打开时，原来的库因结构和这个版本不兼容（正式版之前的旧库）被移到了哪里；
    /// 原位置已经是一个新的空库。平台层据此记日志或提示用户，旧文件不删。
    pub fn set_aside_library(&self) -> Option<&std::path::Path> {
        self.store.set_aside()
    }

    pub fn subscribe(&self, listener: Listener) {
        self.listeners
            .lock()
            .expect("listeners lock")
            .push(listener);
    }

    /// 执行命令；提交成功后通知订阅者。没有任何改动的命令（例如重复完成、⇧⌘Y 没有待归档项、
    /// 空白新建）返回当前 revision 和空的变更，不进撤销栈、不通知。
    pub fn execute(&self, command: Command) -> Result<Outcome, CoreError> {
        self.execute_expecting(command, &[])
    }

    /// 带期望对象版本执行（design.md §2.1）：任一对象的当前版本与 `expected` 不符时返回
    /// `conflict`，不写入；界面重查后显示最新值，保留用户未保存的输入。
    pub fn execute_expecting(
        &self,
        command: Command,
        expected: &[Expected],
    ) -> Result<Outcome, CoreError> {
        let outcome = self.apply(command, expected)?;
        if !outcome.unchanged {
            self.notify(&outcome.change);
        }
        Ok(outcome)
    }

    fn today(&self) -> Result<date::Day, CoreError> {
        views::parse_day(&self.clock.today())
    }

    fn apply(&self, command: Command, expected: &[Expected]) -> Result<Outcome, CoreError> {
        let today = self.today()?;
        let tx = self.store.write_tx()?;
        let applied = match command {
            Command::Undo | Command::Redo => {
                let direction = if command == Command::Undo {
                    undo::Direction::Undo
                } else {
                    undo::Direction::Redo
                };
                self.store.undo_step(&tx, direction, today)?
            }
            _ => {
                let log_mode = store::log_mode(&tx)?;
                ops::run(&tx, &command, expected, today, log_mode)?
            }
        };
        let Some(revision) = applied.revision else {
            drop(tx);
            return Ok(Outcome {
                created: None,
                unchanged: true,
                change: ChangeSet {
                    revision: self.store.revision()?,
                    ..ChangeSet::default()
                },
            });
        };
        tx.commit()?;
        Ok(Outcome {
            created: applied.created,
            unchanged: false,
            change: ChangeSet {
                revision,
                ids: applied.ids,
                views: applied.views,
                lists: applied.lists,
            },
        })
    }

    /// 查询一个系统视图或领域、项目、分组标题列表：分组与行都由核心算好。
    pub fn view(&self, key: &ViewKey) -> Result<ViewResult, CoreError> {
        views::query(self.store.conn(), key, self.today()?)
    }

    /// 一行的当前值（含版本号）；已永久删除的返回 `not_found`。
    pub fn item(&self, id: &str) -> Result<ItemRow, CoreError> {
        let item = views::load_one(self.store.conn(), id, self.today()?)?;
        if item.deleted() {
            return Err(CoreError::NotFound { id: id.to_owned() });
        }
        Ok(item.row)
    }

    /// 一行的当前值，计划里的预测行（`模板ID@期次`）也算：预测行没有对应的任务，核心用模板的内容
    /// 加这一期的出现日、截止日、提醒合成，和计划视图同一套数学。非预测 ID 与 `item()` 相同；
    /// 合成不出来（模板不存在、没有规则）照 `item()` 报 `not_found`。
    pub fn item_or_forecast(&self, id: &str) -> Result<ItemRow, CoreError> {
        let today = self.today()?;
        match repeat::forecast_row(self.store.conn(), id, today)? {
            Some(row) => Ok(row),
            None => self.item(id),
        }
    }

    /// 模板下一期的出现日（「重复」列表行首的日期块）：暂停、等待中、停止、没有下一期为 `None`。
    /// 只读一条规则；不存在的项返回 `not_found`。
    pub fn next_appear(&self, id: &str) -> Result<Option<String>, CoreError> {
        repeat::next_appear(self.store.conn(), id, self.today()?)
    }

    /// 显示简介（N26）：一项的创建、修改、关闭、归档、回收时间，只读；已永久删除的返回 `not_found`。
    pub fn item_info(&self, id: &str) -> Result<ItemInfo, CoreError> {
        views::item_info(self.store.conn(), id)
    }

    /// 拷贝为 JSON（N30，Things 3.26 的 Edit › Copy As › JSON）：Things URL scheme `json` 命令的格式，
    /// 一个数组，按给的顺序。`ids` 可以有计划里的预测行（`模板ID@期次`）。只读；不存在的返回 `not_found`。
    pub fn copy_as_json(&self, ids: &[String]) -> Result<String, CoreError> {
        copy_as::json(self.store.conn(), ids, self.today()?)
    }

    /// 拷贝为纯文本（N30，Copy As › Plain Text）：每项一段，中间空一行。`deadline_label` 是截止日前面的文字
    /// （「截止日期：」），核心不含界面文字。
    pub fn copy_as_text(&self, ids: &[String], deadline_label: &str) -> Result<String, CoreError> {
        copy_as::text(self.store.conn(), ids, deadline_label, self.today()?)
    }

    /// 测试钩子：把一行标成永久删除的墓碑（「清空垃圾箱」属于 C3）。
    #[doc(hidden)]
    pub fn debug_tombstone(&self, id: &str) -> Result<(), CoreError> {
        self.store.conn().execute(
            "UPDATE items SET deleted_at = ?2, version = version + 1, updated_at = ?2 WHERE id = ?1",
            (id, store::now_ms()),
        )?;
        Ok(())
    }

    /// 一个模板或副本的重复规则；普通项返回 `not_found`。
    pub fn repeat_rule(&self, id: &str) -> Result<RepeatRule, CoreError> {
        repeat::rule_for(self.store.conn(), id, self.today()?)
    }

    /// 一条规则已生成的全部副本（含已关闭、垃圾箱里的），按期次。
    pub fn repeat_copies(&self, rule_id: &str) -> Result<Vec<ItemRow>, CoreError> {
        repeat::copies(self.store.conn(), rule_id, self.today()?)
    }

    /// 「重复任务」列表：未回收的模板。
    pub fn repeat_templates(&self) -> Result<Vec<ItemRow>, CoreError> {
        repeat::templates(self.store.conn(), self.today()?)
    }

    /// 「重复」列表（Quick Find 的 repeating，I4）：模板按领域、项目分组，组内按下一次出现日，
    /// 暂停和等待中的在最后的 `SectionKind::Paused` 组。行的 `repeat.next_appear` 是下一次出现日。
    pub fn repeating_list(&self) -> Result<ViewResult, CoreError> {
        Ok(ViewResult {
            sections: repeat::repeating_list(self.store.conn(), self.today()?)?,
        })
    }

    /// 「有截止日期」（N17，Quick Find 的 Deadlines）：见 `views::deadlines`。标签筛选走 `list_page`
    /// 的 `PageKey::Deadlines`。
    pub fn deadlines(&self) -> Result<ViewResult, CoreError> {
        Ok(ViewResult {
            sections: views::deadlines(self.store.conn(), self.today()?)?,
        })
    }

    /// 「所有项目」（K3，Quick Find 的 All Projects / Logged Projects）：见 `views::all_projects`。
    pub fn all_projects(&self) -> Result<ViewResult, CoreError> {
        Ok(ViewResult {
            sections: views::all_projects(self.store.conn(), self.today()?)?,
        })
    }

    /// RepeatPicker 的实时预览（T14）：固定日程接下来最多 4 次的出现日与截止日；
    /// 完成后模式一次：假设今天完成，下一份的日期。规则不合法返回 `invalid_argument`。
    pub fn repeat_preview(&self, spec: &RepeatSpec) -> Result<Vec<RepeatPreview>, CoreError> {
        repeat::preview(spec, self.today()?)
    }

    /// 改日期之前：要不要问「只改这一次 / 更新规则」（N27，Things 3.23）。`None` 直接发日期命令。
    pub fn reschedule_question(
        &self,
        ids: &[String],
        to: &RescheduleTo,
    ) -> Result<Option<RescheduleQuestion>, CoreError> {
        let ctx = ops::Ctx::new(self.store.conn(), "repeat.reschedule", self.today()?);
        repeat::question(&ctx, ids, to)
    }

    /// 提醒排期（C4）：出现日在 `[from, to]` 内、尚未落实也未跳过的期次。已生成的副本是普通任务。
    pub fn occurrences_between(&self, from: &str, to: &str) -> Result<Vec<Occurrence>, CoreError> {
        repeat::occurrences(
            self.store.conn(),
            views::parse_day(from)?,
            views::parse_day(to)?,
        )
    }

    /// 提醒对账（design.md §4.6）：`now` 是本地墙钟 `YYYY-MM-DDTHH:MM`，`capacity` 是平台实测的
    /// 预约容量，`pending` 是系统里当前待触发的预约。返回要新增、取消、更新的预约，以及已覆盖、
    /// 未覆盖和错过的汇总。只读业务数据；记下这次对账的时刻供下次判断错过，不进撤销栈、不发通知。
    pub fn plan_reminders(
        &self,
        now: &str,
        zone: &reminder::TimeZoneRules,
        capacity: usize,
        pending: &[reminder::PendingReminder],
    ) -> Result<reminder::ReminderPlan, CoreError> {
        reminder::plan(self.store.conn(), now, zone, capacity, pending)
    }

    /// 外部入口（design.md §9.1）。`add`、`rename-area`、`delete-area`（L2）、`reorder-area`、`reorder-project`（N6）、`convert-todo`（N12）需要先打开「允许外部添加」，否则返回
    /// `external_add_disabled`、不写入；`show` 只读，校验目标存在后交给界面层定位。
    pub fn open_url(&self, url: &str) -> Result<quick_entry::UrlOutcome, CoreError> {
        use quick_entry::{UrlOutcome, UrlRequest};
        match quick_entry::parse_url(url)? {
            UrlRequest::Add(input) => {
                if !self.external_add_allowed()? {
                    return Err(CoreError::ExternalAddDisabled);
                }
                let outcome = self.execute(Command::QuickEntry(input))?;
                let id = outcome.created_id().ok_or_else(|| CoreError::Invalid {
                    reason: "add needs a non-empty title".into(),
                })?;
                Ok(UrlOutcome::Created { id })
            }
            UrlRequest::RenameArea { area, title } => {
                if !self.external_add_allowed()? {
                    return Err(CoreError::ExternalAddDisabled);
                }
                let id = quick_entry::resolve_area(self.store.conn(), &area)?;
                self.execute(Command::RenameArea {
                    id: id.clone(),
                    title,
                })?;
                Ok(UrlOutcome::Changed { id })
            }
            UrlRequest::DeleteArea { area } => {
                if !self.external_add_allowed()? {
                    return Err(CoreError::ExternalAddDisabled);
                }
                let id = quick_entry::resolve_area(self.store.conn(), &area)?;
                self.execute(Command::DeleteArea { id: id.clone() })?;
                Ok(UrlOutcome::Changed { id })
            }
            UrlRequest::ReorderArea {
                area,
                after,
                before,
            } => {
                if !self.external_add_allowed()? {
                    return Err(CoreError::ExternalAddDisabled);
                }
                let conn = self.store.conn();
                let id = quick_entry::resolve_area(conn, &area)?;
                let resolve =
                    |a: Option<String>| a.map(|a| quick_entry::resolve_area(conn, &a)).transpose();
                self.execute(Command::ReorderArea {
                    id: id.clone(),
                    after: resolve(after)?,
                    before: resolve(before)?,
                })?;
                Ok(UrlOutcome::Changed { id })
            }
            UrlRequest::ReorderProject {
                project,
                area,
                after,
                before,
            } => {
                if !self.external_add_allowed()? {
                    return Err(CoreError::ExternalAddDisabled);
                }
                let conn = self.store.conn();
                let id = quick_entry::resolve_project(conn, &project)?;
                let area = match area {
                    None => self.item(&id)?.area_id,
                    Some(a) if a.trim().is_empty() => None,
                    Some(a) => Some(quick_entry::resolve_area(conn, &a)?),
                };
                let resolve = |p: Option<String>| {
                    p.map(|p| quick_entry::resolve_project(conn, &p))
                        .transpose()
                };
                self.execute(Command::ReorderProject {
                    id: id.clone(),
                    area,
                    after: resolve(after)?,
                    before: resolve(before)?,
                })?;
                Ok(UrlOutcome::Changed { id })
            }
            UrlRequest::ConvertTodo { id } => {
                if !self.external_add_allowed()? {
                    return Err(CoreError::ExternalAddDisabled);
                }
                let id = id.trim().to_owned();
                self.execute(Command::ConvertTodo {
                    ids: vec![id.clone()],
                })?;
                Ok(UrlOutcome::Changed { id })
            }
            UrlRequest::Windows => Ok(UrlOutcome::Windows {
                layout: self.window_layout()?,
            }),
            UrlRequest::ShowItem(id) => match self.list_view(&id)? {
                Some(view) => Ok(UrlOutcome::ShowView { view }),
                None => {
                    self.item(&id)?;
                    Ok(UrlOutcome::ShowItem { id })
                }
            },
            UrlRequest::Copy { .. } => Err(CoreError::Invalid {
                reason: "copy only answers the `errand` command line".into(),
            }),
            UrlRequest::ShowItems(ids) => {
                // 只读：每一项都要存在（和单项的 show?id= 一样），然后交给界面层开特殊列表。
                for id in &ids {
                    self.item(id)?;
                }
                Ok(UrlOutcome::ShowView {
                    view: format!("items:{}", ids.join(",")),
                })
            }
            UrlRequest::ShowView(view) => match quick_entry::built_in_list(&view, self.today()?)? {
                Some(view) => Ok(UrlOutcome::ShowView { view }),
                None => Err(CoreError::Invalid {
                    reason: format!("unknown view `{view}`"),
                }),
            },
        }
    }

    /// 经 socket 来的请求（`errand` 命令行）：同 `open_url`，另外答得了 `copy`（N37）。`deadline_label`
    /// 是纯文本里截止日期前面的字，同 `copy_as_text`。
    pub fn answer_url(
        &self,
        url: &str,
        deadline_label: &str,
    ) -> Result<quick_entry::UrlOutcome, CoreError> {
        use quick_entry::{CopyFormat, UrlRequest};
        let UrlRequest::Copy { format, id } = quick_entry::parse_url(url)? else {
            return self.open_url(url);
        };
        let view = self.list_view(&id)?;
        let text = if format == CopyFormat::Link {
            match view {
                Some(view) => quick_entry::list_link(&view),
                None => copy_as::link(self.store.conn(), &id, self.today()?)?,
            }
        } else {
            let ids = match view {
                Some(view) => self.ids_in(&view)?,
                None => vec![id],
            };
            match format {
                CopyFormat::Json => self.copy_as_json(&ids)?,
                _ => self.copy_as_text(&ids, deadline_label)?,
            }
        };
        Ok(quick_entry::UrlOutcome::Text { text })
    }

    /// `show?id=` 里的内置列表、领域、标签（N30）给视图键，其余（任务、项目，或不存在）是 `None`。
    fn list_view(&self, id: &str) -> Result<Option<String>, CoreError> {
        if let Some(view) = quick_entry::built_in_list(id, self.today()?)? {
            return Ok(Some(view));
        }
        let kind = quick_entry::area_or_tag(self.store.conn(), id)?;
        Ok(kind.map(|kind| format!("{kind}:{id}")))
    }

    /// 一个列表（`list_view` 给的视图键）里的每一项，按界面上的顺序；「隐藏以后的项」打开时和界面一样不含它们。
    fn ids_in(&self, view: &str) -> Result<Vec<String>, CoreError> {
        let sections = match view {
            "repeating" => self.repeating_list()?.sections,
            "all_projects" => self.all_projects()?.sections,
            "logged_projects" => {
                let mut sections = self.all_projects()?.sections;
                sections.retain(|s| s.kind == SectionKind::Logged);
                sections
            }
            _ => {
                let key = match view.split_once(':') {
                    Some(("items", ids)) => {
                        PageKey::Items(ids.split(',').map(str::to_owned).collect())
                    }
                    Some(("area", id)) => PageKey::View(ViewKey::List(ListKey::Area(id.into()))),
                    Some(("tag", id)) => PageKey::Tag(id.into()),
                    Some((_, day)) => PageKey::On(day.into()),
                    None => match (view, View::parse(view)) {
                        (_, Some(view)) => PageKey::View(ViewKey::System(view)),
                        ("tomorrow", _) => PageKey::Tomorrow,
                        ("deadlines", _) => PageKey::Deadlines,
                        ("notes", _) => PageKey::Notes,
                        _ => {
                            return Err(CoreError::Invalid {
                                reason: format!("`{view}` cannot be copied"),
                            })
                        }
                    },
                };
                let hide_later = self.hide_later()?;
                self.list_page(&ListQuery {
                    key,
                    tags: Vec::new(),
                    hide_later,
                })?
                .sections
            }
        };
        Ok(sections
            .into_iter()
            .flat_map(|s| s.rows)
            .map(|r| r.id)
            .collect())
    }

    /// 「允许外部添加」（设置 → 集成），默认关闭，防止网页任意注入任务。不进撤销栈、不发通知。
    pub fn set_external_add_allowed(&self, allowed: bool) -> Result<(), CoreError> {
        self.store
            .set_setting("external_add", if allowed { "on" } else { "off" })
    }

    pub fn external_add_allowed(&self) -> Result<bool, CoreError> {
        Ok(store::setting(self.store.conn(), "external_add")?.as_deref() == Some("on"))
    }

    /// 新库的默认标签，每个库只建一次；用户删掉以后不再出现（G2）。`titles` 是界面语言的名字。
    /// 不进撤销栈、不发变更通知（应用在打开库后、显示界面前调用）。返回新建的标签 ID。
    pub fn seed_default_tags(&self, titles: &[String]) -> Result<Vec<String>, CoreError> {
        self.store.seed_default_tags(titles)
    }

    /// 按核心时钟的今天解析一段输入：快速添加和 Jump Start 边输入边预览。
    pub fn parse_date(
        &self,
        text: &str,
        ignored: &[String],
    ) -> Result<nlp_date::DateParse, CoreError> {
        nlp_date::parse_ignoring(text, &self.clock.today(), ignored)
    }

    /// When / 截止日输入框的候选（I3），按核心时钟的今天和现在的时刻（K2：只有时间时今天过了就不给今天）。
    /// `day_first`：区域设置里日在月前。
    pub fn parse_date_candidates(
        &self,
        text: &str,
        mode: nlp_date::CandidateMode,
        day_first: bool,
    ) -> Result<Vec<nlp_date::DateCandidate>, CoreError> {
        let today = self.clock.today();
        match self.clock.now() {
            Some(now) => nlp_date::candidates_at(text, &today, &now, mode, day_first),
            None => nlp_date::candidates(text, &today, mode, day_first),
        }
    }

    /// 快速查找里输入的整段文字是不是一个日期（N34），是的话打开哪个视图；规则见 `nlp_date::typed_day`。
    pub fn day_page(&self, text: &str, day_first: bool) -> Result<Option<DayPage>, CoreError> {
        let today = self.today()?;
        let day = nlp_date::typed_day(text, &today.to_string(), day_first)?;
        Ok(day.and_then(|day| {
            views::day_view(day, today).map(|view| DayPage {
                day: day.to_string(),
                view,
            })
        }))
    }

    /// 侧边栏：各系统视图的未完成任务数、领域、可见项目与进度。
    pub fn sidebar(&self) -> Result<Sidebar, CoreError> {
        views::sidebar(self.store.conn(), self.today()?)
    }

    /// 删除前的影响说明（UX07）：只读，界面据此确认；取消就不发 `Delete`。
    pub fn delete_preview(&self, ids: &[String]) -> Result<DeletePreview, CoreError> {
        queries::delete_preview(self.store.conn(), ids, self.today()?)
    }

    /// 设置「移入日志」（§2.3）。只影响之后关闭的项；偏好不进撤销栈、不发变更通知。
    pub fn set_log_mode(&self, mode: LogMode) -> Result<(), CoreError> {
        self.store.set_setting("log_mode", mode.as_str())
    }

    pub fn log_mode(&self) -> Result<LogMode, CoreError> {
        store::log_mode(self.store.conn())
    }

    /// 有没有已关闭、还等在列表里没入日志的项（N39）：日志上面的「立即移入日志」按钮只在这时出现。
    pub fn has_unlogged(&self) -> Result<bool, CoreError> {
        ops::has_unlogged(self.store.conn())
    }

    /// DayClock（design.md §4.2）：界面层在启动、每分钟、系统唤醒和时区变化时调用。
    /// 补归档「次日」模式的关闭项，跨日或启动时做每日快照，日期变化时通知受影响的视图。
    pub fn notify_system_event(&self, event: SystemEvent) -> Result<DayReport, CoreError> {
        let (report, change) = day_clock::handle(self, event)?;
        if let Some(change) = &change {
            self.notify(change);
        }
        Ok(report)
    }

    fn notify(&self, change: &ChangeSet) {
        for listener in self.listeners.lock().expect("listeners lock").iter() {
            listener(change);
        }
    }

    /// 撤销/重做菜单的状态。只读本连接的 TEMP 表，读失败按空历史处理。
    pub fn history(&self) -> History {
        self.store.history().unwrap_or_default()
    }

    /// 立即做一份每日快照（Online Backup API，校验后原子发布，只在成功后轮换最近 7 份）。
    /// 内存库没有快照，返回存储错误。
    pub fn snapshot(&self) -> Result<SnapshotInfo, CoreError> {
        let path = self.file_path()?;
        backup::write_snapshot_on(
            self.store.conn(),
            path,
            SnapshotKind::Daily,
            SCHEMA_VERSION,
            Some(&self.clock.today()),
        )
    }

    /// 每日首次运行或跨日调用：今天还没有每日快照时做一份，否则返回 `None`。
    pub fn snapshot_if_due(&self) -> Result<Option<SnapshotInfo>, CoreError> {
        let today = self.clock.today();
        let done = self
            .snapshots()?
            .iter()
            .any(|s| s.kind == SnapshotKind::Daily && s.local_day.as_deref() == Some(&today));
        if done {
            return Ok(None);
        }
        self.snapshot().map(Some)
    }

    /// 已发布的快照（三种都在内），按时间从旧到新。
    pub fn snapshots(&self) -> Result<Vec<SnapshotInfo>, CoreError> {
        backup::list(self.file_path()?)
    }

    /// 用快照替换当前库（design.md §6.1）。先在独立路径复制、校验、迁移、试开候选库，
    /// 不可读、损坏或版本过新的快照在这一步被拒绝，原库不动。然后给当前库做恢复前快照，
    /// 关闭连接、隔离原库及 WAL/SHM、把候选库换到原位；切换失败则放回原库并重新打开。
    /// 切换期间留有标记文件，进程中途退出时下次 `open` 回到原库。
    /// 成功后两个撤销栈清空、搜索投影重建，并通知订阅者全部刷新。
    pub fn restore(&mut self, snapshot: &std::path::Path) -> Result<ChangeSet, CoreError> {
        let path = self.file_path()?.to_owned();
        let paths = backup::RestorePaths::for_db(&path);
        // 上次成功恢复后没清掉的隔离副本（已有恢复前快照），先清掉免得和这次混在一起。
        backup::remove_db_files(&paths.isolated)?;
        let staged = (|| {
            backup::prepare_candidate(snapshot, &paths.candidate)?;
            Store::open_file(&paths.candidate, None)?.close()
        })();
        if let Err(e) = staged {
            let _ = backup::remove_db_files(&paths.candidate);
            return Err(e);
        }
        backup::write_snapshot_on(
            self.store.conn(),
            &path,
            SnapshotKind::PreRestore,
            SCHEMA_VERSION,
            Some(&self.clock.today()),
        )?;
        let seen_revision = self.store.revision()?;

        let old = std::mem::replace(&mut self.store, Store::open_in_memory()?);
        if let Err(e) = old.close() {
            self.store = Store::open(&path)?;
            let _ = backup::remove_db_files(&paths.candidate);
            return Err(e);
        }
        match Self::switch(&path, &paths, snapshot) {
            Ok(store) => {
                self.store = store;
                // 删标记是提交点：此后中断也不再回到原库。隔离的原库已有恢复前快照，清理失败不影响结果。
                std::fs::remove_file(&paths.marker)?;
                let _ = backup::remove_db_files(&paths.isolated);
            }
            Err(e) => {
                // 标记还在：按中断恢复的同一路径放回原库，再正常打开。
                backup::recover_interrupted_restore(&path)?;
                self.store = Store::open(&path)?;
                return Err(e);
            }
        }
        let change = ChangeSet {
            revision: self.store.after_restore(seen_revision)?,
            ids: Vec::new(),
            views: View::ALL.to_vec(),
            lists: Vec::new(),
        };
        self.notify(&change);
        Ok(change)
    }

    fn switch(
        path: &std::path::Path,
        paths: &backup::RestorePaths,
        snapshot: &std::path::Path,
    ) -> Result<Store, CoreError> {
        backup::write_marker(paths, snapshot)?;
        backup::move_db_files(path, &paths.isolated)?;
        backup::move_db_files(&paths.candidate, path)?;
        match backup::take_failpoint() {
            Some(RestoreFailpoint::BeforeReopen) => {
                return Err(CoreError::Io(std::io::Error::other(
                    "injected failure before reopening the restored library",
                )))
            }
            Some(RestoreFailpoint::AbortBeforeReopen) => std::process::abort(),
            None => {}
        }
        Store::open_file(path, Some(path))
    }

    fn file_path(&self) -> Result<&std::path::Path, CoreError> {
        self.store.path().ok_or_else(|| {
            CoreError::Io(std::io::Error::new(
                std::io::ErrorKind::Unsupported,
                "in-memory library has no snapshots",
            ))
        })
    }

    /// 一个事务导入整批数据；成功后通知订阅者。返回的 ID 先项目后任务，与批内顺序一致。
    pub fn import(&self, batch: ImportBatch) -> Result<Vec<String>, CoreError> {
        let (ids, revision) = self.store.import(&batch)?;
        let projects: Vec<ListKey> = ids[..batch.projects.len()]
            .iter()
            .map(|id| ListKey::Project(id.clone()))
            .collect();
        let mut views = vec![View::Anytime];
        if batch.todos.iter().any(|t| t.project.is_none()) {
            views.insert(0, View::Inbox);
        }
        let change = ChangeSet {
            revision,
            ids: ids.clone(),
            views,
            lists: projects,
        };
        self.notify(&change);
        Ok(ids)
    }

    pub fn search(&self, query: &str, scope: SearchScope) -> Result<Vec<SearchHit>, CoreError> {
        self.store.search(query, scope)
    }

    /// 一个任务的清单子项，按顺序（T15）。
    pub fn checklist(&self, item: &str) -> Result<Vec<ChecklistRow>, CoreError> {
        queries::checklist(self.store.conn(), item)
    }

    /// 全部标签，父标签在前、子标签紧随（T16）。
    pub fn tags(&self) -> Result<Vec<TagRow>, CoreError> {
        queries::tags(self.store.conn())
    }

    /// 多选编辑标签时的勾选状态：选中项里部分有的标签为混合态（UX09）。只读。
    pub fn tag_states(&self, ids: &[String]) -> Result<Vec<TagState>, CoreError> {
        queries::tag_states(self.store.conn(), ids, self.today()?)
    }

    /// 项目的分组标题，含已归档的，带任务数（ui-design.md §5.16）。
    pub fn headings(&self, project: &str) -> Result<Vec<HeadingRow>, CoreError> {
        queries::headings(self.store.conn(), project)
    }

    /// 关闭这些项会留下多少未关闭子项（requirements.md §2.3 末尾）：批量时是合计，
    /// 选中项自己不算。只读；为 0 时直接关闭，否则界面询问后带 `remaining` 发 `Close`。
    pub fn open_children(&self, ids: &[String]) -> Result<usize, CoreError> {
        Ok(organize::remaining_children(self.store.conn(), ids)?.len())
    }

    /// 「清空垃圾箱」确认框的数量。只读。
    pub fn empty_trash_preview(&self) -> Result<DeletePreview, CoreError> {
        queries::empty_trash_preview(self.store.conn())
    }

    /// Find Items（N43，Things 文章 9596775）：按筛选找项，按指定方式排序，最多 `FIND_LIMIT` 个。
    /// 返回 ID，顺序就是结果顺序；界面层按 ID 读各项的属性。只读，和界面上的搜索互不影响。
    pub fn find_items(&self, query: &FindQuery) -> Result<Vec<String>, CoreError> {
        find::find(self.store.conn(), query, self.today()?)
    }

    /// 列表页：视图或全应用标签视图，加上顶部标签筛选和隐藏以后的项（T16、T26d）。
    pub fn list_page(&self, query: &ListQuery) -> Result<ListPage, CoreError> {
        queries::list_page(self.store.conn(), query, self.today()?)
    }

    /// 「隐藏以后的项」偏好（⇧⌘E）：全局，所有项目和领域共用；不进撤销栈、不发变更通知。
    pub fn set_hide_later(&self, hide: bool) -> Result<(), CoreError> {
        self.store
            .set_setting("hide_later", if hide { "1" } else { "0" })
    }

    pub fn hide_later(&self) -> Result<bool, CoreError> {
        Ok(store::setting(self.store.conn(), "hide_later")?.as_deref() == Some("1"))
    }

    /// 「在今天列表中分组」（K4，Things → 设置 → 常规）：今天按领域、项目分组。全局偏好，
    /// 不进撤销栈、不发变更通知（界面改了以后自己重查今天）。
    pub fn set_group_today(&self, on: bool) -> Result<(), CoreError> {
        self.store
            .set_setting("group_today", if on { "1" } else { "0" })
    }

    pub fn group_today(&self) -> Result<bool, CoreError> {
        store::group_today(self.store.conn())
    }

    /// 继续搜索的结果页（T20、K4）：结果里出现过的标签（含继承的，筛选条），按 `tags` 交集筛选后的结果。
    /// Things：在快速查找输入、继续搜索，再按标签筛选（⌘-点按可以选几个，N44）。
    pub fn search_page(
        &self,
        query: &str,
        scope: SearchScope,
        tags: &[String],
    ) -> Result<SearchPage, CoreError> {
        let hits = self.store.search(query, scope)?;
        queries::search_page(self.store.conn(), hits, tags, self.today()?)
    }

    /// 存窗口布局（N2）：整体替换，`windows` 从后到前、key 窗口在最后。本机的界面状态：
    /// 不进撤销栈、不递增 revision、不发变更通知、不进搜索，将来也不同步。
    pub fn save_window_layout(&self, windows: &[WindowState]) -> Result<(), CoreError> {
        window_state::save(self.store.conn(), windows)
    }

    /// 上次存下的窗口布局；列表已经不在的窗口换成今天（`FALLBACK_VIEW`）。新库是空的。
    pub fn window_layout(&self) -> Result<Vec<WindowState>, CoreError> {
        window_state::load(self.store.conn(), self.today()?)
    }

    /// A0 契约的扁平查询：视图里的全部行，按显示顺序。
    pub fn query(&self, view: View) -> Result<Vec<TodoRow>, CoreError> {
        Ok(self
            .view(&ViewKey::System(view))?
            .rows()
            .map(|r| TodoRow {
                id: r.id.clone(),
                title: r.title.clone(),
                status: if r.status == ItemStatus::Open {
                    Status::Open
                } else {
                    Status::Completed
                },
                closed_day: r.closed_day.clone(),
            })
            .collect())
    }
}
