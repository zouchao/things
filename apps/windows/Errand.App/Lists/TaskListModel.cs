// 任务列表的交互模型：行顺序与分组、原地展开与编辑草稿、选择、拖拽排序和它的键盘等价。
// 不含界面，方便单测；列表控件只读写这个模型。Swift 里是值类型：要试一次再决定用不用时，先 `Copy()`。
// 移植自 apps/macos/Sources/ErrandList/TaskListModel.swift。
using Errand.App.Commands;
using Errand.App.Platform;
using Errand.App.Store;

namespace Errand.App.Lists;

/// 一次移动的结果，交给数据源的 `Move` 命令。界面只传相邻行 ID，不计算排序值（design.md §3）。
/// <param name="Ids">被移动的行，按移动后的列表顺序。</param>
/// <param name="After">移动后紧挨在这批行之前的同组任务；在分组顶部时为 null。</param>
/// <param name="Before">移动后紧挨在这批行之后的同组任务；在分组底部时为 null。</param>
/// <param name="Section">放进了哪个分组（今晚、计划中的某天等）。</param>
public sealed record MoveResult(ValueList<string> Ids, string? Before, string? After, TaskSectionKind Section);

/// 卡片里要提交的修改；没改的字段为 null。
public sealed record TaskEdit(string Id, string? Title, string? Notes)
{
    /// 还没入库的新任务：提交时新建，`After` 是它下面要接的行。
    public bool IsNew { get; init; }
    public string? After { get; init; }
    /// 新建的是笔记（N31）。
    public bool IsNote { get; init; }
}

/// 项目、领域里以后的项（L3）：是不是正在隐藏、有几项。没有以后的项时 `Count` 是 0，没有开关那一行。
public readonly record struct LaterItems(bool Hidden, int Count);

/// 还没入库的新任务行（核心不存空白任务，UX01）：有了标题或备注才建。`After`：它接在哪一行（或哪个分组标题）下面。
public readonly record struct PendingRow(string Id, string? After);

/// 还没入库的新分组标题（核心在名字回车时才建，N4）：放在 `Before` 这个分组前面（null 在最后），
/// `Moving` 这几行任务显示在它下面。和核心建好后的样子一样。
public sealed record PendingHeading(string? Before, ValueList<string> Moving);

public sealed class TaskListModel
{
    /// 卡片里正在编辑的内容。`Saved*` 是最近一次提交（或展开时）的值，用来判断改没改。
    public sealed record CardDraft(string Id, string Title, string Notes)
    {
        internal string SavedTitle { get; init; } = Title;
        internal string SavedNotes { get; init; } = Notes;
    }

    // 尺寸：都照 Things 的截图量（N38）。

    /// 日历事件一行（N45：四行 64，上下各留 8）。
    public const double EventRowHeight = 16;
    /// 浅灰底块上下各留的空。
    public const double EventBlockPadding = 8;
    /// 灰底块下面到第一个任务。
    public const double EventBlockGap = 28;
    /// 计划里最后一行事件到第一个任务。
    public const double EventGroupGap = 8;
    /// Jira 工单一行（N51）：照只读的日历事件行。
    public const double JiraRowHeight = 16;
    /// 折叠行高（ui-design.md §4.3）。
    public const double RowHeight = 28;
    /// 标题下面有所属项目 / 领域那一行灰字时的行高。
    public const double SubtitledRowHeight = 38;
    /// 打开的卡片上面、下面让开的空（Things：卡片打开时上下的行都让开）。
    public const double CardSpaceAbove = 30;
    public const double CardSpaceBelow = 45;
    /// 展开的那一行的高度：标题、一行备注、底部一行（没有清单时），加上卡片上下的空。备注多一行，卡片高一行（Things 一样）。
    public const double ExpandedHeight = 140 + CardSpaceAbove + CardSpaceBelow;
    /// 备注一行的高度（正文字号加行距）；备注最多长到 MaxNotesLines 行，再多就在框里滚动。
    public const double NotesLineHeight = 19;
    public const int MaxNotesLines = 8;
    /// 日志最上面放按钮的那一行（N39）：按钮离行顶 8、高 24，下沿到第一组标题下面的线 82。
    public const double LogNowHeight = 35;
    /// 清单一行，放得下 24×24 的复选框热区。
    public const double ChecklistRowHeight = 27;
    /// 卡片里的日期行（When、截止日）各一行，最后一行和底部的图标在同一行上，再多一行卡片高一行。
    public const double DateRowHeight = 20;
    public const double DateRowSpacing = 7;
    /// 卡片里的标签行（H1、H3）：有标签时一行胶囊，在日期行上面，卡片高一行；胶囊放不下时换行，每多一行卡片高一行。
    public const double TagRowHeight = 18;
    public const double TagLineSpacing = 4;
    /// 分组标题：最上面的一个，或紧跟在另一个标题下面的。
    public const double HeaderHeight = 38;
    /// 上面还有任务时多留的空（组与组之间），所有列表一样；今晚前面再大一点。
    public const double HeaderGap = 29;
    public const double EveningGap = 40;
    /// 计划的日、月标题：线在字的上面。
    public const double DayHeaderHeight = 39;
    public const double DayHeaderGap = 40;
    /// 领域页里项目和任务之间空的一段。
    public const double ProjectsGap = 14;
    /// 「显示另外 N 项」；「隐藏以后的项」那样的开关离上面的任务再远一点。
    public const double MoreHeight = 36;
    public const double ToggleGap = 28;
    /// 「已移出」那一条，连上下的空。
    public const double NoticeHeight = 77;

