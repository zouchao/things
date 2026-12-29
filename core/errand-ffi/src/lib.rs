//! UniFFI 导出层：把 errand-core 的命令、查询、变更通知和错误转换成 Swift / C# 可用的类型。
//! 只做类型转换，不放业务逻辑。
//!
//! 字符串约定（与契约样例和 Swift 的 `ViewID.description` 一致）：
//! - 视图键：`inbox` … `trash`，或 `area:<id>` / `project:<id>` / `heading:<id>`。
//! - 新建目标：`inbox` `today` `evening` `upcoming` `anytime` `someday` 或上面的容器键。
//! - 移动目标：`inbox` `no_list` 或容器键；排序列表：`today` `evening` `inbox` `anytime` `someday` 或容器键。

mod clock;

use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use errand_core::commands::{Group, Milestone, Scope};
use errand_core::WindowState;
use errand_core::{
    commands, AreaRow, ChangeSet, Clock, Command, ContainerKind, Core, CoreError, CreateTarget,
    DayReport, DayStep, DeletePreview, DerivedView, ErrorCode, Expected, History, ItemInfo,
    ItemKind, ItemRow, ListKey, ListTarget, LogMode, ManualClock, NewTodo, Nudge, OrderList,
    Outcome, ProjectRow, SearchHit, SearchHitKind, SearchScope, Section, SectionKind, SnapshotInfo,
    SnapshotKind, Status, SystemEvent, View, ViewKey, When, WhenInput,
};
use errand_core::{
    ChecklistRow, HeadingRow, ItemStatus, ListQuery, PageKey, PasteTarget, Remaining, TagRow,
    TextRange,
};
use errand_core::{
    FindKind, FindQuery, FindSort, FindStart, ReminderRange, StampRange, FIND_LIMIT,
};
use errand_core::{
    Occurrence, RepeatKind, RepeatMode, RepeatPreview, RepeatRule, RepeatSpec, RepeatState,
    RescheduleQuestion, RescheduleTo,
};

use errand_core::nlp_date::{
    CandidateLabel, CandidateMode, DateCandidate, DateParse, OffsetUnit, ParsedWhen, Span,
};
use errand_core::quick_entry::{EntryInput, UrlOutcome};
use errand_core::reminder::{
    PendingReminder, ReminderEntry, ReminderPlan, TimeZoneRules, TzTransition,
};

use clock::HandleClock;
pub use clock::SystemClock;

uniffi::setup_scaffolding!();

/// 跨边界的错误：错误码是稳定字符串，界面层按它选择本地化文案。
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum FfiError {
    #[error("{code}: {message}")]
    Failed {
        code: String,
        message: String,
        retryable: bool,
    },
}

impl From<CoreError> for FfiError {
    fn from(err: CoreError) -> Self {
        FfiError::Failed {
            code: err.code().as_str().into(),
            message: err.to_string(),
            retryable: err.retryable(),
        }
    }
}

fn invalid_argument(message: String) -> FfiError {
    FfiError::Failed {
        code: "invalid_argument".into(),
        message,
        retryable: false,
    }
}

/// 变更通知里的系统视图（N59 Stage 4a）：镜像核心 `View` 的七个。
/// 「重复」「明天」「所有项目」不是系统视图，走 `FfiDerivedView`；容器列表走 `FfiListKey`。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiView {
    Inbox,
    Today,
    Upcoming,
    Anytime,
    Someday,
    Logbook,
    Trash,
}

/// 受影响的容器列表：镜像核心 `ListKey`，ID 是 payload（类型化前是 `project:<id>` 字符串）。
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiListKey {
    Area { id: String },
    Project { id: String },
    Heading { id: String },
}

/// 可查询的列表（N60 Stage 4b）：镜像核心 `ViewKey`——七个系统视图之一，或一个容器。
/// 类型化前是 `today` / `project:<id>` 这样的字符串，解析失败的兜底已经删掉。
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiViewKey {
    System { view: FfiView },
    List { key: FfiListKey },
}

/// 列表页的数据源（N60 Stage 4b）：镜像核心 `PageKey`——一个视图，或全应用范围的标签页、
/// 「有截止日期」「明天」「笔记」「已归档项目」、某一天的页、特殊列表。
/// 日期仍是 `YYYY-MM-DD` 字符串（日期边界刻意保留 String，核心负责校验）。
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPageKey {
    View { key: FfiViewKey },
    Tag { id: String },
    Deadlines,
    Tomorrow,
    On { date: String },
    Notes,
    LoggedProjects,
    Items { ids: Vec<String> },
}

/// 没有自己视图键的派生列表（K3）：镜像核心 `DerivedView`。
/// 扇出规则在核心里算（`ChangeSet::derived`），两个绑定照着刷新就行。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiDerivedView {
    Repeating,
    Tomorrow,
    AllProjects,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiChange {
    pub revision: u64,
    pub ids: Vec<String>,
    pub views: Vec<FfiView>,
    /// 受影响的领域、项目、分组标题列表。
    pub lists: Vec<FfiListKey>,
    /// 还要顺带刷新的派生列表（N59）：计划视图变动带上「重复」「明天」，
    /// 项目或领域列表变动带上「所有项目」。新增的信息通道，`views`/`lists` 的内容不变。
    pub derived: Vec<FfiDerivedView>,
}

impl From<View> for FfiView {
    fn from(v: View) -> Self {
        match v {
            View::Inbox => FfiView::Inbox,
            View::Today => FfiView::Today,
            View::Upcoming => FfiView::Upcoming,
            View::Anytime => FfiView::Anytime,
            View::Someday => FfiView::Someday,
            View::Logbook => FfiView::Logbook,
            View::Trash => FfiView::Trash,
        }
    }
}

impl From<&ListKey> for FfiListKey {
    fn from(key: &ListKey) -> Self {
        match key {
            ListKey::Area(id) => FfiListKey::Area { id: id.clone() },
            ListKey::Project(id) => FfiListKey::Project { id: id.clone() },
            ListKey::Heading(id) => FfiListKey::Heading { id: id.clone() },
        }
    }
}

impl From<FfiView> for View {
    fn from(v: FfiView) -> Self {
        match v {
            FfiView::Inbox => View::Inbox,
            FfiView::Today => View::Today,
            FfiView::Upcoming => View::Upcoming,
            FfiView::Anytime => View::Anytime,
            FfiView::Someday => View::Someday,
            FfiView::Logbook => View::Logbook,
            FfiView::Trash => View::Trash,
        }
    }
}

/// 容器 ID 不能空。这是**合法输入校验**（payload 里的 String 仍然可以是空串），
/// 不是「不认识的值」兜底：类型化前 `list_key` 就在拒它，错误码照旧 `invalid_argument`。
fn container_id(kind: &str, id: String) -> Result<String, FfiError> {
    if id.is_empty() {
        return Err(invalid_argument(format!("empty {kind} id")));
    }
    Ok(id)
}

impl TryFrom<FfiListKey> for ListKey {
    type Error = FfiError;

    fn try_from(key: FfiListKey) -> Result<Self, FfiError> {
        Ok(match key {
            FfiListKey::Area { id } => ListKey::Area(container_id("area", id)?),
            FfiListKey::Project { id } => ListKey::Project(container_id("project", id)?),
            FfiListKey::Heading { id } => ListKey::Heading(container_id("heading", id)?),
        })
    }
}

impl TryFrom<FfiViewKey> for ViewKey {
    type Error = FfiError;

    fn try_from(key: FfiViewKey) -> Result<Self, FfiError> {
        Ok(match key {
            FfiViewKey::System { view } => ViewKey::System(view.into()),
            FfiViewKey::List { key } => ViewKey::List(key.try_into()?),
        })
    }
}

impl TryFrom<FfiPageKey> for PageKey {
    type Error = FfiError;

    fn try_from(key: FfiPageKey) -> Result<Self, FfiError> {
        Ok(match key {
            FfiPageKey::View { key } => PageKey::View(key.try_into()?),
            FfiPageKey::Tag { id } => PageKey::Tag(container_id("tag", id)?),
            FfiPageKey::Deadlines => PageKey::Deadlines,
            FfiPageKey::Tomorrow => PageKey::Tomorrow,
            FfiPageKey::On { date } => PageKey::On(date),
            FfiPageKey::Notes => PageKey::Notes,
            FfiPageKey::LoggedProjects => PageKey::LoggedProjects,
            // 成员就是给的这几项，按这个顺序；去重、跳过不存在的 ID 都是核心的事。
            FfiPageKey::Items { ids } => PageKey::Items(ids),
        })
    }
}

impl From<DerivedView> for FfiDerivedView {
    fn from(v: DerivedView) -> Self {
        match v {
            DerivedView::Repeating => FfiDerivedView::Repeating,
            DerivedView::Tomorrow => FfiDerivedView::Tomorrow,
            DerivedView::AllProjects => FfiDerivedView::AllProjects,
        }
    }
}

impl From<&ChangeSet> for FfiChange {
    fn from(change: &ChangeSet) -> Self {
        FfiChange {
            revision: change.revision,
            ids: change.ids.clone(),
            views: change.views.iter().copied().map(FfiView::from).collect(),
            lists: change.lists.iter().map(FfiListKey::from).collect(),
            derived: change
                .derived()
                .into_iter()
                .map(FfiDerivedView::from)
                .collect(),
        }
    }
}

/// A0 契约的扁平行（`query`）。新代码用 `view` 的 `FfiItemRow`。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiTodoRow {
    pub id: String,
    pub title: String,
    /// 两值（取消按已关闭报告），同 `FfiSearchHit.status`。
    pub status: FfiStatus,
    pub closed_day: Option<String>,
}

/// 列表中的一行，字段同核心的 `ItemRow`；`when` 拆成 design.md §3 的三列。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiItemRow {
    pub id: String,
    pub kind: FfiItemKind,
    pub title: String,
    pub notes: String,
    pub status: FfiItemStatus,
    pub start_bucket: FfiStartBucket,
    pub start_date: Option<String>,
    pub evening: bool,
    pub deadline: Option<String>,
    pub reminder_time: Option<String>,
    pub area_id: Option<String>,
    pub project_id: Option<String>,
    pub heading_id: Option<String>,
    pub container_title: Option<String>,
    pub closed_day: Option<String>,
    pub logged: bool,
    pub trashed: bool,
    pub in_today: bool,
    pub overdue: bool,
    pub version: i64,
    /// 模板、副本或预测行（计划视图里尚未生成的期次）；普通项为空。
    pub repeat_kind: Option<FfiRepeatKind>,
    pub repeat_rule_id: Option<String>,
    /// 模板 ID：副本、预测行跳转到模板，预测行的命令也作用于它。
    pub repeat_template_id: Option<String>,
    /// 期次键（名义重复日），副本和预测行才有。
    pub occurrence_date: Option<String>,
    /// 标签 ID，按标签窗口的顺序。
    pub tag_ids: Vec<String>,
    /// 任务行的「2/5」。
    pub checklist_done: u64,
    pub checklist_total: u64,
    /// 项目行的进度（H2，只追加）：未完成 / 已完成的任务，不含已取消的；任务行是 0。
    pub project_open: u64,
    pub project_completed: u64,
    /// 模板的下一次出现日（I4，只追加）：只在 `repeating_list` 里有值，「重复」列表行首的灰色日期。
    pub next_appear: Option<String>,
    /// 从所在领域、项目继承的标签（K4，只追加）：行上不显示，筛选和标签视图都算。
    pub inherited_tag_ids: Vec<String>,
}

impl From<ItemRow> for FfiItemRow {
    fn from(r: ItemRow) -> Self {
        let (start_bucket, start_date, evening) = match r.when {
            When::Inbox => (FfiStartBucket::Inbox, None, false),
            When::Anytime => (FfiStartBucket::Anytime, None, false),
            When::Someday => (FfiStartBucket::Someday, None, false),
            When::On { date, evening } => (FfiStartBucket::Dated, Some(date), evening),
        };
        let repeat = r.repeat.clone();
        FfiItemRow {
            repeat_kind: repeat.as_ref().map(|x| x.kind.into()),
            repeat_rule_id: repeat.as_ref().map(|x| x.rule_id.clone()),
            repeat_template_id: repeat.as_ref().map(|x| x.template_id.clone()),
            occurrence_date: repeat.as_ref().and_then(|x| x.occurrence_date.clone()),
            next_appear: repeat.and_then(|x| x.next_appear),
            id: r.id,
            kind: r.kind.into(),
            title: r.title,
            notes: r.notes,
            status: r.status.into(),
            start_bucket,
            start_date,
            evening,
            deadline: r.deadline,
            reminder_time: r.reminder_time,
            area_id: r.area_id,
            project_id: r.project_id,
            heading_id: r.heading_id,
            container_title: r.container_title,
            closed_day: r.closed_day,
            logged: r.logged,
            trashed: r.trashed,
            in_today: r.in_today,
            overdue: r.overdue,
            version: r.version,
            tag_ids: r.tag_ids,
            inherited_tag_ids: r.inherited_tag_ids,
            checklist_done: r.checklist_done as u64,
            checklist_total: r.checklist_total as u64,
            project_open: r.project_open as u64,
            project_completed: r.project_completed as u64,
        }
    }
}

/// 列表里的分组：种类带着自己的日子 / 分组标题 / 容器（N58 Stage 3b）。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiSection {
    pub kind: FfiSectionKind,
    pub rows: Vec<FfiItemRow>,
}

