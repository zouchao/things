using Errand.App.CoreStore;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// 列表界面交给数据源的验收用例，对真实核心运行。
/// 译自 apps/macos/Tests/ErrandCoreStoreTests/CoreTaskStoreAcceptanceTests.swift。
public class CoreTaskStoreAcceptanceTests
{
    private static readonly LocalDay D = new(2026, 12, 18);
    private static readonly When Someday = new When.Someday();

    private static CoreTaskStore MakeStore(LogMode logMode = LogMode.NextDay)
    {
        var store = InMemory(D);
        store.SetLogMode(logMode);
        Assert.Equal(logMode, store.LogMode());
        return store;
    }

    /// 列表里的任务。核心把项目本身也作为一行放进某天等聚合视图（Things 同样如此）；这些用例只比较任务。
    private static IEnumerable<TaskRow> Tasks(CoreTaskStore store, ViewID view)
    {
        var projects = store.Sidebar().Projects.Select(p => p.Id).ToHashSet();
        return store.Query(view).Rows.Where(r => !projects.Contains(r.Id));
    }

    private static IEnumerable<string> Ids(CoreTaskStore store, ViewID view) => Tasks(store, view).Select(r => r.Id);
    private static IEnumerable<string[]> IdsBySection(CoreTaskStore store, ViewID view) =>
        store.Query(view).Sections.Select(s => s.Rows.Select(r => r.Id).ToArray());

    // 创建

    [Fact]
    public void CreateUsesTheListDefaults()
    {
        using var store = MakeStore();
        var p = store.CreateProject("搬家");
        var a = store.Create("收", V.Inbox);
        var t = store.Create("今", V.Today);
        var s = store.Create("某", V.Someday);
        var x = store.Create("项", V.Project(p));

        Assert.Equal([a], Ids(store, V.Inbox));
        Assert.Equal([t], Ids(store, V.Today));
        Assert.Equal([s], Ids(store, V.Someday));
        Assert.Equal([x], Ids(store, V.Project(p)));
        AssertSet([t, x], Ids(store, V.Anytime));
        // 随时按项目分组（F1）：项目由自己的分组标题代表，不是一行。
        Assert.DoesNotContain(p, store.Ids(V.Anytime));
        Assert.Contains(new TaskSectionKind.Container(ContainerKind.Project, p, "搬家"), store.Kinds(V.Anytime));
    }

    [Fact]
    public void CreateAfterASelectedRowInsertsBelowIt()
    {
        using var store = MakeStore();
        var a = store.Create("A", V.Inbox);
        var c = store.Create("C", V.Inbox, after: a);
        var b = store.Create("B", V.Inbox, after: a);
        Assert.Equal([a, b, c], Ids(store, V.Inbox));
    }

    [Fact]
    public void CreateIsRefusedInLogbookAndTrash()
    {
        using var store = MakeStore();
        AssertFails("invalid_argument", () => store.Create("x", V.Logbook));
        AssertFails("invalid_argument", () => store.Create("x", V.Trash));
        AssertFails("unchanged", () => store.Create("", V.Inbox)); // 空白新建不入库（UX01）
    }

    // 排期（T04）

    [Fact]
    public void SettingWhenMovesTheTaskBetweenViewsImmediately()
    {
        using var store = MakeStore();
        var id = store.Create("A", V.Inbox);
        store.SetWhen([id], On(D.AddingDays(3)));
        Assert.Equal([id], Ids(store, V.Upcoming));
        Assert.Empty(Ids(store, V.Inbox));

        store.SetWhen([id], On(D, evening: true));
        Assert.Equal([Plain, new TaskSectionKind.Evening()], store.Kinds(V.Today));
        Assert.Equal([[], [id]], IdsBySection(store, V.Today));
    }

    /// J3（Things）：收件箱里的任务设了截止日仍在收件箱，未到期时也在计划里。
    [Fact]
    public void DeadlineOnAnInboxTaskKeepsItInTheInbox()
    {
        using var store = MakeStore();
        var id = store.Create("A", V.Inbox);
        store.SetDeadline([id], D.AddingDays(6));
        Assert.Equal(new When.Inbox(), store.Task(id).When);
        Assert.Equal([id], Ids(store, V.Inbox));
        Assert.Empty(Ids(store, V.Anytime));
        Assert.Equal([id], Ids(store, V.Upcoming));
        Assert.Equal(D.AddingDays(6), Tasks(store, V.Inbox).First().Deadline);
    }

