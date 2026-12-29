//! 领域值类型（requirements.md §2）：命令参数、视图结果的行与分组。
//! 字段名与 design.md §3 的列一致，FFI 只做类型转换。

use crate::View;

/// 业务状态，含取消。`Status` 只有开放/完成两种，留给 A0 的收件箱查询和 FFI。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ItemStatus {
    Open,
    Completed,
    Canceled,
}

impl ItemStatus {
    pub fn as_str(&self) -> &'static str {
        match self {
            ItemStatus::Open => "open",
            ItemStatus::Completed => "completed",
            ItemStatus::Canceled => "canceled",
        }
    }

    pub(crate) fn parse(s: &str) -> ItemStatus {
        match s {
            "completed" => ItemStatus::Completed,
            "canceled" => ItemStatus::Canceled,
            _ => ItemStatus::Open,
        }
    }
}

/// 项的种类（N58）：`items.kind` 的封闭集，schema 的 CHECK 约束就是这三个
/// （migrations.rs：`kind IN ('todo','project','note')`）。注是 N31 加的第三种。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ItemKind {
    Todo,
    Project,
    Note,
}

impl ItemKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            ItemKind::Todo => "todo",
            ItemKind::Project => "project",
            ItemKind::Note => "note",
        }
    }

    /// 读库：列上的 CHECK 约束保证只有这三个值，写法同 `ItemStatus::parse`。
    pub(crate) fn parse(s: &str) -> ItemKind {
        match s {
            "project" => ItemKind::Project,
            "note" => ItemKind::Note,
            _ => ItemKind::Todo,
        }
    }
}

/// When（计划日期），对应 `start_bucket` + `start_date` + `evening`。
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum When {
    /// 未整理。
    Inbox,
    Anytime,
    Someday,
    /// 具体日期；`evening` 只在计划日当晚分到今晚组。
    On {
        date: String,
        evening: bool,
    },
}

/// 设置 When 的命令参数。「清除排期」就是 `Anytime`（§2.2：清除已有排期回随时，不回收件箱）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WhenInput {
    Today,
    /// 今天的今晚组。
    Evening,
    Anytime,
    Someday,
    /// 具体日期 `YYYY-MM-DD`。今天也可以；今晚用 `Evening`。
    On(String),
}

/// 开始日期或截止日期按天、按周微调（⌃] ⌃[ ⌃⇧] ⌃⇧[ 以及截止日的 ⌃. ⌃,）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DayStep {
    NextDay,
    PrevDay,
    NextWeek,
    PrevWeek,
}

impl DayStep {
    pub(crate) fn days(self) -> i64 {
        match self {
            DayStep::NextDay => 1,
            DayStep::PrevDay => -1,
            DayStep::NextWeek => 7,
            DayStep::PrevWeek => -7,
        }
    }
}

/// 移动目标（T08、T26b）。垃圾箱不是目标：删除用 `Command::Delete`。
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum ListTarget {
    /// 回收件箱：清除归属和排期，保留截止日。
    Inbox,
    /// 不属于任何领域或项目，排期不变（UX08 的「无项目」）。
    NoList,
    Area(String),
    Project(String),
    Heading(String),
}

/// 新建任务放在哪个列表，属性取该列表的默认值（ui-design.md §5.12）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CreateTarget {
    Inbox,
    Today,
    Evening,
    /// 计划视图里新建：明天开始。
    Upcoming,
    /// 某一天的页里新建（N34）：那一天（`YYYY-MM-DD`）开始。
    On(String),
    Anytime,
    Someday,
    Area(String),
    Project(String),
    Heading(String),
}

/// 新建一个任务。`after` 是选中行：新任务插在它下面（Space）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NewTodo {
    pub title: String,
    pub notes: String,
    pub target: CreateTarget,
    pub after: Option<String>,
}

impl Default for NewTodo {
    fn default() -> Self {
        Self {
            title: String::new(),
            notes: String::new(),
            target: CreateTarget::Inbox,
            after: None,
        }
    }
}

/// 命令期望的对象版本（design.md §2.1）：界面读到的 `ItemRow.version`。
/// 不符时返回 `conflict`，不覆盖别处的新值。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Expected {
    pub id: String,
    pub version: i64,
}

/// 可以手动排序的列表。今天用独立的 `today_order`，其余用容器内的 `sort_order`（T08）。
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum OrderList {
    /// 今天的普通组。放进来的今晚项回到普通组。
    Today,
    /// 今天的今晚组。放进来的项改为今天今晚。
    Evening,
    Inbox,
    Anytime,
    Someday,
    Area(String),
    Project(String),
    Heading(String),
    /// 随时里的一个分组（F1）：`None` 是最前面不属于任何领域或项目的那一组。
    /// 从别的组放进来的项先移到这个领域或项目（同一个命令、同一个撤销组），再排序。
    AnytimeGroup(Option<ListKey>),
    /// 某天里的一个分组，规则同 `AnytimeGroup`。
    SomedayGroup(Option<ListKey>),
    /// 某一天的页（N34，`YYYY-MM-DD`）。放进来的别的项改成这一天。
    On(String),
}