impl From<Section> for FfiSection {
    fn from(s: Section) -> Self {
        FfiSection {
            kind: s.kind.into(),
            rows: s.rows.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiViewCount {
    pub view: String,
    pub count: u64,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiArea {
    pub id: String,
    pub title: String,
    /// 领域自己的标签（K4，只追加）。
    pub tag_ids: Vec<String>,
}

impl From<AreaRow> for FfiArea {
    fn from(a: AreaRow) -> Self {
        FfiArea {
            id: a.id,
            title: a.title,
            tag_ids: a.tag_ids,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiProject {
    pub id: String,
    pub title: String,
    pub area_id: Option<String>,
    pub open: u64,
    /// 已完成，不含已取消（进度环）。
    pub completed: u64,
    /// 截止日 YYYY-MM-DD（L3，只追加）：侧边栏右边的「today」「4d left」「5/16」。
    pub deadline: Option<String>,
    /// 放在某天（L3，只追加）：项目图标画虚线圈。
    pub someday: bool,
    /// 项目本身已完成或取消、还没入日志（L2：侧边栏灰色的勾）。
    pub closed: bool,
}

impl From<ProjectRow> for FfiProject {
    fn from(p: ProjectRow) -> Self {
        FfiProject {
            id: p.id,
            title: p.title,
            area_id: p.area_id,
            open: p.open as u64,
            completed: p.completed as u64,
            deadline: p.deadline,
            someday: p.someday,
            closed: p.closed,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiSidebar {
    pub counts: Vec<FfiViewCount>,
    pub areas: Vec<FfiArea>,
    /// 侧边栏顺序：先是不属于领域的项目，再按领域顺序。
    pub projects: Vec<FfiProject>,
    /// 今天里截止日期是今天或已过期的未完成任务数（H2，只追加）。
    pub today_due: u64,
    /// 以后的项目（某天、开始日在以后），侧边栏顺序（L3，只追加）：移动菜单的「显示另外 N 个以后的项目」。
    pub later_projects: Vec<FfiProject>,
    /// 垃圾箱视图的行数，不论完成与否（N16，只追加）：为 0 时侧边栏不显示垃圾箱。
    pub trash_items: u64,
    /// 收件箱里截止日期是今天或已过期的未完成任务数（N36，只追加）；它们同时在今天里。
    pub inbox_due: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct FfiDeletePreview {
    pub items: u64,
    pub headings: u64,
}

impl From<DeletePreview> for FfiDeletePreview {
    fn from(p: DeletePreview) -> Self {
        FfiDeletePreview {
            items: p.items as u64,
            headings: p.headings as u64,
        }
    }
}

/// 方法参数的封闭集合（N57 Stage 2b）：同 2a，Ffi 枚举镜像核心枚举，转换留在这一层。
/// 搜索范围。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSearchScope {
    /// 活动标题：领域、项目、分组标题、标签，最多 8 条任务。
    QuickFind,
    /// 继续搜索：标题、备注、清单、标签名，含日志；不含垃圾箱。
    Full,
}

/// 「移入日志」的模式。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiLogMode {
    Immediate,
    NextDay,
    Manual,
}

/// 界面层转交的 DayClock 事件。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSystemEvent {
    Launch,
    /// 每分钟的定时检查：只在本地日变化时做事。
    Tick,
    Wake,
    TimeZoneChanged,
}

/// 日期候选的输入框是 When（带提醒）还是截止日（只有日子）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiCandidateMode {
    When,
    Deadline,
}

/// 粘贴到哪里：清单里每行一项；备注里只有带列表符号的多行才转换。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPasteTarget {
    Checklist,
    Notes,
}

impl From<FfiSearchScope> for SearchScope {
    fn from(s: FfiSearchScope) -> Self {
        match s {
            FfiSearchScope::QuickFind => SearchScope::QuickFind,
            FfiSearchScope::Full => SearchScope::Full,
        }
    }
}

impl From<FfiLogMode> for LogMode {
    fn from(m: FfiLogMode) -> Self {
        match m {
            FfiLogMode::Immediate => LogMode::Immediate,
            FfiLogMode::NextDay => LogMode::NextDay,
            FfiLogMode::Manual => LogMode::Manual,
        }
    }
}

impl From<FfiSystemEvent> for SystemEvent {
    fn from(e: FfiSystemEvent) -> Self {
        match e {
            FfiSystemEvent::Launch => SystemEvent::Launch,
            FfiSystemEvent::Tick => SystemEvent::Tick,
            FfiSystemEvent::Wake => SystemEvent::Wake,
            FfiSystemEvent::TimeZoneChanged => SystemEvent::TimeZoneChanged,
        }
    }
}

impl From<FfiCandidateMode> for CandidateMode {
    fn from(m: FfiCandidateMode) -> Self {
        match m {
            FfiCandidateMode::When => CandidateMode::When,
            FfiCandidateMode::Deadline => CandidateMode::Deadline,
        }
    }
}

impl From<FfiPasteTarget> for PasteTarget {
    fn from(t: FfiPasteTarget) -> Self {
        match t {
            FfiPasteTarget::Checklist => PasteTarget::Checklist,
            FfiPasteTarget::Notes => PasteTarget::Notes,
        }
    }
}

/// 分组是领域还是项目：标题前的图标不同（立方体 / 进度饼）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiContainerKind {
    Area,
    Project,
}

/// 列表里的分组（N58 Stage 3b）：镜像核心 `SectionKind`，日子、分组标题、容器都跟着变体走，
/// 不再是「kind 字符串 ＋ 一堆此时才有值的可选字段」。
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSectionKind {
    /// 不分组的列表、今天的普通组、项目里不在分组标题下的任务。
    Plain,
    /// 今天的今晚组。
    Evening,
    /// 计划视图未来 7 天中的一天（`YYYY-MM-DD`）。
    Day { date: String },
    /// 一个月（值为该月 1 日）。
    Month { date: String },
    /// 日志里今天或昨天关闭的项（N34c）。
    ClosedOn { date: String },
    /// 项目里的一个分组标题。
    Heading { id: String, title: String },
    /// 随时、某天里的一个领域或项目（F1）；分组的今天（K4）里 `is_evening` 的组属于今晚。
    /// 字段叫 `is_evening` 而不是 `evening`：C# 生成器把它变成位置属性 `Evening`，
    /// 会和同一层的 `Evening` 变体撞名（CS8866）。
    Container {
        kind: FfiContainerKind,
        id: String,
        title: String,
        is_evening: bool,
    },
    /// 「重复」列表最后的灰色「已暂停」组。
    Paused,
    /// 「所有项目」（K3）：一个领域（`None` 是不在领域里的）以后的项目。
    Later { area: Option<String> },
    /// 已归档项目 / 项目页最后的已归档任务。
    Logged,
    /// 某天里「活动项目里的项」的标记（L3），没有行。
    ActiveProjects,
    /// 领域页里开始日在以后的项（N8）。
    Upcoming,
    /// 领域页最后的某天的项（N8）。
    Someday,
    /// 「有截止日期」最前面：截止日已经过去的项。
    Overdue,
    /// 「有截止日期」里 12 个月以后的一年（值为该年 1 月 1 日）。
    Year { date: String },
}

impl From<ContainerKind> for FfiContainerKind {
    fn from(k: ContainerKind) -> Self {
        match k {
            ContainerKind::Area => FfiContainerKind::Area,
            ContainerKind::Project => FfiContainerKind::Project,
        }
    }
}

impl From<SectionKind> for FfiSectionKind {
    fn from(k: SectionKind) -> Self {
        match k {
            SectionKind::Plain => FfiSectionKind::Plain,
            SectionKind::Evening => FfiSectionKind::Evening,
            SectionKind::Day(date) => FfiSectionKind::Day { date },
            SectionKind::Month(date) => FfiSectionKind::Month { date },
            SectionKind::ClosedOn(date) => FfiSectionKind::ClosedOn { date },
            SectionKind::Heading { id, title } => FfiSectionKind::Heading { id, title },
            SectionKind::Paused => FfiSectionKind::Paused,
            // 「所有项目」（K3）：某个领域以后的项目，`area` 是领域（不在领域里的为空）。
            SectionKind::Later { area } => FfiSectionKind::Later { area },
            SectionKind::Logged => FfiSectionKind::Logged,
            // 某天里「活动项目里的项」的标记（L3），没有行。
            SectionKind::ActiveProjects => FfiSectionKind::ActiveProjects,
            // 领域页（N8）：开始日在以后的、某天的两组。
            SectionKind::Upcoming => FfiSectionKind::Upcoming,
            SectionKind::Someday => FfiSectionKind::Someday,
            // 「有截止日期」（N17）：已过期一组；12 个月以后按年。
            SectionKind::Overdue => FfiSectionKind::Overdue,
            SectionKind::Year(date) => FfiSectionKind::Year { date },
            SectionKind::Container {
                kind,
                id,
                title,
                evening,
            } => FfiSectionKind::Container {
                kind: kind.into(),
                id,
                title,
                is_evening: evening,
            },
        }
    }
}

/// 识别出的 When（N58 Stage 3b）：`On` 必带日子，「on 没有 date」这个非法态写不出来。
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiParsedWhen {
    On {
        date: String,
    },
    /// 今天的今晚组。
    Evening,
    Someday,
    Anytime,
}

/// 偏移的单位（「10 周后」）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiOffsetUnit {
    Day,
    Week,
    Month,
    Year,
}

/// 建议行左边怎么写：词、「10 周后」，或者日期本身。数量与单位只在 `Offset` 上。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiCandidateLabel {
    Today,
    Tomorrow,
    Evening,
    Someday,
    Anytime,
    Date,
    Offset { count: i64, unit: FfiOffsetUnit },
}

impl From<ParsedWhen> for FfiParsedWhen {
    fn from(w: ParsedWhen) -> Self {
        match w {
            ParsedWhen::On(date) => FfiParsedWhen::On { date },
            ParsedWhen::Evening => FfiParsedWhen::Evening,
            ParsedWhen::Someday => FfiParsedWhen::Someday,
            ParsedWhen::Anytime => FfiParsedWhen::Anytime,
        }
    }
}

impl From<OffsetUnit> for FfiOffsetUnit {
    fn from(u: OffsetUnit) -> Self {
        match u {
            OffsetUnit::Day => FfiOffsetUnit::Day,
            OffsetUnit::Week => FfiOffsetUnit::Week,
            OffsetUnit::Month => FfiOffsetUnit::Month,
            OffsetUnit::Year => FfiOffsetUnit::Year,
        }
    }
}

impl From<CandidateLabel> for FfiCandidateLabel {
    fn from(l: CandidateLabel) -> Self {
        match l {
            CandidateLabel::Today => FfiCandidateLabel::Today,
            CandidateLabel::Tomorrow => FfiCandidateLabel::Tomorrow,
            CandidateLabel::Evening => FfiCandidateLabel::Evening,
            CandidateLabel::Someday => FfiCandidateLabel::Someday,
            CandidateLabel::Anytime => FfiCandidateLabel::Anytime,
            CandidateLabel::Date => FfiCandidateLabel::Date,
            CandidateLabel::Offset { count, unit } => FfiCandidateLabel::Offset {
                count,
                unit: unit.into(),
            },
        }
    }
}

/// 输出 record 的封闭集合（N58 Stage 3a）：同 N57 的入参侧，Ffi 枚举镜像核心枚举，
/// 转换留在这一层，errand-core 保持免 UniFFI。消费端由此得到穷尽 switch。
///
/// 项的种类：任务、项目、注（N31）。核心 `ItemKind`，库里的 CHECK 约束就是这三个。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiItemKind {
    Todo,
    Project,
    Note,
}

/// 搜索结果的种类：核心 `SearchHitKind`，搜索投影 `search_docs.kind` 的六个值。
/// 比 `FfiItemKind` 多领域、分组标题、标签：它们不是 `items` 的行，但 Quick Find 找得到。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSearchHitKind {
    Todo,
    Project,
    Note,
    Area,
    Heading,
    Tag,
}

/// 两值状态（核心 `Status`）：取消已折叠成完成。**不是** `FfiItemStatus`（三值）。
/// 搜索结果和 A0 扁平查询用它。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiStatus {
    Open,
    Completed,
}

/// 行的开始日桶：核心 `When` 的拍平投影（`On` 的日子在 `start_date`、今晚在 `evening`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiStartBucket {
    Inbox,
    Anytime,
    Someday,
    Dated,
}

/// 行的重复身份：模板、副本，或计划视图里尚未生成的预测行。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiRepeatKind {
    Template,
    Copy,
    Forecast,
}

/// 重复规则的状态：`Waiting` 是完成后模式在等当前副本完成；`Stopped` 的模板已转为普通项。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiRepeatState {
    Active,
    Waiting,
    Paused,
    Stopped,
}

/// 快照的来由。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSnapshotKind {
    Daily,
    PreMigration,
    PreRestore,
}

/// 快捷键帮助和菜单的分组。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiGroup {
    Create,
    Edit,
    Select,
    Move,
    Dates,
    Tags,
    Navigate,
    Window,
}

/// 命令的焦点上下文。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiScope {
    TextEditing,
    Popover,
    List,
    Window,
}

/// 交付阶段。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiMilestone {
    M1,
    M2,
    M3,
    V1_1,
}

/// Find Items 的项类型（笔记在快捷指令里算任务）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiFindKind {
    Todo,
    Heading,
    Project,
    Area,
}

