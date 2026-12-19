using Daybook.Core;

namespace Daybook.Core.Tests;

/// 变更通知：核心在发出命令的线程上、释放锁之后同步回调。
public class CallbackTests
{
    [Fact]
    public void RevisionIncreasesWithEachCommittedCommand()
    {
        using var core = DaybookCore.OpenInMemory("2026-12-18", "09:00");
        var recorder = new Recorder();
        core.Subscribe(recorder);

        var a = core.CreateTodo("a");
        var b = core.CreateTodo("b");
        core.Complete([a, b]);

        var changes = recorder.Snapshot().Select(c => c.Change).ToArray();
        Assert.Equal([1UL, 2UL, 3UL], changes.Select(c => c.Revision));
        Assert.Equal([a], changes[0].Ids);
        Assert.Equal([a, b], changes[2].Ids);
        Assert.All(changes, c => Assert.Equal(["inbox"], c.Views));
    }

    [Fact]
    public void EverySubscriberIsNotified()
    {
        using var core = DaybookCore.OpenInMemory("2026-12-18", "09:00");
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
        using var core = DaybookCore.OpenInMemory("2026-12-18", "09:00");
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
        Assert.Equal(threads * perThread, core.Query("inbox").Length);
    }

    [Fact]
    public void ListenerCanCallBackIntoCoreWithoutDeadlock()
    {
        using var core = DaybookCore.OpenInMemory("2026-12-18", "09:00");
        var reentrant = new ReentrantListener(core);
        core.Subscribe(reentrant);
        core.CreateTodo("a");
        core.CreateTodo("b");
        Assert.Equal([1, 2], reentrant.RowCounts);
    }

    [Fact]
    public void ThrowingListenerSurfacesAsExceptionAfterCommit()
    {
        using var core = DaybookCore.OpenInMemory("2026-12-18", "09:00");
        core.Subscribe(new ThrowingListener());
        // ChangeListener.on_change 没有声明错误类型，监听器抛异常时 UniFFI 在 Rust 侧 panic，
        // 再以 PanicException 回到发命令的调用方；但命令已经提交。界面层的监听器不能抛异常。
        var err = Assert.Throws<PanicException>(() => core.CreateTodo("a"));
        Assert.Contains("listener bug", err.Message);
        Assert.Single(core.Query("inbox"));
    }

    private sealed class ReentrantListener(DaybookCore core) : ChangeListener
    {
        public List<int> RowCounts { get; } = [];
        public void OnChange(FfiChange change) => RowCounts.Add(core.Query("inbox").Length);
    }

    private sealed class ThrowingListener : ChangeListener
    {
        public void OnChange(FfiChange change) => throw new InvalidOperationException("listener bug");
    }
}
