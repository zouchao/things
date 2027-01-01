// 列表里的一行。移植自 apps/macos/Sources/ErrandList/TaskListModel.swift 的 TaskListModel.Row。
using Errand.App.Store;

namespace Errand.App.Lists;

public enum TaskListRowKind
{
    Task, Header,
    /// 随时里折起来的长分组末尾的「显示另外 N 项」（Things 的 Show 18 more），点它展开；日志最下面的「显示更多」也是。
    More,
    /// 一行说明：移出当前列表的项原来的位置上的「1 项已移出收件箱 [好]」（I2，Things），外部页的空态。
    Notice,
    /// 列表里的「显示 / 隐藏…」开关（L3）：以后的项、项目里已归档的项、某天里活动项目的项。
    Toggle,
    LogNow,
    /// 日历事件（N45，Things 的 Calendar Events）。只读：不能选、不能拖、不算数。
    Event,
    /// Jira 工单（N51）。同样只读，点开跳浏览器。
    Jira,
}

/// 灰底块里这一行的位置：决定圆角画在哪两头。计划里的事件没有块（null）。
public enum EventBlock { Single, First, Middle, Last }

public sealed record TaskListRow(string Id, string Title)
{
    public TaskListRowKind Kind { get; init; } = TaskListRowKind.Task;
    public TaskSectionKind Section { get; init; } = new TaskSectionKind.Plain();
    public string Notes { get; init; } = "";
    public ItemStatus Status { get; init; } = ItemStatus.Open;
    /// 非今天视图里属于今天的任务显示黄星（ui-design.md §5.1）。
    public bool ShowsTodayStar { get; init; }
    public bool IsEvening { get; init; }
    public RowFormat.Deadline? Deadline { get; init; }
    /// 还没到的截止日画灰旗（N17，「有截止日期」里 Things 的「1 day left」）；别的列表的旗总是红的。
    public bool GreyFlagAhead { get; init; }
    /// 所属项目或领域，只在聚合视图里显示。
    public string? ContainerTitle { get; init; }
    /// 重复身份（ui-design §5.1，N13）：模板和计划里的期次标题前蓝色圆底箭头，副本小灰箭头。
    public RepeatStyle? RepeatStyle { get; init; }
    /// 副本和期次是哪一期（读屏「12月24日这一期」）。
    public LocalDay? Occurrence { get; init; }
    /// 清单进度「2/5」（T15），行上只显示清单图标，进度给读屏；没有清单时为 null。
    public string? ChecklistText { get; init; }
    /// 列表里的笔记（N31）：复选框的位置画一张纸，不能完成。
    public bool IsNote { get; init; }
    /// 开始于某天：复选框画虚线（Things 一样）。
    public bool IsSomeday { get; init; }
    /// 以后的项（可以隐藏的那些）：未完成，开始日在以后或某天（L3）。
    public bool IsLater { get; init; }
    /// 标签名，行尾显示（T16）。
    public ValueList<string> TagTitles { get; init; } = [];
    /// 铃铛 + HH:MM（ui-design §5.8）；只有开放的项显示，关闭的不再提醒。
    public string? ReminderTime { get; init; }
    /// 项目行（某天里的休眠项目等）：饼图和右边灰色的剩余数（H2）。
    public ProjectProgress? ProjectProgress { get; init; }
    /// 标题前的灰色日期块（I4、J3，Things）：一周内写星期（「周四」），否则「9月2日」。
    public string? DateChip { get; init; }
    /// 已归档的项标题前的蓝字：完成或取消的那一天（N34c，Things）。有它的行标题不划线，除非是取消的。
    public string? ClosedDate { get; init; }
    /// 日志、已归档项目里的行：标题是正文色。项目页里已归档的项是灰的。
    public bool InLogbook { get; init; }
    /// 日历事件（N45）：点它打开日历。别的行是 null。
    public CalendarEvent? Event { get; init; }
    /// 事件行左边的时间（日历的颜色）；全天和跨天的后面几天为 null，那里画小竖条。
    public string? EventTime { get; init; }
    public CalendarColor? EventColor { get; init; }
    /// 事件行在浅灰底块里的位置；计划里的事件没有块。
    public EventBlock? EventBlock { get; init; }
    /// 这一段事件的最后一行：下面留一段空再接任务。
    public bool EventEndsGroup { get; init; }
    /// 读屏念的事件（时间、标题、日历名）。
    public string? EventSpoken { get; init; }
    /// Jira 工单（N51）：点它跳浏览器。别的行是 null。状态色点按它的 StatusCategory 取色。
    public JiraIssue? Jira { get; init; }
    /// 读屏念的工单（工单号、摘要、状态，有到期再加上到期）。
    public string? JiraSpoken { get; init; }
    /// `Toggle` 行是哪个开关。
    public ListToggle? Toggle { get; init; }
    /// `More` 行折起来的行数。
    public int HiddenCount { get; init; }
    /// 分组标题下面有几行任务（读屏说「没有任务」「3 项」）。
    public int SectionCount { get; init; }

    public bool IsTask => Kind == TaskListRowKind.Task;
    public bool IsHeader => Kind == TaskListRowKind.Header;

    /// 项目分组标题那一行的分组 ID；别的行为 null。
    public string? HeadingId => IsHeader && Section is TaskSectionKind.Heading(var id, _) ? id : null;

    private const string MoreItemsId = "more:items";
    public bool IsMoreItems => Id == MoreItemsId;

