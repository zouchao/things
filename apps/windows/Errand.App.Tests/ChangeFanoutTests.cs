using Errand.App.CoreStore;
using Errand.App.Store;
using Errand.Core;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// N59：变更通知带哪些视图。期望值由类型化之前的那套算法给出（字符串键 → ViewID，加两条扇出规则），
/// 逐条对照投递出来的 `StoreChange.Views`。
/// 译自 apps/macos/Tests/ErrandCoreStoreTests/ChangeFanoutTests.swift。
public class ChangeFanoutTests
{
    private static readonly LocalDay D = new(2026, 12, 18);

    /// 收集核心的原始通知。
    private sealed class RawRecorder : ChangeListener
    {
        public List<FfiChange> Changes { get; } = [];
        public void OnChange(FfiChange change) => Changes.Add(change);
    }

    private static HashSet<ViewID> LegacyViews(IEnumerable<string> keys)
    {
        var views = keys.Select(ViewID.Parse).OfType<ViewID>().ToHashSet();
        if (views.Contains(V.Upcoming)) views.UnionWith([V.Repeating, V.Tomorrow]);
        if (views.Any(v => v is ViewID.Project or ViewID.Area)) views.Add(V.AllProjects);
        return views;
    }

    // 拼写独立写一遍，不复用适配器，映射错了才对得出来。
    private static string Key(FfiView view) => view.ToString().ToLowerInvariant();

    private static string Key(FfiListKey key) => key switch
    {
        FfiListKey.Area(var id) => $"area:{id}",
        FfiListKey.Project(var id) => $"project:{id}",
        FfiListKey.Heading(var id) => $"heading:{id}",
        _ => "?",
    };

    private static string Key(FfiDerivedView view) => view switch
    {
        FfiDerivedView.Repeating => "repeating",
        FfiDerivedView.Tomorrow => "tomorrow",
        _ => "all_projects",
    };

    /// 每条通知：投递的视图与旧算法相同，且 derived 正是旧算法多出来的那几个。
    private static void AssertSameAsLegacy(List<FfiChange> raw, List<StoreChange> delivered)
    {
        Assert.Equal(raw.Count, delivered.Count);
        foreach (var (change, store) in raw.Zip(delivered))
        {
            string[] keys = [.. change.Views.Select(Key), .. change.Lists.Select(Key)];
            var legacy = LegacyViews(keys);
            AssertSet(legacy, store.Views);
            AssertSet(change.Ids, store.Ids);
            Assert.Equal(change.Revision, store.Revision);
            AssertSet(legacy.Except(keys.Select(k => ViewID.Parse(k)!)), change.Derived.Select(d => ViewID.Parse(Key(d))!));
        }
    }

    private static (List<FfiChange> Raw, List<StoreChange> Delivered) Record(CoreTaskStore store, Action body)
    {
        var raw = new RawRecorder();
        store.CoreForTesting.Subscribe(raw);
        var delivered = store.Changes();
        body();
        AssertSameAsLegacy(raw.Changes, delivered);
        return (raw.Changes, delivered);
    }

    [Fact]
    public void InboxOnlyChangeFansOutNothing()
    {
        using var store = InMemory(D);
        var (raw, delivered) = Record(store, () => store.SetStatus([store.Create("A", V.Inbox)], ItemStatus.Completed));
        Assert.Equal(2, raw.Count);
        Assert.All(raw, c => Assert.Empty(c.Derived));
        Assert.Equal([V.Inbox], delivered[^1].Views);
    }

    [Fact]
    public void UpcomingChangeStillReachesRepeatingAndTomorrow()
    {
        using var store = InMemory(D);
        var a = store.Create("A", V.Anytime);
        var (raw, delivered) = Record(store, () => store.SetWhen([a], On(D.AddingDays(5))));
        Assert.Equal([FfiDerivedView.Repeating, FfiDerivedView.Tomorrow], raw[^1].Derived);
        Assert.Contains(V.Repeating, delivered[^1].Views);
        Assert.Contains(V.Tomorrow, delivered[^1].Views);
    }

    [Fact]
    public void ProjectChangeStillReachesAllProjects()
    {
        using var store = InMemory(D);
        var (raw, delivered) = Record(store, () =>
        {
            var p = store.CreateProject("P");
            store.Move([store.Create("A", V.Inbox)], new MoveDestination.Project(p));
        });
        // 建项目、把任务移进项目：都带项目列表；中间那条收件箱新建不带容器，所以不扇出。
        Assert.Equal([[FfiDerivedView.AllProjects], [], [FfiDerivedView.AllProjects]], raw.Select(c => c.Derived));
        Assert.Contains(V.AllProjects, delivered[0].Views);
        Assert.Contains(V.AllProjects, delivered[2].Views);
    }

    [Fact]
    public void AreaChangeStillReachesAllProjects()
    {
        using var store = InMemory(D);
        var (raw, delivered) = Record(store, () =>
        {
            var a = store.CreateArea("生活");
            store.CreateProject("P", a);
            store.RenameArea(a, "生活杂事");
        });
        Assert.Equal(3, raw.Count);
        Assert.All(delivered, c => Assert.Contains(V.AllProjects, c.Views));
    }

    /// 分组标题长在项目页里：改它一定连项目一起通知，所以 allProjects 是项目带出来的。
    [Fact]
    public void HeadingChangeRidesWithItsProject()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("P");
        var h = store.CreateHeading("第一步", p);
        var (raw, _) = Record(store, () => store.RenameHeading(h, "第二步"));
        Assert.Equal([new FfiListKey.Project(p), new FfiListKey.Heading(h)], raw[^1].Lists);
        Assert.Equal([FfiDerivedView.AllProjects], raw[^1].Derived);
    }

    [Fact]
    public void RestoreStillReloadsEverySystemViewPlusRepeatingAndTomorrow()
    {
        using var temp = new TempLibrary();
        using var store = temp.Open(D);
        store.Create("留着", V.Inbox);
        var snapshot = store.Notify(SystemEvent.Launch).Snapshot!;
        store.Create("之后", V.Inbox);
        var (raw, delivered) = Record(store, () => store.Restore(snapshot));
        Assert.Equal(ViewID.System.Select(v => v.ToString()), raw[^1].Views.Select(Key));
        Assert.Equal([FfiDerivedView.Repeating, FfiDerivedView.Tomorrow], raw[^1].Derived);
        AssertSet([.. ViewID.System, V.Repeating, V.Tomorrow], delivered[^1].Views);
    }

    [Fact]
    public void CrossingMidnightStillReachesRepeatingAndTomorrow()
    {
        using var store = InMemory(D);
        store.Create("A", V.Upcoming);
        var (raw, delivered) = Record(store, () => store.Advance(D.AddingDays(1)));
        Assert.Equal([FfiDerivedView.Repeating, FfiDerivedView.Tomorrow], raw[^1].Derived);
        Assert.Contains(V.Today, delivered[^1].Views);
    }

    [Fact]
    public void UndoAndRedoKeepTheSameFanout()
    {
        using var store = InMemory(D);
        var a = store.Create("A", V.Anytime);
        var (raw, _) = Record(store, () =>
        {
            store.SetWhen([a], On(D.AddingDays(5)));
            store.Undo();
            store.Redo();
        });
        Assert.Equal(3, raw.Count);
        Assert.All(raw, c => Assert.Equal([FfiDerivedView.Repeating, FfiDerivedView.Tomorrow], c.Derived));
    }
}
