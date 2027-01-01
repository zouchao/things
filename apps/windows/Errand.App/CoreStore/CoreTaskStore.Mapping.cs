// 核心的类型和界面的类型怎么对应（N57、N58、N59、N60）。界面的类型不引用绑定，映射只在这里。
// 枚举和界面自己的类型穷尽 switch：加一种情况这里就编译报错（CS8509），不会悄悄落到兜底。
// 绑定生成的带参数类型 C# 编译器不知道它有哪些子类，没法这样查：那些 switch 遇到不认识的抛异常，
// Errand.Core.Tests 的映射测试把每一种都走一遍。
// 移植自 apps/macos/Sources/ErrandCoreStore/CoreTaskStore.swift。
using Errand.App.Store;
using Errand.Core;

namespace Errand.App.CoreStore;

public sealed partial class CoreTaskStore
{
    private static InvalidOperationException Unmapped(object value) => new($"unmapped core value: {value}");

    // 界面 → 核心

    /// 新建目标（N57：类型化，不拼 `day:<日期>` 字符串交给核心解析）。
    internal FfiCreateTarget CreateTarget(ViewID view) => view switch
    {
        ViewID.Inbox => new FfiCreateTarget.Inbox(),
        ViewID.Today => new FfiCreateTarget.Today(),
        ViewID.Upcoming => new FfiCreateTarget.Upcoming(),
        ViewID.Anytime => new FfiCreateTarget.Anytime(),
        ViewID.Someday => new FfiCreateTarget.Someday(),
        ViewID.Project(var id) => new FfiCreateTarget.Project(id),
        ViewID.Area(var id) => new FfiCreateTarget.Area(id),
        ViewID.Heading(var id) => new FfiCreateTarget.Heading(id),
        ViewID.Tomorrow or ViewID.Day => new FfiCreateTarget.On(view.PlannedDay(Today).ToString()!),
        ViewID.Logbook or ViewID.Trash or ViewID.Tag or ViewID.Repeating or ViewID.Deadlines or ViewID.AllProjects
            or ViewID.LoggedProjects or ViewID.Notes or ViewID.Items or ViewID.Jira or ViewID.Teams or ViewID.Calendar =>
            throw StoreError.Invalid($"cannot create in {view}"),
    };

    /// 手动排序的列表（N57）。和 `CreateTarget` 是两套封闭集合：计划、日志、标签结果等不能排序。
    internal FfiOrderList OrderList(ViewID view) => view switch
    {
        ViewID.Inbox => new FfiOrderList.Inbox(),
        ViewID.Today => new FfiOrderList.Today(),
        ViewID.Anytime => new FfiOrderList.Anytime(),
        ViewID.Someday => new FfiOrderList.Someday(),
        ViewID.Project(var id) => new FfiOrderList.Project(id),
        ViewID.Area(var id) => new FfiOrderList.Area(id),
        ViewID.Heading(var id) => new FfiOrderList.Heading(id),
        ViewID.Tomorrow or ViewID.Day => new FfiOrderList.On(view.PlannedDay(Today).ToString()!),
        ViewID.Upcoming or ViewID.Logbook or ViewID.Trash or ViewID.Tag or ViewID.Repeating or ViewID.Deadlines or ViewID.AllProjects
            or ViewID.LoggedProjects or ViewID.Notes or ViewID.Items or ViewID.Jira or ViewID.Teams or ViewID.Calendar =>
            throw StoreError.Invalid($"cannot reorder in {view}"),
    };

