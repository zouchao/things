// L4、N7：立即移入日志时，勾上的行留在原处等一会儿（大约 1 秒）再离开；分组只剩它时，标题留在它上面，同一次一起走。
// 译自 apps/macos/Tests/ErrandListTests/CompletionDelayTests.swift 和 LeavingSectionTests.swift。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class CompletionDelayTests
{
    private static readonly LocalDay D = new(2026, 12, 21);
    private readonly CoreTaskStore store = InMemory(D);
    private readonly string[] ids;
    private readonly ListHarness list;

    public CompletionDelayTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        store.SetLogMode(LogMode.Immediate);
        ids = [.. new[] { "a", "b", "c" }.Select(title => store.Create(title, V.Anytime))];
        list = new ListHarness(store, V.Anytime);
    }

    private void Toggle(string id) => list.C.ToggleStatus([id], cancel: false);
    private bool IsLeaving(string id) => list.Model.Leaving.Any(r => r.Id == id);

    /// 核心立刻写（马上就能撤销）；行还在，带着勾。
    [Fact]
    public void ATickedRowStaysTickedForAMomentThenLeaves()
    {
        Toggle(ids[1]);
        Assert.Equal(ItemStatus.Completed, store.Task(ids[1]).Status);
        Assert.Equal(["a", "b", "c"], list.Titles);
        Assert.Equal(ItemStatus.Completed, list.Model.Rows[1].Status);
        Assert.Equal(ItemStatus.Completed, list.C.Task(ids[1])?.Status);
        Assert.True(IsLeaving(ids[1]));
        list.Clock.Advance(0.9);
        Assert.Equal(["a", "b", "c"], list.Titles);
        list.Clock.Advance(0.1);
        Assert.Equal(["a", "c"], list.Titles);
        Assert.False(IsLeaving(ids[1]));
        Assert.Equal(["b"], store.Titles(V.Logbook));
    }

    /// 再点一下复选框：重开，留在原处。
    [Fact]
    public void UntickingDuringTheWaitKeepsIt()
    {
        Toggle(ids[0]);
        Toggle(ids[0]);
        Assert.Equal(ItemStatus.Open, store.Task(ids[0]).Status);
        Assert.False(IsLeaving(ids[0]));
        list.Clock.Advance(5);
        Assert.Equal(["a", "b", "c"], list.Titles);
        Assert.Equal(ItemStatus.Open, list.Model.Rows[0].Status);
    }

    /// 另一行改名：列表重查，勾上的那一行还在等，不提前消失。
    [Fact]
    public void OtherChangesDuringTheWaitDoNotDropTheTickedRowEarly()
    {
        Toggle(ids[0]);
        store.Edit(ids[2], "c2", null);
        Assert.Equal(["a", "b", "c2"], list.Titles);
        list.Clock.Advance(1);
        Assert.Equal(["b", "c2"], list.Titles);
    }

    [Fact]
    public void SeveralTicksInARowLeaveTogetherAfterTheLastOne()
    {
        Toggle(ids[0]);
        list.Clock.Advance(0.6);
        Toggle(ids[1]);
        list.Clock.Advance(0.6);
        Assert.Equal(["a", "b", "c"], list.Titles);
        list.Clock.Advance(0.4);
        Assert.Equal(["c"], list.Titles);
        Assert.Single(list.Removals);
    }

    [Fact]
    public void SwitchingListsDuringTheWaitFinishesAtOnce()
    {
        Toggle(ids[0]);
        list.C.Show(V.Logbook);
        Assert.Equal(["a"], list.TaskTitles);
        list.C.Show(V.Anytime);
        Assert.Equal(["b", "c"], list.Titles);
        list.Clock.Advance(5);
        Assert.Empty(list.Removals);
    }

    /// 次日移入日志：行本来就留着。
    [Fact]
    public void WithoutImmediateLoggingRowsStayAsBefore()
    {
        store.SetLogMode(LogMode.NextDay);
        Toggle(ids[0]);
        Assert.False(IsLeaving(ids[0]));
        list.Clock.Advance(5);
        Assert.Equal(["a", "b", "c"], list.Titles);
    }

    [Fact]
    public void ReduceMotionRemovesTheRowWithoutAnimation()
    {
        list.C.ReduceMotion = () => true;
        Toggle(ids[0]);
        list.Clock.Advance(1);
        list.C.ReduceMotion = () => false;
        Toggle(ids[1]);
        list.Clock.Advance(1);
        Assert.Equal(["c"], list.Titles);
        Assert.Equal([false, true], list.Removals.Select(r => r.Animated));
    }

    /// 应用里完成走 OnConfirmClose（查剩余子项、必要时询问，再发命令）：同样要等。询问框里取消的不离开，也不播报。
    [Fact]
    public void TheAppsConfirmClosePathWaitsToo()
    {
        var answer = true;
        list.C.OnConfirmClose = (items, status) =>
        {
            if (answer) store.SetStatus(items, status);
        };
        Toggle(ids[0]);
        Assert.Equal(ItemStatus.Completed, store.Task(ids[0]).Status);
        Assert.Equal(["a", "b", "c"], list.Titles);
        list.Clock.Advance(1);
        Assert.Equal(["b", "c"], list.Titles);
        var said = list.C.LastAnnouncement;
        answer = false;
        Toggle(ids[1]);
        Assert.False(IsLeaving(ids[1]));
        Assert.Equal(ItemStatus.Open, list.Model.Rows[0].Status);
        Assert.Equal(said, list.C.LastAnnouncement);
    }
}

[Collection(InterfaceLanguage.Name)]
public sealed class LeavingSectionTests
{
    private static readonly LocalDay D = new(2026, 12, 21);
    private readonly CoreTaskStore store = InMemory(D);

