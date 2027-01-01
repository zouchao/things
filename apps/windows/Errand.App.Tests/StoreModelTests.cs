using Errand.App.Store;

namespace Errand.App.Tests;

/// 译自 apps/macos/Tests/ErrandStoreTests/JiraIssuesTests.swift。
public class JiraIssuesTests
{
    private static JiraIssue Issue(string key) => new(
        "10001", key, "做点什么", "In Progress", "indeterminate", "我", new LocalDay(2026, 12, 30), "High", "Task", "PROJ");

    [Fact]
    public void IssueIsAValueWithIdentity()
    {
        var a = Issue("PROJ-1");
        Assert.Equal("10001", a.Id);
        Assert.NotEqual(a, Issue("PROJ-2"));
        Assert.Equal(a, Issue("PROJ-1")); // 同样的字段就是同一个值
        Assert.Single(new HashSet<JiraIssue> { a, Issue("PROJ-1") });
    }

    [Fact]
    public void OptionalFieldsMayBeMissing()
    {
        var bare = new JiraIssue("1", "PROJ-9", "无指派", "To Do", "new");
        Assert.Null(bare.Assignee);
        Assert.Null(bare.DueDate);
        Assert.Null(bare.Priority);
        Assert.Null(bare.IssueType);
        Assert.Null(bare.ProjectKey);
    }

    [Theory]
    [InlineData(401)]
    [InlineData(403)]
    public void CredentialErrorSaysCredentialsExpired(int status) =>
        Assert.Contains("凭证", new JiraError.Http(status, "Unauthorized").UserMessage);

    [Fact]
    public void BadRequestPassesServerMessageThrough() =>
        Assert.Equal("JQL syntax error near 'foo'", new JiraError.Http(400, "JQL syntax error near 'foo'").UserMessage);

    [Fact]
    public void OtherErrorsHaveAMessage()
    {
        Assert.NotEmpty(new JiraError.NotConfigured().UserMessage);
        Assert.Contains("bad json", new JiraError.Decoding("bad json").UserMessage);
        Assert.Contains("offline", new JiraError.Network("offline").UserMessage);
        Assert.Contains("500", new JiraError.Http(500, "boom").UserMessage);
        Assert.Contains("429", new JiraError.Http(429, "slow down").UserMessage);
    }

    [Fact]
    public void StatusEquality()
    {
        Assert.Equal(new JiraStatus.Ready(3), new JiraStatus.Ready(3));
        Assert.NotEqual(new JiraStatus.Ready(3), new JiraStatus.Ready(4));
        Assert.NotEqual(new JiraStatus.Error("x"), new JiraStatus.Error("y"));
        Assert.NotEqual<JiraStatus>(new JiraStatus.Disabled(), new JiraStatus.NeedsConfiguration());
        Assert.NotEqual<JiraStatus>(new JiraStatus.Loading(), new JiraStatus.Ready(0));
    }
}

/// 译自 apps/macos/Tests/ErrandStoreTests/ProjectSummaryProgressTests.swift。
public class ProjectSummaryProgressTests
{
    private static ProjectSummary Project(int open, int done) => new("p", "P", null, open, done);

    [Fact]
    public void ProgressPairsOpenWithOpenCountAndDoneWithDoneCount()
    {
        Assert.Equal(new ProjectProgress(Open: 1, Done: 2), Project(open: 1, done: 2).Progress);
        Assert.Equal(2.0 / 3.0, Project(open: 1, done: 2).Progress.Fraction, 12);
    }

    /// 没有任务时是 0，不是 NaN；全未完成、全已完成是两端。
    [Fact]
    public void FractionAtTheEdges()
    {
        Assert.Equal(0, Project(0, 0).Progress.Fraction);
        Assert.Equal(0, Project(3, 0).Progress.Fraction);
        Assert.Equal(1, Project(0, 3).Progress.Fraction);
    }

    /// 进度跟着字段走（不是存下来的快照）。
    [Fact]
    public void ProgressFollowsMutatedCounts()
    {
        var p = Project(2, 0);
        Assert.Equal(0, p.Progress.Fraction);
        Assert.Equal(new ProjectProgress(1, 1), (p with { OpenCount = 1, DoneCount = 1 }).Progress);
    }
}

/// 译自 apps/macos/Tests/ErrandStoreTests/ViewIDExternalPagesTests.swift 和 ViewIDJiraTests.swift。
public class ViewIDExternalPagesTests
{
    private static readonly LocalDay D = new(2026, 12, 29);