/// Find Items 的 Start：On Date / Anytime / Someday。收件箱另看 `is_inbox`。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiFindStart {
    OnDate,
    Anytime,
    Someday,
}

/// Find Items 的排序（八种）。`None` 是库里的手动顺序。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiFindSort {
    Title,
    Start,
    Reminder,
    Deadline,
    Completion,
    Creation,
    Modification,
    Random,
}

impl From<ItemKind> for FfiItemKind {
    fn from(k: ItemKind) -> Self {
        match k {
            ItemKind::Todo => FfiItemKind::Todo,
            ItemKind::Project => FfiItemKind::Project,
            ItemKind::Note => FfiItemKind::Note,
        }
    }
}

impl From<SearchHitKind> for FfiSearchHitKind {
    fn from(k: SearchHitKind) -> Self {
        match k {
            SearchHitKind::Todo => FfiSearchHitKind::Todo,
            SearchHitKind::Project => FfiSearchHitKind::Project,
            SearchHitKind::Note => FfiSearchHitKind::Note,
            SearchHitKind::Area => FfiSearchHitKind::Area,
            SearchHitKind::Heading => FfiSearchHitKind::Heading,
            SearchHitKind::Tag => FfiSearchHitKind::Tag,
        }
    }
}

impl From<Status> for FfiStatus {
    fn from(s: Status) -> Self {
        match s {
            Status::Open => FfiStatus::Open,
            Status::Completed => FfiStatus::Completed,
        }
    }
}

impl From<ItemStatus> for FfiItemStatus {
    fn from(s: ItemStatus) -> Self {
        match s {
            ItemStatus::Open => FfiItemStatus::Open,
            ItemStatus::Completed => FfiItemStatus::Completed,
            ItemStatus::Canceled => FfiItemStatus::Canceled,
        }
    }
}

impl From<RepeatKind> for FfiRepeatKind {
    fn from(k: RepeatKind) -> Self {
        match k {
            RepeatKind::Template => FfiRepeatKind::Template,
            RepeatKind::Copy => FfiRepeatKind::Copy,
            RepeatKind::Forecast => FfiRepeatKind::Forecast,
        }
    }
}

impl From<RepeatState> for FfiRepeatState {
    fn from(s: RepeatState) -> Self {
        match s {
            RepeatState::Active => FfiRepeatState::Active,
            RepeatState::Waiting => FfiRepeatState::Waiting,
            RepeatState::Paused => FfiRepeatState::Paused,
            RepeatState::Stopped => FfiRepeatState::Stopped,
        }
    }
}

impl From<RepeatMode> for FfiRepeatMode {
    fn from(m: RepeatMode) -> Self {
        match m {
            RepeatMode::Schedule => FfiRepeatMode::Schedule,
            RepeatMode::AfterCompletion => FfiRepeatMode::AfterCompletion,
        }
    }
}

impl From<SnapshotKind> for FfiSnapshotKind {
    fn from(k: SnapshotKind) -> Self {
        match k {
            SnapshotKind::Daily => FfiSnapshotKind::Daily,
            SnapshotKind::PreMigration => FfiSnapshotKind::PreMigration,
            SnapshotKind::PreRestore => FfiSnapshotKind::PreRestore,
        }
    }
}

impl From<LogMode> for FfiLogMode {
    fn from(m: LogMode) -> Self {
        match m {
            LogMode::Immediate => FfiLogMode::Immediate,
            LogMode::NextDay => FfiLogMode::NextDay,
            LogMode::Manual => FfiLogMode::Manual,
        }
    }
}

impl From<Group> for FfiGroup {
    fn from(g: Group) -> Self {
        match g {
            Group::Create => FfiGroup::Create,
            Group::Edit => FfiGroup::Edit,
            Group::Select => FfiGroup::Select,
            Group::Move => FfiGroup::Move,
            Group::Dates => FfiGroup::Dates,
            Group::Tags => FfiGroup::Tags,
            Group::Navigate => FfiGroup::Navigate,
            Group::Window => FfiGroup::Window,
        }
    }
}

impl From<Scope> for FfiScope {
    fn from(s: Scope) -> Self {
        match s {
            Scope::TextEditing => FfiScope::TextEditing,
            Scope::Popover => FfiScope::Popover,
            Scope::List => FfiScope::List,
            Scope::Window => FfiScope::Window,
        }
    }
}

impl From<Milestone> for FfiMilestone {
    fn from(m: Milestone) -> Self {
        match m {
            Milestone::M1 => FfiMilestone::M1,
            Milestone::M2 => FfiMilestone::M2,
            Milestone::M3 => FfiMilestone::M3,
            Milestone::V1_1 => FfiMilestone::V1_1,
        }
    }
}

impl From<FfiFindKind> for FindKind {
    fn from(k: FfiFindKind) -> Self {
        match k {
            FfiFindKind::Todo => FindKind::Todo,
            FfiFindKind::Heading => FindKind::Heading,
            FfiFindKind::Project => FindKind::Project,
            FfiFindKind::Area => FindKind::Area,
        }
    }
}

impl From<FfiFindStart> for FindStart {
    fn from(s: FfiFindStart) -> Self {
        match s {
            FfiFindStart::OnDate => FindStart::OnDate,
            FfiFindStart::Anytime => FindStart::Anytime,
            FfiFindStart::Someday => FindStart::Someday,
        }
    }
}

impl From<FfiFindSort> for FindSort {
    fn from(s: FfiFindSort) -> Self {
        match s {
            FfiFindSort::Title => FindSort::Title,
            FfiFindSort::Start => FindSort::Start,
            FfiFindSort::Reminder => FindSort::Reminder,
            FfiFindSort::Deadline => FindSort::Deadline,
            FfiFindSort::Completion => FindSort::Completion,
            FfiFindSort::Creation => FindSort::Creation,
            FfiFindSort::Modification => FindSort::Modification,
            FfiFindSort::Random => FindSort::Random,
        }
    }
}

/// 命令入参的封闭集合（N57 Stage 2a）：Ffi 枚举镜像核心枚举，转换留在这一层，
/// errand-core 保持免 UniFFI。消费端（Swift / C#）由此得到穷尽 switch，漏分支编译报错，
/// 不再各自写 string switch ＋ 静默兜底。
///
/// 非法态在类型里就写不出来：`FfiWhenInput::On` 必带日期（旧写法 `when: "on", date: nil` 没了）、
/// 移动目标只能是这几个、排序列表的组变体只带一个可选的容器键。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiItemStatus {
    Open,
    Completed,
    Canceled,
}

/// 开始日 / 截止日按天、按周微调。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiDayStep {
    NextDay,
    PrevDay,
    NextWeek,
    PrevWeek,
}

/// 键盘挪动（⌘↑ ⌘↓ ⌥⌘↑ ⌥⌘↓）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiNudge {
    Up,
    Down,
    Top,
    Bottom,
}

/// 关闭项目 / 归档分组时剩余未关闭子项怎么处理。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiRemaining {
    CompleteAll,
    CancelAll,
}

/// 重复模式（入参侧；`FfiRepeatRule` 的输出字段留给 Stage 3）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiRepeatMode {
    Schedule,
    AfterCompletion,
}

/// 设置 When。`On` 必带 `YYYY-MM-DD`；今晚用 `Evening`，今天用 `Today`。
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiWhenInput {
    Today,
    Evening,
    Anytime,
    Someday,
    On { date: String },
}

/// 移动目标。垃圾箱不是目标：删除用 `FfiCommand::Delete`。
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiListTarget {
    Inbox,
    NoList,
    Area { id: String },
    Project { id: String },
    Heading { id: String },
}

/// 新建任务放在哪个列表，属性取该列表的默认值。`On` 是某一天的页（N34）。
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiCreateTarget {
    Inbox,
    Today,
    Evening,
    Upcoming,
    Anytime,
    Someday,
    On { date: String },
    Area { id: String },
    Project { id: String },
    Heading { id: String },
}

/// 可以手动排序的列表。`AnytimeGroup` / `SomedayGroup` 是随时、某天里的一个分组（F1）：
/// `group` 为 `None` 是最前面不属于任何领域或项目的那一组，否则是一个领域或项目
/// （N60：类型化，不再拼 `area:<id>` / `project:<id>` 字符串；分组标题不是分组，边界显式拒绝）。
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiOrderList {
    Today,
    Evening,
    Inbox,
    Anytime,
    Someday,
    Area { id: String },
    Project { id: String },
    Heading { id: String },
    On { date: String },
    AnytimeGroup { group: Option<FfiListKey> },
    SomedayGroup { group: Option<FfiListKey> },
}

impl From<FfiItemStatus> for ItemStatus {
    fn from(s: FfiItemStatus) -> Self {
        match s {
            FfiItemStatus::Open => ItemStatus::Open,
            FfiItemStatus::Completed => ItemStatus::Completed,
            FfiItemStatus::Canceled => ItemStatus::Canceled,
        }
    }
}

impl From<FfiDayStep> for DayStep {
    fn from(s: FfiDayStep) -> Self {
        match s {
            FfiDayStep::NextDay => DayStep::NextDay,
            FfiDayStep::PrevDay => DayStep::PrevDay,
            FfiDayStep::NextWeek => DayStep::NextWeek,
            FfiDayStep::PrevWeek => DayStep::PrevWeek,
        }
    }
}

impl From<FfiNudge> for Nudge {
    fn from(n: FfiNudge) -> Self {
        match n {
            FfiNudge::Up => Nudge::Up,
            FfiNudge::Down => Nudge::Down,
            FfiNudge::Top => Nudge::Top,
            FfiNudge::Bottom => Nudge::Bottom,
        }
    }
}

impl From<FfiRemaining> for Remaining {
    fn from(r: FfiRemaining) -> Self {
        match r {
            FfiRemaining::CompleteAll => Remaining::CompleteAll,
            FfiRemaining::CancelAll => Remaining::CancelAll,
        }
    }
}

impl From<FfiRepeatMode> for RepeatMode {
    fn from(m: FfiRepeatMode) -> Self {
        match m {
            FfiRepeatMode::Schedule => RepeatMode::Schedule,
            FfiRepeatMode::AfterCompletion => RepeatMode::AfterCompletion,
        }
    }
}

impl From<FfiWhenInput> for WhenInput {
    fn from(w: FfiWhenInput) -> Self {
        match w {
            FfiWhenInput::Today => WhenInput::Today,
            FfiWhenInput::Evening => WhenInput::Evening,
            FfiWhenInput::Anytime => WhenInput::Anytime,
            FfiWhenInput::Someday => WhenInput::Someday,
            FfiWhenInput::On { date } => WhenInput::On(date),
        }
    }
}

impl From<FfiListTarget> for ListTarget {
    fn from(t: FfiListTarget) -> Self {
        match t {
            FfiListTarget::Inbox => ListTarget::Inbox,
            FfiListTarget::NoList => ListTarget::NoList,
            FfiListTarget::Area { id } => ListTarget::Area(id),
            FfiListTarget::Project { id } => ListTarget::Project(id),
            FfiListTarget::Heading { id } => ListTarget::Heading(id),
        }
    }
}

impl From<FfiCreateTarget> for CreateTarget {
    fn from(t: FfiCreateTarget) -> Self {
        match t {
            FfiCreateTarget::Inbox => CreateTarget::Inbox,
            FfiCreateTarget::Today => CreateTarget::Today,
            FfiCreateTarget::Evening => CreateTarget::Evening,
            FfiCreateTarget::Upcoming => CreateTarget::Upcoming,
            FfiCreateTarget::Anytime => CreateTarget::Anytime,
            FfiCreateTarget::Someday => CreateTarget::Someday,
            FfiCreateTarget::On { date } => CreateTarget::On(date),
            FfiCreateTarget::Area { id } => CreateTarget::Area(id),
            FfiCreateTarget::Project { id } => CreateTarget::Project(id),
            FfiCreateTarget::Heading { id } => CreateTarget::Heading(id),
        }
    }
}