    /// 随时里一个项目分组最多先显示几行，其余折进「显示另外 N 项」（Things 一样）。某天全部显示。
    public const int CollapsedGroupLimit = 3;

    internal const string PendingHeadingId = "new:heading";

    private List<TaskListRow> rows;
    private List<TaskListRow> leaving = [];
    private HashSet<string> selectedIds = [];
    private int pendingSequence;
    /// 最近一次重查时核心给的行（不含放回去的离开行）。
    private HashSet<string> rowsFromQuery = [];
    /// 和离开行一起放回去的分组标题（N7）：分组只剩离开的行，核心重查就不再给它的标题（今晚、计划的某天、
    /// 今天和随时里的项目组）。等的时候标题留在行上面，到时间和行一起淡出收起。
    private HashSet<string> heldHeaders = [];

    public IReadOnlyList<TaskListRow> Rows => rows;
    public IReadOnlyList<TaskListRow> TaskRows => [.. rows.Where(r => r.IsTask)];
    public ViewID? View { get; private set; }
    /// 同一时间只有一行展开（ui-design.md §5.2）。
    public string? ExpandedId { get; private set; }
    public CardDraft? Draft { get; private set; }
    public IReadOnlySet<string> SelectedIds => selectedIds;
    /// 选中的项目分组标题（G2，Things 一样）：新建时放在这个分组的最前面。和任务的选择互斥。
    public string? SelectedHeading { get; private set; }
    /// 选中的是「显示更多」那一行（N39）：↓ 走得到它，回车、空格再显示一页。没有选中任何任务。
    public bool SelectsMoreItems { get; private set; }
    public PendingRow? Pending { get; private set; }
    public PendingHeading? PendingHeading { get; private set; }
    /// 收起时丢掉的那一行空白新任务的下标（还没告诉列表控件）。控制器每次改完模型都要取走它并删掉控件里的那一行，
    /// 否则控件还以为有这一行，下标错位。
    public int? DroppedRow { get; private set; }

    /// 展开的卡片里备注框的高度（按当时的宽度排出来的行数，1…MaxNotesLines 行）；null 表示一行。
    public double? ExpandedNotesHeight { get; set; }
    /// 展开的卡片里有几行清单（已有的项加上正在新建的那一项）；null 表示不显示清单。
    public int? ExpandedChecklistRows { get; set; }
    /// 展开的卡片里设置了几个日期（When、截止日：0…2）。
    public int ExpandedDateRows { get; set; }
    /// 展开的卡片里标签行排成几行（0 是没有标签行）。编辑标签时输入框跟在最后一个胶囊后面，也算在里面。
    public int ExpandedTagLines { get; set; }

    public static bool IsPendingId(string id) => id.StartsWith("new:", StringComparison.Ordinal);

    public TaskListModel(IEnumerable<TaskListRow> rows) => this.rows = [.. rows];

    /// 各改各的一份。
    public TaskListModel Copy()
    {
        var copy = (TaskListModel)MemberwiseClone();
        copy.rows = [.. rows];
        copy.leaving = [.. leaving];
        copy.selectedIds = [.. selectedIds];
        copy.rowsFromQuery = [.. rowsFromQuery];
        copy.heldHeaders = [.. heldHeaders];
        return copy;
    }

