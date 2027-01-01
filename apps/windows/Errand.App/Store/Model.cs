// 界面和数据源之间传递的值类型。字段名尽量和 design.md §3 的列一致，CoreTaskStore 只做类型转换。
// 移植自 apps/macos/Sources/ErrandStore/Model.swift。改字段用 `with`。
namespace Errand.App.Store;

/// When（计划日期），对应 `start_bucket` + `start_date` + `evening`。
public closed record When
{
    public sealed record Inbox : When;
    public sealed record Anytime : When;
    public sealed record Someday : When;
    public sealed record On(LocalDay Day, bool Evening = false) : When;
}

/// 任务的归属容器。任务只能直接属于一个项目或一个领域，或都不属于。
public closed record Container
{
    public sealed record None : Container;
    public sealed record Project(string Id) : Container;
    public sealed record Area(string Id) : Container;
}

/// Swift 的 TaskStatus；.NET 已有同名的 System.Threading.Tasks.TaskStatus，默认就被引用，所以换了名字。
public enum ItemStatus { Open, Completed, Canceled }

/// 项目的进度：未完成 / 已完成的任务，不含已取消的（侧边栏和项目行同一个口径）。
public readonly record struct ProjectProgress(int Open, int Done)
{
    /// 饼图填满的比例；没有任务时是 0。
    public double Fraction => Open + Done == 0 ? 0 : (double)Done / (Open + Done);
}

/// 一行任务。核心算好视图成员和分组，界面只负责显示。
public sealed record TaskRow(string Id, string Title)
{
    public string Notes { get; init; } = "";
    public ItemStatus Status { get; init; }
    public When When { get; init; } = new When.Inbox();
    public LocalDay? Deadline { get; init; }
    public Container Container { get; init; } = new Container.None();
    /// 所属项目或领域的名字；聚合视图（今天、随时等）显示在行尾。
    public string? ContainerTitle { get; init; }
    /// 是否属于今天（视图决策表）。非今天视图据此显示黄星。
    public bool IsInToday { get; init; }
    /// 今晚组只在计划日当晚成立（核心算好，界面不再自己推导）。
    public bool IsEveningToday { get; init; }
    /// 乐观并发的对象版本（design.md §2.1），写命令可以带上它。
    public long Version { get; init; }
    /// 项目本身也会作为一行出现在随时、某天、垃圾箱等列表里。
    public bool IsProject { get; init; }
    /// 列表里的笔记（N31）：没有复选框、截止日期、提醒、重复和清单，也不算任务。
    public bool IsNote { get; init; }
    /// 重复：模板、副本或计划视图里的预测行（C1）；普通项为 null。
    public RepeatBadge? RepeatBadge { get; init; }
    /// 标签，按标签窗口的顺序（T16）。
    public ValueList<string> TagIds { get; init; } = [];
    /// 从所在领域、项目继承的标签（K4），不含 `TagIds` 里已有的。
    public ValueList<string> InheritedTagIds { get; init; } = [];
    /// 清单进度，任务行显示「2/5」（T15）；没有清单时为 null。
    public ChecklistProgress? Checklist { get; init; }
    /// 所属分组标题（项目里）。
    public string? HeadingId { get; init; }
    /// 提醒时刻 `HH:MM`（T17）；挂在 When 日期上，没有日期就没有提醒。
    public string? ReminderTime { get; init; }
    /// 项目行的进度（H2）；任务行为 null。
    public ProjectProgress? ProjectProgress { get; init; }
    /// 模板的下一次出现日（I4）：只在「重复」列表里有值。
    public LocalDay? NextAppear { get; init; }
    /// 关闭日（完成或取消的那一天）：日志行首的日期（N34c）。未关闭的项为 null。
    public LocalDay? ClosedDay { get; init; }
    /// 已经移入日志。完成了还没归档的项是 false。
    public bool IsLogged { get; init; }

    /// 开始日晚于截止日（requirements §2.2：提示冲突，确认后两个值都保留）。核心保留两个值，由界面比较后提示。
    public DateConflict? DateConflict =>
        When is When.On(var start, _) && Deadline is { } deadline && start > deadline ? new DateConflict(start, deadline) : null;
}

