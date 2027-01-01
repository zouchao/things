// N45、N51、N65：列表接上日历、Teams、Jira 以后。事件和工单只读——不能选、不能拖、不进全选、不算进计数；来源变了会重查；
// 搜索里的三个外部页不查核心，窗口内按天分组，有页内筛选和「去设置」的空态。会议、事件、工单全是假的。
// 译自 apps/macos/Tests/ErrandListTests/ 的 CalendarListControllerTests、JiraListControllerTests、ExternalPagesListTests、ExternalPagesRowsTests。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class CalendarListControllerTests
{
    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);
    private readonly FakeEvents calendar = new();
    private readonly string[] ids;

    public CalendarListControllerTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        ids = [store.Create("买牛奶", V.Today), store.Create("写周报", V.Today)];
    }

    private static CalendarEvent Event(string title, int hour, LocalDay? day = null) => EventFixtures.Timed(title, title, day ?? D, hour);

    private ListHarness Open(ViewID view, params CalendarEvent[] events)
    {
        calendar.ByDay[D] = events;
        return new ListHarness(store, view) { C = { Calendar = calendar } };
    }

    [Fact]
    public void EventsAreAboveTheTodosAndCannotBeSelectedOrDragged()
    {
        var list = Open(V.Today, Event("晨会", 9));
        Assert.Equal(["@晨会", "买牛奶", "写周报"], list.Outline);
        Assert.Equal([false, true, true], Enumerable.Range(0, 3).Select(list.C.CanSelect));
        Assert.Equal([false, true, true], Enumerable.Range(0, 3).Select(list.C.CanDrag));
    }

    /// 特殊列表（N44）不是某一天的页：不显示事件，也不去问日历要——所以打开它不会带出权限询问。
    [Fact]
    public void TheShownItemsPageHasNoEventsAndNeverAsksTheCalendar()
    {
        var list = Open(V.Today, Event("晨会", 9));
        Assert.Equal(1, calendar.Opens);
        list.C.Show(new ViewID.Items(ids.ToValueList()));
        Assert.Equal(["买牛奶", "写周报"], list.Outline);
        Assert.Equal(1, calendar.Opens);
    }

    [Fact]
    public void SelectAllAndCountsTakeOnlyTheToDos()
    {
        var before = store.Sidebar().Counts[V.Today];
        var list = Open(V.Today, Event("晨会", 9), Event("周会", 11));
        list.C.Perform("select.all");
        Assert.Equal(ids, list.C.Selection);
        Assert.Equal(before, store.Sidebar().Counts[V.Today]);
        Assert.Equal(2, list.Model.TaskRows.Count());
    }

    [Fact]
    public void ClickingAnEventOpensTheCalendarWithoutSelectingIt()
    {
        var list = Open(V.Today, Event("晨会", 9));
        list.C.OpenExternal(list.Model.Rows[0]);
        Assert.Equal(["晨会"], calendar.Opened.Select(e => e.Title));
        Assert.Empty(list.C.Selection);
    }

    [Fact]
    public void AChangeInTheCalendarReloadsTheList()
    {
        var list = Open(V.Today, Event("晨会", 9));
        calendar.ByDay[D] = [Event("晨会", 9), Event("周会", 11)];
        calendar.Changed();
        Assert.Equal(["@晨会", "@周会", "买牛奶", "写周报"], list.Outline);
    }

    [Fact]
    public void MidnightRolloverMovesTheEventsToTheNewDay()
    {
        var next = D.AddingDays(1);
        calendar.ByDay[next] = [Event("明天的会", 10, next)];
        var list = Open(V.Today, Event("今天的会", 9));
        Assert.Equal("@今天的会", list.Outline.First());
        store.Advance(next);
        calendar.Changed();
        Assert.Equal("@明天的会", list.Outline.First());
    }

    [Fact]
    public void OpeningADayListTellsTheCalendarButOtherListsDoNot()
    {
        var list = Open(V.Today);
        list.C.Show(V.Anytime);
        Assert.Equal(1, calendar.Opens);
        list.C.Show(V.Tomorrow);
        Assert.Equal(2, calendar.Opens);
    }

    /// 计划按天显示的是明天起的七天，只问这七天。接上日历以后，没有事件也没有任务的那几天照样有标题——Mac 就是这样
    /// （`presentation.events[day] = []` 也算一天），和没接日历时不同，见 W1D-REPORT.md。（C# 另加。）
    [Fact]
    public void UpcomingAsksForTheNextSevenDays()
    {
        LocalDay last = D.AddingDays(7), beyond = D.AddingDays(8);
        calendar.ByDay[last] = [Event("第七天", 9, last)];
        calendar.ByDay[beyond] = [Event("第八天", 9, beyond)];
        var list = Open(V.Upcoming, Event("今天的会", 9));
        Assert.Equal(Enumerable.Range(1, 7).Select(n => (TaskSectionKind)new TaskSectionKind.Day(D.AddingDays(n))), list.Model.Rows.Where(r => r.IsHeader).Select(r => r.Section));
        Assert.Equal(["@第七天"], list.Outline.Where(r => r.StartsWith('@')));
    }

    [Fact]
    public void DetachingOrReplacingUnsubscribesFromTheCalendar()
    {
        var list = Open(V.Today);
        Assert.Equal(1, calendar.Subscribers);
        list.C.Calendar = calendar;
        Assert.Equal(1, calendar.Subscribers);
        list.C.Detach();
        Assert.Equal(0, calendar.Subscribers);
    }
}