/// 键盘挪动（⌘↑ ⌘↓ ⌥⌘↑ ⌥⌘↓）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Nudge {
    Up,
    Down,
    Top,
    Bottom,
}

/// 设置「移入日志」（§2.3）。只影响之后关闭的项：关闭时把当时的模式写进 `log_mode`。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum LogMode {
    Immediate,
    #[default]
    NextDay,
    Manual,
}

impl LogMode {
    pub fn as_str(&self) -> &'static str {
        match self {
            LogMode::Immediate => "immediate",
            LogMode::NextDay => "next_day",
            LogMode::Manual => "manual",
        }
    }

    pub fn parse(s: &str) -> Option<LogMode> {
        match s {
            "immediate" => Some(LogMode::Immediate),
            "next_day" => Some(LogMode::NextDay),
            "manual" => Some(LogMode::Manual),
            _ => None,
        }
    }
}

/// 领域、项目、分组标题：系统视图以外可以查询的列表，也是 `ChangeSet.lists` 的元素。
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum ListKey {
    Area(String),
    Project(String),
    Heading(String),
}

/// 可查询的列表：七个系统视图或一个容器。
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum ViewKey {
    System(View),
    List(ListKey),
}

/// 列表中的一行（任务或项目）。视图成员、分组、旗标都由核心算好。
#[derive(Debug, Clone, PartialEq)]
pub struct ItemRow {
    pub id: String,
    /// 任务、项目或注（N31）。
    pub kind: ItemKind,
    pub title: String,
    pub notes: String,
    pub status: ItemStatus,
    pub when: When,
    pub deadline: Option<String>,
    pub reminder_time: Option<String>,
    pub area_id: Option<String>,
    pub project_id: Option<String>,
    pub heading_id: Option<String>,
    /// 所属项目或领域的名字：今天、随时等聚合视图显示在行尾。
    pub container_title: Option<String>,
    pub closed_day: Option<String>,
    pub logged: bool,
    pub trashed: bool,
    /// 属于今天：非今天视图据此显示星标。
    pub in_today: bool,
    /// 截止日已过（早于今天，或关闭项早于关闭日）。截止日就是今天不算过期。
    pub overdue: bool,
    /// 乐观并发：命令带上这个版本，别处改过时返回 `conflict`（design.md §2.1）。
    pub version: i64,
    /// 重复：模板、副本或计划视图里的预测行；普通项为 `None`（requirements §2.4）。
    pub repeat: Option<crate::RepeatInfo>,
    /// 标签 ID，按标签窗口的顺序（T16）。
    pub tag_ids: Vec<String>,
    /// 从所在领域、项目继承的标签（K4，Things）：不显示在行上，筛选和标签视图都算。
    /// 不含已经在 `tag_ids` 里的；按标签窗口的顺序。
    pub inherited_tag_ids: Vec<String>,
    /// 任务行的「2/5」：已勾选的清单项 / 全部清单项（T15）。
    pub checklist_done: usize,
    pub checklist_total: usize,
    /// 项目行的进度（H2，某天里的项目行画饼图）：未完成 / 已完成的任务，不含已取消、回收的。
    /// 和侧边栏的 `ProjectRow` 同一个口径；任务行都是 0。
    pub project_open: usize,
    pub project_completed: usize,
}

/// 显示简介（N26，Things 的 Get Info）：一项的几个时间，库里存的原值（UTC 毫秒），界面按本机的地区和时区写。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ItemInfo {
    pub id: String,
    /// 任务、项目或注（N31）。
    pub kind: ItemKind,
    pub title: String,
    pub status: ItemStatus,
    pub created_at: i64,
    pub updated_at: i64,
    /// 完成或取消的时间，是哪一个看 `status`；未关闭为 `None`。
    pub closed_at: Option<i64>,
    /// 移入日志的时间。
    pub logged_at: Option<i64>,
    pub trashed_at: Option<i64>,
}