    [Fact]
    public void CrossingMidnightMovesDatedTaskIntoTodayAndNotifies()
    {
        using var store = MakeStore();
        var id = store.Create("A", V.Inbox);
        store.SetWhen([id], On(D.AddingDays(1)));
        var changes = store.Changes();
        store.Advance(D.AddingDays(1));
        Assert.Equal([id], Ids(store, V.Today));
        Assert.Contains(V.Today, changes[^1].Views);
    }

    // 计划视图（T06）

    [Fact]
    public void UpcomingShowsOnlyDaysAndMonthsThatHaveTasks()
    {
        using var store = MakeStore();
        Assert.Empty(store.Kinds(V.Upcoming)); // 没有空的日子和月份（Things、G2）
        foreach (var day in new[] { D.AddingDays(2), D.AddingDays(7), new LocalDay(2027, 4, 2) })
            store.SetWhen([store.Create("t", V.Anytime)], On(day));
        // 七天内逐日，之后按月
        Assert.Equal(
            [new TaskSectionKind.Day(D.AddingDays(2)), new TaskSectionKind.Day(D.AddingDays(7)), new TaskSectionKind.Month(new LocalDay(2027, 4, 1))],
            store.Kinds(V.Upcoming));
    }

    [Fact]
    public void DroppingIntoAnUpcomingGroupReschedulesAllSelectedTasks()
    {
        using var store = MakeStore();
        var a = store.Create("A", V.Anytime);
        var b = store.Create("B", V.Anytime);
        store.SetDeadline([b], D.AddingDays(20));
        var before = store.Revision;
        store.Move([a, b], V.Upcoming, new TaskSectionKind.Day(D.AddingDays(2)), null, null);
        Assert.Equal(before + 1, store.Revision); // 多行拖放是一个命令
        Assert.Equal(On(D.AddingDays(2)), store.Task(a).When);
        Assert.Equal(D.AddingDays(20), store.Task(b).Deadline); // 截止日不跟着走

        store.Move([a], V.Upcoming, new TaskSectionKind.Month(new LocalDay(2027, 1, 1)), null, null);
        Assert.Equal(On(new LocalDay(2027, 1, 1)), store.Task(a).When);
        AssertFails("invalid_argument", () => store.Move([a], V.Upcoming, Plain, null, null));
    }

    // 排序（T08）

    [Fact]
    public void TodayOrderAndProjectOrderAreIndependent()
    {
        using var store = MakeStore();
        var p = store.CreateProject("P");
        var a = store.Create("A", V.Project(p));
        var b = store.Create("B", V.Project(p), after: a);
        var c = store.Create("C", V.Project(p), after: b);
        store.SetWhen([a, b, c], On(D));

        store.Move([c], V.Today, Plain, after: null, before: a);
        Assert.Equal([c, a, b], Ids(store, V.Today));
        Assert.Equal([a, b, c], Ids(store, V.Project(p)));

        store.Move([a], V.Project(p), Plain, after: c, before: null);
        Assert.Equal([b, c, a], Ids(store, V.Project(p)));
        Assert.Equal([c, a, b], Ids(store, V.Today));
    }

    [Fact]
    public void MoveWithOnlyABeforeNeighbourGoesToTheTop()
    {
        using var store = MakeStore();
        var a = store.Create("A", V.Inbox);
        var b = store.Create("B", V.Inbox, after: a);
        var c = store.Create("C", V.Inbox, after: b);
        store.Move([c, b], V.Inbox, Plain, after: null, before: a);
        Assert.Equal([b, c, a], Ids(store, V.Inbox)); // 被移动的行保持列表里的顺序
    }

    [Fact]
    public void DroppingIntoTheEveningGroupSetsEveningInOneCommand()
    {
        using var store = MakeStore();
        var a = store.Create("A", V.Today);
        var b = store.Create("B", V.Today, after: a);
        var before = store.Revision;
        store.Move([a], V.Today, new TaskSectionKind.Evening(), null, null);
        Assert.Equal(On(D, evening: true), store.Task(a).When);
        Assert.Equal([[b], [a]], IdsBySection(store, V.Today));
        Assert.Equal(before + 1, store.Revision);
        store.Move([a], V.Today, Plain, after: null, before: b);
        Assert.Equal([[a, b]], IdsBySection(store, V.Today));
    }