public readonly record struct DateConflict(LocalDay Start, LocalDay Deadline);

/// 分组是领域还是项目：标题前的图标不同（立方体 / 进度饼）。
public enum ContainerKind { Area, Project }

/// 分组的种类（Swift 的 TaskSection.Kind）。
public closed record TaskSectionKind
{
    /// 今天的普通组、收件箱、随时等不分组的列表。
    public sealed record Plain : TaskSectionKind;
    /// 今天视图的今晚组。拖进来 = 设为今晚。
    public sealed record Evening : TaskSectionKind;
    /// 计划视图中的某一天。拖进来 = 开始日改为这天（ui-design.md §5.14）。
    public sealed record Day(LocalDay Date) : TaskSectionKind;
    /// 计划视图中的某个月（值为该月 1 日）。
    public sealed record Month(LocalDay First) : TaskSectionKind;
    /// 日志里今天或昨天关闭的项（N34c）；更早的按月。
    public sealed record ClosedOn(LocalDay Date) : TaskSectionKind;
    /// 项目里的一个分组标题。
    public sealed record Heading(string Id, string Title) : TaskSectionKind;
    /// 随时、某天里的一个领域或项目（F1）。拖进来 = 移到这个领域或项目。
    public sealed record Container(ContainerKind Kind, string Id, string Title) : TaskSectionKind;
    /// 分组的今天（K4）里今晚之后的领域或项目组：和白天的同名组分开，拖进来 = 设为今晚。
    public sealed record EveningGroup(ContainerKind Kind, string Id, string Title) : TaskSectionKind;
    /// 「重复」列表最后的灰色「已暂停」组（I4）。
    public sealed record Paused : TaskSectionKind;
    /// 「所有项目」里一个领域（null 是不在领域里的）以后的项目，折在「显示另外 N 个以后的项目」后面（K3）。
    public sealed record Later(string? AreaId) : TaskSectionKind;
    /// 「所有项目」最后的已归档项目（K3）；项目页最后的已归档任务（L3）。
    public sealed record Logged : TaskSectionKind;
    /// 某天里活动项目的组前面的标记（L3），没有行。
    public sealed record ActiveProjects : TaskSectionKind;
    /// 领域页里开始日在以后的项（N8），按开始日。不能拖进来。
    public sealed record Upcoming : TaskSectionKind;
    /// 领域页最后的某天的项（N8）。不能拖进来。
    public sealed record Someday : TaskSectionKind;
    /// 「有截止日期」（N17）最前面：截止日已经过去的项。
    public sealed record Overdue : TaskSectionKind;
    /// 「有截止日期」里 12 个月以后的一年（值为该年 1 月 1 日）。
    public sealed record Year(LocalDay First) : TaskSectionKind;

    /// 计划里拖进这一组的项改到哪天（ui-design §5.14）：那一天；月份是该月 1 日，已过则是明天。别的组为 null。
    public LocalDay? PlannedDay(LocalDay today) => this switch
    {
        Day(var date) => date,
        Month(var first) => first > today ? first : today.AddingDays(1),
        _ => null,
    };
}

/// 列表里的一个分组。没有标题的分组不画标题行。
public sealed record TaskSection(TaskSectionKind Kind, ValueList<TaskRow> Rows)
{
    /// 分组的稳定 ID，界面用来识别「放进了哪个分组」。
    public string Id => Kind switch
    {
        TaskSectionKind.Plain => "plain",
        TaskSectionKind.Evening => "evening",
        TaskSectionKind.Day(var date) => $"day:{date}",
        TaskSectionKind.Month(var first) => $"month:{first}",
        TaskSectionKind.ClosedOn(var date) => $"closed:{date}",
        TaskSectionKind.Heading(var id, _) => $"heading:{id}",
        TaskSectionKind.Container(var kind, var id, _) => $"{Prefix(kind)}:{id}",
        TaskSectionKind.EveningGroup(var kind, var id, _) => $"evening:{Prefix(kind)}:{id}",
        TaskSectionKind.Paused => "paused",
        TaskSectionKind.Later(var area) => $"later:{area}",
        TaskSectionKind.Logged => "logged",
        TaskSectionKind.ActiveProjects => "active_projects",
        TaskSectionKind.Upcoming => "upcoming",
        TaskSectionKind.Someday => "someday",
        TaskSectionKind.Overdue => "overdue",
        TaskSectionKind.Year(var first) => $"year:{first}",
    };

