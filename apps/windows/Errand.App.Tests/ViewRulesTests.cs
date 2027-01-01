using Errand.App.CoreStore;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// requirements.md §2.2 视图决策表，一行一个测试。D = 2026-12-18。规则只在核心里（errand-core 的 views.rs），
/// 这里断言经绑定返回的结果，保证界面看到的与表一致。
/// 译自 apps/macos/Tests/ErrandCoreStoreTests/ViewRulesTests.swift。
public sealed class ViewRulesTests : IDisposable
{
    private enum In { None, Project, DormantProject, Area }

    private static readonly LocalDay D = new(2026, 12, 18);
    private static readonly When Anytime = new When.Anytime(), Someday = new When.Someday();
    private readonly CoreTaskStore store = InMemory(D);

    public void Dispose() => store.Dispose();

    /// 造一个任务，返回它出现在哪些系统视图和容器列表里。
    private HashSet<ViewID> Views(When when, LocalDay? deadline = null, In container = In.None)
    {
        var view = container switch
        {
            In.None => V.Anytime,
            In.Project => V.Project(store.CreateProject("P")),
            In.DormantProject => V.Project(store.CreateProject("P", when: Someday)),
            _ => V.Area(store.CreateArea("A")),
        };
        var id = store.Create("t", view);
        if (when is When.Inbox) store.Move([id], new MoveDestination.Inbox());
        else if (when != Anytime) store.SetWhen([id], when);
        if (deadline is { } day) store.SetDeadline([id], day);
        return Membership(id, view);
    }

    /// 系统视图、侧边栏里的列表，再加上 `also`（休眠项目不在侧边栏里）。
    private HashSet<ViewID> Membership(string id, ViewID? also = null)
    {
        var sidebar = store.Sidebar();
        IEnumerable<ViewID> lists =
            [.. ViewID.System, .. sidebar.Projects.Select(p => V.Project(p.Id)), .. sidebar.Areas.Select(a => V.Area(a.Id)), also ?? V.Inbox];
        return [.. lists.Distinct().Where(view => store.Ids(view).Contains(id))];
    }

    private static IEnumerable<ViewID> System(IEnumerable<ViewID> views) => views.Intersect(ViewID.System);

    [Fact]
    public void UnfiledWithoutDeadlineIsInbox() => AssertSet([V.Inbox], Views(new When.Inbox()));

    [Fact]
    public void AnytimeWithoutDeadlineIsAnytimeOnly() => AssertSet([V.Anytime], Views(Anytime));

    [Fact]
    public void AnytimeWithFutureDeadlineIsAnytimeAndUpcomingUnderTheDeadline()
    {
        var due = D.AddingDays(7);
        AssertSet([V.Anytime, V.Upcoming], Views(Anytime, due));
        Assert.Equal(new TaskSectionKind.Day(due), store.Query(V.Upcoming).Sections.First(s => s.Rows.Count > 0).Kind);
    }

    [Fact]
    public void StartedTodayOrEarlierIsTodayAndAnytime()
    {
        AssertSet([V.Today, V.Anytime], Views(On(D)));
        AssertSet([V.Today, V.Anytime], Views(On(D.AddingDays(-3)), D.AddingDays(9)));
    }

    [Fact]
    public void FutureStartIsUpcomingOnlyGroupedByStart()
    {
        var start = D.AddingDays(3);
        AssertSet([V.Upcoming], Views(On(start)));
        AssertSet([V.Upcoming], Views(On(start), D.AddingDays(5)));
        // 开始日优先于截止日
        Assert.Equal([new TaskSectionKind.Day(start)], store.Query(V.Upcoming).Sections.Where(s => s.Rows.Count > 0).Select(s => s.Kind));
    }

    [Fact]
    public void AnytimeDueTodayOrOverdueIsTodayAndAnytime()
    {
        AssertSet([V.Today, V.Anytime], Views(Anytime, D));
        AssertSet([V.Today, V.Anytime], Views(Anytime, D.AddingDays(-1)));
    }

    [Fact]
    public void SomedayStaysOutOfUpcomingAndAnytime()
    {
        AssertSet([V.Someday], Views(Someday));
        AssertSet([V.Someday], Views(Someday, D.AddingDays(4)));
    }

    [Fact]
    public void DueDeadlineOverridesFutureOrSomedayStartButOnlyInToday()
    {
        AssertSet([V.Today], Views(On(D.AddingDays(4)), D));
        AssertSet([V.Today], Views(Someday, D.AddingDays(-2)));
    }

    [Fact]
    public void ContainerViewIsAddedToTheDerivedViews()
    {
        var inProject = Views(Anytime, container: In.Project);
        AssertSet([V.Anytime], System(inProject));
        Assert.Equal(2, inProject.Count);
        var inArea = Views(Someday, container: In.Area);
        AssertSet([V.Someday], System(inArea));
        Assert.Equal(2, inArea.Count);
    }

    [Fact]
    public void UnscheduledChildOfDormantProjectFollowsIt()
    {
        Assert.Empty(System(Views(Anytime, container: In.DormantProject)));
        // 子项自己到期或开始日已到，仍然进今天
        AssertSet([V.Today], System(Views(Anytime, D, In.DormantProject)));
        AssertSet([V.Today, V.Anytime], System(Views(On(D), container: In.DormantProject)));
    }

    [Fact]
    public void TrashAndLogbookWinOverEverything()
    {
        store.SetLogMode(LogMode.Immediate);
        var a = store.Create("a", V.Today);
        store.SetStatus([a], ItemStatus.Completed);
        AssertSet([V.Logbook], Membership(a));
        store.Delete([a]);
        AssertSet([V.Trash], Membership(a));
    }

    [Fact]
    public void ClosedButNotLoggedIsFrozenOnItsClosedDay()
    {
        // 今天完成，次日模式下还没归档：仍是今天的成员，划线显示
        var a = store.Create("a", V.Today);
        Assert.False(store.HasUnlogged());
        store.SetStatus([a], ItemStatus.Completed);
        Assert.True(store.HasUnlogged());
        AssertSet([V.Today, V.Anytime], Membership(a));
        // 完成时还在计划里的项，不因日期推进进入今天
        var future = store.Create("f", V.Anytime);
        store.SetWhen([future], On(D.AddingDays(2)));
        store.SetLogMode(LogMode.Manual);
        store.SetStatus([future], ItemStatus.Completed);
        store.Advance(D.AddingDays(5));
        AssertSet([V.Upcoming], Membership(future));
    }

    [Fact]
    public void ClosedProjectNoLongerContributesActiveChildren()
    {
        var p = store.CreateProject("P");
        var a = store.Create("a", V.Project(p));
        store.SetStatus([p], ItemStatus.Completed);
        Assert.Empty(System(Membership(a)));
    }

    [Fact]
    public void EveningOnlyGroupsOnItsPlannedDay()
    {
        var a = store.Create("a", V.Today);
        store.SetWhen([a], On(D, evening: true));
        Assert.Equal([Plain, new TaskSectionKind.Evening()], store.Kinds(V.Today));
        Assert.True(store.Task(a).IsEveningToday);
        store.Advance(D.AddingDays(1));
        Assert.Equal([Plain], store.Kinds(V.Today)); // 昨天的今晚回到今天的普通组
        Assert.False(store.Task(a).IsEveningToday);
        Assert.Equal([a], store.Ids(V.Today));
    }
}