/// 写命令。每个变体对应核心的一个 `Command`，命令 ID 见 `command_id`。
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum FfiCommand {
    Create {
        title: String,
        notes: String,
        target: FfiCreateTarget,
        after: Option<String>,
    },
    /// 新建笔记：参数同 `Create`。笔记没有勾选框、截止日期、提醒和清单。
    CreateNote {
        title: String,
        notes: String,
        target: FfiCreateTarget,
        after: Option<String>,
    },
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
    /// 原地新建分组标题（N4）：放在 `before` 前面（nil 在最后），把 `ids` 移进去，一个撤销组。命令 ID `heading.create`。
    CreateHeadingAt {
        project: String,
        title: String,
        before: Option<String>,
        ids: Vec<String>,
    },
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
    Reopen {
        ids: Vec<String>,
    },
    LogCompleted,
    SetWhen {
        ids: Vec<String>,
        when: FfiWhenInput,
    },
    ShiftWhen {
        ids: Vec<String>,
        step: FfiDayStep,
    },
    SetDeadline {
        ids: Vec<String>,
        deadline: String,
    },
    ClearDeadline {
        ids: Vec<String>,
    },
    ShiftDeadline {
        ids: Vec<String>,
        step: FfiDayStep,
    },
    Move {
        ids: Vec<String>,
        to: FfiListTarget,
    },
    Reorder {
        ids: Vec<String>,
        list: FfiOrderList,
        after: Option<String>,
        before: Option<String>,
    },
    Nudge {
        ids: Vec<String>,
        list: FfiOrderList,
        direction: FfiNudge,
    },
    Delete {
        ids: Vec<String>,
    },
    /// `to` 为空时回原归属；原归属不存在返回 `restore_target_missing`。
    Restore {
        ids: Vec<String>,
        to: Option<FfiListTarget>,
    },
    /// 设置重复：任务或项目变成模板。
    SetRepeat {
        id: String,
        spec: FfiRepeatSpec,
    },
    /// 改规则（`id` 是模板或副本），不能批量。
    EditRepeat {
        id: String,
        spec: FfiRepeatSpec,
    },
    PauseRepeat {
        ids: Vec<String>,
    },
    /// `next`：完成后模式取消后恢复时选的下一日，默认今天。
    ResumeRepeat {
        ids: Vec<String>,
        next: Option<String>,
    },
    /// 模板转普通项，保留已有副本。
    StopRepeat {
        ids: Vec<String>,
    },
    CreateNextOccurrence {
        id: String,
    },
    /// 跳过期次 `date`（期次键）。
    SkipOccurrence {
        id: String,
        date: String,
    },
    /// 勾选预测行：按期次键取出或建立副本并完成，返回副本 ID。
    CompleteOccurrence {
        id: String,
        date: String,
    },
    /// 快速添加、URL、CLI 的新建（C2）：`parse_title` 时从标题里识别日期；`when` / `deadline` 是
    /// 自然语言或 `YYYY-MM-DD`；`list` 是项目、领域的 ID 或名称；`ignored` 是用户撤回的识别片段。
    QuickEntry {
        title: String,
        notes: String,
        when: Option<String>,
        deadline: Option<String>,
        list: Option<String>,
        parse_title: bool,
        ignored: Vec<String>,
        /// 标签：ID 或不分大小写的完整名称（C3）；任何一个不存在整个命令失败，不新建标签。
        tags: Vec<String>,
        /// 快速添加面板里新建的标签名（N19）：同一个撤销组里建，已有同名的用那一个。
        new_tags: Vec<String>,
        /// 清单项（N19），按顺序。
        checklist: Vec<String>,
    },
    /// Jump Start 输入框：整段文字是日期，带时间时同时设置提醒。
    JumpStart {
        ids: Vec<String>,
        text: String,
    },
    /// 列表中粘贴多行：每行一个任务，`target` 同 `Create`；一个撤销组。
    CreateTodos {
        text: String,
        target: FfiCreateTarget,
        after: Option<String>,
    },
    Undo,
    Redo,
    AddChecklist {
        item: String,
        after: Option<String>,
        titles: Vec<String>,
    },
    EditChecklist {
        id: String,
        title: String,
    },
    ToggleChecklist {
        id: String,
    },
    DeleteChecklist {
        id: String,
    },
    ReorderChecklist {
        id: String,
        after: Option<String>,
        before: Option<String>,
    },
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
    SetTagShortcut {
        id: String,
        shortcut: Option<String>,
    },
    DeleteTag {
        id: String,
    },
    SetTags {
        ids: Vec<String>,
        add: Vec<String>,
        remove: Vec<String>,
    },
    ToggleTag {
        ids: Vec<String>,
        tag: String,
    },
    ReorderHeading {
        id: String,
        after: Option<String>,
        before: Option<String>,
    },
    RenameHeading {
        id: String,
        title: String,
    },
    /// 分组里还有未关闭任务时 `remaining` 必须给。
    ArchiveHeading {
        id: String,
        remaining: Option<FfiRemaining>,
    },
    RestoreHeading {
        id: String,
    },
    ConvertHeading {
        id: String,
    },
    /// 任务转换为项目（N12）：同一个 ID 变成项目，清单项变成里面的任务。几个一起转是一个撤销组（N33）。
    ConvertTodo {
        ids: Vec<String>,
    },
    /// 任务变笔记：ID、位置、日期、标签不变，清单写进备注，截止日期和提醒清掉。
    ConvertToNote {
        ids: Vec<String>,
    },
    /// 笔记变回任务。
    ConvertToTodo {
        ids: Vec<String>,
    },
    /// `status` 只能是 `Completed` / `Canceled`（`Open` 由核心拒绝）；`remaining` 同
    /// `ArchiveHeading`，先用 `open_children` 查数量。
    Close {
        ids: Vec<String>,
        status: FfiItemStatus,
        remaining: Option<FfiRemaining>,
    },
    EmptyTrash,
    /// 提醒（C4）：批量设置 `HH:MM`；没有 When 日期的项同时安排到今天。
    SetReminder {
        ids: Vec<String>,
        time: String,
    },
    ClearReminder {
        ids: Vec<String>,
    },
    /// 点击预测期次的通知：按期次键落实副本、不完成，返回副本 ID（C4）。
    MaterialiseOccurrence {
        id: String,
        date: String,
    },
    /// 「更新规则」（N27）：选中的那一期挪到新的日子，以后的跟着走。先用 `reschedule_question` 判断要不要问；
    /// 「只改这一次」直接发日期命令（`ids` 可以是预测行的 ID）。命令 ID `repeat.reschedule`。
    RescheduleRule {
        ids: Vec<String>,
        to: FfiRescheduleTo,
    },
    /// 标签编辑器里输入新名字回车（G2）：新建标签并加到 `ids` 上，一个撤销组。命令 ID `tag.create`。
    CreateTagOn {
        title: String,
        ids: Vec<String>,
    },
    /// 移动弹窗的「新建项目“…”」（I2）：新建不属于领域的项目并把 `ids` 移进去，一个撤销组。命令 ID `project.create`。
    CreateProjectWith {
        title: String,
        ids: Vec<String>,
    },
    /// 分组标题 ··· 菜单的「移动」（I2）：分组连同任务移到 `project` 末尾，返回分组的新 ID。命令 ID `heading.move`。
    MoveHeading {
        id: String,
        project: String,
    },
    /// 领域改名（L2）。命令 ID `area.rename`。
    RenameArea {
        id: String,
        title: String,
    },
    /// 删除领域（L2）：项目和任务进垃圾箱。先用 `delete_preview(vec![领域 ID])` 确认数量。命令 ID `area.delete`。
    DeleteArea {
        id: String,
    },
    /// 侧边栏里拖动领域（N6）：放在相邻两个领域之间，都不传放到最后；项目跟着走。命令 ID `area.reorder`。
    ReorderArea {
        id: String,
        after: Option<String>,
        before: Option<String>,
    },
    /// 侧边栏里拖动项目（N6）：在 `area`（`None` 是不属于领域）的项目之间排序，换领域同一个撤销组。
    /// 命令 ID `project.reorder`。
    ReorderProject {
        id: String,
        area: Option<String>,
        after: Option<String>,
        before: Option<String>,
    },
    /// 复制项目（L2，模板）：返回副本 ID。命令 ID `project.duplicate`。
    DuplicateProject {
        id: String,
    },
    /// ⌘D（L2）：每项复制一份放在下面，带清单、备注、标签；分组标题（N43）连组里的项一起复制。
    /// 返回第一份副本 ID。命令 ID `todo.duplicate`。
    Duplicate {
        ids: Vec<String>,
    },
    /// 彻底删除这几项（N43，Delete Items › Delete Immediately）：项目连子树、分组标题连组里的项，
    /// 领域忽略。一步撤销（和 `EmptyTrash` 一样）。命令 ID `todo.delete_forever`。
    DeleteForever {
        ids: Vec<String>,
    },
    /// 改完成时间（N43，Edit Items › Completion Date）：`at` 是毫秒，`day` 是它对应的本地日历日
    /// （时区只有平台层知道）。只改已关闭的项；日志按关闭日分组，所以这一项会换组。
    /// 命令 ID `todo.set_completion_date`。
    SetCompletionDate {
        ids: Vec<String>,
        at: i64,
        day: String,
    },
    /// 改创建时间（N43，Edit Items › Creation Date）。命令 ID `todo.set_creation_date`。
    SetCreationDate {
        ids: Vec<String>,
        at: i64,
    },
}

/// RepeatPicker 的内容（只作入参：`SetRepeat` / `EditRepeat` / `repeat_preview`）。
/// `rrule` 是 RFC 5545 子集，可含 `UNTIL` 或 `COUNT`；`lead_days` 仅固定日程
/// （有值时重复日是截止日）。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiRepeatSpec {
    pub mode: FfiRepeatMode,
    pub rrule: String,
    pub anchor: Option<String>,
    pub lead_days: Option<i64>,
    pub reminder_time: Option<String>,
}

/// 一条重复规则。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiRepeatRule {
    pub id: String,
    pub template_id: String,
    pub state: FfiRepeatState,
    pub mode: FfiRepeatMode,
    pub rrule: String,
    pub anchor_date: String,
    pub lead_days: Option<i64>,
    pub reminder_time: Option<String>,
    pub until_date: Option<String>,
    pub remaining_count: Option<i64>,
    pub next_date: Option<String>,
}

impl From<RepeatRule> for FfiRepeatRule {
    fn from(r: RepeatRule) -> Self {
        FfiRepeatRule {
            id: r.id,
            template_id: r.template_id,
            state: r.state.into(),
            mode: r.mode.into(),
            rrule: r.rrule,
            anchor_date: r.anchor_date,
            lead_days: r.lead_days,
            reminder_time: r.reminder_time,
            until_date: r.until_date,
            remaining_count: r.remaining_count,
            next_date: r.next_date,
        }
    }
}

/// 预览的一次：期次、出现日与截止日。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiRepeatPreview {
    pub occurrence_date: String,
    pub appear: String,
    pub deadline: Option<String>,
}

impl From<RepeatPreview> for FfiRepeatPreview {
    fn from(p: RepeatPreview) -> Self {
        FfiRepeatPreview {
            occurrence_date: p.occurrence_date,
            appear: p.appear,
            deadline: p.deadline,
        }
    }
}

/// 重复任务改到哪一天（N27），写法和日期命令一样：`when` 同 `SetWhen`，`step` 同 `ShiftWhen`，
/// `text` 同 `JumpStart`。
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum FfiRescheduleTo {
    When { when: FfiWhenInput },
    Step { step: FfiDayStep },
    Text { text: String },
}

/// 改日期前要问的内容（N27）：哪个重复任务、从哪天到哪天。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiRescheduleQuestion {
    pub template_id: String,
    pub title: String,
    pub from: String,
    pub to: String,
    /// 更新规则以后，那一期的名义重复日（有截止日时就是截止日）。
    pub occurrence_after: String,
}

impl From<RescheduleQuestion> for FfiRescheduleQuestion {
    fn from(q: RescheduleQuestion) -> Self {
        FfiRescheduleQuestion {
            template_id: q.template_id,
            title: q.title,
            from: q.from,
            to: q.to,
            occurrence_after: q.occurrence_after,
        }
    }
}

/// 尚未生成的期次（提醒排期用），期次键是 `(rule_id, occurrence_date)`。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiOccurrence {
    pub rule_id: String,
    pub template_id: String,
    pub title: String,
    pub occurrence_date: String,
    pub appear: String,
    pub deadline: Option<String>,
    pub reminder_time: Option<String>,
}

impl From<Occurrence> for FfiOccurrence {
    fn from(o: Occurrence) -> Self {
        FfiOccurrence {
            rule_id: o.rule_id,
            template_id: o.template_id,
            title: o.title,
            occurrence_date: o.occurrence_date,
            appear: o.appear,
            deadline: o.deadline,
            reminder_time: o.reminder_time,
        }
    }
}

fn repeat_spec(spec: FfiRepeatSpec) -> RepeatSpec {
    RepeatSpec {
        mode: spec.mode.into(),
        rrule: spec.rrule,
        anchor: spec.anchor,
        lead_days: spec.lead_days,
        reminder_time: spec.reminder_time,
    }
}

/// 命令期望的对象版本（design.md §2.1）：界面读到的 `FfiItemRow.version`。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiExpected {
    pub id: String,
    pub version: i64,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiOutcome {
    pub created_id: Option<String>,
    /// 没有改动任何东西：没有提交、没有进撤销栈、没有通知。
    pub unchanged: bool,
    pub change: FfiChange,
}