    private static string Prefix(ContainerKind kind) => kind switch
    {
        ContainerKind.Area => "area",
        ContainerKind.Project => "project",
    };
}

/// 一个视图的查询结果。
public sealed record ViewResult(ViewID View, string Title, ValueList<TaskSection> Sections)
{
    public IEnumerable<TaskRow> Rows => Sections.SelectMany(s => s.Rows);
}

/// 「移动到…」和拖到侧边栏的目标（T08、T26b）。
public closed record MoveDestination
{
    public sealed record Inbox : MoveDestination;
    public sealed record Today : MoveDestination;
    public sealed record Anytime : MoveDestination;
    public sealed record Someday : MoveDestination;
    public sealed record Trash : MoveDestination;
    public sealed record Project(string Id) : MoveDestination;
    public sealed record Area(string Id) : MoveDestination;

    /// 放下就是改计划日期的目标（今天、随时、某天）；移动、删除为 null。
    public When? PlannedWhen(LocalDay today) => this switch
    {
        Today => new When.On(today),
        Anytime => new When.Anytime(),
        Someday => new When.Someday(),
        Inbox or Trash or Project or Area => null,
    };

    /// 侧边栏上可以放下任务的视图；别的（计划、日志…）返回 null。
    public static MoveDestination? From(ViewID view) => view switch
    {
        ViewID.Inbox => new Inbox(),
        ViewID.Today => new Today(),
        ViewID.Anytime => new Anytime(),
        ViewID.Someday => new Someday(),
        ViewID.Trash => new Trash(),
        ViewID.Project(var id) => new Project(id),
        ViewID.Area(var id) => new Area(id),
        ViewID.Upcoming or ViewID.Logbook or ViewID.Heading or ViewID.Tag or ViewID.Repeating or ViewID.Deadlines
            or ViewID.AllProjects or ViewID.LoggedProjects or ViewID.Tomorrow or ViewID.Day or ViewID.Notes or ViewID.Items
            or ViewID.Jira or ViewID.Teams or ViewID.Calendar => null,
    };
}

/// 移动菜单（I2）的目标。比 MoveDestination 多了「无项目」「分组标题」「新建项目」：这些只在移动菜单里出现。
public closed record MoveTarget
{
    public sealed record Inbox : MoveTarget;
    /// 去掉项目和领域，计划日期不变（移动项目时是「无领域」）。
    public sealed record NoProject : MoveTarget;
    public sealed record Area(string Id) : MoveTarget;
    public sealed record Project(string Id) : MoveTarget;
    public sealed record Heading(string Id, string ProjectId) : MoveTarget;
    /// 没有匹配时的最后一行：新建这个名字的项目（不属于领域），把选中项移进去。
    public sealed record NewProject(string Title) : MoveTarget;
}

/// <param name="Id">项目 ID。</param>
/// <param name="Title">名字。</param>
/// <param name="AreaId">所属领域；不属于领域为 null。</param>
/// <param name="OpenCount">未完成的任务数。</param>
/// <param name="DoneCount">已完成的任务数。</param>
/// <param name="Deadline">截止日（L3）：侧边栏右边的「今天」「还剩 4 天」「5/16」。</param>
/// <param name="IsSomeday">放在某天（L3）：饼画虚线圈。</param>
/// <param name="IsClosed">项目已完成或取消、还没入日志（L2：侧边栏里灰色的勾）。</param>
public sealed record ProjectSummary(
    string Id, string Title, string? AreaId, int OpenCount, int DoneCount,
    LocalDay? Deadline = null, bool IsSomeday = false, bool IsClosed = false)
{
    /// 侧边栏、项目行、移动弹窗都从这里取进度，别再各自拼 open/done（口径见 ProjectProgress）。
    public ProjectProgress Progress => new(OpenCount, DoneCount);
}

