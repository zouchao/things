// N45 日历事件：摆进列表的规则。事件是只读的系统数据，不入库：不能选、不能拖、不算数、不进 Ctrl+A。
// 译自 apps/macos/Tests/ErrandListTests/CalendarEventsTests.swift。
using System.Globalization;
using Errand.App.Commands;
using Errand.App.Lists;
using Errand.App.Store;

namespace Errand.App.Tests;

/// 造日历事件：上海时区。
internal static class EventFixtures
{
    public static readonly TimeZoneInfo Zone = TimeZoneInfo.FindSystemTimeZoneById("Asia/Shanghai");

    public static DateTimeOffset At(LocalDay day, int hour, int minute = 0) =>
        new(day.Year, day.Month, day.Day, hour, minute, 0, TimeSpan.FromHours(8));

    public static CalendarEvent Timed(string id, string title, LocalDay day, int hour, int minute = 0) =>
        new(id, title, At(day, hour, minute), At(day, hour, minute).AddHours(1), false, "work", "工作", new CalendarColor(0.2, 0.5, 0.9));

    public static CalendarEvent AllDay(string id, string title, LocalDay day) =>
        new(id, title, At(day, 0), At(day.AddingDays(1), 0), true, "home", "个人", new CalendarColor(0.4, 0.7, 0.3));
}