impl From<&Outcome> for FfiOutcome {
    fn from(o: &Outcome) -> Self {
        FfiOutcome {
            created_id: o.created_id(),
            unchanged: o.unchanged(),
            change: o.change().into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiHistory {
    pub can_undo: bool,
    pub can_redo: bool,
    /// 下一步撤销对应的命令 ID，界面据此生成「撤销完成」。
    pub undo_label: Option<String>,
    pub redo_label: Option<String>,
}

impl From<History> for FfiHistory {
    fn from(h: History) -> Self {
        FfiHistory {
            can_undo: h.can_undo(),
            can_redo: h.can_redo(),
            undo_label: h.undo_label().map(Into::into),
            redo_label: h.redo_label().map(Into::into),
        }
    }
}

/// 显示简介（N26）：字段同核心的 `ItemInfo`，时间是 UTC 毫秒。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiItemInfo {
    pub id: String,
    pub kind: FfiItemKind,
    pub title: String,
    pub status: FfiItemStatus,
    pub created_at: i64,
    pub updated_at: i64,
    /// 完成或取消的时间（看 `status`）。
    pub closed_at: Option<i64>,
    pub logged_at: Option<i64>,
    pub trashed_at: Option<i64>,
}

impl From<ItemInfo> for FfiItemInfo {
    fn from(i: ItemInfo) -> Self {
        FfiItemInfo {
            id: i.id,
            kind: i.kind.into(),
            title: i.title,
            status: i.status.into(),
            created_at: i.created_at,
            updated_at: i.updated_at,
            closed_at: i.closed_at,
            logged_at: i.logged_at,
            trashed_at: i.trashed_at,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiSnapshot {
    pub path: String,
    pub kind: FfiSnapshotKind,
    pub app_version: String,
    pub schema_version: i64,
    /// UTC 毫秒。
    pub created_at: i64,
    pub local_day: Option<String>,
}

impl From<SnapshotInfo> for FfiSnapshot {
    fn from(s: SnapshotInfo) -> Self {
        FfiSnapshot {
            path: s.path.to_string_lossy().into_owned(),
            kind: s.kind.into(),
            app_version: s.app_version,
            schema_version: s.schema_version,
            created_at: s.created_at,
            local_day: s.local_day,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiDayReport {
    pub previous_day: Option<String>,
    pub today: String,
    pub day_changed: bool,
    pub clock_went_back: bool,
    pub archived: Vec<String>,
    pub generated: Vec<String>,
    pub snapshot: Option<FfiSnapshot>,
    pub snapshot_error: Option<String>,
    pub reconcile_reminders: bool,
}

impl From<DayReport> for FfiDayReport {
    fn from(r: DayReport) -> Self {
        FfiDayReport {
            previous_day: r.previous_day,
            today: r.today,
            day_changed: r.day_changed,
            clock_went_back: r.clock_went_back,
            archived: r.archived,
            generated: r.generated,
            snapshot: r.snapshot.map(Into::into),
            snapshot_error: r.snapshot_error,
            reconcile_reminders: r.reconcile_reminders,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiSearchHit {
    pub id: String,
    pub kind: FfiSearchHitKind,
    pub title: String,
    /// 两值：取消按已关闭报告。
    pub status: FfiStatus,
    pub in_title: bool,
    /// 分组标题或任务所在的项目。
    pub project_id: Option<String>,
    /// 已在日志里（只有 `full` 会返回）。
    pub logged: bool,
    /// 标题里的高亮（UTF-16 偏移，落在字素边界）。
    pub title_ranges: Vec<FfiTextRange>,
    /// 只在正文命中时：命中的那一行原文。
    pub snippet: Option<String>,
    pub snippet_ranges: Vec<FfiTextRange>,
}

impl From<SearchHit> for FfiSearchHit {
    fn from(h: SearchHit) -> Self {
        let (snippet, snippet_ranges) = match h.snippet {
            Some(s) => (Some(s.text), s.ranges.into_iter().map(Into::into).collect()),
            None => (None, Vec::new()),
        };
        FfiSearchHit {
            id: h.id,
            kind: h.kind.into(),
            title: h.title,
            status: h.status.into(),
            in_title: h.in_title,
            project_id: h.project_id,
            logged: h.logged,
            title_ranges: h.title_ranges.into_iter().map(Into::into).collect(),
            snippet,
            snippet_ranges,
        }
    }
}

/// 一段高亮：UTF-16 偏移和长度（Swift `NSRange`、C# `string` 直接可用）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FfiTextRange {
    pub start: u64,
    pub len: u64,
}

impl From<TextRange> for FfiTextRange {
    fn from(r: TextRange) -> Self {
        FfiTextRange {
            start: r.start as u64,
            len: r.len as u64,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiChecklistItem {
    pub id: String,
    pub title: String,
    pub done: bool,
}

impl From<ChecklistRow> for FfiChecklistItem {
    fn from(c: ChecklistRow) -> Self {
        FfiChecklistItem {
            id: c.id,
            title: c.title,
            done: c.done,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiTag {
    pub id: String,
    pub title: String,
    pub parent_id: Option<String>,
    pub shortcut: Option<String>,
}

impl From<TagRow> for FfiTag {
    fn from(t: TagRow) -> Self {
        FfiTag {
            id: t.id,
            title: t.title,
            parent_id: t.parent_id,
            shortcut: t.shortcut,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiTagState {
    pub tag_id: String,
    /// 选中项里部分有：标签窗口显示混合态（UX09）。
    pub mixed: bool,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiHeading {
    pub id: String,
    pub project_id: String,
    pub title: String,
    pub archived: bool,
    pub open: u64,
    pub total: u64,
    pub version: i64,
}

impl From<HeadingRow> for FfiHeading {
    fn from(h: HeadingRow) -> Self {
        FfiHeading {
            id: h.id,
            project_id: h.project_id,
            title: h.title,
            archived: h.archived,
            open: h.open as u64,
            total: h.total as u64,
            version: h.version,
        }
    }
}

/// 列表页：分组、筛选条里的标签、以后的项的数量。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiListPage {
    pub sections: Vec<FfiSection>,
    pub tags: Vec<String>,
    pub hidden_later: u64,
}

/// 继续搜索的结果页（K4）：筛选条里的标签（含继承的）和筛选后的结果。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiSearchPage {
    pub tags: Vec<String>,
    pub hits: Vec<FfiSearchHit>,
}

/// 粘贴列表变成清单（ui-design.md §5.19）。返回 `None` 表示照常粘贴文本。
#[uniffi::export]
pub fn checklist_lines_from_paste(
    text: String,
    target: FfiPasteTarget,
) -> Result<Option<Vec<String>>, FfiError> {
    Ok(errand_core::checklist_lines_from_paste(
        &text,
        target.into(),
    ))
}

/// 查询在原文里的高亮（UTF-16 偏移、字素边界），界面高亮自己的文本时用。
#[uniffi::export]
pub fn highlight_ranges(text: String, query: String) -> Vec<FfiTextRange> {
    errand_core::highlight_ranges(&text, &query)
        .into_iter()
        .map(Into::into)
        .collect()
}

/// 命令目录的一条，字段同 `core/fixtures/commands/catalog.json`。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiCommandSpec {
    pub id: String,
    pub resource_key: String,
    pub group: FfiGroup,
    pub scope: FfiScope,
    pub batch: bool,
    pub requires_selection: bool,
    pub requirement: String,
    pub milestone: FfiMilestone,
    pub enabled: bool,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiCommandCatalog {
    pub current_milestone: FfiMilestone,
    pub commands: Vec<FfiCommandSpec>,
}

/// 命令目录（B4）：菜单、帮助面板、键位表都从它生成。
#[uniffi::export]
pub fn command_catalog() -> FfiCommandCatalog {
    FfiCommandCatalog {
        current_milestone: commands::CURRENT_MILESTONE.into(),
        commands: commands::catalog()
            .iter()
            .map(|c| FfiCommandSpec {
                id: c.id.into(),
                resource_key: c.resource_key.into(),
                group: c.group.into(),
                scope: c.scope.into(),
                batch: c.batch,
                requires_selection: c.requires_selection,
                requirement: c.requirement.into(),
                milestone: c.milestone.into(),
                enabled: c.is_enabled(),
            })
            .collect(),
    }
}

/// 全部稳定错误码。Swift / C# 的本地化表按 `error.<code>` 提供文案，测试用它检查没有漏翻。
#[uniffi::export]
pub fn error_codes() -> Vec<String> {
    const ALL: [ErrorCode; 10] = [
        ErrorCode::NotFound,
        ErrorCode::Storage,
        ErrorCode::SchemaTooNew,
        ErrorCode::NothingToUndo,
        ErrorCode::NothingToRedo,
        ErrorCode::Conflict,
        ErrorCode::SnapshotInvalid,
        ErrorCode::InvalidArgument,
        ErrorCode::RestoreTargetMissing,
        ErrorCode::ExternalAddDisabled,
    ];
    // 穷举 match：核心新增错误码时这里编译失败，提醒把它加进 ALL 并补上两端的文案。
    let _exhaustive = |c: ErrorCode| match c {
        ErrorCode::NotFound
        | ErrorCode::Storage
        | ErrorCode::SchemaTooNew
        | ErrorCode::NothingToUndo
        | ErrorCode::NothingToRedo
        | ErrorCode::Conflict
        | ErrorCode::SnapshotInvalid
        | ErrorCode::InvalidArgument
        | ErrorCode::RestoreTargetMissing
        | ErrorCode::ExternalAddDisabled => (),
    };
    ALL.iter().map(|c| c.as_str().to_owned()).collect()
}

/// 一个命令的稳定命令 ID（撤销菜单、契约样例用）。参数不合法时返回 `invalid_argument`。
#[uniffi::export]
pub fn command_id(command: FfiCommand) -> Result<String, FfiError> {
    Ok(to_command(command)?.id().into())
}

/// 界面层实现的回调。会在任意线程调用，界面层自行切回主线程。
#[uniffi::export(with_foreign)]
pub trait ChangeListener: Send + Sync {
    fn on_change(&self, change: FfiChange);
}

/// 核心句柄。核心本身不是线程安全的，这里用锁串行化。
/// 核心的变更（命令、DayClock、恢复）先进待投递队列，释放核心锁之后才调用界面层的监听器，
/// 所以界面层在回调里再调核心不会死锁。
#[derive(uniffi::Object)]
pub struct ErrandCore {
    core: Mutex<Core>,
    clock: HandleClock,
    pending: Arc<Mutex<Vec<ChangeSet>>>,
    listeners: Mutex<Vec<(u64, Arc<dyn ChangeListener>)>>,
    next_token: AtomicU64,
}

#[uniffi::export]
impl ErrandCore {
    /// 内存库 + 可推进的时钟：测试与契约样例使用。`time` 为 `HH:MM`：只有时间的 When 候选按它判断今天还来不来得及（K2）。
    #[uniffi::constructor]
    pub fn open_in_memory(day: String, time: String) -> Result<Arc<Self>, FfiError> {
        if crate::clock::parse_hhmm(&time).is_none() {
            return Err(invalid_argument(format!("`{time}` is not HH:MM")));
        }
        let clock = HandleClock::Manual(ManualClock::at(&day, &time));
        let core = Core::open_in_memory(clock.clone())?;
        Ok(Self::wrap(core, clock))
    }

    /// 打开（或新建）磁盘库：迁移、收尾被打断的恢复。`day` 为空时读系统时间（应用用这个），
    /// 给定时用可推进的时钟（测试用，见 `set_today`）。
    #[uniffi::constructor]
    pub fn open(path: String, day: Option<String>) -> Result<Arc<Self>, FfiError> {
        let clock = match day {
            Some(day) => HandleClock::Manual(ManualClock::new(&day)),
            None => HandleClock::System,
        };
        let core = Core::open(Path::new(&path), clock.clone())?;
        Ok(Self::wrap(core, clock))
    }

    /// 只读打开一个已经存在的库（N42：桌面小组件读共享容器里的副本）。查询照常，写命令返回
    /// `storage`；不新建、不迁移、不把结构对不上的库移开。`day` 同 `open`。
    #[uniffi::constructor]
    pub fn open_read_only(path: String, day: Option<String>) -> Result<Arc<Self>, FfiError> {
        let clock = match day {
            Some(day) => HandleClock::Manual(ManualClock::new(&day)),
            None => HandleClock::System,
        };
        let core = Core::open_read_only(Path::new(&path), clock.clone())?;
        Ok(Self::wrap(core, clock))
    }

    /// 把当前库完整地写一份到 `to`（N42：应用把副本放进小组件的共享容器，扩展只读它）。
    /// 原库照常读写；已有的旧副本被换掉。
    pub fn write_copy(&self, to: String) -> Result<(), FfiError> {
        self.core
            .lock()
            .expect("core lock")
            .write_copy(Path::new(&to))?;
        Ok(())
    }

    /// 订阅变更通知，返回订阅令牌；窗口销毁时用它取消订阅（design.md §2.1）。
    pub fn subscribe(&self, listener: Arc<dyn ChangeListener>) -> u64 {
        let token = self.next_token.fetch_add(1, Ordering::Relaxed);
        self.listeners
            .lock()
            .expect("listeners lock")
            .push((token, listener));
        token
    }

    /// 打开时原来的库因结构和这个版本不兼容（正式版之前的旧库）被移到了哪里；没有移就是空。
    /// 原位置已经是一个新的空库，旧文件不删。界面层据此记日志。
    pub fn set_aside_library(&self) -> Option<String> {
        self.core
            .lock()
            .expect("core lock")
            .set_aside_library()
            .map(|p| p.display().to_string())
    }

    /// 取消订阅。令牌不存在（已取消过）时返回 false，不报错。
    pub fn unsubscribe(&self, token: u64) -> bool {
        let mut listeners = self.listeners.lock().expect("listeners lock");
        let before = listeners.len();
        listeners.retain(|(t, _)| *t != token);
        listeners.len() != before
    }

    /// A0：收件箱新建。
    pub fn create_todo(&self, title: String) -> Result<String, FfiError> {
        let outcome = self.run(Command::CreateTodo { title }, &[])?;
        Ok(outcome.created_id().expect("create returns an id"))
    }

    /// A0：完成。
    pub fn complete(&self, ids: Vec<String>) -> Result<(), FfiError> {
        self.run(Command::Complete { ids }, &[]).map(|_| ())
    }

    /// 执行写命令。`expected` 非空时先校验对象版本，不符返回 `conflict`、不写入。
    pub fn execute(
        &self,
        command: FfiCommand,
        expected: Vec<FfiExpected>,
    ) -> Result<FfiOutcome, FfiError> {
        let command = to_command(command)?;
        let expected: Vec<Expected> = expected
            .into_iter()
            .map(|e| Expected {
                id: e.id,
                version: e.version,
            })
            .collect();
        Ok((&self.run(command, &expected)?).into())
    }

    /// A0 契约的扁平查询（系统视图）。N60：视图是枚举，不再有「不认识的视图」这条路。
    pub fn query(&self, view: FfiView) -> Result<Vec<FfiTodoRow>, FfiError> {
        let rows = self.core.lock().expect("core lock").query(view.into())?;
        Ok(rows
            .into_iter()
            .map(|r| FfiTodoRow {
                id: r.id,
                title: r.title,
                status: r.status.into(),
                closed_day: r.closed_day,
            })
            .collect())
    }

    /// 一个列表的分组与行，按显示顺序。N60：键是枚举，只有空容器 ID 还要校验。
    pub fn view(&self, key: FfiViewKey) -> Result<Vec<FfiSection>, FfiError> {
        let key = key.try_into()?;
        let result = self.core.lock().expect("core lock").view(&key)?;
        Ok(result.sections.into_iter().map(Into::into).collect())
    }

    /// 一行的当前值（含版本号）。
    pub fn item(&self, id: String) -> Result<FfiItemRow, FfiError> {
        Ok(self.core.lock().expect("core lock").item(&id)?.into())
    }

    /// 一行的当前值，计划里的预测行（`模板ID@期次`）也算：核心用模板的内容加这一期的日子合成。
    /// 非预测 ID 与 `item` 相同。
    pub fn item_or_forecast(&self, id: String) -> Result<FfiItemRow, FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .item_or_forecast(&id)?
            .into())
    }

    /// 模板下一期的出现日（「重复」列表行首的日期块）：暂停、等待中、停止、没有下一期为 `None`。
    pub fn next_appear(&self, id: String) -> Result<Option<String>, FfiError> {
        Ok(self.core.lock().expect("core lock").next_appear(&id)?)
    }

    /// 显示简介（N26）：一项的几个时间，只读。
    pub fn item_info(&self, id: String) -> Result<FfiItemInfo, FfiError> {
        Ok(self.core.lock().expect("core lock").item_info(&id)?.into())
    }

    /// 拷贝为 JSON（N30）：Things URL scheme `json` 命令的格式，按给的顺序一个数组。
    /// `ids` 可以有计划里的预测行（`模板ID@期次`）。
    pub fn copy_as_json(&self, ids: Vec<String>) -> Result<String, FfiError> {
        Ok(self.core.lock().expect("core lock").copy_as_json(&ids)?)
    }

    /// 拷贝为纯文本（N30）。`deadline_label` 是截止日前面的文字（界面的语言）。
    pub fn copy_as_text(
        &self,
        ids: Vec<String>,
        deadline_label: String,
    ) -> Result<String, FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .copy_as_text(&ids, &deadline_label)?)
    }

    pub fn sidebar(&self) -> Result<FfiSidebar, FfiError> {
        let sidebar = self.core.lock().expect("core lock").sidebar()?;
        Ok(FfiSidebar {
            counts: sidebar
                .counts
                .into_iter()
                .map(|(v, n)| FfiViewCount {
                    view: v.as_str().into(),
                    count: n as u64,
                })
                .collect(),
            areas: sidebar.areas.into_iter().map(Into::into).collect(),
            projects: sidebar.projects.into_iter().map(Into::into).collect(),
            today_due: sidebar.today_due as u64,
            later_projects: sidebar.later_projects.into_iter().map(Into::into).collect(),
            trash_items: sidebar.trash_items as u64,
            inbox_due: sidebar.inbox_due as u64,
        })
    }

    /// 删除前的影响说明（UX07），只读。
    pub fn delete_preview(&self, ids: Vec<String>) -> Result<FfiDeletePreview, FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .delete_preview(&ids)?
            .into())
    }

    /// 搜索。`QuickFind` 只看标题（最多 8 条任务），`Full` 连备注、清单一起看。
    pub fn search(
        &self,
        query: String,
        scope: FfiSearchScope,
    ) -> Result<Vec<FfiSearchHit>, FfiError> {
        let hits = self
            .core
            .lock()
            .expect("core lock")
            .search(&query, scope.into())?;
        Ok(hits.into_iter().map(Into::into).collect())
    }

    /// 继续搜索的结果页（K4）：`tags` 是顶部的标签筛选（含继承的标签），几个标签是交集（N44）。
    pub fn search_page(
        &self,
        query: String,
        scope: FfiSearchScope,
        tags: Vec<String>,
    ) -> Result<FfiSearchPage, FfiError> {
        let page = self
            .core
            .lock()
            .expect("core lock")
            .search_page(&query, scope.into(), &tags)?;
        Ok(FfiSearchPage {
            tags: page.tags,
            hits: page.hits.into_iter().map(Into::into).collect(),
        })
    }

    /// 一个任务的清单子项，按顺序。
    pub fn checklist(&self, item: String) -> Result<Vec<FfiChecklistItem>, FfiError> {
        let rows = self.core.lock().expect("core lock").checklist(&item)?;
        Ok(rows.into_iter().map(Into::into).collect())
    }

    /// 全部标签：父标签在前，子标签紧随。
    pub fn tags(&self) -> Result<Vec<FfiTag>, FfiError> {
        let rows = self.core.lock().expect("core lock").tags()?;
        Ok(rows.into_iter().map(Into::into).collect())
    }

    /// 多选编辑标签的勾选状态（UX09），只读。
    pub fn tag_states(&self, ids: Vec<String>) -> Result<Vec<FfiTagState>, FfiError> {
        let states = self.core.lock().expect("core lock").tag_states(&ids)?;
        Ok(states
            .into_iter()
            .map(|s| FfiTagState {
                tag_id: s.tag_id,
                mixed: s.mixed,
            })
            .collect())
    }

    /// 项目的分组标题，含已归档的。
    pub fn headings(&self, project: String) -> Result<Vec<FfiHeading>, FfiError> {
        let rows = self.core.lock().expect("core lock").headings(&project)?;
        Ok(rows.into_iter().map(Into::into).collect())
    }

    /// 关闭这些项会留下的未关闭子项合计（批量时只问一次），只读。
    pub fn open_children(&self, ids: Vec<String>) -> Result<u64, FfiError> {
        Ok(self.core.lock().expect("core lock").open_children(&ids)? as u64)
    }

    /// Find Items（N43，Things 文章 9596775）：按筛选找项，返回 ID，顺序就是结果顺序。
    /// 只读；界面上的搜索（`search`、`search_page`）不受影响。
    pub fn find_items(&self, query: FfiFindQuery) -> Result<Vec<String>, FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .find_items(&find_query(query)?)?)
    }

    /// 「清空垃圾箱」确认框的数量，只读。
    pub fn empty_trash_preview(&self) -> Result<FfiDeletePreview, FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .empty_trash_preview()?
            .into())
    }

    /// 列表页：`key` 是视图键，或全应用标签页、「有截止日期」、「明天」、某一天的页、
    /// 「笔记」、「已归档项目」（按月分组，N34）、特殊列表（N44：成员就是这几项，按这个顺序）。
    /// N60：键是枚举，只有空标签／容器 ID 还要校验。
    /// `tags` 是顶部的标签筛选，几个标签是交集（Things：⌘-点按加选）；`hide_later` 只在项目和领域里生效。
    pub fn list_page(
        &self,
        key: FfiPageKey,
        tags: Vec<String>,
        hide_later: bool,
    ) -> Result<FfiListPage, FfiError> {
        let key = key.try_into()?;
        let page = self.core.lock().expect("core lock").list_page(&ListQuery {
            key,
            tags,
            hide_later,
        })?;
        Ok(FfiListPage {
            sections: page.sections.into_iter().map(Into::into).collect(),
            tags: page.tags,
            hidden_later: page.hidden_later as u64,
        })
    }

    /// ⇧⌘E 的全局偏好，不进撤销栈、不发变更通知。
    pub fn set_hide_later(&self, hide: bool) -> Result<(), FfiError> {
        Ok(self.core.lock().expect("core lock").set_hide_later(hide)?)
    }

    pub fn hide_later(&self) -> Result<bool, FfiError> {
        Ok(self.core.lock().expect("core lock").hide_later()?)
    }

    /// 「在今天列表中分组」（K4）：全局偏好，不进撤销栈、不发变更通知。
    pub fn set_group_today(&self, on: bool) -> Result<(), FfiError> {
        Ok(self.core.lock().expect("core lock").set_group_today(on)?)
    }

    pub fn group_today(&self) -> Result<bool, FfiError> {
        Ok(self.core.lock().expect("core lock").group_today()?)
    }

    /// 存窗口布局（N2）：整体替换，`windows` 从后到前、key 窗口在最后。本机的界面状态：
    /// 不进撤销栈、不发变更通知、不进搜索，将来也不同步。
    pub fn save_window_layout(&self, windows: Vec<FfiWindowState>) -> Result<(), FfiError> {
        let windows: Vec<WindowState> = windows.into_iter().map(Into::into).collect();
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .save_window_layout(&windows)?)
    }

    /// 上次存下的窗口布局，顺序同上；列表已经不在的窗口换成 `today`。新库是空的。
    pub fn window_layout(&self) -> Result<Vec<FfiWindowState>, FfiError> {
        let windows = self.core.lock().expect("core lock").window_layout()?;
        Ok(windows.into_iter().map(Into::into).collect())
    }

    pub fn history(&self) -> FfiHistory {
        self.core.lock().expect("core lock").history().into()
    }

    /// 新库的默认标签，每个库只建一次，删掉后不再出现（G2）。`titles` 是界面语言的名字。
    /// 不进撤销栈、不发变更通知。返回新建的标签 ID。
    pub fn seed_default_tags(&self, titles: Vec<String>) -> Result<Vec<String>, FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .seed_default_tags(&titles)?)
    }

    /// 只影响之后关闭的项，不发变更通知。
    pub fn set_log_mode(&self, mode: FfiLogMode) -> Result<(), FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .set_log_mode(mode.into())?)
    }

    /// 有没有已关闭、还等在列表里没入日志的项（N39）。
    pub fn has_unlogged(&self) -> Result<bool, FfiError> {
        Ok(self.core.lock().expect("core lock").has_unlogged()?)
    }

    pub fn log_mode(&self) -> Result<FfiLogMode, FfiError> {
        Ok(self.core.lock().expect("core lock").log_mode()?.into())
    }

    /// DayClock：界面层在启动、每分钟、系统唤醒和时区变化时调用；
    /// 日期变化时通过监听器通知受影响的视图。
    pub fn notify_system_event(&self, event: FfiSystemEvent) -> Result<FfiDayReport, FfiError> {
        Ok(self
            .writing(|core| core.notify_system_event(event.into()))?
            .into())
    }

    /// 时钟眼里的今天（`YYYY-MM-DD`）。
    pub fn today(&self) -> String {
        self.clock.today()
    }

    /// 测试与契约样例：把可推进的时钟改到另一天，随后用 `notify_system_event` 通知核心。
    /// 读系统时间的句柄不能改，返回 `invalid_argument`。
    pub fn set_today(&self, day: String) -> Result<(), FfiError> {
        if !is_calendar_day(&day) {
            return Err(invalid_argument(format!("`{day}` is not YYYY-MM-DD")));
        }
        match &self.clock {
            HandleClock::Manual(c) => {
                c.set(&day);
                Ok(())
            }
            HandleClock::System => Err(invalid_argument(
                "this library follows the system clock".into(),
            )),
        }
    }

    /// 立即做一份每日快照。内存库返回 `storage`。
    pub fn snapshot(&self) -> Result<FfiSnapshot, FfiError> {
        Ok(self.core.lock().expect("core lock").snapshot()?.into())
    }

    /// 今天还没有每日快照时做一份。
    pub fn snapshot_if_due(&self) -> Result<Option<FfiSnapshot>, FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .snapshot_if_due()?
            .map(Into::into))
    }

    /// 已发布的快照，按时间从旧到新。
    pub fn snapshots(&self) -> Result<Vec<FfiSnapshot>, FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .snapshots()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// 用快照替换当前库（design.md §6.1）。成功后撤销栈清空，监听器收到全部视图的变更。
    pub fn restore(&self, path: String) -> Result<FfiChange, FfiError> {
        Ok((&self.writing(|core| core.restore(Path::new(&path)))?).into())
    }

    /// 模板或副本的重复规则；普通项返回 `not_found`。
    pub fn repeat_rule(&self, id: String) -> Result<FfiRepeatRule, FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .repeat_rule(&id)?
            .into())
    }

    /// 一条规则已生成的副本（含已关闭、垃圾箱里的），按期次。
    pub fn repeat_copies(&self, rule_id: String) -> Result<Vec<FfiItemRow>, FfiError> {
        let rows = self
            .core
            .lock()
            .expect("core lock")
            .repeat_copies(&rule_id)?;
        Ok(rows.into_iter().map(Into::into).collect())
    }

    /// 「重复任务」列表：未回收的模板。
    pub fn repeat_templates(&self) -> Result<Vec<FfiItemRow>, FfiError> {
        let rows = self.core.lock().expect("core lock").repeat_templates()?;
        Ok(rows.into_iter().map(Into::into).collect())
    }

    /// 「重复」列表（I4）：模板按领域、项目分组，组内按下一次出现日；暂停和等待中的在最后的
    /// `paused` 组。行的 `next_appear` 是下一次出现日。
    pub fn repeating_list(&self) -> Result<Vec<FfiSection>, FfiError> {
        let result = self.core.lock().expect("core lock").repeating_list()?;
        Ok(result.sections.into_iter().map(Into::into).collect())
    }

    /// 「所有项目」（K3）：不在领域里的项目（`plain`），每个领域一组（`area`），各自后面跟着以后的项目
    /// （`later`，`container_id` 是领域），最后是已关闭的项目（`logged`）。行的 `project_open` /
    /// `project_completed` 是进度（不含已取消）。
    pub fn all_projects(&self) -> Result<Vec<FfiSection>, FfiError> {
        let result = self.core.lock().expect("core lock").all_projects()?;
        Ok(result.sections.into_iter().map(Into::into).collect())
    }

    /// 「有截止日期」（N17）：带截止日的任务和项目，`overdue` 组、逐日 `day`、按月 `month`、按年 `year`。
    /// 标签筛选用 `list_page("deadlines", tags: tag.into_iter().collect(), false)`。
    pub fn deadlines(&self) -> Result<Vec<FfiSection>, FfiError> {
        let result = self.core.lock().expect("core lock").deadlines()?;
        Ok(result.sections.into_iter().map(Into::into).collect())
    }

    /// RepeatPicker 实时预览：固定日程最多 4 次；完成后模式一次（今天完成 → 下次）。
    pub fn repeat_preview(&self, spec: FfiRepeatSpec) -> Result<Vec<FfiRepeatPreview>, FfiError> {
        let spec = repeat_spec(spec);
        let p = self.core.lock().expect("core lock").repeat_preview(&spec)?;
        Ok(p.into_iter().map(Into::into).collect())
    }

    /// 改日期之前：要不要问「只改这一次 / 更新规则」（N27）。空：直接发日期命令。
    pub fn reschedule_question(
        &self,
        ids: Vec<String>,
        to: FfiRescheduleTo,
    ) -> Result<Option<FfiRescheduleQuestion>, FfiError> {
        let to = reschedule_to(to);
        let q = self
            .core
            .lock()
            .expect("core lock")
            .reschedule_question(&ids, &to)?;
        Ok(q.map(Into::into))
    }

    /// 提醒排期（C4）：出现日在 `[from, to]` 内、尚未生成也未跳过的期次。
    pub fn occurrences_between(
        &self,
        from: String,
        to: String,
    ) -> Result<Vec<FfiOccurrence>, FfiError> {
        let o = self
            .core
            .lock()
            .expect("core lock")
            .occurrences_between(&from, &to)?;
        Ok(o.into_iter().map(Into::into).collect())
    }
}