    /// K4：分组的今天里给两个邻居，组内相邻的在整体顺序里不一定相邻。Mac 上由列表拖放的测试覆盖。
    [Fact]
    public void ReorderingAGroupedTodayUsesOneNeighbour()
    {
        using var store = MakeStore();
        var p = store.CreateProject("P");
        var a = store.Create("a", V.Project(p));
        var b = store.Create("b", V.Project(p));
        var c = store.Create("c", V.Project(p));
        var loose = store.Create("loose", V.Today);
        store.SetWhen([a, b, c], On(D));
        store.Move([loose], V.Today, Plain, after: a, before: b); // 整体顺序：a loose b c
        store.SetGroupToday(true);
        var group = new TaskSectionKind.Container(ContainerKind.Project, p, "P");
        store.Move([c], V.Today, group, after: a, before: b);
        Assert.Equal([[loose], [a, c, b]], IdsBySection(store, V.Today));
        store.Move([c], V.Today, group, after: b, before: null);
        Assert.Equal([[loose], [a, b, c]], IdsBySection(store, V.Today));
        var evening = new TaskSectionKind.EveningGroup(ContainerKind.Project, p, "P");
        store.Move([a], V.Today, evening, null, null);
        Assert.Equal(On(D, evening: true), store.Task(a).When);
        // 今晚也一样。
        store.SetWhen([a, loose, b, c], On(D, evening: true));
        store.Move([loose], V.Today, new TaskSectionKind.Evening(), after: a, before: b);
        store.Move([c], V.Today, evening, after: a, before: b);
        Assert.Equal([a, c, b], store.Query(V.Today).Sections.Single(s => s.Kind == evening).Rows.Select(r => r.Id));
    }

    /// F1：随时、某天里从别的组拖进来就移到那个领域或项目。Mac 上由列表拖放的测试覆盖。
    [Fact]
    public void DroppingIntoAGroupInAnytimeOrSomedayMovesTheTaskThere()
    {
        foreach (var view in new[] { V.Anytime, V.Someday })
        {
            using var store = MakeStore();
            var area = store.CreateArea("工作");
            var first = store.Create("1", V.Area(area));
            var second = store.Create("2", V.Area(area));
            var loose = store.Create("x", view);
            if (view == V.Someday) store.SetWhen([first, second], Someday);
            store.Move([loose], view, new TaskSectionKind.Container(ContainerKind.Area, area, "工作"), after: first, before: second);
            Assert.Equal(new Container.Area(area), store.Task(loose).Container);
            Assert.Equal([first, loose, second], Ids(store, view));
            store.Move([loose], view, Plain, null, null);
            Assert.Equal(new Container.None(), store.Task(loose).Container);
        }
    }

    [Fact]
    public void MovingWithinAReadOnlyListIsRefused()
    {
        using var store = MakeStore();
        var a = store.Create("A", V.Inbox);
        store.SetStatus([a], ItemStatus.Completed);
        store.ArchiveCompleted();
        AssertFails("invalid_argument", () => store.Move([a], V.Logbook, Plain, null, null));
    }

    // 移动到列表（T08 拖到侧边栏、T26b）

    [Fact]
    public void MovingAnInboxTaskIntoAProjectMakesItAnytime()
    {
        using var store = MakeStore();
        var p = store.CreateProject("P");
        var a = store.Create("A", V.Inbox);
        store.Move([a], new MoveDestination.Project(p));
        Assert.Equal(new When.Anytime(), store.Task(a).When);
        Assert.Equal([a], Ids(store, V.Project(p)));
        Assert.Empty(Ids(store, V.Inbox));
    }

    [Fact]
    public void MovingToInboxClearsContainerAndSchedule()
    {
        using var store = MakeStore();
        var p = store.CreateProject("P");
        var a = store.Create("A", V.Project(p));
        store.SetWhen([a], On(D, evening: true));
        store.Move([a], new MoveDestination.Inbox());
        Assert.Equal(new When.Inbox(), store.Task(a).When);
        Assert.Equal(new Container.None(), store.Task(a).Container);
        store.Move([a], new MoveDestination.Someday());
        Assert.Equal(Someday, store.Task(a).When);
        store.Move([a], new MoveDestination.Anytime());
        Assert.Equal(new When.Anytime(), store.Task(a).When);
    }

