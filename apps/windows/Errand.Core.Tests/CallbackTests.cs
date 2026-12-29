using Errand.Core;

namespace Errand.Core.Tests;

/// 变更通知：核心在发出命令的线程上、释放锁之后同步回调。
public class CallbackTests
{
    [Fact]
    public void RevisionIncreasesWithEachCommittedCommand()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var recorder = new Recorder();
        core.Subscribe(recorder);

        var a = core.CreateTodo("a");
        var b = core.CreateTodo("b");
        core.Complete([a, b]);

        var changes = recorder.Snapshot().Select(c => c.Change).ToArray();
        Assert.Equal([1UL, 2UL, 3UL], changes.Select(c => c.Revision));
        Assert.Equal([a], changes[0].Ids);
        Assert.Equal([a, b], changes[2].Ids);
        // N59：views 类型化了（七个系统视图），收件箱里的改动不扇出派生视图。
        Assert.All(changes, c => Assert.Equal([FfiView.Inbox], c.Views));
        Assert.All(changes, c => Assert.Empty(c.Derived));
    }

    [Fact]
    public void EverySubscriberIsNotified()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var first = new Recorder();
        var second = new Recorder();
        core.Subscribe(first);
        core.Subscribe(second);
        core.CreateTodo("a");
        Assert.Equal(1UL, first.Last()?.Revision);
        Assert.Equal(1UL, second.Last()?.Revision);
    }

    [Fact]
    public async Task CallbacksFromWorkerThreadsAreDeliveredOncePerRevision()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var recorder = new Recorder();
        core.Subscribe(recorder);
        var mainThread = Environment.CurrentManagedThreadId;

        const int threads = 8, perThread = 50;
        using var start = new Barrier(threads);
        var workers = Enumerable.Range(0, threads).Select(t => Task.Factory.StartNew(() =>
        {
            start.SignalAndWait();
            for (var i = 0; i < perThread; i++) core.CreateTodo($"t{t}-{i}");
        }, TaskCreationOptions.LongRunning)).ToArray();
        await Task.WhenAll(workers);

        var got = recorder.Snapshot();
        // 每个 revision 恰好通知一次，没有丢失或重复
        Assert.Equal(
            Enumerable.Range(1, threads * perThread).Select(r => (ulong)r),
            got.Select(c => c.Change.Revision).Order());
        // 回调在发命令的工作线程上执行，不是测试主线程
        Assert.DoesNotContain(got, c => c.ThreadId == mainThread);
        Assert.True(got.Select(c => c.ThreadId).Distinct().Count() > 1);
        Assert.Equal(threads * perThread, core.Query(FfiView.Inbox).Length);
    }

    [Fact]
    public void ListenerCanCallBackIntoCoreWithoutDeadlock()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var reentrant = new ReentrantListener(core);
        core.Subscribe(reentrant);
        core.CreateTodo("a");
        core.CreateTodo("b");
        Assert.Equal([1, 2], reentrant.RowCounts);
    }

    [Fact]
    public void ThrowingListenerDoesNotFailTheCommittedCommand()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var later = new Recorder();
        core.Subscribe(new ThrowingListener());
        core.Subscribe(later);
        // 命令已经提交：C# 监听器抛出的异常由核心吞掉并记日志，调用方拿到成功，
        // 否则界面会以为失败而重试，造成重复创建。后面的监听器照常收到通知。
        var id = core.CreateTodo("a");
        Assert.Equal(id, Assert.Single(core.Query(FfiView.Inbox)).Id);
        Assert.Equal(1UL, later.Last()?.Revision);
    }

    [Fact]
    public void UnsubscribedListenerStopsHearingChanges()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var kept = new Recorder();
        var dropped = new Recorder();
        core.Subscribe(kept);
        var token = core.Subscribe(dropped);

        core.CreateTodo("a");
        Assert.True(core.Unsubscribe(token));
        Assert.False(core.Unsubscribe(token));
        core.CreateTodo("b");

        Assert.Equal(2UL, kept.Last()?.Revision);
        Assert.Equal(1UL, dropped.Last()?.Revision);
    }

    private sealed class ReentrantListener(ErrandCore core) : ChangeListener
    {
        public List<int> RowCounts { get; } = [];
        public void OnChange(FfiChange change) => RowCounts.Add(core.Query(FfiView.Inbox).Length);
    }

    private sealed class ThrowingListener : ChangeListener
    {
        public void OnChange(FfiChange change) => throw new InvalidOperationException("listener bug");
    }
}