    /// 把数据源的查询结果铺成行：没有标题的普通组不画标题行。
    /// `expandedGroups` 是这次会话里点过「显示另外 N 项」的分组（`TaskSection.Id`），
    /// 也记着打开了的开关（`ListToggle` 的名字，某天的活动项目反过来：记着收起了的）。
    /// `limit`：只显示前这么多项，后面的换成「显示更多」一行（日志，N39）；`offersLogNow`：最上面放移入日志的按钮。
    public TaskListModel(
        ViewResult result, LocalDay today, IReadOnlyDictionary<string, string>? tagTitles = null, IReadOnlySet<string>? expandedGroups = null,
        LaterItems? later = null, int? limit = null, bool offersLogNow = false, CalendarPresentation? calendar = null,
        JiraPresentation? jira = null, CalendarPresentation? teams = null, string externalFilter = "")
    {
        rows = [];
        View = result.View;
        bool Expanded(string group) => expandedGroups?.Contains(group) ?? false;
        var room = limit ?? int.MaxValue;
        foreach (var section in result.Sections)
        {
            // 某天（L3）：标记后面是活动项目里的某天任务，默认展开（Things 3.7.4），收起时整段不要。
            if (section.Kind is TaskSectionKind.ActiveProjects)
            {
                var open = !Expanded(ListToggle.ActiveProjects.Key);
                rows.Add(TaskListRow.ForToggle(ListToggle.ActiveProjects, open, 0, section.Kind));
                if (open) continue;
                break;
            }
            if (room <= 0) continue;
            List<TaskListRow> tasks =
            [
                .. section.Rows.Take(room).Select(row => TaskListRow.From(row, result.View, today, section.Kind) with
                {
                    TagTitles = row.TagIds.Select(id => tagTitles?.GetValueOrDefault(id)).OfType<string>().ToValueList(),
                }),
            ];
            room -= tasks.Count;
            if (section.Kind is TaskSectionKind.Plain)
            {
                rows.AddRange(tasks);
            }
            // 项目页最后的已归档任务（L3，Things 的「Show logged items」）：先收起来，打开后开关在它们上面。
            else if (section.Kind is TaskSectionKind.Logged && result.View is ViewID.Project)
            {
                var open = Expanded(ListToggle.Logged.Key);
                rows.Add(TaskListRow.ForToggle(ListToggle.Logged, open, tasks.Count, section.Kind));
                if (open) rows.AddRange(tasks);
            }
            // 「所有项目」（K3）：以后的、已归档的项目没有标题，先折在灰色的「显示…」一行后面，点了就地展开。
            else if (section.Kind is TaskSectionKind.Later or TaskSectionKind.Logged)
            {
                if (Expanded(section.Id)) rows.AddRange(tasks);
                else rows.Add(TaskListRow.ForMore(section.Kind, tasks.Count));
            }
            else
            {
                rows.Add(TaskListRow.ForHeader(section.Kind, today, result.View) with { SectionCount = section.Rows.Count });
                if (Folds(section, result.View) && !Expanded(section.Id))
                    rows.AddRange([.. tasks.Take(CollapsedGroupLimit), TaskListRow.ForMore(section.Kind, tasks.Count - CollapsedGroupLimit)]);
                else
                    rows.AddRange(tasks);
            }
        }
        if (later is { Count: > 0 } items) PlaceLaterToggle(items);
        if (limit is { } shown && result.Sections.Sum(s => s.Rows.Count) is var total && total > shown) rows.Add(TaskListRow.ForMoreItems(total - shown));
        if (offersLogNow) rows.Insert(0, TaskListRow.ForLogNow());
        calendar ??= CalendarPresentation.Empty;
        PlaceEvents(calendar, today);
        var filter = externalFilter.Trimmed();
        // 外部页（N51、N65）：整页都是外部数据。核心不服务这些视图，行全从这里来。
        if (View is ViewID.Jira) rows = [.. JiraPage(jira ?? JiraPresentation.Empty, today, filter)];
        else if (View is ViewID.Teams) rows = [.. ExternalEventRows.Rows(teams ?? CalendarPresentation.Empty, View, today, "teams", filter)];
        else if (View is ViewID.Calendar) rows = [.. ExternalEventRows.Rows(calendar, View, today, "calendar", filter)];
    }

    /// 功能没开时是引导去设置的一行；页内筛选按已取回工单的摘要过滤。
    private static IReadOnlyList<TaskListRow> JiraPage(JiraPresentation jira, LocalDay today, string filter)
    {
        if (!jira.IsEnabled) return [TaskListRow.ForNotice("jira:disabled", L10n.Text("jira.disabled"))];
        var needle = TextMatch.Fold(filter);
        if (needle.Length == 0) return JiraRows.Rows(jira.Issues, new TaskSectionKind.Plain(), today);
        IReadOnlyList<JiraIssue> issues = [.. jira.Issues.Where(i => TextMatch.Matches(i.Summary, needle))];
        return issues.Count == 0 ? [TaskListRow.ForNotice("jira:no_matches", L10n.Format("external.no_matches", filter))]
            : JiraRows.Rows(issues, new TaskSectionKind.Plain(), today);
    }

    /// 日历事件（N45）：今天、明天、某一天的页在最上面摆一整块；计划里摆在每一天标题下面、任务上面。
    /// 别的列表不显示事件（Things 只在今天和计划里显示，明天照计划的某一天）。
    private void PlaceEvents(CalendarPresentation calendar, LocalDay today)
    {
        if (View is ViewID.Upcoming)
            PlaceUpcomingEvents(calendar, today);
        else if ((View is ViewID.Today ? today : View?.PlannedDay(today)) is { } day)
            rows.InsertRange(0, CalendarRows.Rows(calendar.On(day), day, FirstSection, block: true, calendar));
    }

    private TaskSectionKind FirstSection => rows.Count == 0 ? new TaskSectionKind.Plain() : rows[0].Section;