[Collection(InterfaceLanguage.Name)]
public sealed class JiraListControllerTests
{
    private static readonly LocalDay D = new(2026, 12, 29);
    private readonly CoreTaskStore store = InMemory(D);
    private readonly FakeJira jira = new();

    public JiraListControllerTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        store.Create("买牛奶", V.Inbox);
    }

    private static JiraIssue Issue(string key, string summary, LocalDay? due = null) =>
        new(key, key, summary, "进行中", "indeterminate", "测试人", due, "Medium", "Task", "PROJ");

    private ListHarness Open(ViewID view, params JiraIssue[] issues)
    {
        jira.Stored = issues;
        return new ListHarness(store, view) { C = { Jira = jira } };
    }

    /// 核心不服务 jira：查核心之前短路，标题回退到本地化的名字。
    [Fact]
    public void JiraViewShortCircuitsCore()
    {
        var list = Open(V.Jira, Issue("PROJ-1", "修登录超时"));
        var (result, tags) = list.C.LoadPage(V.Jira);
        Assert.Equal(V.Jira, result.View);
        Assert.Empty(result.Sections);
        Assert.Empty(tags);
        Assert.Equal(["J修登录超时"], list.Outline);
        Assert.Equal(ListHeader.Empty, list.C.Header);
        Assert.Throws<StoreError>(() => store.Query(V.Jira));
        Assert.Equal("Jira", list.C.Title(V.Jira));
    }

    [Fact]
    public void JiraRowShowsKeySummaryStatusDueAndIsReadOnly()
    {
        var due = D.AddingDays(2);
        var list = Open(V.Jira, Issue("PROJ-1", "修登录超时", due));
        var row = Assert.Single(list.Model.Rows);
        Assert.Equal(("jira:PROJ-1", "修登录超时", "PROJ-1", "indeterminate"), (row.Id, row.Title, row.Jira!.Key, row.Jira.StatusCategory));
        Assert.Equal(RowFormat.DeadlineText(due, D).Text, row.Deadline?.Text);
        foreach (var part in new[] { "PROJ-1", "修登录超时", "进行中", row.Deadline!.Value.Text }) Assert.Contains(part, row.JiraSpoken);
        Assert.False(list.C.CanSelect(0));
        Assert.False(list.C.CanDrag(0));
        list.C.Perform("select.all");
        Assert.Empty(list.C.Selection);
        Assert.False(store.Sidebar().Counts.ContainsKey(V.Jira));
    }

    [Fact]
    public void AnOverdueIssueIsMarkedDue() =>
        Assert.Equal([true, true, false], Open(V.Jira, Issue("PROJ-1", "过期的", D.AddingDays(-1)), Issue("PROJ-2", "今天的", D),
            Issue("PROJ-3", "以后的", D.AddingDays(9))).Model.Rows.Select(r => r.Deadline!.Value.IsDue));

    [Fact]
    public void ClickOpensIssue()
    {
        var list = Open(V.Jira, Issue("PROJ-1", "修登录超时"));
        list.C.OpenExternal(list.Model.Rows[0]);
        Assert.Equal(["PROJ-1"], jira.Opened.Select(i => i.Key));
        Assert.Empty(list.C.Selection);
    }

    [Fact]
    public void EmptyJiraShowsNotice()
    {
        var list = Open(V.Jira);
        Assert.Equal([$"!{L10n.Text("jira.empty")}"], list.Outline);
        Assert.False(list.C.CanSelect(0));
    }

    /// 取数失败时服务保留上次缓存（F3）：行不变。
    [Fact]
    public void AChangeInJiraReloadsTheList()
    {
        var list = Open(V.Jira, Issue("PROJ-1", "修登录超时"));
        jira.Stored = [.. jira.Stored, Issue("PROJ-2", "补文档")];
        jira.Changed();
        Assert.Equal(2, list.Model.Rows.Count);
        jira.Changed();
        Assert.Equal(2, list.Model.Rows.Count);
    }

    [Fact]
    public void OnlyTheJiraListTellsTheServiceAndShowsIssues()
    {
        var list = Open(V.Jira, Issue("PROJ-1", "修登录超时"));
        Assert.Equal(1, jira.Opens);
        list.C.Show(V.Inbox);
        Assert.Equal(1, jira.Opens);
        Assert.Equal(["买牛奶"], list.Outline);
        list.C.Show(V.Jira);
        Assert.Equal(2, jira.Opens);
        list.C.Detach();
        Assert.Equal(0, jira.Subscribers);
    }
}