    /// 核心 `View` 的键：七个系统视图＋三种容器。其余的在 `Query` 里走不到这：标签、截止、明天、某一天、笔记、
    /// 已归档、特殊列表转 `Page`，重复、所有项目走各自的查询，Jira、Teams、日历由列表那边短路。
    /// 走到了就抛 `invalid_argument`，不静默兜底。
    internal static FfiViewKey ViewKey(ViewID view) => view switch
    {
        ViewID.Inbox => new FfiViewKey.System(FfiView.Inbox),
        ViewID.Today => new FfiViewKey.System(FfiView.Today),
        ViewID.Upcoming => new FfiViewKey.System(FfiView.Upcoming),
        ViewID.Anytime => new FfiViewKey.System(FfiView.Anytime),
        ViewID.Someday => new FfiViewKey.System(FfiView.Someday),
        ViewID.Logbook => new FfiViewKey.System(FfiView.Logbook),
        ViewID.Trash => new FfiViewKey.System(FfiView.Trash),
        ViewID.Project(var id) => new FfiViewKey.List(new FfiListKey.Project(id)),
        ViewID.Area(var id) => new FfiViewKey.List(new FfiListKey.Area(id)),
        ViewID.Heading(var id) => new FfiViewKey.List(new FfiListKey.Heading(id)),
        ViewID.Tag or ViewID.Repeating or ViewID.Deadlines or ViewID.AllProjects or ViewID.LoggedProjects or ViewID.Tomorrow or ViewID.Day
            or ViewID.Notes or ViewID.Items or ViewID.Jira or ViewID.Teams or ViewID.Calendar =>
            throw StoreError.Invalid($"not a view key: {view}"),
    };

    /// 核心 `ListPage` 的键。重复、所有项目在 `Page` 上短路（它们不是核心的页面键），Jira、Teams、日历由列表那边短路。
    /// 「明天」仍是核心的 Tomorrow（随日子走），不是固定的一天。
    internal static FfiPageKey PageKey(ViewID view) => view switch
    {
        ViewID.Tag(var id) => new FfiPageKey.Tag(id),
        ViewID.Deadlines => new FfiPageKey.Deadlines(),
        ViewID.Tomorrow => new FfiPageKey.Tomorrow(),
        ViewID.Day(var day) => new FfiPageKey.On(day.ToString()),
        ViewID.Notes => new FfiPageKey.Notes(),
        ViewID.LoggedProjects => new FfiPageKey.LoggedProjects(),
        ViewID.Items(var ids) => new FfiPageKey.Items([.. ids]),
        ViewID.Inbox or ViewID.Today or ViewID.Upcoming or ViewID.Anytime or ViewID.Someday or ViewID.Logbook or ViewID.Trash
            or ViewID.Project or ViewID.Area or ViewID.Heading => new FfiPageKey.View(ViewKey(view)),
        ViewID.Repeating or ViewID.AllProjects or ViewID.Jira or ViewID.Teams or ViewID.Calendar =>
            throw StoreError.Invalid($"not a list page: {view}"),
    };

    /// 随时、某天里的一个分组（F1）：只有领域和项目，分组标题不是分组。
    internal static FfiListKey OrderGroup(ContainerKind kind, string id) => kind switch
    {
        ContainerKind.Area => new FfiListKey.Area(id),
        ContainerKind.Project => new FfiListKey.Project(id),
    };

    internal static FfiCommand SetWhenCommand(string[] ids, When when, LocalDay today) => when switch
    {
        When.Inbox => new FfiCommand.Move(ids, new FfiListTarget.Inbox()),
        When.Anytime or When.Someday or When.On => new FfiCommand.SetWhen(ids, WhenInput(when, today)),
    };

    /// 没有「收件箱」这种日期，当作随时。
    private static FfiWhenInput WhenInput(When when, LocalDay today) => when switch
    {
        When.Inbox or When.Anytime => new FfiWhenInput.Anytime(),
        When.Someday => new FfiWhenInput.Someday(),
        When.On(var day, var evening) when day == today => evening ? new FfiWhenInput.Evening() : new FfiWhenInput.Today(),
        When.On(var day, _) => new FfiWhenInput.On(day.ToString()),
    };

