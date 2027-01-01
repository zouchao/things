// N17：「有截止日期」。按截止日分组，标题是普通的粗体小标题；右边是截止日：到期「今天」，其余「还剩 N 天」。
// 译自 apps/macos/Tests/ErrandListTests/DeadlinesListTests.swift。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class DeadlinesListTests
{
    /// 2026-12-18，周五。
    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);
    private readonly string late, due, step, april, launch;

    /// 已过期「交税」、今天「回信」、明天「订票」（在项目「发布」里）、周一「复盘」、4 月的任务「续签」和项目「发布」。
    public DeadlinesListTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        launch = store.CreateProject("发布");
        step = store.Create("订票", V.Project(launch));
        late = store.Create("交税", V.Anytime);
        due = store.Create("回信", V.Anytime, late);
        var monday = store.Create("复盘", V.Anytime, due);
        april = store.Create("续签", V.Anytime, monday);
        store.SetDeadline([late], D.AddingDays(-2));
        store.SetDeadline([due], D);
        store.SetDeadline([step], D.AddingDays(1));
        store.SetDeadline([monday], D.AddingDays(3));
        store.SetDeadline([april], new(2027, 4, 2));
        store.SetDeadline([launch], new(2027, 4, 20));
    }

    private ListHarness Open() => new(store, V.Deadlines);

    [Fact]
    public void TheStoreMapsOverdueDayMonthAndYearSections()
    {
        store.SetDeadline([store.Create("护照", V.Anytime)], new(2028, 6, 1));
        Assert.Equal<TaskSectionKind>([new TaskSectionKind.Overdue(), new TaskSectionKind.Day(D), new TaskSectionKind.Day(D.AddingDays(1)),
            new TaskSectionKind.Day(D.AddingDays(3)), new TaskSectionKind.Month(new(2027, 4, 1)), new TaskSectionKind.Year(new(2028, 1, 1))],
            store.Kinds(V.Deadlines));
        var result = store.Query(V.Deadlines);
        Assert.Equal([april, launch], result.Sections[4].Rows.Select(r => r.Id));
        Assert.True(result.Rows.First(r => r.Id == launch).IsProject);
    }

    [Fact]
    public void TheKeyRoundTripsAndTheListIsReadOnly()
    {
        Assert.Equal("deadlines", V.Deadlines.ToString());
        Assert.Equal(V.Deadlines, ViewID.Parse("deadlines"));
        Assert.False(V.Deadlines.AllowsCreate);
        Assert.False(V.Deadlines.AllowsManualOrder);
        Assert.Null(MoveDestination.From(V.Deadlines));
        Assert.Equal(ListIcon.Deadlines, ListIcons.For(V.Deadlines));
    }

    [Fact]
    public void ThePageHasATagFilter()
    {
        var video = store.CreateTag("Video", [due]);
        Assert.Equal([video], store.Page(V.Deadlines, new ListFilter()).Tags);
        Assert.Equal([due], store.Page(V.Deadlines, new ListFilter { Tags = [video] }).Result.Rows.Select(r => r.Id));
        var list = Open();
        Assert.Equal([video], list.C.Header.Tags.Select(t => t.Id));
        list.C.SetTagFilters(video);
        Assert.Equal(["#今天", "回信"], list.Titles);
    }

    [Fact]
    public void HeadersArePlainTitlesInDeadlineOrder()
    {
        Assert.Equal(["#已过期", "交税", "#今天", "回信", "#明天", "订票", "#周一", "复盘", "#2027年4月", "续签", "发布"], Open().Titles);
        Assert.True(RowFormat.HasPlainTitles(V.Deadlines));
    }

    [Fact]
    public void EnglishTitlesSpellOutWeekdaysAndMonths()
    {
        L10n.Current = new Localizer(["en"]);
        static string? Title(TaskSectionKind kind) => RowFormat.PlainTitle(kind, D);
        Assert.Equal("Overdue", Title(new TaskSectionKind.Overdue()));
        Assert.Equal("Today", Title(new TaskSectionKind.Day(D)));
        Assert.Equal("Tomorrow", Title(new TaskSectionKind.Day(D.AddingDays(1))));
        Assert.Equal("Monday", Title(new TaskSectionKind.Day(D.AddingDays(3))));
        Assert.Equal("December", Title(new TaskSectionKind.Month(new(2026, 12, 1))));
        Assert.Equal("April 2027", Title(new TaskSectionKind.Month(new(2027, 4, 1))));
        Assert.Equal("2028", Title(new TaskSectionKind.Year(new(2028, 1, 1))));
        Assert.Equal(new RowFormat.Deadline("today", true), RowFormat.DeadlineCountdown(D, D));
        Assert.Equal("1 day left", RowFormat.DeadlineCountdown(D.AddingDays(1), D).Text);
        Assert.Equal(new RowFormat.Deadline("3 days overdue", true), RowFormat.DeadlineCountdown(D.AddingDays(-3), D));
    }

    [Fact]
    public void RowsShowTheContainerUnderTheTitleAndTheDeadlineOnTheRight()
    {
        var list = Open();
        TaskListRow Row(string id) => list.Model.Rows[list.Row(id)];
        Assert.Equal("发布", Row(step).ContainerTitle);
        Assert.Null(Row(due).ContainerTitle);
        Assert.Equal(new RowFormat.Deadline("已过期 2 天", true), Row(late).Deadline);
        Assert.Equal(new RowFormat.Deadline("今天", true), Row(due).Deadline);
        Assert.Equal(new RowFormat.Deadline("还剩 1 天", false), Row(step).Deadline);
        Assert.Equal(new RowFormat.Deadline("还剩 105 天", false), Row(april).Deadline);
        Assert.True(Row(due).ShowsTodayStar);
        Assert.NotNull(Row(launch).ProjectProgress);
        // 还没到的截止日是灰旗。
        Assert.True(Row(step).GreyFlagAhead);
    }

    [Fact]
    public void OtherListsKeepTheirDeadlineText()
    {
        var list = new ListHarness(store, V.Anytime);
        Assert.Equal(RowFormat.DeadlineText(D, D), list.Model.Rows[list.Row(due)].Deadline);
    }

    [Fact]
    public void TheListFollowsStoreChanges()
    {
        var list = Open();
        var fresh = store.Create("新的", V.Anytime);
        Assert.DoesNotContain("新的", list.Titles);
        store.SetDeadline([fresh], D.AddingDays(1));
        Assert.Equal(["#已过期", "交税", "#今天", "回信", "#明天", "订票", "新的"], list.Titles.Take(7));
        store.SetDeadline([fresh], null);
        Assert.DoesNotContain("新的", list.Titles);
    }
}