    /// 计划里每一天的标题下面摆事件。核心只给有任务的那一天；只有日历事件的那一天也要出现（Things 的计划是看一周的日程）。
    /// 日子组在最前面，月份组接在后面，顺序不变。
    private void PlaceUpcomingEvents(CalendarPresentation calendar, LocalDay today)
    {
        static LocalDay? DayOf(TaskListRow row) => row.Section is TaskSectionKind.Day(var day) ? day : null;
        List<TaskListRow> dated = [.. rows.TakeWhile(r => DayOf(r) is not null)], rest = [.. rows.Skip(dated.Count)];
        var groups = dated.GroupBy(r => DayOf(r)!.Value).ToDictionary(g => g.Key, g => g.ToList());
        rows = [];
        foreach (var day in groups.Keys.Union(calendar.Events.Keys.Where(d => d > today)).Order())
        {
            TaskSectionKind section = new TaskSectionKind.Day(day);
            var group = groups.GetValueOrDefault(day, [TaskListRow.ForHeader(section, today, View)]);
            rows.Add(group[0]);
            rows.AddRange(CalendarRows.Rows(calendar.On(day), day, section, block: false, calendar));
            rows.AddRange(group.Skip(1));
        }
        rows.AddRange(rest);
    }

    /// 「隐藏以后的项」开关（L3）：显示时放在第一个以后的项前面（核心把以后的项排在现在的项后面），
    /// 隐藏时放在列表最后（已归档的项之前）。领域页的以后的项有自己的「计划」「某天」组（N8，Things 的截图）：
    /// 开关总在最后，显示时在这两组下面。
    private void PlaceLaterToggle(LaterItems later)
    {
        var at = later.Hidden || rows.Exists(r => IsLaterSection(r.Section)) ? -1 : rows.FindIndex(r => r.IsTask && r.IsLater);
        if (at < 0) at = rows.FindIndex(r => r.Section is TaskSectionKind.Logged);
        if (at < 0) at = rows.Count;
        rows.Insert(at, TaskListRow.ForToggle(ListToggle.Later, !later.Hidden, later.Count, SectionAround(at)));
    }

    /// 插在 `at` 处的行归哪个分组：原来在那里的行的，末尾就是最后一行的。
    private TaskSectionKind SectionAround(int at) => rows.Count == 0 ? new TaskSectionKind.Plain() : rows[Math.Min(at, rows.Count - 1)].Section;

    /// 领域页的「计划」「某天」组（N8）：按日子排，不能拖进来，也不能在里面手动排序。
    public static bool IsLaterSection(TaskSectionKind kind) => kind is TaskSectionKind.Upcoming or TaskSectionKind.Someday;

    /// 随时里任务超过上限的项目分组折起来。
    private static bool Folds(TaskSection section, ViewID view) =>
        view is ViewID.Anytime && section.Kind is TaskSectionKind.Container(ContainerKind.Project, _, _) && section.Rows.Count > CollapsedGroupLimit;

    /// 在第 `index` 行之前放一条「已移出」（I2）。已经有一条时换掉它；下标超出时放到末尾。
    public void InsertNotice(string title, int index)
    {
        RemoveNotice();
        var at = Math.Clamp(index, 0, rows.Count);
        rows.Insert(at, TaskListRow.ForNotice("notice:moved", title, SectionAround(at)));
    }

    public void RemoveNotice() => rows.RemoveAll(r => r.Kind == TaskListRowKind.Notice);

    public TaskListRow? Notice => rows.Find(r => r.Kind == TaskListRowKind.Notice);

    private TaskListRow? Find(string id) => rows.Find(r => r.Id == id);

    // 勾上后稍等再离开（L4）

    /// 刚勾上、马上要离开当前列表的行（立即移入日志，Things：勾上后约 1 秒才收起）：重查结果里已经没有它们，
    /// 这期间仍放在原来的位置，显示为已完成。
    public IReadOnlyList<TaskListRow> Leaving => leaving;

    /// 记下这几行（勾上之前在列表里的样子），之后重查时放回原位。
    public void BeginLeaving(IEnumerable<string> ids, ItemStatus status = ItemStatus.Completed)
    {
        foreach (var id in ids)
        {
            if (!leaving.Exists(r => r.Id == id) && Find(id) is { IsTask: true } row)
                leaving.Add(row with { Status = status, ReminderTime = null, ShowsTodayStar = false });
        }
    }

    /// 等待结束：不再放回去，返回它们现在的下标（由大到小，列表控件按这个删）。和它们一起留着的分组标题（N7）也一起走。
    public IReadOnlyList<int> FinishLeaving()
    {
        HashSet<string> ids = [.. leaving.Select(r => r.Id), .. heldHeaders];
        leaving = [];
        heldHeaders = [];
        List<int> removed = [];
        for (var i = rows.Count - 1; i >= 0; i--)
        {
            if (!ids.Contains(rows[i].Id) || rowsFromQuery.Contains(rows[i].Id)) continue;
            rows.RemoveAt(i);
            removed.Add(i);
        }
        selectedIds.ExceptWith(ids);
        return removed;
    }