    [Fact]
    public void MovingToTodayKeepsTheContainer()
    {
        using var store = MakeStore();
        var area = store.CreateArea("工作");
        var a = store.Create("A", V.Area(area));
        store.Move([a], new MoveDestination.Today());
        Assert.Equal([a], Ids(store, V.Today));
        Assert.Equal([a], Ids(store, V.Area(area)));
    }

    [Fact]
    public void MovingToTrashOnlyShowsInTrash()
    {
        using var store = MakeStore();
        var a = store.Create("A", V.Today);
        store.Move([a], new MoveDestination.Trash());
        Assert.Equal([a], Ids(store, V.Trash));
        Assert.Empty(Ids(store, V.Today));
        Assert.Empty(Ids(store, V.Anytime));
    }

    [Fact]
    public void MoveToUnknownProjectFailsWithoutChangingAnything()
    {
        using var store = MakeStore();
        var a = store.Create("A", V.Inbox);
        var before = store.Revision;
        AssertFails("not_found", () => store.Move([a], new MoveDestination.Project("nope")));
        Assert.Equal([a], Ids(store, V.Inbox));
        Assert.Equal(before, store.Revision);
    }

    [Fact]
    public void ABatchWithOneUnknownIDChangesNothing()
    {
        using var store = MakeStore();
        var a = store.Create("A", V.Inbox);
        AssertFails("not_found", () => store.SetStatus([a, "ghost"], ItemStatus.Completed));
        Assert.Equal(ItemStatus.Open, store.Task(a).Status);
    }

    // 完成与日志（§2.3）

    [Fact]
    public void NextDayModeKeepsCompletedTaskStruckThroughUntilTomorrow()
    {
        using var store = MakeStore();
        var a = store.Create("A", V.Today);
        store.SetStatus([a], ItemStatus.Completed);
        Assert.Equal([ItemStatus.Completed], store.Query(V.Today).Rows.Select(r => r.Status));
        Assert.Equal(0, store.Sidebar().Counts[V.Today]); // 数字立刻减
        store.Advance(D.AddingDays(1));
        Assert.Empty(Ids(store, V.Today));
        Assert.Equal([a], Ids(store, V.Logbook));
        Assert.True(store.Task(a).IsLogged);
    }

    [Fact]
    public void ImmediateModeLogsOnClose()
    {
        using var store = MakeStore(LogMode.Immediate);
        var a = store.Create("A", V.Today);
        store.SetStatus([a], ItemStatus.Canceled);
        Assert.Empty(Ids(store, V.Today));
        Assert.Equal([new TaskSectionKind.ClosedOn(D)], store.Kinds(V.Logbook));
        store.Advance(D.AddingDays(2));
        Assert.Equal([new TaskSectionKind.Month(D.FirstOfMonth)], store.Kinds(V.Logbook));
    }

    [Fact]
    public void ArchiveCompletedTwiceHasNoSideEffect()
    {
        using var store = MakeStore(LogMode.Manual);
        var a = store.Create("A", V.Today);
        store.SetStatus([a], ItemStatus.Completed);
        store.ArchiveCompleted();
        store.ArchiveCompleted();
        Assert.Equal([a], Ids(store, V.Logbook));
    }

    [Fact]
    public void ReopenRestoresTheActiveLists()
    {
        using var store = MakeStore(LogMode.Immediate);
        var a = store.Create("A", V.Today);
        store.SetStatus([a], ItemStatus.Completed);
        store.SetStatus([a], ItemStatus.Open);
        Assert.Equal([a], Ids(store, V.Today));
        Assert.Empty(Ids(store, V.Logbook));
    }

    // 编辑

    [Fact]
    public void EditChangesOnlyTheGivenTaskAndFieldsAndIsOneCommand()
    {
        using var store = MakeStore();
        var a = store.Create("A", "n", V.Inbox, null);
        var b = store.Create("B", V.Inbox, after: a);
        var changes = store.Changes();
        store.Edit(a, "A2", null);
        Assert.Equal(("A2", "n"), (store.Task(a).Title, store.Task(a).Notes));
        Assert.Equal("B", store.Task(b).Title);
        Assert.Equal([a], Assert.Single(changes).Ids);
        store.Edit(a, null, "备注");
        Assert.Equal(("A2", "备注"), (store.Task(a).Title, store.Task(a).Notes));
    }