    [Fact]
    public void JiraViewIDRoundTrip()
    {
        Assert.Equal(V.Jira, ViewID.Parse("jira"));
        Assert.Equal("jira", V.Jira.ToString());
    }

    [Fact]
    public void TeamsAndCalendarRoundTrip()
    {
        Assert.Equal(V.Teams, ViewID.Parse("teams"));
        Assert.Equal(V.Calendar, ViewID.Parse("calendar"));
        Assert.Equal("teams", V.Teams.ToString());
        Assert.Equal("calendar", V.Calendar.ToString());
        Assert.Equal(3, new HashSet<ViewID> { V.Teams, V.Calendar, V.Jira }.Count);
    }

    /// 只读：不能新建、不能手动排序，也不是拖放目标。（含 ViewIDJiraTests.testJiraIsReadOnly）
    [Theory]
    [InlineData("jira")]
    [InlineData("teams")]
    [InlineData("calendar")]
    public void AllAreReadOnly(string key)
    {
        var view = ViewID.Parse(key)!;
        Assert.True(view.IsExternalPage);
        Assert.False(view.AllowsCreate);
        Assert.False(view.AllowsManualOrder);
        Assert.Null(MoveDestination.From(view));
        Assert.Null(view.PlannedDay(D));
        Assert.False(view.HasLaterItems);
    }

    /// 不进系统表：Ctrl+1…Ctrl+7 轮不到它们。（含 ViewIDJiraTests.testJiraIsNotASystemView）
    [Fact]
    public void TheSevenSystemViewsAndTheirKeysAreUntouched()
    {
        Assert.Equal(["inbox", "today", "upcoming", "anytime", "someday", "logbook", "trash"], ViewID.System.Select(v => v.ToString()));
        Assert.DoesNotContain(ViewID.System, v => v.IsExternalPage);
    }

    /// 别的键照旧：不带参数的键后面跟了参数不认。
    [Fact]
    public void OtherKeysStillParse()
    {
        Assert.Equal(V.Today, ViewID.Parse("today"));
        Assert.Equal(V.Project("p"), ViewID.Parse("project:p"));
        Assert.Equal(V.Day(D), ViewID.Parse("day:2026-12-29"));
        foreach (var key in new[] { "teams:meeting", "calendar:work", "jira:PROJ-1", "nonsense", "", ":", "project:", ":p", "items:", "items:,", "day:soon", "foo:bar" })
            Assert.Null(ViewID.Parse(key));
    }
}

/// Mac 上没有专门的测试（由编译器或别的测试顺带覆盖）；C# 的写法不同，单独钉住。
public class StoreValueTests
{
    private static readonly LocalDay D = new(2026, 12, 30);

    /// 每一种列表的键。
    internal static readonly string[] AllKeys =
    [
        "inbox", "today", "upcoming", "anytime", "someday", "logbook", "trash", "project:p", "area:a", "heading:h", "tag:t", "repeating",
        "deadlines", "all_projects", "logged_projects", "tomorrow", "day:2026-12-29", "notes", "items:a,b", "jira", "teams", "calendar",
    ];

    public static TheoryData<string> Keys => [.. AllKeys];

    [Theory]
    [MemberData(nameof(Keys))]
    public void EveryViewKeyRoundTrips(string key) => Assert.Equal(key, ViewID.Parse(key)?.ToString());

    [Fact]
    public void ParsingADayFollowsSwift()
    {
        Assert.Equal(new LocalDay(2026, 12, 9), LocalDay.Parse("2026-12-09"));
        Assert.Equal("2026-12-09", new LocalDay(2026, 12, 9).ToString());
        foreach (var text in new[] { null, "", "2026-12", "soon", "2026-12-09-1", "2026-12-x" }) Assert.Null(LocalDay.Parse(text));
    }

    [Fact]
    public void DaysCountAcrossMonthsAndYears()
    {
        Assert.Equal(new LocalDay(2027, 1, 1), D.AddingDays(2));
        Assert.Equal(2, D.DaysUntil(new LocalDay(2027, 1, 1)));
        Assert.Equal(-1, D.DaysUntil(new LocalDay(2026, 12, 29)));
        Assert.Equal(new LocalDay(2027, 2, 28), D.AddingMonths(2)); // 没有 30 号：月底
        Assert.Equal(new LocalDay(2026, 12, 1), D.FirstOfMonth);
        Assert.Equal(4, D.Weekday); // 周三
        Assert.Equal(1, new LocalDay(2027, 1, 3).Weekday); // 周日
        Assert.True(D < new LocalDay(2027, 1, 1));
        Assert.True(new LocalDay(2026, 9, 30) < new LocalDay(2026, 12, 1));
    }