    /// 重查后：核心又给了、而且是未完成的离开行（等的时候重开了）不再离开；核心已不再给的按勾上前的位置放回去。
    /// 核心不再给的、紧挨在离开行上面的分组标题（分组的今天里还有再上面的「今晚」）也一起放回去。
    private void RestoreLeaving(List<TaskListRow> previous)
    {
        rowsFromQuery = [.. rows.Select(r => r.Id)];
        heldHeaders = [];
        if (leaving.Count == 0) return;
        leaving.RemoveAll(row => Find(row.Id) is { Status: ItemStatus.Open });
        var missing = leaving.Where(r => !rowsFromQuery.Contains(r.Id)).ToDictionary(r => r.Id);
        foreach (var id in missing.Keys)
        {
            // 往上跳过同组的行，到这一组的标题；它和再上面连着的空分组标题核心都不给了，就留着。
            var i = previous.FindIndex(r => r.Id == id) - 1;
            while (i >= 0 && !previous[i].IsHeader) i--;
            for (; i >= 0 && previous[i].IsHeader && !rowsFromQuery.Contains(previous[i].Id); i--) heldHeaders.Add(previous[i].Id);
        }
        // 按勾上前的顺序一行行放回去：标题先放，行就接在它后面。
        HashSet<string> present = [.. rowsFromQuery];
        for (var i = 0; i < previous.Count; i++)
        {
            var id = previous[i].Id;
            if (!missing.Remove(id, out var row) && !heldHeaders.Contains(id)) continue;
            // 放在它原来上一行的后面；上一行也不在了就放在原来的下标。
            var above = previous.FindLastIndex(Math.Max(i - 1, 0), i, r => present.Contains(r.Id));
            var at = above < 0 ? Math.Min(i, rows.Count) : rows.FindIndex(r => r.Id == previous[above].Id) + 1;
            rows.Insert(at, row ?? previous[i]);
            present.Add(id);
        }
        rows.AddRange(missing.Values);
    }

    // 高度

    public double HeightOfRow(int index)
    {
        var row = rows[index];
        return row.Kind switch
        {
            TaskListRowKind.Event => EventHeight(row),
            TaskListRowKind.Jira => JiraRowHeight,
            TaskListRowKind.Notice => NoticeHeight,
            TaskListRowKind.More => MoreHeight,
            TaskListRowKind.Toggle => MoreHeight + (index > 0 ? ToggleGap : 0),
            TaskListRowKind.LogNow => LogNowHeight,
            TaskListRowKind.Header => HeaderRowHeight(row, afterTasks: index > 0 && !rows[index - 1].IsHeader),
            TaskListRowKind.Task when row.Id == ExpandedId => CardHeight,
            TaskListRowKind.Task => (row.ContainerTitle is null ? RowHeight : SubtitledRowHeight) + SpaceBelow(index),
        };
    }

    private static double HeaderRowHeight(TaskListRow row, bool afterTasks)
    {
        var (height, gap) = row.Section switch
        {
            TaskSectionKind.Day or TaskSectionKind.Month or TaskSectionKind.ClosedOn => (DayHeaderHeight, DayHeaderGap),
            TaskSectionKind.Evening => (HeaderHeight, EveningGap),
            _ => (HeaderHeight, HeaderGap),
        };
        return height + (afterTasks ? gap : 0);
    }

    /// 清单每项一行（T15），没有常驻的新建一格；没有清单能力的数据源不加。
    private double CardHeight =>
        ExpandedHeight + (ExpandedNotesHeight ?? NotesLineHeight) - NotesLineHeight
        + Math.Max(0, ExpandedDateRows - 1) * (DateRowHeight + DateRowSpacing)
        + (ExpandedTagLines == 0 ? 0 : ExpandedTagLines * TagRowHeight + (ExpandedTagLines - 1) * TagLineSpacing + DateRowSpacing)
        + (ExpandedChecklistRows ?? 0) * ChecklistRowHeight;

    /// 事件行：一行 16，灰底块两头各加 8 的内边距，最后一行下面再加到任务的空。
    private static double EventHeight(TaskListRow row) =>
        EventRowHeight
        + (row.EventBlock is EventBlock.First or EventBlock.Single ? EventBlockPadding : 0)
        + (row.EventBlock is EventBlock.Last or EventBlock.Single ? EventBlockPadding : 0)
        + (!row.EventEndsGroup ? 0 : row.EventBlock is null ? EventGroupGap : EventBlockGap);

    /// 行下面多空的一段（算在行高里）：领域页里最后一个项目和第一个任务之间。
    public double SpaceBelow(int index) =>
        View is ViewID.Area && rows[index].ProjectProgress is not null && index + 1 < rows.Count
        && rows[index + 1] is { IsTask: true, ProjectProgress: null } ? ProjectsGap : 0;

    // 选择与展开

    /// 改变选择。多选或选中别的行时收起卡片，并返回需要提交的修改（UX02）。
    public TaskEdit? Select(IReadOnlySet<string> ids)
    {
        selectedIds = [.. rows.Where(r => r.IsTask && ids.Contains(r.Id)).Select(r => r.Id)];
        var only = ids.Count == 1 ? Find(ids.First()) : null;
        SelectedHeading = only?.HeadingId;
        SelectsMoreItems = only is { IsMoreItems: true };
        return ExpandedId is null || selectedIds.SetEquals([ExpandedId]) ? null : Collapse();
    }