public sealed record AreaSummary(string Id, string Title)
{
    /// 领域自己的标签（K4）：里面的任务都继承，标题旁显示。
    public ValueList<string> TagIds { get; init; } = [];
}

/// 侧边栏需要的全部数据：各视图未完成计数（今天也数项目，N36）、领域与项目树（休眠项目不在其中）。
/// <param name="Counts">各视图的未完成数；没有的视图不在里面。</param>
/// <param name="Projects">按侧边栏顺序：先是不属于领域的项目，再按领域顺序。</param>
/// <param name="Areas">按侧边栏顺序。</param>
public sealed record SidebarSnapshot(
    IReadOnlyDictionary<ViewID, int> Counts, ValueList<ProjectSummary> Projects, ValueList<AreaSummary> Areas)
{
    /// 读不到数据时用的空快照。
    public static SidebarSnapshot Empty { get; } = new(new Dictionary<ViewID, int>(), [], []);

    /// 今天里截止日期是今天或已过期的未完成任务和项目数：今天旁边的红色数字（H2）。
    public int TodayDue { get; init; }
    /// 收件箱里截止日期是今天或已过期的未完成任务数（N36）。它们同时在今天里。
    public int InboxDue { get; init; }
    /// 以后的项目（某天、开始日在以后），侧边栏顺序（L3）：侧边栏不显示，移动菜单折在每个领域末尾。
    public ValueList<ProjectSummary> LaterProjects { get; init; } = [];
    /// 垃圾箱视图的行数，不论完成与否（N16）：为 0 时侧边栏不显示垃圾箱。
    public int TrashCount { get; init; }
}

/// 一次已提交命令的变更通知，对应核心的 `ChangeSet(revision, ids, views)`。
/// <param name="Revision">命令的序号。</param>
/// <param name="Ids">改到的项。</param>
/// <param name="Views">成员或顺序可能变化的视图；界面只需重查这些。</param>
public sealed record StoreChange(ulong Revision, IReadOnlySet<string> Ids, IReadOnlySet<ViewID> Views);

/// 设置「移入日志」（requirements.md §2.3）。
public enum LogMode { Immediate, NextDay, Manual }

/// 从垃圾箱放回到哪里（UX08）。原归属不存在时数据源报 `restore_target_missing`，界面让用户选择。
public closed record RestoreTarget
{
    public sealed record Inbox : RestoreTarget;
    /// 不属于任何项目或领域，排期不变。
    public sealed record NoList : RestoreTarget;
    public sealed record Project(string Id) : RestoreTarget;
    public sealed record Area(string Id) : RestoreTarget;
}

/// 撤销/重做菜单的状态：标签是命令 ID，界面按资源键生成「撤销完成」。
public sealed record UndoHistory(string? UndoCommandId, string? RedoCommandId)
{
    public bool CanUndo => UndoCommandId is not null;
    public bool CanRedo => RedoCommandId is not null;
}

/// 显示简介（N26）：一项的几个时间，核心存的原值。
public sealed record ItemInfo(string Id, string Title, ItemStatus Status, DateTimeOffset CreatedAt, DateTimeOffset UpdatedAt)
{
    public bool IsProject { get; init; }
    public bool IsNote { get; init; }
    /// 完成或取消的时间，是哪一个看 `Status`。
    public DateTimeOffset? ClosedAt { get; init; }
    public DateTimeOffset? LoggedAt { get; init; }
    public DateTimeOffset? TrashedAt { get; init; }
}

public enum SnapshotKind { Daily, PreMigration, PreRestore }

/// 一份快照（design.md §6.1），设置 → 高级 → 备份与恢复列出它们。
public sealed record SnapshotRecord(
    string Path, SnapshotKind Kind, string AppVersion, long SchemaVersion, DateTimeOffset CreatedAt, LocalDay? LocalDay);

/// DayClock 转交的系统事件（design.md §4.2）。
public enum SystemEvent { Launch, Tick, Wake, TimeZoneChanged }