impl ErrandCore {
    fn wrap(core: Core, clock: HandleClock) -> Arc<Self> {
        let pending: Arc<Mutex<Vec<ChangeSet>>> = Arc::default();
        let sink = pending.clone();
        core.subscribe(Box::new(move |change| {
            sink.lock().expect("pending lock").push(change.clone());
        }));
        Arc::new(Self {
            core: Mutex::new(core),
            clock,
            pending,
            listeners: Mutex::default(),
            next_token: AtomicU64::new(1),
        })
    }

    fn run(&self, command: Command, expected: &[Expected]) -> Result<Outcome, FfiError> {
        Ok(self.writing(|core| core.execute_expecting(command, expected))?)
    }

    /// 在核心锁里执行一次可能产生变更的调用，在同一把锁里取走它产生的变更，
    /// 释放锁之后在调用线程上交给监听器：每个调用只投递自己的变更，返回前投递完。
    fn writing<T>(
        &self,
        f: impl FnOnce(&mut Core) -> Result<T, CoreError>,
    ) -> Result<T, CoreError> {
        let (result, changes) = {
            let mut core = self.core.lock().expect("core lock");
            let result = f(&mut core);
            let changes = std::mem::take(&mut *self.pending.lock().expect("pending lock"));
            (result, changes)
        };
        self.deliver(&changes);
        result
    }