    /// 展开一行；之前展开的行先收起，返回它需要提交的修改。
    public TaskEdit? Expand(string id)
    {
        if (id == ExpandedId || Find(id) is not { IsTask: true } row) return null;
        var edit = Collapse();
        Open(id, row.Title, row.Notes);
        return edit;
    }

    private void Open(string id, string title, string notes)
    {
        ExpandedId = id;
        Draft = new CardDraft(id, title, notes);
        selectedIds = [id];
        SelectsMoreItems = false;
    }

    /// 收起卡片，返回需要提交的修改。还空着的新任务直接丢掉：不入库、不占撤销。
    public TaskEdit? Collapse()
    {
        var edit = SaveDraft();
        ExpandedId = null;
        Draft = null;
        if (edit is null && Pending is { } pending)
        {
            var at = rows.FindIndex(r => r.Id == pending.Id);
            if (at >= 0)
            {
                rows.RemoveAt(at);
                DroppedRow = at;
            }
            selectedIds.Remove(pending.Id);
            Pending = null;
        }
        return edit;
    }

    /// 控制器已经让列表控件删掉了这一行。
    public void DropDroppedRow() => DroppedRow = null;

    /// 在 `after` 下面（没有选中时在第一个分组末尾）放一行空白新任务并展开。
    /// `heading` 是选中的分组标题（G2）：放在这个分组的最前面，入库时 `After` 是分组 ID（核心据此放进分组顶部）。
    /// `note`：放的是一条新笔记（N31）。返回之前展开的行需要提交的修改。
    public TaskEdit? InsertPending(string? after, string? heading = null, bool note = false)
    {
        var edit = Collapse();
        var id = $"new:{++pendingSequence}";
        var headingRow = heading is null ? -1 : rows.FindIndex(r => r.HeadingId == heading);
        var anchor = after is null ? -1 : rows.FindIndex(r => r.Id == after);
        TaskSectionKind section;
        int at;
        if (heading is null && rows.Count > 0 && IsLaterSection(rows[Math.Max(anchor, 0)].Section))
        {
            // 领域页的计划、某天组（N8）：新任务没有日期，放在现在的项的最后（不然存下来后会跳出这一组）。
            section = new TaskSectionKind.Plain();
            var last = rows.FindLastIndex(r => r.IsTask && r.Section is TaskSectionKind.Plain);
            at = last + 1;
            after = last < 0 ? null : rows[last].Id;
        }
        else if (headingRow >= 0)
        {
            section = rows[headingRow].Section;
            at = headingRow + 1;
            after = heading;
        }
        else if (anchor >= 0)
        {
            section = rows[anchor].Section;
            at = anchor + 1;
        }
        else
        {
            section = FirstSection;
            at = rows.FindLastIndex(r => r.Section == section) + 1;
        }
        rows.Insert(at, new TaskListRow(id, "") { Section = section, IsNote = note });
        Pending = new PendingRow(id, after);
        Open(id, "", "");
        SelectedHeading = null;
        return edit;
    }

    /// 新任务入库后：把占位 ID 换成核心给的 ID，卡片和草稿接着用。
    /// 如果入库的变更通知已经把真实行带进来（重查发生在 Create 返回之前），同一个任务就有两行：
    /// 保留用户正在编辑的占位行（换成真实 ID），删掉重复的真实行，返回它原来的下标，
    /// 让控制器只删这一行、不重建正在编辑的单元格。没有重复时返回 null。
    public int? Adopt(string pending, string real)
    {
        if (Pending?.Id != pending) return null;
        Pending = null;
        int? removed = null;
        var at = rows.FindIndex(r => r.Id == pending);
        if (at >= 0)
        {
            var row = rows[at];
            var duplicate = rows.FindIndex(r => r.Id == real);
            if (duplicate >= 0)
            {
                // 真实行带着核心算好的字段（今天星标、所属项目等），占位行带着用户的位置：
                // 用真实行的内容、占位行的位置和分组。
                rows[at] = rows[duplicate] with { Section = row.Section };
                rows.RemoveAt(duplicate);
                removed = duplicate;
            }
            else
            {
                rows[at] = new TaskListRow(real, row.Title) { Section = row.Section, Notes = row.Notes, IsNote = row.IsNote };
            }
        }
        if (ExpandedId == pending) ExpandedId = real;
        if (Draft?.Id == pending) Draft = Draft with { Id = real };
        if (selectedIds.Remove(pending)) selectedIds.Add(real);
        return removed;
    }

    /// 卡片里的输入变化。不提交，等停输、失焦或收起时由 `SaveDraft` 取出。
    public void UpdateDraft(string? title, string? notes) =>
        Draft = Draft is { } draft ? draft with { Title = title ?? draft.Title, Notes = notes ?? draft.Notes } : null;