    private FfiRescheduleTo RescheduleTo(RedateTarget to) => to switch
    {
        RedateTarget.Step(var days) => new FfiRescheduleTo.Step(Step(days)),
        RedateTarget.Text(var text) => new FfiRescheduleTo.Text(text),
        RedateTarget.When(var when) => new FfiRescheduleTo.When(WhenInput(when, Today)),
    };

    private static FfiDayStep Step(int days) => days switch
    {
        1 => FfiDayStep.NextDay,
        -1 => FfiDayStep.PrevDay,
        7 => FfiDayStep.NextWeek,
        _ => FfiDayStep.PrevWeek,
    };

    private static FfiRepeatSpec Spec(RepeatSetting s) =>
        new(RepeatModeInput(s.Mode), s.Rule, s.Anchor?.ToString(), s.LeadDays, s.ReminderTime);

    internal static FfiRepeatMode RepeatModeInput(RepeatMode mode) => mode switch
    {
        RepeatMode.Schedule => FfiRepeatMode.Schedule,
        RepeatMode.AfterCompletion => FfiRepeatMode.AfterCompletion,
    };

    internal static FfiItemStatus StatusInput(ItemStatus status) => status switch
    {
        ItemStatus.Open => FfiItemStatus.Open,
        ItemStatus.Completed => FfiItemStatus.Completed,
        ItemStatus.Canceled => FfiItemStatus.Canceled,
    };

    internal static FfiRemaining RemainingInput(RemainingChoice choice) => choice switch
    {
        RemainingChoice.CompleteAll => FfiRemaining.CompleteAll,
        RemainingChoice.CancelAll => FfiRemaining.CancelAll,
    };

    internal static FfiLogMode LogModeInput(LogMode mode) => mode switch
    {
        Store.LogMode.Immediate => FfiLogMode.Immediate,
        Store.LogMode.NextDay => FfiLogMode.NextDay,
        Store.LogMode.Manual => FfiLogMode.Manual,
    };

    internal static FfiSystemEvent SystemEventInput(SystemEvent e) => e switch
    {
        SystemEvent.Launch => FfiSystemEvent.Launch,
        SystemEvent.Tick => FfiSystemEvent.Tick,
        SystemEvent.Wake => FfiSystemEvent.Wake,
        SystemEvent.TimeZoneChanged => FfiSystemEvent.TimeZoneChanged,
    };

    internal static FfiPasteTarget PasteTargetInput(PasteTarget target) => target switch
    {
        PasteTarget.Checklist => FfiPasteTarget.Checklist,
        PasteTarget.Notes => FfiPasteTarget.Notes,
    };

    // 核心 → 界面

    internal static ItemStatus Status(FfiItemStatus status) => status switch
    {
        FfiItemStatus.Open => ItemStatus.Open,
        FfiItemStatus.Completed => ItemStatus.Completed,
        FfiItemStatus.Canceled => ItemStatus.Canceled,
    };

    internal static RepeatState RepeatStateOutput(FfiRepeatState state) => state switch
    {
        FfiRepeatState.Active => RepeatState.Active,
        FfiRepeatState.Waiting => RepeatState.Waiting,
        FfiRepeatState.Paused => RepeatState.Paused,
        FfiRepeatState.Stopped => RepeatState.Stopped,
    };

    internal static RepeatMode RepeatModeOutput(FfiRepeatMode mode) => mode switch
    {
        FfiRepeatMode.Schedule => RepeatMode.Schedule,
        FfiRepeatMode.AfterCompletion => RepeatMode.AfterCompletion,
    };

    internal static LogMode LogModeOutput(FfiLogMode mode) => mode switch
    {
        FfiLogMode.Immediate => Store.LogMode.Immediate,
        FfiLogMode.NextDay => Store.LogMode.NextDay,
        FfiLogMode.Manual => Store.LogMode.Manual,
    };

    internal static ViewID SystemView(FfiView view) => view switch
    {
        FfiView.Inbox => new ViewID.Inbox(),
        FfiView.Today => new ViewID.Today(),
        FfiView.Upcoming => new ViewID.Upcoming(),
        FfiView.Anytime => new ViewID.Anytime(),
        FfiView.Someday => new ViewID.Someday(),
        FfiView.Logbook => new ViewID.Logbook(),
        FfiView.Trash => new ViewID.Trash(),
    };