    fn deliver(&self, changes: &[ChangeSet]) {
        if changes.is_empty() {
            return;
        }
        let listeners = self.listeners.lock().expect("listeners lock").clone();
        for change in changes {
            let change = FfiChange::from(change);
            for (token, listener) in &listeners {
                // 命令已经提交：监听器出错（界面层抛异常在这里表现为 panic）只记日志，
                // 不改变命令结果，也不影响其他监听器；否则调用方会以为失败而重试。
                let delivered =
                    catch_unwind(AssertUnwindSafe(|| listener.on_change(change.clone())));
                if delivered.is_err() {
                    eprintln!(
                        "errand: listener {token} failed on revision {}; command result unchanged",
                        change.revision
                    );
                }
            }
        }
    }
}

/// 排序列表：穷尽映射，没有「不认识的值」这条路（N60 删掉了最后一个 `unknown()`）。
fn order_list(list: FfiOrderList) -> Result<OrderList, FfiError> {
    Ok(match list {
        FfiOrderList::Today => OrderList::Today,
        FfiOrderList::Evening => OrderList::Evening,
        FfiOrderList::Inbox => OrderList::Inbox,
        FfiOrderList::Anytime => OrderList::Anytime,
        FfiOrderList::Someday => OrderList::Someday,
        FfiOrderList::Area { id } => OrderList::Area(id),
        FfiOrderList::Project { id } => OrderList::Project(id),
        FfiOrderList::Heading { id } => OrderList::Heading(id),
        FfiOrderList::On { date } => OrderList::On(date),
        FfiOrderList::AnytimeGroup { group } => OrderList::AnytimeGroup(order_group(group)?),
        FfiOrderList::SomedayGroup { group } => OrderList::SomedayGroup(order_group(group)?),
    })
}

/// 随时、某天里的一个分组：`None` 是最前面没有容器的那一组，否则只接受领域或项目。
/// 分组标题不是分组（核心也不接受）：这是合法输入校验，和空 ID 一样显式拒绝。
fn order_group(group: Option<FfiListKey>) -> Result<Option<ListKey>, FfiError> {
    let Some(key) = group else { return Ok(None) };
    match ListKey::try_from(key)? {
        k @ (ListKey::Area(_) | ListKey::Project(_)) => Ok(Some(k)),
        ListKey::Heading(_) => Err(invalid_argument(
            "a heading is not an ordered list group".into(),
        )),
    }
}

fn reschedule_to(to: FfiRescheduleTo) -> RescheduleTo {
    match to {
        FfiRescheduleTo::When { when } => RescheduleTo::When(when.into()),
        FfiRescheduleTo::Step { step } => RescheduleTo::Step(step.into()),
        FfiRescheduleTo::Text { text } => RescheduleTo::Text(text),
    }
}

fn is_calendar_day(s: &str) -> bool {
    let parts: Vec<&str> = s.split('-').collect();
    matches!(parts.as_slice(), [y, m, d]
        if y.len() == 4 && m.len() == 2 && d.len() == 2
            && [y, m, d].iter().all(|p| p.bytes().all(|b| b.is_ascii_digit()))
            && (1..=12).contains(&m.parse::<u32>().unwrap_or(0))
            && (1..=31).contains(&d.parse::<u32>().unwrap_or(0)))
}

#[cfg(test)]
mod to_command_probe;
#[cfg(test)]
mod to_command_tests;

fn to_command(command: FfiCommand) -> Result<Command, FfiError> {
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

/// Find Items 的筛选（N43）。空字段不筛；标签给 ID。区间两端都含，两端相同就是「等于这一刻」。
/// 创建 / 修改 / 完成用毫秒；提醒用本地墙上时间 `YYYY-MM-DDTHH:MM`（核心里提醒是「开始日 + 时刻」，
/// 没有绝对时间戳，换算由平台层做）。`sort`：`title` / `start` / `reminder` / `deadline` /
/// `completion` / `creation` / `modification` / `random`；空是库里的手动顺序。`limit` 上限 500。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiFindQuery {
    pub kind: Option<FfiFindKind>,
    pub title: Option<String>,
    pub notes: Option<String>,
    pub parent_id: Option<String>,
    pub is_inbox: Option<bool>,
    pub start: Option<FfiFindStart>,
    pub start_date: Option<String>,
    pub evening: Option<bool>,
    pub reminder_from: Option<String>,
    pub reminder_to: Option<String>,
    pub deadline: Option<String>,
    pub tag: Option<String>,
    pub all_matching_tags: Option<String>,
    pub status: Option<FfiItemStatus>,
    pub completion_from: Option<i64>,
    pub completion_to: Option<i64>,
    pub is_logged: Option<bool>,
    pub creation_from: Option<i64>,
    pub creation_to: Option<i64>,
    pub modification_from: Option<i64>,
    pub modification_to: Option<i64>,
    pub id: Option<String>,
    pub sort: Option<FfiFindSort>,
    pub limit: u32,
}

/// 四个筛选都是穷尽映射，没有「不认识的值」这条路（N58 删掉了原来的四个 `unknown()`）。
fn find_query(q: FfiFindQuery) -> Result<FindQuery, FfiError> {
    let kind = q.kind.map(Into::into);
    let start = q.start.map(Into::into);
    let sort = q.sort.map(Into::into);
    let status = q.status.map(Into::into);
    let range = |from: Option<i64>, to: Option<i64>| {
        (from.is_some() || to.is_some()).then_some(StampRange { from, to })
    };
    Ok(FindQuery {
        kind,
        title: q.title,
        notes: q.notes,
        parent_id: q.parent_id,
        is_inbox: q.is_inbox,
        start,
        start_date: q.start_date,
        evening: q.evening,
        reminder_date: (q.reminder_from.is_some() || q.reminder_to.is_some()).then_some(
            ReminderRange {
                from: q.reminder_from,
                to: q.reminder_to,
            },
        ),
        deadline: q.deadline,
        tag: q.tag,
        all_matching_tags: q.all_matching_tags,
        status,
        completion_date: range(q.completion_from, q.completion_to),
        is_logged: q.is_logged,
        creation_date: range(q.creation_from, q.creation_to),
        modification_date: range(q.modification_from, q.modification_to),
        id: q.id,
        sort,
        limit: (q.limit as usize).min(FIND_LIMIT),
    })
}

// ---- C2：录入 ----

/// 原文里的一段，下标按 UTF-16（Swift `NSString`、C# `string` 的下标）。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiSpan {
    pub start: u32,
    pub end: u32,
    pub text: String,
}

/// 日期预览（快速添加、Jump Start 边输入边显示）。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiDateParse {
    /// 去掉识别片段后的标题。
    pub title: String,
    /// 识别出的 When（`On` 自带日子）；没识别出为空。
    pub when: Option<FfiParsedWhen>,
    pub reminder_time: Option<String>,
    /// 识别出的片段：界面高亮，用户可以逐段撤回（放进 `ignored` 重新解析）。
    pub spans: Vec<FfiSpan>,
    /// 写法像日期但不存在（2 月 30 日）：留在标题里，界面提示（UX10）。
    pub rejected: Vec<FfiSpan>,
}

/// 快速查找里输入的日期（N34）。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiDayPage {
    /// `YYYY-MM-DD`。
    pub day: String,
    /// 视图键：`today`、`tomorrow` 或 `day:YYYY-MM-DD`。
    pub view: String,
}

/// When / 截止日输入框的一个候选（I3，只追加）。When 和建议行的写法都带着自己的数据。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiDateCandidate {
    pub when: FfiParsedWhen,
    /// `HH:MM`：When 模式下的提醒。
    pub time: Option<String>,
    pub label: FfiCandidateLabel,
    /// 交给 `when.jump_start` 的规范写法：应用这个候选仍是一条命令、一次撤销。
    pub text: String,
    /// 截止日模式里输入带了时间、被丢掉了。
    pub time_ignored: bool,
}

impl From<DateCandidate> for FfiDateCandidate {
    fn from(c: DateCandidate) -> Self {
        FfiDateCandidate {
            when: c.when.into(),
            time: c.time,
            label: c.label.into(),
            text: c.text,
            time_ignored: c.time_ignored,
        }
    }
}

/// 经 socket 处理完一个请求（C5）：界面层据此激活应用、显示主窗口并定位。会在 socket 线程上调用。
#[uniffi::export(with_foreign)]
pub trait IpcObserver: Send + Sync {
    fn on_outcome(&self, outcome: FfiUrlOutcome);
}

/// 把一条 `errand://` 请求发给正在服务 `socket` 的应用（CLI 用的同一个客户端）。C5：同一数据目录的
/// 第二个应用实例用它让第一个显示主窗口。连不上（没有应用在服务）返回 `not_running`；
/// 应用拒绝时返回应用给的错误码。
#[uniffi::export]
pub fn send_ipc(socket: String, url: String) -> Result<FfiUrlOutcome, FfiError> {
    let failed = |code: &str, message: String| FfiError::Failed {
        code: code.into(),
        message,
        retryable: false,
    };
    match errand_cli::client::send(Path::new(&socket), &url) {
        // 回复已在 wire 边界（`Reply::from_line`）解析成变体，这里是穷尽映射，没有兜底。
        Ok(errand_cli::Reply::Created { id }) => Ok(FfiUrlOutcome::Created { id }),
        Ok(errand_cli::Reply::ShowItem { id }) => Ok(FfiUrlOutcome::ShowItem { id }),
        Ok(errand_cli::Reply::ShowView { view }) => Ok(FfiUrlOutcome::ShowView { view }),
        Ok(errand_cli::Reply::Changed { id }) => Ok(FfiUrlOutcome::Changed { id }),
        Ok(errand_cli::Reply::Windows { .. }) => Ok(FfiUrlOutcome::Windows),
        Ok(errand_cli::Reply::Text { .. }) => Ok(FfiUrlOutcome::Text),
        Ok(errand_cli::Reply::Error { code, message }) => Err(failed(&code, message)),
        Err(e) => Err(failed("not_running", e.to_string())),
    }
}

