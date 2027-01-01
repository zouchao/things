// F1：随时、某天按领域和项目分组，计划的日 / 月标题像 Things。
// 译自 apps/macos/Tests/ErrandListTests/GroupedListTests.swift。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class GroupedListTests
{
    public GroupedListTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);

    private sealed record World(string Family, string Rome, string Haircut, string Plumber, string[] Rome4);

    /// 理发（散项）| 家庭：罗马度假（项目）、叫水管工 | 罗马度假：四项。
    private World Setup()
    {
        var family = store.CreateArea("家庭");
        var rome = store.CreateProject("罗马度假", family);
        var haircut = store.Create("理发", V.Anytime);
        var plumber = store.Create("叫水管工", V.Area(family));
        List<string> four = [];
        foreach (var title in new[] { "参观斗兽场", "借旅行指南", "订机票", "订酒店" }) four.Add(store.Create(title, V.Project(rome), four.LastOrDefault()));
        return new World(family, rome, haircut, plumber, [.. four]);
    }

    private ListHarness Open(ViewID view) => new(store, view);

    private string Planned(string title, LocalDay day)
    {
        var id = store.Create(title, V.Anytime);
        store.SetWhen([id], On(day));
        return id;
    }

    // 分组与「显示另外 N 项」

    /// 项目不在领域组里列一行：它只由自己的分组标题代表（Things 的 list-anytime.jpg）。
    [Fact]
    public void AnytimeShowsLooseItemsThenEachAreaAndProjectAndFoldsLongProjectGroups()
    {
        var w = Setup();
        var list = Open(V.Anytime);
        Assert.Equal(["理发", "#家庭", "叫水管工", "#罗马度假", "参观斗兽场", "借旅行指南", "订机票", "…显示另外 1 项"], list.Outline);
        Assert.Equal(new TaskSectionKind.Container(ContainerKind.Area, w.Family, "家庭"), list.Model.Rows[1].Section);
        Assert.Equal(new TaskSectionKind.Container(ContainerKind.Project, w.Rome, "罗马度假"), list.Model.Rows[3].Section);
        Assert.DoesNotContain(w.Rome, list.RowIds);
    }

    [Fact]
    public void RowsInsideAGroupDropTheContainerLineButAggregatedListsKeepIt()
    {
        var w = Setup();
        var anytime = Open(V.Anytime);
        Assert.All(anytime.Model.TaskRows, r => Assert.Null(r.ContainerTitle));
        Assert.Equal(TaskListModel.RowHeight, anytime.Model.HeightOfRow(0));
        store.SetWhen([w.Rome4[0]], On(D));
        Assert.Equal("罗马度假", Open(V.Today).Model.TaskRows.First().ContainerTitle);
    }

    /// 本次会话一直展开；新开的列表（新会话）又折起来。
    [Fact]
    public void ShowMoreExpandsTheGroupForTheRestOfTheSession()
    {
        Setup();
        var list = Open(V.Anytime);
        list.C.ShowMore(list.Model.Rows.First(r => r.Kind == TaskListRowKind.More).Section);
        Assert.Equal(["#罗马度假", "参观斗兽场", "借旅行指南", "订机票", "订酒店"], list.Outline.TakeLast(5));
        list.C.Show(V.Today);
        list.C.Show(V.Anytime);
        Assert.DoesNotContain(list.Model.Rows, r => r.Kind == TaskListRowKind.More);
        Assert.Contains("…显示另外 1 项", Open(V.Anytime).Outline);
    }

    [Fact]
    public void ShortGroupsAndAreaGroupsDoNotFold()
    {
        store.SetStatus([Setup().Rome4[3]], ItemStatus.Completed);
        store.ArchiveCompleted();
        Assert.DoesNotContain(Open(V.Anytime).Model.Rows, r => r.Kind == TaskListRowKind.More);
    }

    /// 罗马度假本身是活动项目：它的某天任务在「隐藏活动项目里的项」下面（L3，Things）。
    [Fact]
    public void SomedayShowsEveryRow()
    {
        store.SetWhen(Setup().Rome4, new When.Someday());
        Assert.Equal(["~隐藏活动项目里的项", "#罗马度假", "参观斗兽场", "借旅行指南", "订机票", "订酒店"], Open(V.Someday).Outline);
    }

    // 拖动

    [Fact]
    public void DraggingInsideAGroupReorders()
    {
        var w = Setup();
        var list = Open(V.Anytime);
        Assert.True(list.Drag([list.Row(w.Rome4[2])], list.RowTitled("罗马度假") + 1));
        Assert.Equal(["订机票", "参观斗兽场", "借旅行指南", "订酒店"], store.Titles(V.Project(w.Rome)));
    }

    [Fact]
    public void DraggingIntoAnotherGroupMovesTheItemIntoThatProject()
    {
        var w = Setup();
        var list = Open(V.Anytime);
        Assert.True(list.Drag([list.Row(w.Haircut)], list.RowTitled("罗马度假") + 2));
        Assert.Equal(new Container.Project(w.Rome), store.Task(w.Haircut).Container);
        Assert.Equal(["参观斗兽场", "理发", "借旅行指南"], store.Titles(V.Project(w.Rome)).Take(3));
    }

    [Fact]
    public void DraggingIntoTheLooseGroupTakesTheItemOutOfItsArea()
    {
        var w = Setup();
        var list = Open(V.Anytime);
        Assert.True(list.Drag([list.Row(w.Plumber)], 1));
        Assert.Equal(new Container.None(), store.Task(w.Plumber).Container);
        Assert.Equal(["理发", "叫水管工"], store.TitlesBySection(V.Anytime).First());
    }

    // 计划的日、月标题

    /// 只有任务的日子和月份有标题（G2）；第一组的标题上面不留空。
    [Fact]
    public void UpcomingDayHeadersShowTheDayNumberAndAGreyRelativeName()
    {
        foreach (var (title, day) in new[] { ("A", D.AddingDays(1)), ("B", D.AddingDays(2)), ("C", new LocalDay(2027, 2, 3)) }) Planned(title, day);
        var list = Open(V.Upcoming);
        Assert.Equal([TaskListRowKind.Header, TaskListRowKind.Task, TaskListRowKind.Header, TaskListRowKind.Task, TaskListRowKind.Header, TaskListRowKind.Task],
            list.Model.Rows.Select(r => r.Kind));
        Assert.Equal(("19", "明天"), RowFormat.DayHeader(D.AddingDays(1), D));
        Assert.Equal(("20", "周日"), RowFormat.DayHeader(D.AddingDays(2), D));
        Assert.Equal("12月20日，周日，1 项", list.Spoken(2));
        Assert.Equal("明天，12月19日，1 项", list.Spoken(0));
        Assert.Equal("2027年2月", list.Model.Rows[4].Title);
        Assert.Equal(TaskListModel.DayHeaderHeight, list.Model.HeightOfRow(0));
    }

    [Fact]
    public void UpcomingWithoutTasksHasNoGroups() => Assert.Empty(Open(V.Upcoming).Model.Rows);

    /// 有任务的那一天后面，下一天的标题上面留一段空；中间没有任务的日子不显示。
    [Fact]
    public void DayHeadersLeaveAGapAboveAndSkipEmptyDays()
    {
        Planned("A", D.AddingDays(2));
        Planned("B", D.AddingDays(4));
        var list = Open(V.Upcoming);
        Assert.Equal($"header:day:{D.AddingDays(4)}", list.Model.Rows[2].Id);
        Assert.Equal(TaskListModel.DayHeaderHeight + TaskListModel.DayHeaderGap, list.Model.HeightOfRow(2));
    }

    [Fact]
    public void DroppingOntoAnotherDayGroupSetsThatDate()
    {
        var a = Planned("A", D.AddingDays(1));
        Planned("B", D.AddingDays(4));
        var list = Open(V.Upcoming);
        Assert.True(list.Drag([list.Row(a)], list.Row($"header:day:{D.AddingDays(4)}"), on: true));
        Assert.Equal(On(D.AddingDays(4)), store.Task(a).When);
    }

    [Fact]
    public void AreaAndProjectHeadersAreSpokenWithTheirKindAndCount()
    {
        Setup();
        var list = Open(V.Anytime);
        Assert.Equal("家庭，领域，1 项", list.Spoken(1));
        Assert.Equal("罗马度假，项目，4 项", list.Spoken(3));
    }

    /// 分组标题的饼图份额（C# 另加：Mac 在标题视图的测试里）。
    [Fact]
    public void ProjectHeadersHaveTheirProgress()
    {
        var w = Setup();
        store.SetStatus([w.Rome4[3]], ItemStatus.Completed);
        var list = Open(V.Anytime);
        Assert.Equal(0.25, list.C.ProjectFraction(list.Model.Rows[3].Section));
        Assert.Null(list.C.ProjectFraction(list.Model.Rows[1].Section));
    }
}