    /// 两次查询得到的同样内容是相等的（Swift 的数组按内容比较）。
    [Fact]
    public void ValuesWithListsCompareByContent()
    {
        static ViewResult Result(params string[] tags) =>
            new(V.Today, "", [new TaskSection(StoreTesting.Plain, [new TaskRow("a", "A") { TagIds = tags.ToValueList() }])]);
        Assert.Equal(Result("x", "y"), Result("x", "y"));
        Assert.Equal(Result("x").GetHashCode(), Result("x").GetHashCode());
        Assert.NotEqual(Result("x"), Result("y"));
        Assert.Equal(new ViewID.Items(["a", "b"]), new ViewID.Items(["a", "b"]));
        Assert.NotEqual(new ViewID.Items(["a", "b"]), new ViewID.Items(["b", "a"]));
    }

    [Fact]
    public void AMonthThatHasStartedTakesDropsTomorrow()
    {
        Assert.Equal(new LocalDay(2027, 1, 1), new TaskSectionKind.Month(new LocalDay(2027, 1, 1)).PlannedDay(D));
        Assert.Equal(new LocalDay(2026, 12, 31), new TaskSectionKind.Month(new LocalDay(2026, 12, 1)).PlannedDay(D));
        Assert.Equal(D, new TaskSectionKind.Day(D).PlannedDay(D));
        Assert.Null(StoreTesting.Plain.PlannedDay(D));
    }

    [Fact]
    public void SectionIdsTellSectionsApart()
    {
        TaskSectionKind[] kinds =
        [
            new TaskSectionKind.Plain(), new TaskSectionKind.Evening(), new TaskSectionKind.Day(D), new TaskSectionKind.Month(D),
            new TaskSectionKind.ClosedOn(D), new TaskSectionKind.Heading("x", ""), new TaskSectionKind.Container(ContainerKind.Area, "x", ""),
            new TaskSectionKind.Container(ContainerKind.Project, "x", ""), new TaskSectionKind.EveningGroup(ContainerKind.Area, "x", ""),
            new TaskSectionKind.EveningGroup(ContainerKind.Project, "x", ""), new TaskSectionKind.Paused(), new TaskSectionKind.Later(null),
            new TaskSectionKind.Later("x"), new TaskSectionKind.Logged(), new TaskSectionKind.ActiveProjects(), new TaskSectionKind.Upcoming(),
            new TaskSectionKind.Someday(), new TaskSectionKind.Overdue(), new TaskSectionKind.Year(D),
        ];
        var ids = kinds.Select(k => new TaskSection(k, []).Id).ToArray();
        Assert.Equal(ids.Length, ids.Distinct().Count());
        Assert.Contains("evening:project:x", ids);
        Assert.Contains("day:2026-12-30", ids);
    }
}

/// 按天摆日历事件的规则。Mac 上由 ErrandAppTests 覆盖；期望的时刻是 Foundation 的 Calendar 实际给出的。
public class CalendarDayTests
{
    private static readonly TimeZoneInfo Shanghai = TimeZoneInfo.FindSystemTimeZoneById("Asia/Shanghai");
    private static readonly LocalDay D = new(2026, 12, 18);

    private static DateTimeOffset At(int day, int hour, int minute = 0) => new(2026, 12, day, hour, minute, 0, TimeSpan.FromHours(8));
    private static CalendarEvent Event(string title, DateTimeOffset start, DateTimeOffset end, bool allDay = false) =>
        new(title, title, start, end, allDay, "cal", "", CalendarColor.Fallback);

    private static IEnumerable<string> Shown(params CalendarEvent[] events) => CalendarDay.Events(events, D, Shanghai).Select(e => e.Title);

    [Fact]
    public void AllDayAndContinuingEventsComeFirstThenByTimeThenTitle() => Assert.Equal(
        ["跨天", "全天", "会 2", "会 10", "晚会"],
        Shown(Event("晚会", At(18, 20), At(18, 22)), Event("会 10", At(18, 9), At(18, 10)), Event("会 2", At(18, 9), At(18, 10)),
            Event("全天", At(18, 0), At(19, 0), allDay: true), Event("跨天", At(17, 22), At(18, 2))));

    [Fact]
    public void EventsTouchingTheDayOnlyAtItsEdgesAreNotOnIt() => Assert.Empty(
        Shown(Event("昨晚到零点", At(17, 22), At(18, 0)), Event("明天零点", At(19, 0), At(19, 1))));