[Collection(InterfaceLanguage.Name)]
public sealed class CalendarEventsTests
{
    public CalendarEventsTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 18);
    private static readonly LocalDay Tomorrow = D.AddingDays(1), After = D.AddingDays(2);
    private static readonly TaskSectionKind Plain = new TaskSectionKind.Plain(), Evening = new TaskSectionKind.Evening();

    private static CalendarEvent Timed(string id, string title, LocalDay day, int hour, int minute = 0) => EventFixtures.Timed(id, title, day, hour, minute);
    private static CalendarEvent AllDay(string id, string title, LocalDay day) => EventFixtures.AllDay(id, title, day);

    /// 24 小时制、不随机器设置变：断言里的「07:00」才稳定。
    private static CalendarPresentation On(IReadOnlyList<LocalDay> days, params CalendarEvent[] events) => new()
    {
        Zone = EventFixtures.Zone, Culture = CultureInfo.GetCultureInfo("en-GB"),
        Events = days.ToDictionary(d => d, IReadOnlyList<CalendarEvent> (_) => events),
    };

    private static TaskListModel Model(ViewID view, CalendarPresentation? calendar, LocalDay today, params ValueList<TaskSection> sections) =>
        new(new ViewResult(view, "", sections), today, calendar: calendar);

    private static TaskListModel Today(CalendarPresentation? calendar, LocalDay? today = null, ViewID? view = null) =>
        Model(view ?? V.Today, calendar, today ?? D, ModelTesting.Section(Plain, "A", "B"), ModelTesting.Section(Evening, "E"));

    private static TaskListModel Today(params CalendarEvent[] events) => Today(On([D], events));

    private static TaskSection OnDay(LocalDay day, params string[] ids) => ModelTesting.Section(new TaskSectionKind.Day(day), ids);

    private static void AssertTitles(TaskListModel m, params string[] titles) => Assert.Equal(titles, m.Rows.Select(r => r.Title));
    private static void AssertKinds(TaskListModel m, params TaskListRowKind[] kinds) => Assert.Equal(kinds, m.Rows.Select(r => r.Kind));

    // 今天

    [Fact]
    public void TodayPutsEventsAboveTheTodosInAGreyBlock()
    {
        var m = Today(Timed("e1", "健身", D, 7), AllDay("b1", "Ben 的生日", D));
        ModelTesting.AssertIds(m, $"event:b1:{D}", $"event:e1:{D}", "A", "B", "header:evening", "E");
        Assert.Equal(TaskListRowKind.Event, m.Rows[0].Kind);
        Assert.Equal(["Ben 的生日", "健身"], m.Rows.Take(2).Select(r => r.Title));
        // 灰底块：第一行圆上边、最后一行圆下边，中间是方的。
        Assert.Equal(EventBlock.First, m.Rows[0].EventBlock);
        Assert.Equal(EventBlock.Last, m.Rows[1].EventBlock);
        Assert.False(m.Rows[0].EventEndsGroup);
        Assert.True(m.Rows[1].EventEndsGroup);
        // 事件不是任务：全选、复制、计数都只看 TaskRows。
        Assert.Equal(["A", "B", "E"], m.TaskRows.Select(r => r.Id));
    }

    [Fact]
    public void AllDayEventsComeBeforeTimedOnesAndTimedOnesFollowTheirStart()
    {
        var m = Today(Timed("e2", "预算回顾", D, 15, 30), Timed("e1", "健身", D, 7), AllDay("b1", "Ben 的生日", D), Timed("e3", "团队会", D, 11));
        Assert.Equal(["Ben 的生日", "健身", "团队会", "预算回顾"], m.Rows.Take(4).Select(r => r.Title));
    }

    [Fact]
    public void TimedRowShowsItsStartTimeInTheCalendarsColourAndAllDayRowShowsABar()
    {
        var m = Today(Timed("e1", "健身", D, 7), AllDay("b1", "Ben 的生日", D));
        TaskListRow bar = m.Rows[0], timed = m.Rows[1];
        Assert.Null(bar.EventTime);
        Assert.Equal(new CalendarColor(0.4, 0.7, 0.3), bar.EventColor);
        Assert.Equal("07:00", timed.EventTime);
        Assert.Equal(new CalendarColor(0.2, 0.5, 0.9), timed.EventColor);
        // 读屏念时间、标题和日历名。
        Assert.Equal("全天 Ben 的生日，日历「个人」", bar.EventSpoken);
        Assert.Equal("07:00 健身，日历「工作」", timed.EventSpoken);
    }

    [Fact]
    public void TwelveHourLocaleShowsTheShortSystemTime()
    {
        var m = Today(On([D], Timed("e1", "Interview", D, 10)) with { Culture = CultureInfo.GetCultureInfo("en-US") });
        Assert.StartsWith("10:00", m.Rows[0].EventTime);
        Assert.EndsWith("AM", m.Rows[0].EventTime);
    }

    [Fact]
    public void OneEventIsASingleRoundedBlock()
    {
        var m = Today(Timed("e1", "健身", D, 7));
        Assert.Equal(EventBlock.Single, m.Rows[0].EventBlock);
        Assert.Equal(TaskListModel.EventRowHeight + 2 * TaskListModel.EventBlockPadding + TaskListModel.EventBlockGap, m.HeightOfRow(0));
        Assert.Equal(TaskListModel.RowHeight, m.HeightOfRow(1));
    }

    [Fact]
    public void BlockHeightIsPaddingPlusOneLinePerEvent()
    {
        var m = Today([.. Enumerable.Range(0, 4).Select(i => Timed($"e{i}", $"会 {i}", D, 7 + i))]);
        Assert.Equal(4 * TaskListModel.EventRowHeight + 2 * TaskListModel.EventBlockPadding + TaskListModel.EventBlockGap,
            Enumerable.Range(0, 4).Sum(m.HeightOfRow));
        Assert.Equal(TaskListModel.EventRowHeight, m.HeightOfRow(1));
        Assert.Equal(EventBlock.Middle, m.Rows[1].EventBlock);
    }

    [Fact]
    public void NoEventsLeavesTheListExactlyAsItWas() => Assert.Equal(Today(calendar: null).Rows, Today(On([D])).Rows);

    // 跨天、全天

    [Fact]
    public void MultiDayEventShowsOnEveryDayItCoversAndOnlyTheFirstDayHasTheTime()
    {
        var span = new CalendarEvent("trip", "出差", EventFixtures.At(D, 9), EventFixtures.At(After, 17), false, "work", "工作", CalendarColor.Fallback);
        var p = On([D, Tomorrow, After, D.AddingDays(3)], span);
        Assert.Equal("09:00", Today(p).Rows[0].EventTime);
        var tomorrow = Today(p, view: V.Tomorrow).Rows[0];
        Assert.Equal("出差", tomorrow.Title);
        Assert.Null(tomorrow.EventTime);
        Assert.Equal("跨天 出差，日历「工作」", tomorrow.EventSpoken);
        AssertTitles(Model(V.Day(After), p, D), "出差");
        Assert.Empty(Model(V.Day(D.AddingDays(3)), p, D).Rows);
    }

    [Fact]
    public void AllDayEventEndingAtMidnightDoesNotLeakIntoTheNextDay() =>
        Assert.Empty(Model(V.Tomorrow, On([D, Tomorrow], AllDay("b1", "生日", D)), D).Rows);

    [Fact]
    public void CancelledAndDeclinedEventsAreHidden()
    {
        var m = Today(Timed("c", "取消的会", D, 9) with { IsCancelled = true }, Timed("r", "拒绝的会", D, 10) with { IsDeclined = true },
            Timed("ok", "照常", D, 11));
        Assert.Equal("照常", Assert.Single(m.Rows, r => r.Kind == TaskListRowKind.Event).Title);
        Assert.Equal("照常", m.Rows[0].Title);
    }

    // 计划、明天、某一天

    [Fact]
    public void UpcomingPutsEachDaysEventsUnderItsHeaderWithoutABlock()
    {
        var m = Model(V.Upcoming, On([Tomorrow, After], Timed("e1", "面试", Tomorrow, 10), Timed("e2", "体检", After, 17)), D,
            OnDay(Tomorrow, "T"), OnDay(After, "U"));
        ModelTesting.AssertIds(m, $"header:day:{Tomorrow}", $"event:e1:{Tomorrow}", "T", $"header:day:{After}", $"event:e2:{After}", "U");
        Assert.Null(m.Rows[1].EventBlock);
        Assert.True(m.Rows[1].EventEndsGroup);
        Assert.Equal(TaskListModel.EventRowHeight + TaskListModel.EventGroupGap, m.HeightOfRow(1));
    }

    /// 核心只给有任务的那一天；明天只有日历事件，也要出现（Things 的计划按天看一周）。
    [Fact]
    public void UpcomingAddsADayThatHasOnlyEvents()
    {
        var m = Model(V.Upcoming, On([Tomorrow, After], Timed("e1", "面试", Tomorrow, 10)), D, OnDay(After, "U"));
        ModelTesting.AssertIds(m, $"header:day:{Tomorrow}", $"event:e1:{Tomorrow}", $"header:day:{After}", "U");
        Assert.Equal(RowFormat.Title(new TaskSectionKind.Day(Tomorrow), D), m.Rows[0].Title);
    }

    [Fact]
    public void UpcomingKeepsMonthGroupsAfterTheDays()
    {
        var month = D.AddingMonths(2).FirstOfMonth;
        var m = Model(V.Upcoming, On([Tomorrow], Timed("e1", "面试", Tomorrow, 10)), D, ModelTesting.Section(new TaskSectionKind.Month(month), "M"));
        ModelTesting.AssertIds(m, $"header:day:{Tomorrow}", $"event:e1:{Tomorrow}", $"header:month:{month}", "M");
    }

    [Fact]
    public void UpcomingDayWithOnlyEventsStillShowsItsHeader() =>
        AssertKinds(Model(V.Upcoming, On([Tomorrow], Timed("e1", "面试", Tomorrow, 10)), D, OnDay(Tomorrow)), TaskListRowKind.Header, TaskListRowKind.Event);

    [Fact]
    public void TomorrowShowsTomorrowsEventsNotTodays()
    {
        var m = Model(V.Tomorrow, On([D, Tomorrow], Timed("e0", "今天的会", D, 9), Timed("e1", "明天的会", Tomorrow, 10)), D, ModelTesting.Section(Plain, "T"));
        AssertTitles(m, "明天的会", "T");
        Assert.Equal(EventBlock.Single, m.Rows[0].EventBlock);
    }

    [Fact]
    public void DayPageShowsThatDaysEvents()
    {
        var far = D.AddingDays(10);
        AssertTitles(Model(V.Day(far), On([far], Timed("e1", "那天的会", far, 14)), D, ModelTesting.Section(Plain, "T")), "那天的会", "T");
    }

    [Fact]
    public void OtherListsNeverShowEvents()
    {
        foreach (var view in (ViewID[])[V.Inbox, V.Anytime, V.Someday, V.Logbook, V.Trash, V.Notes, V.Deadlines])
            ModelTesting.AssertIds(Model(view, On([D], Timed("e1", "会", D, 9)), D, ModelTesting.Section(Plain, "A")), "A");
    }

    [Fact]
    public void GroupedTodayKeepsEventsAboveEveryGroup()
    {
        var m = Model(V.Today, On([D], Timed("e1", "会", D, 9)), D,
            ModelTesting.Section(new TaskSectionKind.Container(ContainerKind.Project, "p", "项目"), "A"), ModelTesting.Section(Evening, "E"));
        AssertKinds(m, TaskListRowKind.Event, TaskListRowKind.Header, TaskListRowKind.Task, TaskListRowKind.Header, TaskListRowKind.Task);
    }

    // 只读：不能选、不能拖、不算数

    [Fact]
    public void EventsCannotBeSelectedAndSelectAllSkipsThem()
    {
        var m = Today(Timed("e1", "会", D, 9));
        m.Select(ModelTesting.Set($"event:e1:{D}", "A"));
        Assert.Equal(["A"], m.SelectedIds);
        Assert.Equal(["A"], m.OrderedSelection);
        m.Select(ModelTesting.Set($"event:e1:{D}"));
        Assert.Empty(m.SelectedIds);
        Assert.Null(m.Expand($"event:e1:{D}"));
        Assert.Null(m.ExpandedId);
    }

    [Fact]
    public void DraggingNeverMovesAnEventAndDroppingBelowTheBlockLandsInTheFirstGroup()
    {
        var m = Today(Timed("e1", "会", D, 9));
        var moved = m.Move([$"event:e1:{D}", "B"], 1);
        Assert.Equal(["B"], moved.Ids);
        ModelTesting.AssertIds(m, $"event:e1:{D}", "B", "A", "header:evening", "E");
        Assert.Equal(Plain, moved.Section);
        Assert.Null(m.Nudge([$"event:e1:{D}"], 1));
    }

    [Fact]
    public void NewTaskWithNothingSelectedGoesBelowTheEventsNotAboveThem()
    {
        var m = Today(Timed("e1", "会", D, 9));
        m.InsertPending(null);
        AssertKinds(m, TaskListRowKind.Event, TaskListRowKind.Task, TaskListRowKind.Task, TaskListRowKind.Task, TaskListRowKind.Header, TaskListRowKind.Task);
        Assert.Equal(m.ExpandedId, m.Rows[3].Id);
    }

    [Fact]
    public void ReplacingTheResultKeepsTheEventsAndDropsSelectionOnThem()
    {
        var m = Today(Timed("e1", "会", D, 9));
        m.Select(ModelTesting.Set("A"));
        Assert.Null(m.Replace(Today(Timed("e2", "新的会", D, 10))));
        Assert.Equal("新的会", m.Rows[0].Title);
        Assert.Equal(["A"], m.SelectedIds);
    }

    /// 过了零点：同一个数据源，今天变成明天。
    [Fact]
    public void EventsSurviveTheRolloverIntoANewDay()
    {
        var p = On([D, Tomorrow], Timed("e0", "今天的会", D, 9), Timed("e1", "明天的会", Tomorrow, 10));
        Assert.Equal("今天的会", Today(p).Rows[0].Title);
        Assert.Equal("明天的会", Today(p, Tomorrow).Rows[0].Title);
    }
}