    internal static ViewID ListView(FfiListKey key) => key switch
    {
        FfiListKey.Area(var id) => new ViewID.Area(id),
        FfiListKey.Project(var id) => new ViewID.Project(id),
        FfiListKey.Heading(var id) => new ViewID.Heading(id),
        _ => throw Unmapped(key),
    };

    /// 核心算好的派生列表（K3）：没有系统视图键，扇出规则不在这里。
    internal static ViewID DerivedView(FfiDerivedView view) => view switch
    {
        FfiDerivedView.Repeating => new ViewID.Repeating(),
        FfiDerivedView.Tomorrow => new ViewID.Tomorrow(),
        FfiDerivedView.AllProjects => new ViewID.AllProjects(),
    };

    internal static SnapshotKind SnapshotKindOutput(FfiSnapshotKind kind) => kind switch
    {
        FfiSnapshotKind.Daily => SnapshotKind.Daily,
        FfiSnapshotKind.PreMigration => SnapshotKind.PreMigration,
        FfiSnapshotKind.PreRestore => SnapshotKind.PreRestore,
    };

    /// `SearchResult.Kind` 是字符串（下游列表、打印、快捷操作按它分派）：这里是唯一的映射点。
    internal static string SearchKind(FfiSearchHitKind kind) => kind switch
    {
        FfiSearchHitKind.Todo => "todo",
        FfiSearchHitKind.Project => "project",
        FfiSearchHitKind.Note => "note",
        FfiSearchHitKind.Area => "area",
        FfiSearchHitKind.Heading => "heading",
        FfiSearchHitKind.Tag => "tag",
    };

    private static ProjectSummary Project(FfiProject p) =>
        new(p.Id, p.Title, p.AreaId, (int)p.Open, (int)p.Completed, LocalDay.Parse(p.Deadline), p.Someday, p.Closed);

    private ValueList<TaskSection> Sections(FfiSection[] sections)
    {
        var today = Today;
        return sections.Select(s => new TaskSection(SectionKind(s.Kind), s.Rows.Select(r => Row(r, today)).ToValueList())).ToValueList();
    }

    private ValueList<TaskRow> Rows(FfiItemRow[] rows)
    {
        var today = Today;
        return rows.Select(r => Row(r, today)).ToValueList();
    }

    /// 日子是 `YYYY-MM-DD` 字符串（设计边界），解析不出来时退回 Plain。
    internal static TaskSectionKind SectionKind(FfiSectionKind kind) => kind switch
    {
        FfiSectionKind.Plain => new TaskSectionKind.Plain(),
        FfiSectionKind.Evening => new TaskSectionKind.Evening(),
        FfiSectionKind.Day(var date) => Dated(date, d => new TaskSectionKind.Day(d)),
        FfiSectionKind.Month(var date) => Dated(date, d => new TaskSectionKind.Month(d)),
        FfiSectionKind.ClosedOn(var date) => Dated(date, d => new TaskSectionKind.ClosedOn(d)),
        FfiSectionKind.Heading(var id, var title) => new TaskSectionKind.Heading(id, title),
        FfiSectionKind.Container(var container, var id, var title, true) => new TaskSectionKind.EveningGroup(Container(container), id, title),
        FfiSectionKind.Container(var container, var id, var title, false) => new TaskSectionKind.Container(Container(container), id, title),
        FfiSectionKind.Paused => new TaskSectionKind.Paused(),
        FfiSectionKind.Later(var area) => new TaskSectionKind.Later(area),
        FfiSectionKind.Logged => new TaskSectionKind.Logged(),
        FfiSectionKind.ActiveProjects => new TaskSectionKind.ActiveProjects(),
        FfiSectionKind.Upcoming => new TaskSectionKind.Upcoming(),
        FfiSectionKind.Someday => new TaskSectionKind.Someday(),
        FfiSectionKind.Overdue => new TaskSectionKind.Overdue(),
        FfiSectionKind.Year(var date) => Dated(date, d => new TaskSectionKind.Year(d)),
        _ => throw Unmapped(kind),
    };