    /// 取出未提交的修改并标记为已提交；没有修改返回 null，所以同一份修改只会提交一次。
    public TaskEdit? SaveDraft()
    {
        if (Draft is not { } draft) return null;
        var title = draft.Title == draft.SavedTitle ? null : draft.Title;
        var notes = draft.Notes == draft.SavedNotes ? null : draft.Notes;
        if (title is null && notes is null) return null;
        Draft = draft with { SavedTitle = draft.Title, SavedNotes = draft.Notes };
        ShowDraft(draft);
        return Pending is { } pending && pending.Id == draft.Id
            ? new TaskEdit(draft.Id, draft.Title, draft.Notes) { IsNew = true, After = pending.After, IsNote = Find(draft.Id)?.IsNote ?? false }
            : new TaskEdit(draft.Id, title, notes);
    }

    /// 正在编辑的行显示草稿的内容。
    private void ShowDraft(CardDraft draft)
    {
        var at = rows.FindIndex(r => r.Id == draft.Id);
        if (at >= 0) rows[at] = rows[at] with { Title = draft.Title, Notes = draft.Notes };
    }

    /// 数据源发来新结果后替换行，保留选择、展开和草稿。展开的行已经不在这个列表里时收起，
    /// 返回它未提交的修改（例如在别的窗口里被移走）。
    public TaskEdit? Replace(TaskListModel other)
    {
        // 还没入库的新任务行在重查结果里没有：放回原位置，卡片不动。
        var pendingRow = Pending is { } p ? Find(p.Id) : null;
        var previous = rows;
        rows = [.. other.rows];
        View = other.View;
        RestoreLeaving(previous);
        if (pendingRow is not null)
        {
            // `After` 也可能是分组标题的 ID（在分组最前面新建，G2）。
            var after = Pending?.After;
            var above = after is null ? -1 : rows.FindIndex(r => r.Id == after || r.HeadingId == after);
            if (above < 0) above = rows.FindLastIndex(r => r.Section == pendingRow.Section);
            rows.Insert(above < 0 ? rows.Count : above + 1, pendingRow);
        }
        if (PendingHeading is not null) LayOutPendingHeading();
        HashSet<string> ids = [.. rows.Where(r => r.IsTask).Select(r => r.Id)];
        selectedIds.IntersectWith(ids);
        if (SelectedHeading is { } heading && !rows.Exists(r => r.HeadingId == heading)) SelectedHeading = null;
        SelectsMoreItems = SelectsMoreItems && rows.Exists(r => r.IsMoreItems);
        if (ExpandedId is not { } expanded) return null;
        if (!ids.Contains(expanded)) return Collapse();
        // 正在编辑的行显示草稿内容，不被查询结果覆盖
        if (Draft is { } draft) ShowDraft(draft);
        return null;
    }

    // 原地新建分组标题（N4）

    /// 新建分组标题（Things：选中最后一项再新建，分组就在它下面）：在 `anchor` 下面放一行空的分组标题，
    /// 同一分组里 `anchor` 后面的任务归到新分组；`selection` 时把选中的任务归进去，分组放在它们所在的分组后面。
    /// 没有 `anchor` 时放在最后。返回卡片需要提交的修改。
    public TaskEdit? InsertPendingHeading(string? anchor, IReadOnlyCollection<string>? selection = null)
    {
        var edit = Collapse();
        RemovePendingHeading();
        var anchorRow = anchor is null ? -1 : rows.FindIndex(r => r.Id == anchor && r.IsTask);
        string? before = null;
        IEnumerable<TaskListRow> moving = [];
        if (anchorRow >= 0)
        {
            var section = rows[anchorRow].Section;
            // 散放的任务在所有分组前面；新分组放在 anchor 所在分组的下一个分组前面。
            var headings = rows.Select(r => r.HeadingId).OfType<string>();
            before = (section is TaskSectionKind.Heading(var current, _) ? headings.SkipWhile(h => h != current).Skip(1) : headings).FirstOrDefault();
            moving = rows.Skip(anchorRow + 1).TakeWhile(r => r.Section == section);
        }
        if (selection is not null) moving = rows.Where(r => selection.Contains(r.Id));
        PendingHeading = new PendingHeading(before, moving.Where(r => r.IsTask && !IsPendingId(r.Id)).Select(r => r.Id).ToValueList());
        selectedIds = [];
        SelectedHeading = null;
        LayOutPendingHeading();
        return edit;
    }

    /// 放弃（Esc、空名字）或入库后：去掉占位行，任务回到原来的分组（下一次重查给出真实的样子）。
    public void RemovePendingHeading()
    {
        if (PendingHeading is null) return;
        PendingHeading = null;
        rows.RemoveAll(r => r.HeadingId == PendingHeadingId);
    }