/// 一个主窗口的布局（N2），字段同核心的 `WindowState`。坐标是 AppKit 的屏幕坐标（左下角原点，pt）。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiWindowState {
    /// 视图键，同 `errand://show?view=`：`today`、`project:<id>`、`tag:<id>`、`all_projects` 等。
    pub view: String,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    /// 屏幕标识（macOS 的 `NSScreenNumber`）。
    pub screen: Option<String>,
    /// Slim Mode：侧边栏收起。
    pub sidebar_hidden: bool,
    pub sidebar_width: f64,
}

impl From<FfiWindowState> for WindowState {
    fn from(w: FfiWindowState) -> Self {
        WindowState {
            view: w.view,
            x: w.x,
            y: w.y,
            width: w.width,
            height: w.height,
            screen: w.screen,
            sidebar_hidden: w.sidebar_hidden,
            sidebar_width: w.sidebar_width,
        }
    }
}

impl From<WindowState> for FfiWindowState {
    fn from(w: WindowState) -> Self {
        FfiWindowState {
            view: w.view,
            x: w.x,
            y: w.y,
            width: w.width,
            height: w.height,
            screen: w.screen,
            sidebar_hidden: w.sidebar_hidden,
            sidebar_width: w.sidebar_width,
        }
    }
}

/// `errand://` 的结果（N58 Stage 3b）：ID / 视图键跟着变体走，
/// 「created 还带个 view」这种非法态写不出来。
/// `Windows` / `Text` 是单元变体：布局经 `window_layout` 读、文字经 `errand copy` 拿，
/// 界面没有要做的（和类型化前一样，Swift 侧这两条照旧不处理）。
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiUrlOutcome {
    Created {
        id: String,
    },
    ShowItem {
        id: String,
    },
    /// 视图键仍是字符串（`ViewKey` 的类型化在 Stage 4）。
    ShowView {
        view: String,
    },
    /// 改了一个已有的对象（L2：领域改名、删除领域）。
    Changed {
        id: String,
    },
    Windows,
    Text,
}

impl From<UrlOutcome> for FfiUrlOutcome {
    fn from(o: UrlOutcome) -> Self {
        match o {
            UrlOutcome::Created { id } => FfiUrlOutcome::Created { id },
            UrlOutcome::ShowItem { id } => FfiUrlOutcome::ShowItem { id },
            UrlOutcome::ShowView { view } => FfiUrlOutcome::ShowView { view },
            UrlOutcome::Changed { id } => FfiUrlOutcome::Changed { id },
            // 布局本身经 `window_layout` 读；链接只说「这是布局」。
            UrlOutcome::Windows { .. } => FfiUrlOutcome::Windows,
            // 文字只回给 `errand copy`（N37），界面没有要做的。
            UrlOutcome::Text { .. } => FfiUrlOutcome::Text,
        }
    }
}

fn utf16_span(text: &str, s: &Span) -> FfiSpan {
    let at = |byte: usize| text[..byte].encode_utf16().count() as u32;
    FfiSpan {
        start: at(s.start),
        end: at(s.end),
        text: text[s.start..s.end].to_owned(),
    }
}

fn date_parse(text: &str, p: DateParse) -> FfiDateParse {
    FfiDateParse {
        title: p.title,
        when: p.when.map(Into::into),
        reminder_time: p.reminder_time,
        spans: p.spans.iter().map(|s| utf16_span(text, s)).collect(),
        rejected: p.rejected.iter().map(|s| utf16_span(text, s)).collect(),
    }
}

/// 应用持有的 CLI socket（design.md §9.1）。`stop` 或释放时关闭并删除 socket 文件。
#[derive(Debug, uniffi::Object)]
pub struct IpcServer {
    server: Mutex<Option<errand_cli::server::Server>>,
}

#[uniffi::export]
impl IpcServer {
    pub fn stop(&self) {
        if let Some(s) = self.server.lock().expect("ipc lock").take() {
            s.stop();
        }
    }
}

#[uniffi::export]
impl ErrandCore {
    /// 按核心时钟的今天解析输入，只读。`ignored`：用户撤回的识别片段。
    pub fn parse_date(&self, text: String, ignored: Vec<String>) -> Result<FfiDateParse, FfiError> {
        let p = self
            .core
            .lock()
            .expect("core lock")
            .parse_date(&text, &ignored)?;
        Ok(date_parse(&text, p))
    }

    /// When / 截止日输入框的候选（I3，只追加），只读。
    /// `day_first`：区域设置里日在月前（「10-3」是 3 月 10 日）。
    pub fn parse_date_candidates(
        &self,
        text: String,
        mode: FfiCandidateMode,
        day_first: bool,
    ) -> Result<Vec<FfiDateCandidate>, FfiError> {
        let list = self.core.lock().expect("core lock").parse_date_candidates(
            &text,
            mode.into(),
            day_first,
        )?;
        Ok(list.into_iter().map(Into::into).collect())
    }

    /// 快速查找里输入的整段文字是一个日期（N34）：那一天和打开它的视图键；不是日期（或已过去）给空。只读。
    /// 单独的数字、带时间的、没写完的词（「to」）都不算：搜索框里输入的多半是标题。
    pub fn day_page(&self, text: String, day_first: bool) -> Result<Option<FfiDayPage>, FfiError> {
        let page = self
            .core
            .lock()
            .expect("core lock")
            .day_page(&text, day_first)?;
        Ok(page.map(|p| FfiDayPage {
            day: p.day,
            view: p.view,
        }))
    }

    /// 外部入口 `errand://add?…` / `errand://show?…`。新建需要先打开「允许外部添加」，
    /// 否则返回 `external_add_disabled`；成功的新建和应用内一样通知监听器、进撤销栈。
    pub fn open_url(&self, url: String) -> Result<FfiUrlOutcome, FfiError> {
        Ok(self.writing(|core| core.open_url(&url))?.into())
    }

    pub fn set_external_add_allowed(&self, allowed: bool) -> Result<(), FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .set_external_add_allowed(allowed)?)
    }

    pub fn external_add_allowed(&self) -> Result<bool, FfiError> {
        Ok(self
            .core
            .lock()
            .expect("core lock")
            .external_add_allowed()?)
    }

    /// 在 `socket` 上服务 `errand` 命令行，请求走 `answer_url`。已经有一个应用在服务这个 socket 时
    /// 返回 `already_running`：同一数据目录只有一个写入宿主。
    /// `deadline_label` 是 `errand copy text` 里截止日期前面的字（N37），同 `copy_as_text`。
    pub fn start_ipc(
        self: Arc<Self>,
        socket: String,
        deadline_label: String,
    ) -> Result<Arc<IpcServer>, FfiError> {
        self.serve_ipc(socket, None, deadline_label)
    }

    /// 同 `start_ipc`，另外把每个成功请求的结果交给 `observer`（C5）：`errand show` 和同一数据目录的
    /// 第二个应用实例发来的 `show` 由界面层激活并显示主窗口。回调在 socket 线程上，界面层自行切回主线程。
    pub fn start_ipc_observed(
        self: Arc<Self>,
        socket: String,
        observer: Arc<dyn IpcObserver>,
        deadline_label: String,
    ) -> Result<Arc<IpcServer>, FfiError> {
        self.serve_ipc(socket, Some(observer), deadline_label)
    }
}

impl ErrandCore {
    fn serve_ipc(
        self: Arc<Self>,
        socket: String,
        observer: Option<Arc<dyn IpcObserver>>,
        deadline_label: String,
    ) -> Result<Arc<IpcServer>, FfiError> {
        let core = Arc::downgrade(&self);
        let server = errand_cli::server::Server::start(Path::new(&socket), move |url| {
            match core.upgrade() {
                Some(core) => {
                    let result = core.writing(|c| c.answer_url(url, &deadline_label));
                    if let (Ok(outcome), Some(observer)) = (&result, &observer) {
                        observer.on_outcome(outcome.clone().into());
                    }
                    errand_cli::Reply::from_result(result)
                }
                None => errand_cli::Reply::Error {
                    code: "storage".into(),
                    message: "library is closed".into(),
                },
            }
        })
        .map_err(|e| FfiError::Failed {
            code: if e.kind() == std::io::ErrorKind::AddrInUse {
                "already_running".into()
            } else {
                "storage".into()
            },
            message: e.to_string(),
            retryable: false,
        })?;
        Ok(Arc::new(IpcServer {
            server: Mutex::new(Some(server)),
        }))
    }
}

// ---- C4：提醒 ----

/// 时区规则：`offset_minutes` 是现在的 UTC 偏移；`transitions` 是规划范围内的切换点（夏令时）。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiTimeZone {
    pub offset_minutes: i32,
    pub transitions: Vec<FfiTzTransition>,
}

/// 从 `utc`（`YYYY-MM-DDTHH:MM`，UTC）起偏移变成 `offset_minutes`。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiTzTransition {
    pub utc: String,
    pub offset_minutes: i32,
}

/// 系统里一条待触发的预约：标识符（稳定键）和预约的本地墙钟。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiPendingReminder {
    pub key: String,
    pub fire: String,
    pub title: String,
}

/// 一条应当存在的预约。`key` 是 `item:<id>` 或 `occurrence:<rule>:<date>`，用作系统通知标识符。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiReminderEntry {
    pub key: String,
    pub item_id: Option<String>,
    pub template_id: Option<String>,
    pub rule_id: Option<String>,
    pub occurrence_date: Option<String>,
    pub title: String,
    /// 本地墙钟 `YYYY-MM-DDTHH:MM`（夏令时缺失时已顺延），平台按日期分量预约。
    pub fire: String,
    pub fire_utc: String,
}

impl From<ReminderEntry> for FfiReminderEntry {
    fn from(e: ReminderEntry) -> Self {
        FfiReminderEntry {
            key: e.key,
            item_id: e.item_id,
            template_id: e.template_id,
            rule_id: e.rule_id,
            occurrence_date: e.occurrence_date,
            title: e.title,
            fire: e.fire,
            fire_utc: e.fire_utc,
        }
    }
}

/// 一次对账：要新增、取消、更新的预约，以及覆盖与错过的汇总（design.md §4.6）。
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiReminderPlan {
    pub add: Vec<FfiReminderEntry>,
    pub remove: Vec<String>,
    pub update: Vec<FfiReminderEntry>,
    pub target: Vec<FfiReminderEntry>,
    pub desired_count: u64,
    /// 系统已确认（键和时刻一致）的数量；只有它们算已覆盖。
    pub covered: u64,
    pub uncovered_count: u64,
    pub earliest_uncovered: Option<String>,
    pub beyond_capacity: u64,
    pub earliest_beyond_capacity: Option<String>,
    /// 上次对账之后错过、系统也没替我们弹出的：只报告一次。
    pub missed_count: u64,
    pub earliest_missed: Option<String>,
}

impl From<ReminderPlan> for FfiReminderPlan {
    fn from(p: ReminderPlan) -> Self {
        let entries = |v: Vec<ReminderEntry>| v.into_iter().map(Into::into).collect();
        FfiReminderPlan {
            add: entries(p.add),
            remove: p.remove,
            update: entries(p.update),
            target: entries(p.target),
            desired_count: p.desired_count as u64,
            covered: p.covered as u64,
            uncovered_count: p.uncovered_count as u64,
            earliest_uncovered: p.earliest_uncovered,
            beyond_capacity: p.beyond_capacity as u64,
            earliest_beyond_capacity: p.earliest_beyond_capacity,
            missed_count: p.missed_count as u64,
            earliest_missed: p.earliest_missed,
        }
    }
}

#[uniffi::export]
impl ErrandCore {
    /// 提醒对账（design.md §4.6）：`now` 是本地墙钟 `YYYY-MM-DDTHH:MM`，`capacity` 是平台实测容量，
    /// `pending` 是系统当前待触发的预约。不进撤销栈、不发变更通知。
    pub fn plan_reminders(
        &self,
        now: String,
        zone: FfiTimeZone,
        capacity: u64,
        pending: Vec<FfiPendingReminder>,
    ) -> Result<FfiReminderPlan, FfiError> {
        let zone = TimeZoneRules {
            offset_minutes: zone.offset_minutes,
            transitions: zone
                .transitions
                .into_iter()
                .map(|t| TzTransition {
                    utc: t.utc,
                    offset_minutes: t.offset_minutes,
                })
                .collect(),
        };
        let pending: Vec<PendingReminder> = pending
            .into_iter()
            .map(|p| PendingReminder {
                key: p.key,
                fire: p.fire,
                title: p.title,
            })
            .collect();
        let capacity = usize::try_from(capacity).unwrap_or(usize::MAX);
        let plan = self
            .core
            .lock()
            .expect("core lock")
            .plan_reminders(&now, &zone, capacity, &pending)?;
        Ok(plan.into())
    }
}