/// 列表里的分组。
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum SectionKind {
    /// 不分组的列表、今天的普通组、项目里不在分组标题下的任务。
    Plain,
    /// 今天的今晚组。
    Evening,
    /// 计划视图未来 7 天中的一天。
    Day(String),
    /// 一个月（值为该月 1 日）：计划视图 7 天之后，日志昨天以前。
    Month(String),
    /// 日志里今天或昨天关闭的项（N34c）；更早的按月，在 `Month` 组里。
    ClosedOn(String),
    /// 项目里的一个分组标题。
    Heading { id: String, title: String },
    /// 随时、某天里的一个领域或项目（F1，Things 的分组）：领域的组里是它自己的任务和项目行，
    /// 项目的组里是项目的任务。不属于任何领域或项目的项在最前面的 `Plain` 组。
    /// 打开「在今天列表中分组」时今天也这样分（K4）：`evening` 的组在 `Evening` 之后，属于今晚。
    Container {
        kind: ContainerKind,
        id: String,
        title: String,
        evening: bool,
    },
    /// 「重复」列表最后的灰色「已暂停」组：暂停的和等待中的模板（I4）。
    Paused,
    /// 「所有项目」（K3）：一个领域（`None` 是不在领域里的）以后的项目（某天、开始日在以后），
    /// 收在「显示另外 N 个以后的项目」后面，紧跟在这个领域现在的项目之后。
    Later { area: Option<String> },
    /// 「所有项目」最后的「显示已归档项目」：已完成、已取消的项目（Quick Find 的 Logged Projects）；
    /// 项目页最后的已归档任务（L3，Things 的「Show logged items」），按关闭时间倒序。
    Logged,
    /// 某天里的标记（L3，Things 的「Hide items from active projects」）：后面的组是活动项目（不在某天、
    /// 开始日已到）里的某天任务，排在领域和不属于项目的组之后。标记本身没有行。
    ActiveProjects,
    /// 领域页里开始日在以后的项（N8，Things：现在的项下面一个带计划图标的「Upcoming」标题），按开始日。
    Upcoming,
    /// 领域页最后的某天的项（N8，Things 3.11.2「spacing between Someday to-dos and projects inside areas」）。
    Someday,
    /// 「有截止日期」列表（N17）最前面：截止日已经过去的项。
    Overdue,
    /// 「有截止日期」列表里 12 个月以后的一年（值为该年 1 月 1 日）。
    Year(String),
}

/// `SectionKind::Container` 是领域还是项目：标题前的图标不同（立方体 / 进度饼）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ContainerKind {
    Area,
    Project,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Section {
    pub kind: SectionKind,
    pub rows: Vec<ItemRow>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ViewResult {
    pub sections: Vec<Section>,
}

impl ViewResult {
    pub fn rows(&self) -> impl Iterator<Item = &ItemRow> {
        self.sections.iter().flat_map(|s| s.rows.iter())
    }
}

/// 删除前的影响说明（UX07：显示受影响数量，取消不写入）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct DeletePreview {
    /// 被选中的项加上项目里随之回收的任务。
    pub items: usize,
    /// 随项目一起不可见的分组标题。
    pub headings: usize,
}

/// 侧边栏：系统视图的未完成任务数、领域、可见项目（休眠和已入日志的不在其中）。
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Sidebar {
    pub counts: Vec<(View, usize)>,
    pub areas: Vec<AreaRow>,
    pub projects: Vec<ProjectRow>,
    /// 今天里截止日期是今天或已过期的未完成任务和项目数（H2、N36：Things 今天旁边的红色数字）。
    pub today_due: usize,
    /// 收件箱里截止日期是今天或已过期的未完成任务数（N36：Things 收件箱旁边的红色数字）。
    /// 它们同时在今天里，也就是收件箱和今天的交集：「今天 + 收件箱」的角标减掉它，不数两遍。
    pub inbox_due: usize,
    /// 以后的项目（某天、开始日在以后），同样按侧边栏顺序（L3）：侧边栏不显示它们，
    /// 移动菜单把它们折在每个领域的「显示另外 N 个以后的项目」后面（move-mac-basics-sheet.jpg）。
    pub later_projects: Vec<ProjectRow>,
    /// 垃圾箱视图的行数，不论完成与否（N16）：为 0 时侧边栏不显示垃圾箱。
    pub trash_items: usize,
}

#[derive(Debug, Clone, PartialEq)]
pub struct AreaRow {
    pub id: String,
    pub title: String,
    /// 领域自己的标签（K4），按标签窗口的顺序；里面的任务都继承它们。
    pub tag_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ProjectRow {
    pub id: String,
    pub title: String,
    pub area_id: Option<String>,
    /// 进度环：已完成 / (已完成 + 未完成)，不含已取消（T07）。
    pub open: usize,
    pub completed: usize,
    /// 截止日（L3）：侧边栏右边的「today」「4d left」「5/16」（sidebar-deadlines-mac.png）。
    pub deadline: Option<String>,
    /// 放在某天（L3）：项目图标画虚线圈（someday-dashed-mac-dark.png）。
    pub someday: bool,
    /// 已完成或取消、还没入日志（L2，Things：侧边栏里灰色的勾，入日志前一直在）。
    pub closed: bool,
}

/// 一个清单子项（T15）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChecklistRow {
    pub id: String,
    pub title: String,
    pub done: bool,
}