/// 一次 DayClock 事件的结果。
public sealed record DayReport(LocalDay Today, bool DayChanged)
{
    public ValueList<string> Archived { get; init; } = [];
    public SnapshotRecord? Snapshot { get; init; }
    /// 每日快照失败的错误码（磁盘满等），界面提示；不影响跨日处理。
    public string? SnapshotError { get; init; }
    /// 本次补生成的重复副本（C1）。
    public ValueList<string> Generated { get; init; } = [];
    /// 需要重新对账提醒：跨日、唤醒、时区变化、启动（C4、design.md §4.2）。
    public bool ReconcileReminders { get; init; }
}

/// 数据源抛出的错误，与 FfiException 同形：错误码稳定，界面按错误码选文案（Errand.Core.ErrorText）。
public sealed class StoreError(string code, string message, bool retryable = false) : Exception(message)
{
    public string Code { get; } = code;
    public bool Retryable { get; } = retryable;

    public static StoreError Invalid(string message) => new("invalid_argument", message);
}

// 组织（C3）

/// 任务行的「2/5」。
public readonly record struct ChecklistProgress(int Done, int Total);

public sealed record ChecklistItem(string Id, string Title, bool IsDone);

/// 粘贴到哪里（ui-design.md §5.19）。
public enum PasteTarget { Checklist, Notes }

/// 一个标签：最多嵌套一层，`Shortcut` 是单个小写字符（Alt + 它开关标签）。
public sealed record TagInfo(string Id, string Title, string? ParentId = null, string? Shortcut = null);

/// 多选编辑标签时一个标签的状态（UX09）。`IsMixed`：选中项里部分有，标签窗口显示混合态。
public readonly record struct TagState(string TagId, bool IsMixed);

/// 项目里的一个分组标题，含已归档的（ui-design.md §5.16）。
/// `Open` 是未关闭的任务数；为 0 且有任务时标题右侧常驻「归档」。
public sealed record HeadingInfo(string Id, string ProjectId, string Title, bool IsArchived, int Open, int Total, long Version);

/// 关闭项目或归档分组时，剩余未关闭子项怎么处理（requirements.md §2.3 末尾）。「取消操作」就是不发命令。
public enum RemainingChoice { CompleteAll, CancelAll }

/// 列表顶部的标签筛选和隐藏以后的项。
public sealed record ListFilter
{
    /// 只显示同时带这些标签的行（N44）。空＝不筛选。
    public ValueList<string> Tags { get; init; } = [];
    public bool HideLater { get; init; }
}

/// 筛选条上的一次点按（N44）：「全部」清空；标签普通点按＝只按它筛，Ctrl+点按（`Additive`）＝加选 / 取消它。
public closed record TagFilterPick
{
    public sealed record All : TagFilterPick;
    public sealed record Tag(string Id, bool Additive) : TagFilterPick;
}

/// 一页列表：查询结果、筛选条里的标签、以后的项的数量。
public sealed record ListPage(ViewResult Result)
{
    public ValueList<string> Tags { get; init; } = [];
    public int HiddenLater { get; init; }
}

/// 文字里的一段（Swift 用 NSRange）：UTF-16 位置和长度，可以直接用在 string 上。
public readonly record struct TextRange(int Location, int Length)
{
    /// 这一段之后的第一个位置。
    public int End => Location + Length;
}

/// 一条搜索结果（核心的 SearchHit）。`Kind`：`area` `project` `heading` `tag` `todo` `note`。
public sealed record SearchResult(string Id, string Kind, string Title)
{
    public bool IsDone { get; init; }
    public bool InTitle { get; init; } = true;
    /// 分组标题所在的项目，或任务所在的项目。
    public string? ProjectId { get; init; }
    public bool IsLogged { get; init; }
    /// 标题里的高亮（字素边界）。
    public ValueList<TextRange> TitleRanges { get; init; } = [];
    /// 正文命中：命中的那一行原文与高亮。
    public string? Snippet { get; init; }
    public ValueList<TextRange> SnippetRanges { get; init; } = [];
}