    // 侧边栏（T02）

    [Fact]
    public void SidebarCountsOpenTasksAndHidesDormantProjects()
    {
        using var store = MakeStore();
        var area = store.CreateArea("工作");
        var p = store.CreateProject("P", area);
        var dormant = store.CreateProject("以后", when: Someday);
        store.Create("1", V.Inbox);
        store.Create("2", V.Today);
        store.Create("3", V.Project(p));
        store.SetStatus([store.Create("4", V.Project(p))], ItemStatus.Completed);

        var sidebar = store.Sidebar();
        Assert.Equal(1, sidebar.Counts[V.Inbox]);
        Assert.Equal(1, sidebar.Counts[V.Today]);
        Assert.Equal([new ProjectSummary(p, "P", area, OpenCount: 1, DoneCount: 1)], sidebar.Projects);
        Assert.Equal([new ProjectSummary(dormant, "以后", null, 0, 0, IsSomeday: true)], sidebar.LaterProjects);
        Assert.Equal([new AreaSummary(area, "工作")], sidebar.Areas);
    }

    [Fact]
    public void RowsInAggregateViewsCarryTheirProjectNameAndTodayStar()
    {
        using var store = MakeStore();
        var p = store.CreateProject("搬家");
        var a = store.Create("A", V.Project(p));
        store.SetWhen([a], On(D));
        var row = Tasks(store, V.Anytime).First();
        Assert.Equal("搬家", row.ContainerTitle);
        Assert.True(row.IsInToday);
    }

    // 订阅

    [Fact]
    public void ChangeNamesTheViewsBeforeAndAfter()
    {
        using var store = MakeStore();
        var p = store.CreateProject("P");
        var a = store.Create("A", V.Inbox);
        List<StoreChange> changes = [];
        var token = store.Subscribe(changes.Add);
        store.Move([a], new MoveDestination.Project(p));
        Assert.Equal([a], Assert.Single(changes).Ids);
        Assert.Superset(new HashSet<ViewID> { V.Inbox, V.Anytime, V.Project(p) }, changes[0].Views.ToHashSet());
        Assert.True(store.Unsubscribe(token));
        Assert.False(store.Unsubscribe(token));
        store.Edit(a, "x", null);
        Assert.Single(changes);
    }

    [Fact]
    public void FailedCommandDoesNotNotify()
    {
        using var store = MakeStore();
        var changes = store.Changes();
        AssertFails("not_found", () => store.Edit("ghost", "x", null));
        Assert.Empty(changes);
    }

    /// N26 显示简介：每个时间在它该在的位置。Mac 上由简介窗口的测试覆盖。
    [Fact]
    public void ItemInfoFillsEachTimeAsItHappens()
    {
        using var store = MakeStore(LogMode.Manual);
        var a = store.Create("A", V.Today);
        (bool Closed, bool Logged, bool Trashed) Times()
        {
            var info = store.ItemInfo(a);
            Assert.InRange(info.UpdatedAt, info.CreatedAt, DateTimeOffset.UtcNow);
            return (info.ClosedAt is not null, info.LoggedAt is not null, info.TrashedAt is not null);
        }
        Assert.Equal((false, false, false), Times());
        store.SetStatus([a], ItemStatus.Completed);
        Assert.Equal((true, false, false), Times());
        store.ArchiveCompleted();
        Assert.Equal((true, true, false), Times());
        a = store.Create("B", V.Today);
        store.Delete([a]);
        Assert.Equal((false, false, true), Times());
    }

    /// 记录用的包装：成功的修改才记。
    [Fact]
    public void TheRecordingStoreKeepsOnlySuccessfulEdits()
    {
        using var store = Recording(D);
        var a = store.Create("A", V.Inbox);
        store.Edit(a, "B", null);
        Assert.Throws<StoreError>(() => store.Edit("ghost", "x", null));
        Assert.Equal([new RecordingTaskStore.EditRecord(a, "B", null)], store.Edits);
        Assert.Equal(2UL, store.CommandCount);
        // 别的原样交给真实核心，参数不能错位。
        var first = store.AddChecklist(a, ["一", "二"], null)!;
        var second = store.Checklist(a)[1].Id;
        store.MoveChecklist(first, after: second, before: null);
        Assert.Equal(["二", "一"], store.Checklist(a).Select(i => i.Title));
    }
}