    private static TaskSectionKind Dated(string date, Func<LocalDay, TaskSectionKind> kind) =>
        LocalDay.Parse(date) is { } day ? kind(day) : new TaskSectionKind.Plain();

    internal static ContainerKind Container(FfiContainerKind kind) => kind switch
    {
        FfiContainerKind.Area => ContainerKind.Area,
        FfiContainerKind.Project => ContainerKind.Project,
    };

    internal static TaskRow Row(FfiItemRow r, LocalDay today) => new(r.Id, r.Title)
    {
        Notes = r.Notes,
        Status = Status(r.Status),
        When = r.StartBucket switch
        {
            FfiStartBucket.Inbox => new When.Inbox(),
            FfiStartBucket.Anytime => new When.Anytime(),
            FfiStartBucket.Someday => new When.Someday(),
            FfiStartBucket.Dated => LocalDay.Parse(r.StartDate) is { } day ? new When.On(day, r.Evening) : new When.Anytime(),
        },
        Deadline = LocalDay.Parse(r.Deadline),
        Container = r.ProjectId is { } project ? new Container.Project(project)
            : r.AreaId is { } area ? new Container.Area(area)
            : new Container.None(),
        ContainerTitle = r.ContainerTitle,
        IsInToday = r.InToday,
        // 今晚组只在计划日当晚（核心的 is_evening_today 用的是同一个比较）。
        IsEveningToday = r.Evening && r.StartDate == today.ToString(),
        Version = r.Version,
        IsProject = r.Kind == FfiItemKind.Project,
        IsNote = r.Kind == FfiItemKind.Note,
        RepeatBadge = Badge(r),
        TagIds = r.TagIds.ToValueList(),
        InheritedTagIds = r.InheritedTagIds.ToValueList(),
        Checklist = r.ChecklistTotal == 0 ? null : new ChecklistProgress((int)r.ChecklistDone, (int)r.ChecklistTotal),
        HeadingId = r.HeadingId,
        ReminderTime = r.ReminderTime,
        ProjectProgress = r.Kind == FfiItemKind.Project ? new ProjectProgress((int)r.ProjectOpen, (int)r.ProjectCompleted) : null,
        NextAppear = LocalDay.Parse(r.NextAppear),
        ClosedDay = LocalDay.Parse(r.ClosedDay),
        IsLogged = r.Logged,
    };

    internal static RepeatBadge? Badge(FfiItemRow r)
    {
        if (r.RepeatKind is not { } kind) return null;
        if (kind == FfiRepeatKind.Template) return r.RepeatRuleId is { } rule ? new RepeatBadge.Template(rule) : null;
        if (r.RepeatTemplateId is not { } template || LocalDay.Parse(r.OccurrenceDate) is not { } day) return null;
        return kind switch
        {
            FfiRepeatKind.Copy => new RepeatBadge.Copy(template, day),
            FfiRepeatKind.Forecast => new RepeatBadge.Forecast(template, day),
            FfiRepeatKind.Template => throw new InvalidOperationException("handled above"),
        };
    }

    private static SnapshotRecord Snapshot(FfiSnapshot s) =>
        new(s.Path, SnapshotKindOutput(s.Kind), s.AppVersion, s.SchemaVersion, Instant(s.CreatedAt), LocalDay.Parse(s.LocalDay));

    private static DateTimeOffset Instant(long milliseconds) => DateTimeOffset.FromUnixTimeMilliseconds(milliseconds);
    private static DateTimeOffset? Instant(long? milliseconds) => milliseconds is { } ms ? Instant(ms) : null;
}
