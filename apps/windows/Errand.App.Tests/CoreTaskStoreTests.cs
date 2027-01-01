using System.Runtime.CompilerServices;
using Errand.App.CoreStore;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// ITaskStore 契约以外的入口：撤销、垃圾箱恢复、日期冲突、DayClock、快照与恢复、回调线程。
/// 译自 apps/macos/Tests/ErrandCoreStoreTests/CoreTaskStoreTests.swift。
public class CoreTaskStoreTests
{
    private static readonly LocalDay D = new(2026, 12, 18);

    [Fact]
    public void UndoAndRedoRevertTheLastCommandAndReportTheirLabels()
    {
        using var store = InMemory(D);
        AssertFails("nothing_to_undo", store.Undo);
        var a = store.Create("A", V.Inbox);
        store.SetStatus([a], ItemStatus.Completed);
        Assert.Equal("todo.complete", store.History.UndoCommandId);
        store.Undo();
        Assert.Equal(ItemStatus.Open, store.Task(a).Status);
        Assert.Equal("todo.complete", store.History.RedoCommandId);
        store.Redo();
        Assert.Equal(ItemStatus.Completed, store.Task(a).Status);
    }

    [Fact]
    public void RestoreFromTrashAsksForANewHomeWhenTheProjectIsGone()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("旧");
        var a = store.Create("A", V.Project(p));
        store.Delete([a]);
        store.Delete([p]);
        AssertFails("restore_target_missing", () => store.Restore([a], null));
        store.Restore([a], new RestoreTarget.NoList());
        Assert.Equal([a], store.Ids(V.Anytime));
    }

    [Fact]
    public void StartAfterDeadlineIsFlaggedForTheUIButBothValuesAreKept()
    {
        using var store = InMemory(D);
        var a = store.Create("A", V.Anytime);
        store.SetDeadline([a], D.AddingDays(2));
        Assert.Null(store.Task(a).DateConflict);
        store.SetWhen([a], On(D.AddingDays(5)));
        var row = store.Task(a);
        Assert.Equal(new DateConflict(D.AddingDays(5), D.AddingDays(2)), row.DateConflict);
        Assert.Equal(D.AddingDays(2), row.Deadline);
        // 同一天不算冲突；清掉截止日也不算。
        store.SetWhen([a], On(D.AddingDays(2)));
        Assert.Null(store.Task(a).DateConflict);
        store.SetDeadline([a], null);
        Assert.Null(store.Task(a).Deadline);
    }

    [Fact]
    public void DayClockTickMovesTodayAndNotifiesOnTheMainThread()
    {
        using var store = InMemory(D);
        var a = store.Create("A", V.Upcoming);
        var changes = store.Changes();
        store.Advance(D.AddingDays(1));
        Assert.Equal(D.AddingDays(1), store.Today);
        Assert.Equal([a], store.Ids(V.Today));
        Assert.Contains(V.Today, changes[^1].Views);
    }

    [Fact]
    public async Task ChangeFromAnotherThreadIsDeliveredOnMain()
    {
        // 真的界面线程：自己的 SynchronizationContext，打开库时不传主线程。
        await Task.Run(() => MainLoop.Run(async () =>
        {
            var main = Environment.CurrentManagedThreadId;
            using var store = CoreTaskStore.InMemory(D);
            var delivered = new TaskCompletionSource<(int Thread, StoreChange Change)>();
            store.Subscribe(change => delivered.SetResult((Environment.CurrentManagedThreadId, change)));
            var core = store.CoreForTesting;
            var worker = await Task.Run(() =>
            {
                core.CreateTodo("from a worker");
                return Environment.CurrentManagedThreadId;
            });
            Assert.NotEqual(main, worker);
            var (thread, change) = await delivered.Task;
            Assert.Equal(main, thread);
            Assert.Equal([V.Inbox], change.Views);
        }));
    }

    [Fact]
    public void ListsInAChangeAreProjectAndAreaViews()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("P");
        var a = store.Create("A", V.Inbox);
        var changes = store.Changes();
        store.Move([a], new MoveDestination.Project(p));
        Assert.Superset(new HashSet<ViewID> { V.Inbox, V.Anytime, V.Project(p) }, changes[0].Views.ToHashSet());
    }

    [Fact]
    public void DiskLibrarySnapshotsRestoresAndSurvivesReopening()
    {
        using var temp = new TempLibrary();
        using (var store = temp.Open(D))
        {
            var kept = store.Create("留着", V.Inbox);
            var snapshot = store.Notify(SystemEvent.Launch).Snapshot!;
            Assert.Equal(SnapshotKind.Daily, snapshot.Kind);
            Assert.Equal(D, snapshot.LocalDay);
            Assert.InRange(snapshot.CreatedAt, DateTimeOffset.UtcNow.AddMinutes(-5), DateTimeOffset.UtcNow.AddMinutes(5));
            store.Create("之后", V.Inbox);

            var changes = store.Changes();
            store.Restore(snapshot);
            Assert.Equal([kept], store.Ids(V.Inbox));
            // 「重复」（I4）和「明天」（N34）跟着计划视图重查。
            AssertSet([.. ViewID.System, V.Repeating, V.Tomorrow], changes[^1].Views);
            Assert.Equal([SnapshotKind.PreRestore, SnapshotKind.Daily], store.Snapshots().Select(s => s.Kind)); // 新的在前
            Assert.False(store.History.CanUndo);
        }
        using var reopened = temp.Open(D);
        Assert.Equal(["留着"], reopened.Titles(V.Inbox));
    }

    /// N10：正式版之前的旧库（迁移记录对不上）移到旁边，原位置是新库；`SetAsideLibrary` 报告新路径。
    [Fact]
    public void IncompatibleLibraryIsSetAsideAndAFreshOneOpens()
    {
        using var temp = new TempLibrary();
        SystemSqlite.Execute(temp.Library, """
            CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at INTEGER NOT NULL);
            INSERT INTO schema_migrations VALUES (1, 'a3_baseline', 0), (2, 'full_data_model', 0);
            CREATE TABLE items (id TEXT PRIMARY KEY, title TEXT NOT NULL);
            INSERT INTO items VALUES ('old', '旧任务');
            """);
        using (var store = temp.Open(D))
        {
            var aside = store.SetAsideLibrary!;
            Assert.StartsWith("errand.incompatible-", Path.GetFileName(aside));
            Assert.True(File.Exists(aside));
            Assert.Empty(store.Query(V.Inbox).Rows);
            store.Create("新库", V.Inbox);
        }
        using var again = temp.Open(D);
        Assert.Null(again.SetAsideLibrary);
    }

    // 以下 Mac 上没有同名测试，由 ErrandAppTests 顺带覆盖，或者是 C# 才有的问题。

    [Fact]
    public void ReadOnlyCopyAnswersQueriesAndRefusesWrites()
    {
        using var temp = new TempLibrary();
        var copy = Path.Combine(temp.Directory, "widget.sqlite");
        using (var store = temp.Open(D))
        {
            store.Create("A", V.Inbox);
            store.WriteCopy(copy);
            store.Create("B", V.Inbox);
        }
        using var readOnly = CoreTaskStore.OpenReadOnly(copy, D, new TestMainThread());
        Assert.Equal(["A"], readOnly.Titles(V.Inbox));
        AssertFails("storage", () => readOnly.Create("C", V.Inbox));
    }

    [Fact]
    public void WindowLayoutComesBackAsItWasSaved()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("P");
        SavedWindow[] windows =
        [
            new(V.Project(p), new WindowFrame(1, 2, 300.5, 400), "display-1", true, 210),
            new(V.Logbook, new WindowFrame(-50, 20, 800, 600), null, false, 240.5),
        ];
        store.SaveWindowLayout(windows);
        Assert.Equal(windows, store.WindowLayout());
        store.Delete([p]);
        Assert.Equal([V.Today, V.Logbook], store.WindowLayout().Select(w => w.View));
    }

    [Fact]
    public void GroupingTodayReloadsTodayWithoutACommand()
    {
        using var store = InMemory(D);
        store.Create("A", V.Inbox);
        var (changes, revision) = (store.Changes(), store.Revision);
        Assert.False(store.GroupToday());
        store.SetGroupToday(true);
        Assert.True(store.GroupToday());
        var change = Assert.Single(changes);
        Assert.Equal([V.Today], change.Views);
        Assert.Equal(revision, change.Revision);
        Assert.Equal(revision, store.Revision);
    }

    /// 关掉窗口会在通知里退订；正在发的这一次照旧发给原来的那些。
    [Fact]
    public void ListenersMayUnsubscribeAndSubscribeWhileBeingNotified()
    {
        using var store = InMemory(D);
        List<string> heard = [];
        ulong first = 0;
        first = store.Subscribe(_ =>
        {
            heard.Add("first");
            store.Unsubscribe(first);
            store.Subscribe(_ => heard.Add("late"));
        });
        store.Subscribe(_ => heard.Add("second"));
        store.Create("A", V.Inbox);
        Assert.Equal(["first", "second"], heard);
        Assert.Equal(2, store.ListenerCount);
        store.Create("B", V.Inbox);
        Assert.Equal(["first", "second", "second", "late"], heard);
    }

    [Fact]
    public void OpeningWithoutAUiThreadFailsEarly()
    {
        var thread = new Thread(() => Assert.Throws<InvalidOperationException>(() => CoreTaskStore.InMemory(D)));
        thread.Start();
        thread.Join();
    }

    /// 核心拿着回调对象；没有 Dispose 的数据源也要能回收。
    [Fact]
    public void AForgottenStoreIsCollected()
    {
        var store = Forgotten();
        for (var i = 0; i < 10 && store.IsAlive; i++)
        {
            GC.Collect();
            GC.WaitForPendingFinalizers();
        }
        Assert.False(store.IsAlive);

        [MethodImpl(MethodImplOptions.NoInlining)]
        static WeakReference Forgotten() => new(InMemory(D));
    }

    [Fact]
    public void AChangePostedBeforeDisposeIsNotDeliveredAfterIt()
    {
        var main = new TestMainThread();
        var store = CoreTaskStore.InMemory(D, main);
        var changes = store.Changes();
        var core = store.CoreForTesting;
        var worker = new Thread(() => core.CreateTodo("worker"));
        worker.Start();
        worker.Join();
        store.Dispose();
        main.RunNext();
        Assert.Empty(changes);
        store.Dispose(); // 第二次没有影响
    }
}
