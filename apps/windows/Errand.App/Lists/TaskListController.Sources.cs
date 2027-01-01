// 列表里只读的外部数据：日历事件（N45）、Jira 工单（N51）、Teams 会议和搜索里的日历页（N65）。
// 移植自 apps/macos/Sources/ErrandList/TaskListView.swift。
using Errand.App.Store;

namespace Errand.App.Lists;

public sealed partial class TaskListController
{
    private ulong? calendarToken, teamsToken, appleCalendarToken, jiraToken;

    /// 日历事件（合并源）：应用启动后设置。今天、明天、某一天、计划里显示；只读，不入库。
    /// 事件变了（日历里改了、设置里换了日历、过了零点）就重查当前列表。
    public ICalendarEventsProviding? Calendar
    {
        get;
        set
        {
            calendarToken = Resubscribe(field, value, calendarToken);
            field = value;
            // 接上日历时列表已经开着（应用启动时就是这样）：这一下也算「打开了按天显示的列表」。
            if (CurrentView is { } view && ShowsEvents(view)) value?.DayListOpened();
            Refresh();
        }
    }

    /// Teams 会议：搜索里「Teams」那一页的数据源。和 `Calendar` 分开——那个是合并源，这一页只要 Teams 那一侧。
    public ICalendarEventsProviding? Teams
    {
        get;
        set
        {
            teamsToken = Resubscribe(field, value, teamsToken);
            field = value;
            if (CurrentView is ViewID.Teams) value?.DayListOpened();
            Refresh();
        }
    }

    /// 搜索里「日历」那一页的数据源（不含 Teams 会议）。名字照 Mac：那边是 Apple 日历，Windows 上是系统日历那一侧。
    public ICalendarEventsProviding? AppleCalendar
    {
        get;
        set
        {
            appleCalendarToken = Resubscribe(field, value, appleCalendarToken);
            field = value;
            if (CurrentView is ViewID.Calendar) value?.DayListOpened();
            Refresh();
        }
    }

    /// Jira 工单。只在「Jira」这一页显示；取数回来（或出错保留缓存）就重查当前列表。
    public IJiraIssuesProviding? Jira
    {
        get;
        set
        {
            if (jiraToken is { } old) field?.Unsubscribe(old);
            jiraToken = value?.Subscribe(() => Refresh());
            field = value;
            if (CurrentView is ViewID.Jira) value?.ListOpened();
            Refresh();
        }
    }

    /// 三个外部页的页内筛选（N65）：按标题客户端过滤，折叠和快速查找共用 TextMatch。换列表就清空。
    public string ExternalFilter { get; private set; } = "";

    /// 页内筛选改了：重查这一页。只有三个外部页读它。
    public void SetExternalFilter(string text)
    {
        if (text == ExternalFilter) return;
        ExternalFilter = text;
        Refresh();
    }

    private ulong? Resubscribe(ICalendarEventsProviding? old, ICalendarEventsProviding? next, ulong? token)
    {
        if (token is { } subscribed) old?.Unsubscribe(subscribed);
        return next?.Subscribe(() => Refresh());
    }

    private void DetachSources()
    {
        if (calendarToken is { } calendar) Calendar?.Unsubscribe(calendar);
        if (teamsToken is { } teams) Teams?.Unsubscribe(teams);
        if (appleCalendarToken is { } apple) AppleCalendar?.Unsubscribe(apple);
        if (jiraToken is { } jira) Jira?.Unsubscribe(jira);
        calendarToken = teamsToken = appleCalendarToken = jiraToken = null;
    }

    /// 显示日历事件的列表：今天、计划，以及按天显示的明天和某一天。
    internal static bool ShowsEvents(ViewID view) => view is ViewID.Today or ViewID.Upcoming or ViewID.Tomorrow or ViewID.Day;

    /// 打开这一页时通知哪个来源：三个外部页各自一个，按天显示的列表走合并源
    /// （第一次打开时请求日历权限，只一次；功能关着或已经决定过的不请求）。
    private void OpenSources(ViewID view)
    {
        if (view is ViewID.Jira) Jira?.ListOpened();
        else if (view is ViewID.Teams) Teams?.DayListOpened();
        else if (view is ViewID.Calendar) AppleCalendar?.DayListOpened();
        else if (ShowsEvents(view)) Calendar?.DayListOpened();
    }

    /// 点一行事件或工单：Teams 页交给 Teams（joinUrl／webLink），日历页交给日历，别的列表交给合并源（它按 CalendarId 路由）。
    public void OpenExternal(TaskListRow row)
    {
        if (row.Jira is { } issue) Jira?.Open(issue);
        if (row.Event is { } calendarEvent)
        {
            (CurrentView switch
            {
                ViewID.Teams => Teams,
                ViewID.Calendar => AppleCalendar,
                _ => Calendar,
            })?.Open(calendarEvent);
        }
    }

    /// 这次重查要显示的事件：按天问日历要，跨天的事件在覆盖到的每一天各出现一次。
    /// 搜索里「日历」这一页只问系统日历那一侧，今天／计划／某一天走合并源。
    private CalendarPresentation CalendarPresentation(ViewID view)
    {
        var today = store.Today;
        if (view is ViewID.Calendar) return ExternalPage(AppleCalendar);
        if (Calendar is not { } calendar || !ShowsEvents(view)) return Lists.CalendarPresentation.Empty;
        return Ask(calendar, view switch
        {
            // 计划按天显示的是明天起的七天（核心 UPCOMING_DAYS）：只有事件、没有任务的那一天也要问。
            ViewID.Upcoming => Enumerable.Range(1, 7).Select(today.AddingDays),
            _ => [view.PlannedDay(today) ?? today],
        });
    }

    private CalendarPresentation TeamsPresentation(ViewID view) => view is ViewID.Teams ? ExternalPage(Teams) : Lists.CalendarPresentation.Empty;

    /// 外部页的窗口照 ExternalEventWindow。没接来源就是「还没打开」：这一页给引导去设置的空态，不是一片白。
    private CalendarPresentation ExternalPage(ICalendarEventsProviding? source) => source is null
        ? Lists.CalendarPresentation.Empty with { IsEnabled = false }
        : Ask(source, ExternalEventWindow.Days(store.Today)) with { IsEnabled = source.IsEnabled };

    private static CalendarPresentation Ask(ICalendarEventsProviding source, IEnumerable<LocalDay> days) =>
        new() { Events = days.ToDictionary(day => day, source.Events) };

    /// 这次重查要显示的工单：只有「Jira」这一页问服务要（同步读缓存，网络绝不阻塞主线程）。
    private JiraPresentation JiraPresentation(ViewID view) => view is ViewID.Jira
        ? new JiraPresentation(Jira?.Issues() ?? [], Jira?.IsEnabled ?? false) : Lists.JiraPresentation.Empty;
}
