// N8：领域页里以后的项按「计划」「某天」分组，开关在最后（Things 的领域页）。
// 译自 apps/macos/Tests/ErrandListTests/AreaUpcomingTests.swift。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class AreaUpcomingTests
{
    private static readonly LocalDay D = new(2026, 12, 18);
    private static readonly TaskSectionKind Upcoming = new TaskSectionKind.Upcoming();
    private readonly CoreTaskStore store = InMemory(D);
    private readonly string area, weekly, next, idea;

    /// 今天的项目 weekly，开始日在以后的项目 weekly（重复项目的下一次），再加一个某天的任务。
    public AreaUpcomingTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        area = store.CreateArea("Review");
        weekly = store.CreateProject("weekly", area, On(D));
        next = store.CreateProject("weekly", area, On(new LocalDay(2027, 3, 18)));
        idea = store.Create("年度回顾", V.Area(area));
        store.SetWhen([idea], new When.Someday());
    }

    private ListHarness Open() => new(store, V.Area(area));
    private static int HeaderRow(ListHarness list, TaskSectionKind section) =>
        list.Model.Rows.Index().First(r => r.Item.IsHeader && r.Item.Section == section).Index;

    [Fact]
    public void CurrentRowsThenUpcomingWithDateChipsThenSomedayThenTheToggleLast()
    {
        var list = Open();
        Assert.Equal(["weekly", "#计划", "[3月18日] weekly", "#某天", "年度回顾", "~隐藏以后的项"], list.Outline);
        Assert.True(list.Model.TaskRows.First().ShowsTodayStar);
    }

    [Fact]
    public void HidingRemovesBothSectionsAndShowingBringsThemBack()
    {
        var list = Open();
        list.Press("隐藏以后的项");
        Assert.Equal(["weekly", "~显示以后的 2 项"], list.Outline);
        list.Press("显示以后的 2 项");
        Assert.Equal(["weekly", "#计划", "[3月18日] weekly", "#某天", "年度回顾", "~隐藏以后的项"], list.Outline);
    }

    [Fact]
    public void TheHeadersCannotBeSelected()
    {
        var list = Open();
        Assert.Equal([0, 2, 4], Enumerable.Range(0, list.Model.Rows.Count).Where(list.C.CanSelect));
    }

    [Fact]
    public void RowsCannotBeDroppedIntoTheUpcomingOrSomedaySections()
    {
        var now = store.Create("整理笔记", V.Area(area), weekly);
        var list = Open();
        var upcoming = HeaderRow(list, Upcoming);
        Assert.True(list.C.AcceptsReorder([now], 0));
        Assert.True(list.C.AcceptsReorder([now], upcoming));
        Assert.False(list.C.AcceptsReorder([now], upcoming + 1));
        Assert.False(list.C.AcceptsReorder([now], list.Model.Rows.Count));
        Assert.False(list.C.AcceptsReorder([next], 0));
        Assert.Null(list.C.ValidateDrop([now], upcoming + 1));
        Assert.Null(list.C.DropSection);
        // 最后一个现在的项下移，也不进计划组。
        list.C.SelectIds([now]);
        list.C.NudgeSelection(1);
        Assert.Equal(["weekly", "整理笔记", "#计划", "[3月18日] weekly", "#某天", "年度回顾", "~隐藏以后的项"], list.Outline);
        Assert.Equal(new When.Anytime(), store.Task(now).When);
    }

    [Fact]
    public void TheTagFilterFiltersTheSections()
    {
        var tag = store.CreateTag("月度", [next]);
        var list = Open();
        list.C.SetTagFilters(tag);
        Assert.Equal(["#计划", "[3月18日] weekly", "~隐藏以后的项"], list.Outline);
    }

    /// 默认次日入日志：勾上后它回到现在的项里（打勾），计划组没有了。
    [Fact]
    public void CompletingTheLastUpcomingRowClearsTheSection()
    {
        var list = Open();
        list.C.ToggleStatus([next], cancel: false);
        Assert.DoesNotContain("#计划", list.Outline);
        Assert.DoesNotContain(list.Model.Rows, r => r.Section == Upcoming);
    }

    /// N7：分组只剩离开的那一行时，标题留在它上面，到时间一起走。
    [Fact]
    public void CompletingTheLastUpcomingRowWithImmediateLoggingLeavesNoEmptyHeader()
    {
        store.SetLogMode(LogMode.Immediate);
        var list = Open();
        list.C.ToggleStatus([next], cancel: false);
        Assert.Equal(["weekly", "#计划", "[3月18日] weekly", "#某天", "年度回顾", "~隐藏以后的项"], list.Outline);
        list.Clock.Advance(1);
        Assert.Equal(["weekly", "#某天", "年度回顾", "~隐藏以后的项"], list.Outline);
    }

    /// 在计划、某天组里新建：新任务没有日期，放在现在的项的最后（不然存下来后会从计划组跳上去）。
    [Fact]
    public void ANewToDoFromAScheduledRowGoesToTheEndOfTheCurrentPart()
    {
        var list = Open();
        list.C.SelectIds([next]);
        Assert.True(list.C.Perform("todo.create"));
        var pending = list.Row(list.Model.ExpandedId!);
        Assert.Equal(Plain, list.Model.Rows[pending].Section);
        Assert.True(list.Model.Rows[pending + 1] is { IsHeader: true } header && header.Section == Upcoming);
    }

    [Fact]
    public void ANewToDoInAnAreaWithOnlyLaterItemsStartsAboveUpcoming()
    {
        var empty = store.CreateArea("空的");
        store.CreateProject("weekly", empty, On(D.AddingDays(30)));
        var list = new ListHarness(store, V.Area(empty));
        Assert.Equal("#计划", list.Outline.First());
        Assert.True(list.C.Perform("todo.create"));
        Assert.True(TaskListModel.IsPendingId(list.Model.Rows[0].Id));
        Assert.Equal(Plain, list.Model.Rows[0].Section);
    }

    /// 项目页不分组（Things 的以后的项留在各自的分组标题下面）：开关照旧在第一个以后的项前面。
    [Fact]
    public void ProjectPagesAreUnchanged()
    {
        var p = store.CreateProject("p");
        var later = store.Create("以后", V.Project(p));
        store.SetWhen([later], On(D.AddingDays(3)));
        store.Create("现在", V.Project(p), later);
        Assert.Equal(["现在", "~隐藏以后的项", "[周一] 以后"], new ListHarness(store, V.Project(p)).Outline);
    }
}