    public static TaskListRow From(TaskRow row, ViewID view, LocalDay today, TaskSectionKind? section = null)
    {
        section ??= new TaskSectionKind.Plain();
        var open = row.Status == ItemStatus.Open;
        var someday = row.When is When.Someday;
        // 完成了的项目一关闭就在「已归档项目」里，那时它自己可能还没归档。垃圾箱里没有日期。
        var closed = (row.IsLogged || view is ViewID.LoggedProjects || section is TaskSectionKind.Logged) && view is not ViewID.Trash;
        return new TaskListRow(row.Id, row.Title)
        {
            Section = section,
            Notes = row.Notes,
            Status = row.Status,
            IsNote = row.IsNote,
            ShowsTodayStar = row.IsInToday && open && view is not ViewID.Today,
            IsEvening = row.IsEveningToday && view is not ViewID.Today,
            // 「有截止日期」（N17）：右边是倒数（「今天」「还剩 1 天」），别的列表照旧。
            Deadline = row.Deadline is not { } deadline ? null
                : view is ViewID.Deadlines ? RowFormat.DeadlineCountdown(deadline, today) : RowFormat.DeadlineText(deadline, today),
            GreyFlagAhead = view is ViewID.Deadlines,
            // 随时、某天、笔记按领域和项目分组（F1）：分组标题就是所属，行里不再重复。
            ContainerTitle = view is ViewID.Project or ViewID.Area or ViewID.Anytime or ViewID.Someday or ViewID.Repeating or ViewID.AllProjects or ViewID.Notes
                ? null : row.ContainerTitle,
            RepeatStyle = row.RepeatBadge is { } badge ? Lists.RepeatStyle.From(badge) : null,
            Occurrence = row.RepeatBadge?.Occurrence,
            ReminderTime = open ? row.ReminderTime : null,
            ChecklistText = row.Checklist is { } checklist ? L10n.Format("row.checklist_progress", checklist.Done, checklist.Total) : null,
            IsSomeday = someday,
            IsLater = open && (someday || (row.When is When.On(var start, _) && start > today)),
            ProjectProgress = row.IsProject ? row.ProjectProgress : null,
            InLogbook = view is ViewID.Logbook or ViewID.LoggedProjects,
            ClosedDate = closed && row.ClosedDay is { } closedDay ? RowFormat.ClosedDate(closedDay, today) : null,
            DateChip = !closed && ChipDay(row, view, today) is { } chip ? RowFormat.DateChip(chip, today) : null,
        };
    }

    /// 标题前灰色日期块上的那一天（J3，Things 的「Nov 13」）：重复列表是下一次出现日；
    /// 项目、领域、随时、标签、笔记里是以后某天的开始日。
    /// 计划已按天分组，收件箱、今天、某天没有；今天、今晚的项照旧是 ⭐ / 🌙。已归档的项没有，它们是蓝字的 `ClosedDate`。
    private static LocalDay? ChipDay(TaskRow row, ViewID view, LocalDay today) => view switch
    {
        ViewID.Repeating => row.NextAppear,
        ViewID.Project or ViewID.Area or ViewID.Heading or ViewID.Anytime or ViewID.Tag or ViewID.Notes or ViewID.Items =>
            row.When is When.On(var start, _) && start > today ? start : null,
        _ => null,
    };

    internal static TaskListRow ForHeader(TaskSectionKind kind, LocalDay today, ViewID? view = null) =>
        new($"header:{SectionId(kind)}", RowFormat.HasPlainTitles(view) ? RowFormat.PlainTitle(kind, today) : RowFormat.Title(kind, today))
        {
            Kind = TaskListRowKind.Header, Section = kind,
        };

    internal static TaskListRow ForMore(TaskSectionKind kind, int hidden) => new($"more:{SectionId(kind)}", kind switch
    {
        TaskSectionKind.Later => L10n.Format("list.show_later_projects", hidden),
        TaskSectionKind.Logged => L10n.Text("list.show_logged_projects"),
        _ => L10n.Format("list.show_more", hidden),
    })
    {
        Kind = TaskListRowKind.More, Section = kind, HiddenCount = hidden,
    };

    /// 日志最下面的「显示更多」（N39，Things 的 More items）：点了再显示一页。
    internal static TaskListRow ForMoreItems(int hidden) =>
        new(MoreItemsId, L10n.Text("list.more_items")) { Kind = TaskListRowKind.More, HiddenCount = hidden };

    /// 日志最上面的「已完成项移入日志」按钮（N39，Things 的 Log Now）。
    internal static TaskListRow ForLogNow() => new("log_now", L10n.Text("list.log_now")) { Kind = TaskListRowKind.LogNow };

    internal static TaskListRow ForToggle(ListToggle toggle, bool open, int hidden, TaskSectionKind section) => new(toggle.Key, toggle.Title(open, hidden))
    {
        Kind = TaskListRowKind.Toggle, Section = section, Toggle = toggle, HiddenCount = hidden,
    };

    /// 一行说明：外部页（Jira／Teams／日历）的空态、未启用、筛选无匹配。只读，不能选。
    internal static TaskListRow ForNotice(string id, string title, TaskSectionKind? section = null) =>
        new(id, title) { Kind = TaskListRowKind.Notice, Section = section ?? new TaskSectionKind.Plain() };

    private static string SectionId(TaskSectionKind kind) => new TaskSection(kind, []).Id;
}