[Collection(InterfaceLanguage.Name)]
public sealed class ExternalPagesTests
{
    private static readonly LocalDay D = new(2026, 12, 29);
    private readonly CoreTaskStore store = InMemory(D);
    private readonly FakeEvents teams = new(), apple = new();
    private readonly FakeJira jira = new();

    public ExternalPagesTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        store.Create("买牛奶", V.Inbox);
        foreach (var (offset, title) in new[] { (-2, "窗口前的会"), (-1, "昨天复盘"), (0, "周会"), (1, "明天的会"), (8, "第八天的会"), (9, "窗口外的会") })
            teams.ByDay[D.AddingDays(offset)] = [Event($"t{offset}", title, D.AddingDays(offset), 9)];
        apple.ByDay[D] = [Event("a0", "系统的会", D, 11)];
        apple.ByDay[D.AddingDays(1)] = [Event("a1", "看牙", D.AddingDays(1), 14)];
        jira.Stored = [new("1", "PROJ-1", "修登录超时", "进行中", "indeterminate"), new("2", "PROJ-2", "补文档", "待办", "new")];
    }

    private static CalendarEvent Event(string id, string title, LocalDay day, int hour) => EventFixtures.Timed(id, title, day, hour);

    private ListHarness Open(ViewID view) => new(store, view)
    {
        C = { Calendar = new Combined(apple, teams), Teams = teams, AppleCalendar = apple, Jira = jira },
    };

    /// 合并源的替身：两侧的事件合在一起，打开时通知两侧。真的合并服务在外壳里。
    private sealed class Combined(FakeEvents apple, FakeEvents teams) : ICalendarEventsProviding
    {
        private readonly Dictionary<ulong, (ulong Apple, ulong Teams)> tokens = [];
        private ulong next = 1;

        public IReadOnlyList<CalendarEvent> Events(LocalDay day) => [.. apple.Events(day).Concat(teams.Events(day)).OrderBy(e => e.Start)];

        public ulong Subscribe(Action handler)
        {
            tokens[next] = (apple.Subscribe(handler), teams.Subscribe(handler));
            return next++;
        }

        public void Unsubscribe(ulong token)
        {
            if (!tokens.Remove(token, out var both)) return;
            apple.Unsubscribe(both.Apple);
            teams.Unsubscribe(both.Teams);
        }

        public void Open(CalendarEvent calendarEvent) => throw new NotSupportedException();

        public void DayListOpened()
        {
            apple.DayListOpened();
            teams.DayListOpened();
        }
    }

    public static TheoryData<string> Pages => ["teams", "calendar", "jira"];
    private static ViewID Page(string key) => ViewID.Parse(key)!;
    private static IEnumerable<string> EventTitles(ListHarness list) => list.Model.Rows.Where(r => r.Event is not null).Select(r => r.Event!.Title);

    /// 核心不服务这几个键：loadPage 短路，库里的任务一条都不进来；标题回退到本地化的列表名；只读。
    [Theory]
    [MemberData(nameof(Pages))]
    public void TheCoreIsNeverAskedForAnExternalPageAndItIsReadOnly(string key)
    {
        var list = Open(Page(key));
        Assert.Empty(list.C.LoadPage(Page(key)).Result.Sections);
        Assert.Equal(ListHeader.Empty, list.C.Header);
        Assert.Empty(list.Model.TaskRows);
        Assert.Throws<StoreError>(() => store.Query(Page(key)));
        Assert.Equal(key switch { "teams" => "Teams", "calendar" => "日历", _ => "Jira" }, list.C.Title(Page(key)));
        Assert.All(Enumerable.Range(0, list.Model.Rows.Count), i => Assert.False(list.C.CanSelect(i) || list.C.CanDrag(i)));
        list.C.Perform("select.all");
        Assert.Empty(list.C.Selection);
        Assert.Null(list.C.ValidateDrop([store.Ids(V.Inbox).First()], 0));
        Assert.Empty(list.Errors);
    }

    /// 窗口内（昨天到往后八天）的会议按天分组，日标题 ＋ 事件行；没有事件的那一天不出现；没有灰底块。
    [Fact]
    public void TeamsPageGroupsMeetingsByDay()
    {
        var list = Open(V.Teams);
        Assert.Equal(["昨天复盘", "周会", "明天的会", "第八天的会"], EventTitles(list));
        TaskSectionKind[] days = [.. new[] { -1, 0, 1, 8 }.Select(n => new TaskSectionKind.Day(D.AddingDays(n)))];
        Assert.Equal(days.SelectMany(day => new[] { (TaskListRowKind.Header, day), (TaskListRowKind.Event, day) }), list.Model.Rows.Select(r => (r.Kind, r.Section)));
        Assert.All(list.Model.Rows, r => Assert.Null(r.EventBlock));
    }

    [Fact]
    public void CalendarPageShowsOnlyItsOwnEventsInCalendarOrder()
    {
        var list = Open(V.Calendar);
        Assert.Equal(["系统的会", "看牙"], EventTitles(list));
        Assert.Equal([TaskListRowKind.Header, TaskListRowKind.Event, TaskListRowKind.Header, TaskListRowKind.Event], list.Model.Rows.Select(r => r.Kind));
        apple.ByDay[D] = [EventFixtures.AllDay("all", "出差", D), Event("early", "早上的会", D, 8), Event("late", "下午的会", D, 15)];
        apple.Changed();
        Assert.Equal(["出差", "早上的会", "下午的会", "看牙"], EventTitles(list));
        Assert.Null(list.Model.Rows.First(r => r.Event?.Id == "all").EventTime);
    }

    /// 一天最后一行下面留出到下一天的空。
    [Fact]
    public void RowsUseTheEventRowMetrics()
    {
        var m = Open(V.Teams).Model;
        foreach (var (i, row) in m.Rows.Index().Where(r => r.Item.Kind == TaskListRowKind.Event))
        {
            var last = i == m.Rows.Count - 1 || m.Rows[i + 1].IsHeader;
            Assert.Equal(TaskListModel.EventRowHeight + (last ? TaskListModel.EventGroupGap : 0), m.HeightOfRow(i));
        }
    }

    /// 按标题过滤：只剩匹配的行，空掉的整天连标题一起消失。
    [Fact]
    public void FilterKeepsOnlyMatchingTitles()
    {
        var list = Open(V.Teams);
        list.C.SetExternalFilter("会");
        Assert.Equal("会", list.C.ExternalFilter);
        Assert.Equal(["周会", "明天的会", "第八天的会"], EventTitles(list));
        Assert.Equal(3, list.Model.Rows.Count(r => r.IsHeader));
        list.C.SetExternalFilter("");
        Assert.Equal(4, EventTitles(list).Count());
    }

    /// 折叠照快速查找那套：大小写、全角、首尾空白都不影响。
    [Theory]
    [InlineData("standup")]
    [InlineData("STANDUP")]
    [InlineData("ｓｔａｎｄｕｐ")]
    [InlineData("  StandUp  ")]
    public void TheFilterFoldsLikeQuickFind(string needle)
    {
        teams.ByDay[D] = [Event("t0", "Weekly STANDUP", D, 9)];
        var list = Open(V.Teams);
        list.C.SetExternalFilter(needle);
        Assert.Equal(["Weekly STANDUP"], EventTitles(list));

        jira.Stored = [new("3", "PROJ-3", "Fix standUP page", "进行中", "indeterminate")];
        list.C.Show(V.Jira);
        list.C.SetExternalFilter(needle);
        Assert.Equal(["JFix standUP page"], list.Outline);
    }

    [Fact]
    public void JiraFilterMatchesTheSummary()
    {
        var list = Open(V.Jira);
        Assert.Equal(["J修登录超时", "J补文档"], list.Outline);
        list.C.SetExternalFilter("登录");
        Assert.Equal(["J修登录超时"], list.Outline);
        list.C.SetExternalFilter("文档");
        Assert.Equal(["J补文档"], list.Outline);
    }

    private static void AssertNotice(ListHarness list, string key, string suffix, string title)
    {
        var row = Assert.Single(list.Model.Rows);
        Assert.Equal((TaskListRowKind.Notice, $"{key}:{suffix}", title), (row.Kind, row.Id, row.Title));
        Assert.NotEqual("", title);
        Assert.False(list.C.CanSelect(0));
    }

    /// 筛选后一条都不剩：一行说明，不是一片白。
    [Theory]
    [MemberData(nameof(Pages))]
    public void NoMatchesShowsANotice(string key)
    {
        var list = Open(Page(key));
        list.C.SetExternalFilter("绝不存在的字");
        AssertNotice(list, key, "no_matches", L10n.Format("external.no_matches", "绝不存在的字"));
    }

    /// 功能没打开、或者没接来源：页内是引导去设置的那一行。筛选也不改这一行。
    [Theory]
    [MemberData(nameof(Pages))]
    public void DisabledOrUnwiredShowsTheSettingsNotice(string key)
    {
        teams.IsEnabled = key != "teams";
        apple.IsEnabled = key != "calendar";
        jira.IsEnabled = key != "jira";
        var list = Open(Page(key));
        AssertNotice(list, key, "disabled", L10n.Text($"{key}.disabled"));
        list.C.SetExternalFilter("会");
        AssertNotice(list, key, "disabled", L10n.Text($"{key}.disabled"));
        AssertNotice(new ListHarness(store, Page(key)), key, "disabled", L10n.Text($"{key}.disabled"));
    }

    /// 开着但这段时间没有东西：普通的空态说明（不是「去设置」）。
    [Theory]
    [MemberData(nameof(Pages))]
    public void EnabledButEmptyShowsTheEmptyNotice(string key)
    {
        teams.ByDay.Clear();
        apple.ByDay.Clear();
        jira.Stored = [];
        AssertNotice(Open(Page(key)), key, "empty", L10n.Text($"{key}.empty"));
    }

    /// 换列表就清空筛选（和标签筛选同一条规矩）。
    [Fact]
    public void TheFilterResetsWhenLeavingThePage()
    {
        var list = Open(V.Teams);
        list.C.SetExternalFilter("周会");
        list.C.Show(V.Calendar);
        Assert.Equal("", list.C.ExternalFilter);
        Assert.Equal(["系统的会", "看牙"], EventTitles(list));
    }

    /// 点一行交给这一页自己的来源。（合并源的 Open 会抛异常：这几页不能经过它。）
    [Fact]
    public void ClickingRoutesToTheOwningSource()
    {
        var list = Open(V.Teams);
        list.C.OpenExternal(list.Model.Rows[1]);
        list.C.Show(V.Calendar);
        list.C.OpenExternal(list.Model.Rows[1]);
        list.C.Show(V.Jira);
        list.C.OpenExternal(list.Model.Rows[0]);
        Assert.Equal(["昨天复盘"], teams.Opened.Select(e => e.Title));
        Assert.Equal(["系统的会"], apple.Opened.Select(e => e.Title));
        Assert.Equal(["PROJ-1"], jira.Opened.Select(i => i.Key));
    }

    /// 打开这一页只通知它自己的来源；今天照旧经合并源通知两侧。
    [Fact]
    public void OpeningThePageTellsOnlyItsOwnSource()
    {
        var list = Open(V.Teams);
        Assert.Equal((1, 0, 0), (teams.Opens, apple.Opens, jira.Opens));
        list.C.Show(V.Calendar);
        Assert.Equal((1, 1, 0), (teams.Opens, apple.Opens, jira.Opens));
        list.C.Show(V.Jira);
        Assert.Equal((1, 1, 1), (teams.Opens, apple.Opens, jira.Opens));
        list.C.Show(V.Today);
        Assert.Equal((2, 2, 1), (teams.Opens, apple.Opens, jira.Opens));
    }

    [Fact]
    public void AChangeReloadsThePageAndDetachingUnsubscribes()
    {
        var list = Open(V.Teams);
        teams.ByDay[D.AddingDays(2)] = [Event("t2", "新加的会", D.AddingDays(2), 9)];
        teams.Changed();
        Assert.Equal(["昨天复盘", "周会", "明天的会", "新加的会", "第八天的会"], EventTitles(list));
        // 合并源一份、自己的页一份。
        Assert.Equal((2, 2, 1), (teams.Subscribers, apple.Subscribers, jira.Subscribers));
        list.C.Detach();
        Assert.Equal((0, 0, 0), (teams.Subscribers, apple.Subscribers, jira.Subscribers));
    }

    /// 今天照旧显示合并后的事件、一整块灰底；收件箱一条外部行也没有。
    [Fact]
    public void OtherListsAreUnaffected()
    {
        var list = Open(V.Today);
        Assert.Equal(["@周会", "@系统的会"], list.Outline);
        Assert.Equal([EventBlock.First, EventBlock.Last], list.Model.Rows.Select(r => r.EventBlock));
        list.C.Show(V.Inbox);
        Assert.Equal(["买牛奶"], list.Outline);
    }
}