    public LeavingSectionTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        store.SetLogMode(LogMode.Immediate);
    }

    private string Today(string title, bool evening = false)
    {
        var id = store.Create(title, V.Today);
        if (evening) store.SetWhen([id], On(D, evening: true));
        return id;
    }

    /// 勾上 `id`，等的时候它上面紧挨着 `headers`（自上而下），到时间都走：一次动画删除，不是重载。
    private void AssertLeavesWithHeaders(ListHarness list, string id, params string[] headers)
    {
        string[] before = [.. list.RowIds];
        list.C.ToggleStatus([id], cancel: false);
        Assert.Equal(before, list.RowIds);
        var at = list.Row(id);
        Assert.Equal(headers, before[(at - headers.Length)..at]);
        var reloads = list.Reloads;
        list.Clock.Advance(1);
        Assert.Equal(before.Where(r => r != id && !headers.Contains(r)), list.RowIds);
        var (rows, animated) = Assert.Single(list.Removals);
        Assert.Equal(Enumerable.Range(at - headers.Length, headers.Length + 1).Reverse(), rows);
        Assert.True(animated);
        Assert.Equal(reloads, list.Reloads);
    }

    private ListHarness Open(ViewID view) => new(store, view);

    [Fact]
    public void TheLastEveningToDoTakesTheEveningHeaderWithIt()
    {
        Today("买菜");
        var night = Today("打电话", evening: true);
        AssertLeavesWithHeaders(Open(V.Today), night, "header:evening");
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void TheLastToDoOfAGroupedTodayProjectTakesItsHeaders(bool evening)
    {
        var p = store.CreateProject("搬家");
        Today("买菜");
        var box = store.Create("打包", V.Project(p));
        store.SetWhen([box], On(D, evening));
        store.SetGroupToday(true);
        AssertLeavesWithHeaders(Open(V.Today), box, evening ? ["header:evening", $"header:evening:project:{p}"] : [$"header:project:{p}"]);
    }

    [Fact]
    public void TheLastToDoOfAnUpcomingDayTakesTheDayHeader()
    {
        var a = store.Create("交房租", V.Anytime);
        store.SetWhen([a], On(D.AddingDays(2)));
        store.SetWhen([store.Create("看牙", V.Anytime)], On(D.AddingDays(4)));
        AssertLeavesWithHeaders(Open(V.Upcoming), a, $"header:day:{D.AddingDays(2)}");
    }

    [Fact]
    public void TheLastToDoOfAnAnytimeGroupTakesTheGroupHeader()
    {
        var p = store.CreateProject("搬家");
        store.Create("买菜", V.Anytime);
        AssertLeavesWithHeaders(Open(V.Anytime), store.Create("打包", V.Project(p)), $"header:project:{p}");
    }

    [Fact]
    public void TwoOfThreeEveningToDosKeepTheHeaderThroughout()
    {
        Today("买菜");
        string[] n = [.. new[] { "一", "二", "三" }.Select(t => Today(t, evening: true))];
        var list = Open(V.Today);
        list.C.ToggleStatus([n[0]], cancel: false);
        list.C.ToggleStatus([n[1]], cancel: false);
        Assert.Equal(["header:evening", n[0], n[1], n[2]], list.RowIds.TakeLast(4));
        list.Clock.Advance(1);
        Assert.Equal(["header:evening", n[2]], list.RowIds.TakeLast(2));
    }

    /// 计时从最后一项算起，两行和标题一起走。
    [Fact]
    public void TickingAllEveningToDosOneAfterAnotherLeavesTogether()
    {
        Today("买菜");
        string[] n = [.. new[] { "一", "二" }.Select(t => Today(t, evening: true))];
        var list = Open(V.Today);
        list.C.ToggleStatus([n[0]], cancel: false);
        list.Clock.Advance(0.5);
        list.C.ToggleStatus([n[1]], cancel: false);
        Assert.Equal(["header:evening", n[0], n[1]], list.RowIds.TakeLast(3));
        list.Clock.Advance(1);
        Assert.DoesNotContain("header:evening", list.RowIds);
        Assert.Equal(3, Assert.Single(list.Removals).Rows.Length);
    }

    [Fact]
    public void ReopeningDuringTheWaitKeepsTheRowAndTheHeader()
    {
        Today("买菜");
        var night = Today("打电话", evening: true);
        var list = Open(V.Today);
        list.C.ToggleStatus([night], cancel: false);
        list.C.ToggleStatus([night], cancel: false);
        Assert.Equal(ItemStatus.Open, store.Task(night).Status);
        list.Clock.Advance(5);
        Assert.Equal(["header:evening", night], list.RowIds.TakeLast(2));
        Assert.Equal(list.Model.Rows.Count, list.RowCount);
    }

    /// 等的时候别的修改让列表重查：标题和行照旧在原处。
    [Fact]
    public void OtherChangesDuringTheWaitKeepTheHeader()
    {
        var first = Today("买菜");
        var night = Today("打电话", evening: true);
        var list = Open(V.Today);
        list.C.ToggleStatus([night], cancel: false);
        store.Edit(first, "买水果", null);
        Assert.Equal([first, "header:evening", night], list.RowIds);
        list.Clock.Advance(1);
        Assert.Equal([first], list.RowIds);
    }

    [Fact]
    public void ReduceMotionRemovesHeaderAndRowAtOnce()
    {
        Today("买菜");
        var night = Today("打电话", evening: true);
        var list = Open(V.Today);
        list.C.ReduceMotion = () => true;
        list.C.ToggleStatus([night], cancel: false);
        list.Clock.Advance(1);
        Assert.DoesNotContain("header:evening", list.RowIds);
        var (rows, animated) = Assert.Single(list.Removals);
        Assert.Equal((2, false), (rows.Length, animated));
    }
}