    [Fact]
    public void CancelledAndDeclinedEventsAreHidden()
    {
        var e = Event("会", At(18, 9), At(18, 10));
        Assert.Empty(Shown(e with { IsCancelled = true }, e with { IsDeclined = true }));
        Assert.Single(Shown(e));
    }

    [Theory]
    // 零点拨快，这一天从第一个存在的时刻开始。
    [InlineData("America/Sao_Paulo", "2018-11-04", "2018-11-04T03:00:00Z", "2018-11-05T02:00:00Z")]
    [InlineData("America/Havana", "2026-03-08", "2026-03-08T05:00:00Z", "2026-03-09T04:00:00Z")]
    // 零点有两次，取早的那次（日期都用过去的：将来的夏令时规则会随时区数据改）。
    [InlineData("America/Havana", "2025-11-02", "2025-11-02T04:00:00Z", "2025-11-03T05:00:00Z")]
    // 零点拨慢到前一天的 23 点：零点只有一次。
    [InlineData("Asia/Beirut", "2025-10-26", "2025-10-25T22:00:00Z", "2025-10-26T22:00:00Z")]
    // 前一天的末尾多出一小时。
    [InlineData("America/Sao_Paulo", "2018-02-17", "2018-02-17T02:00:00Z", "2018-02-18T03:00:00Z")]
    [InlineData("Asia/Shanghai", "2026-12-18", "2026-12-17T16:00:00Z", "2026-12-18T16:00:00Z")]
    public void BoundsFollowTheZoneAcrossDaylightSaving(string zone, string day, string start, string end)
    {
        var info = TimeZoneInfo.FindSystemTimeZoneById(zone);
        var bounds = CalendarDay.Bounds(LocalDay.Parse(day)!.Value, info);
        Assert.Equal(DateTimeOffset.Parse(start), bounds.Start);
        Assert.Equal(DateTimeOffset.Parse(end), bounds.End);
        Assert.Equal(LocalDay.Parse(day), CalendarDay.Day(bounds.Start, info));
    }

    /// 更多零点遇上夏令时切换的日子，期望值来自 Swift 的实际输出（W1c）。
    [Theory]
    [InlineData("America/New_York", 2026, 11, 1, 1793505600)]
    [InlineData("Africa/Cairo", 2026, 4, 24, 1776981600)]
    [InlineData("Asia/Beirut", 2026, 3, 29, 1774735200)]
    [InlineData("America/Havana", 2026, 11, 1, 1793505600)]
    [InlineData("Atlantic/Azores", 2026, 10, 25, 1792886400)] // 零点出现两次，取第一次
    public void DaysStartWhenTheMacSaysTheyDo(string zone, int year, int month, int day, long start) =>
        Assert.Equal(start, CalendarDay.Bounds(new LocalDay(year, month, day), TimeZoneInfo.FindSystemTimeZoneById(zone)).Start.ToUnixTimeSeconds());

    /// 拨快跨过零点（23:30 → 00:30）：这一天从 00:30 开始。多伦多 1919-03-31 就是这样，Foundation 给出同样的时刻；
    /// Windows 的时区数据没有那么早的，所以自己造一个。
    [Fact]
    public void ADayWhoseMidnightIsSkippedStartsAtTheFirstRealMoment()
    {
        var spring = TimeZoneInfo.TransitionTime.CreateFixedDateRule(new DateTime(1, 1, 1, 23, 30, 0), 3, 30);
        var autumn = TimeZoneInfo.TransitionTime.CreateFixedDateRule(new DateTime(1, 1, 1, 2, 0, 0), 10, 26);
        var zone = TimeZoneInfo.CreateCustomTimeZone("test", TimeSpan.FromHours(-5), "test", "test", "test",
            [TimeZoneInfo.AdjustmentRule.CreateAdjustmentRule(DateTime.MinValue.Date, DateTime.MaxValue.Date, TimeSpan.FromHours(1), spring, autumn)]);
        Assert.Equal(DateTimeOffset.Parse("2025-03-31T04:30:00Z"), CalendarDay.Bounds(new LocalDay(2025, 3, 31), zone).Start);
        Assert.Equal(DateTimeOffset.Parse("2025-03-31T04:30:00Z"), CalendarDay.Bounds(new LocalDay(2025, 3, 30), zone).End);
    }

    [Fact]
    public void TheWindowIsYesterdayToEightDaysAhead()
    {
        var days = ExternalEventWindow.Days(D);
        Assert.Equal(10, days.Count);
        Assert.Equal(new LocalDay(2026, 12, 17), days[0]);
        Assert.Equal(new LocalDay(2026, 12, 26), days[^1]);
    }
}