    private void LayOutPendingHeading()
    {
        if (PendingHeading is not { } pending) return;
        rows.RemoveAll(r => r.HeadingId == PendingHeadingId);
        TaskSectionKind section = new TaskSectionKind.Heading(PendingHeadingId, "");
        List<TaskListRow> moved = [.. pending.Moving.Select(Find).Where(r => r is { IsTask: true }).Select(r => r! with { Section = section })];
        HashSet<string> ids = [.. moved.Select(r => r.Id)];
        rows.RemoveAll(r => ids.Contains(r.Id));
        var at = pending.Before is null ? -1 : rows.FindIndex(r => r.HeadingId == pending.Before);
        if (at < 0) at = rows.FindIndex(r => r.Section is TaskSectionKind.Logged);
        rows.InsertRange(at < 0 ? rows.Count : at,
            [new TaskListRow($"header:{PendingHeadingId}", "") { Kind = TaskListRowKind.Header, Section = section, SectionCount = moved.Count }, .. moved]);
    }

    // 移动

    /// 把 `ids` 移到 `toIndex`（放置位置：目标行之前的下标，可以等于行数）。
    /// 多选不连续时，被移动的行保持它们在原列表里的相对顺序。分组标题不会被移动；放在某个标题下面就进入那个分组。
    public MoveResult Move(IEnumerable<string> ids, int toIndex)
    {
        HashSet<string> moving = [.. ids];
        bool IsMoving(TaskListRow row) => row.IsTask && moving.Contains(row.Id);
        // 放置位置之前有几行要被搬走，插入点就要往前挪几格
        var at = toIndex - rows.Take(toIndex).Count(IsMoving);
        List<TaskListRow> moved = [.. rows.Where(IsMoving)];
        rows.RemoveAll(IsMoving);
        // 第一个分组有标题时，放到最顶上等于放进第一个分组
        if (at == 0 && rows is [{ IsHeader: true }, ..]) at = 1;
        var section = SectionForDrop(at);
        rows.InsertRange(at, moved.Select(r => r with { Section = section }));
        var end = at + moved.Count;
        return new MoveResult(moved.Select(r => r.Id).ToValueList(),
            Before: end < rows.Count && rows[end].IsTask ? rows[end].Id : null,
            After: at > 0 && rows[at - 1].IsTask ? rows[at - 1].Id : null, section);
    }

    /// 别的窗口拖来的任务（N3）：作为行插在 `index`，接着照常 `Move(ids, toIndex)`，
    /// 分组和相邻行就和在这个列表里拖过来的一样。
    public void InsertRows(IEnumerable<TaskListRow> added, int index)
    {
        var at = Math.Clamp(index, 0, rows.Count);
        var section = SectionForDrop(at);
        rows.InsertRange(at, added.Select(r => r with { Section = section }));
    }

    /// 放在 `index` 处会进入哪个分组，拖动时用来高亮目标分组标题。
    public TaskSectionKind SectionForDrop(int index) => index > 0 && index <= rows.Count ? rows[index - 1].Section : FirstSection;

    /// 按列表顺序排列的选中任务，批量命令用。还没入库的新任务行不算。
    public IReadOnlyList<string> OrderedSelection =>
        [.. rows.Where(r => r.IsTask && selectedIds.Contains(r.Id) && !IsPendingId(r.Id)).Select(r => r.Id)];

    /// 上移 / 下移：与把这批行拖到上一行之上、下一行之下完全相同（UI06、UX11）。
    /// 越过分组标题就进入相邻分组。已在最边上时返回 null。
    public MoveResult? Nudge(IReadOnlyCollection<string> ids, int direction)
    {
        int first = rows.FindIndex(r => r.IsTask && ids.Contains(r.Id)), last = rows.FindLastIndex(r => r.IsTask && ids.Contains(r.Id));
        if (first < 0) return null;
        var target = direction < 0 ? first - 1 : last + 2;
        return target < 0 || target > rows.Count ? null : MoveIfChanged(ids, target);
    }

    /// 移到所在分组的顶部或底部。
    public MoveResult? MoveToEdge(IReadOnlyCollection<string> ids, bool top)
    {
        if (rows.Find(r => r.IsTask && ids.Contains(r.Id)) is not { Section: var section }) return null;
        int low = rows.FindIndex(r => r.Section == section), high = rows.FindLastIndex(r => r.Section == section);
        return MoveIfChanged(ids, top ? low + (rows[low].IsHeader ? 1 : 0) : high + 1);
    }

    private MoveResult? MoveIfChanged(IReadOnlyCollection<string> ids, int toIndex)
    {
        List<TaskListRow> before = [.. rows];
        var result = Move(ids, toIndex);
        return rows.SequenceEqual(before) ? null : result;
    }

    /// 读屏播报的新位置，例如「回复邮件，今晚第 2 项，共 3 项」（ui-design.md §9 第 3 条）。
    public string? PositionDescription(string id)
    {
        if (Find(id) is not { } row) return null;
        List<TaskListRow> siblings = [.. rows.Where(r => r.IsTask && r.Section == row.Section)];
        var index = siblings.FindIndex(r => r.Id == id);
        if (index < 0) return null;
        var group = rows.Find(r => r.IsHeader && r.Section == row.Section)?.Title ?? "";
        return L10n.Format("list.position", row.Title, group, index + 1, siblings.Count);
    }
}