/// 一个标签（T16）：最多嵌套一层；`shortcut` 是单个小写字符。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TagRow {
    pub id: String,
    pub title: String,
    pub parent_id: Option<String>,
    pub shortcut: Option<String>,
}

/// 多选编辑标签时每个标签的状态（UX09）：选中项里有的有、有的没有就是混合态。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TagState {
    pub tag_id: String,
    pub mixed: bool,
}

/// 项目里的一个分组标题，含已归档的（ui-design.md §5.16）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HeadingRow {
    pub id: String,
    pub project_id: String,
    pub title: String,
    pub archived: bool,
    /// 未关闭的任务数；为 0 时界面常驻「归档」按钮。
    pub open: usize,
    /// 不含垃圾箱里的任务；「已归档的分组」一栏显示它。
    pub total: usize,
    pub version: i64,
}

/// 关闭项目（或归档分组）时剩余未关闭子项怎么处理（requirements.md §2.3 末尾）。
/// 「取消操作」就是界面不发命令。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Remaining {
    CompleteAll,
    CancelAll,
}

/// 粘贴到哪里（ui-design.md §5.19）：清单里每行一项；备注里只有带列表符号的多行才转换。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PasteTarget {
    Checklist,
    Notes,
}

/// 列表页的数据源：一个视图，或全应用范围的标签过滤视图（ui-design.md §5.13 的标签结果）。
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum PageKey {
    View(ViewKey),
    Tag(String),
    /// 「有截止日期」列表（N17，Quick Find 的 Deadlines）。
    Deadlines,
    /// 「明天」（N34，Things 的 Tomorrow）：随日期走的那一天。
    Tomorrow,
    /// 某一天的页（N34）：`YYYY-MM-DD`，明天以后。
    On(String),
    /// 「笔记」（N34）：全部活动的注。
    Notes,
    /// 「已归档项目」（N34，Things 的 Logged Projects）：已关闭的项目，按关闭的月份分组。
    LoggedProjects,
    /// 特殊列表（N44，Things 的 Show Items 传多项：「shown together in a special list」）：
    /// 成员就是这些 ID，按给定顺序。不是查询算出来的，所以垃圾箱、日志里的项照样在里面。
    Items(Vec<String>),
}

/// 快速查找里输入的日期（N34）：哪一天，打开哪个视图（`today`、`tomorrow`、`day:YYYY-MM-DD`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DayPage {
    pub day: String,
    pub view: String,
}

/// 列表页查询：顶部的标签筛选（T16）和隐藏以后的项（T26d）都在核心里算，两端一致。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ListQuery {
    pub key: PageKey,
    /// 只显示同时带这些标签的行（N44，Things：⌘-点按加选，「contain all the tags you've selected」）。
    /// 每个标签都算上它的子标签；空数组＝不筛选。
    pub tags: Vec<String>,
    /// 只在项目和领域里生效：隐藏开始日期在未来或标记为某天的任务。
    pub hide_later: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ListPage {
    pub sections: Vec<Section>,
    /// 不加标签筛选时这一页出现过的标签，按标签窗口的顺序：列表顶部的筛选条。
    pub tags: Vec<String>,
    /// 「以后的项」的数量（不论是否隐藏）；系统视图为 0。
    pub hidden_later: usize,
}

impl ListPage {
    pub fn rows(&self) -> impl Iterator<Item = &ItemRow> {
        self.sections.iter().flat_map(|s| s.rows.iter())
    }
}

/// 继续搜索的结果页（T20、K4）：顶部的标签筛选条和筛选后的结果。
#[derive(Debug, Clone, PartialEq)]
pub struct SearchPage {
    /// 筛选前的结果里任务、项目带的标签（含从领域、项目继承的），按标签窗口的顺序。
    pub tags: Vec<String>,
    pub hits: Vec<crate::SearchHit>,
}

#[cfg(test)]
mod tests {
    use super::*;

    /// N58：`ItemKind` 的三个变体和库里的写法一一对应（migrations.rs 的 CHECK 约束）。
    #[test]
    fn item_kind_spelling_round_trips() {
        for (kind, spelling) in [
            (ItemKind::Todo, "todo"),
            (ItemKind::Project, "project"),
            (ItemKind::Note, "note"),
        ] {
            assert_eq!(kind.as_str(), spelling);
            assert_eq!(ItemKind::parse(spelling), kind);
        }
    }
}
