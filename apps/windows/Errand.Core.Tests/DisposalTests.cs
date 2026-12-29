using System.Diagnostics;
using System.Runtime.CompilerServices;
using Errand.Core;
using Xunit.Abstractions;

namespace Errand.Core.Tests;

/// 释放：核心对象用 IDisposable 确定性释放；Rust 侧随之放掉它持有的 C# 回调对象。
/// 这一组测量进程内存，不能和别的测试并行。
[Collection(nameof(DisposalTests))]
[CollectionDefinition(nameof(DisposalTests), DisableParallelization = true)]
public class DisposalTests(ITestOutputHelper output)
{
    [Fact]
    public void CallAfterDisposeThrowsObjectDisposed()
    {
        var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        core.CreateTodo("a");
        core.Dispose();
        core.Dispose(); // 重复释放无害

        Assert.Throws<ObjectDisposedException>(() => core.CreateTodo("b"));
        Assert.Throws<ObjectDisposedException>(() => core.Query(FfiView.Inbox));
        Assert.Throws<ObjectDisposedException>(() => core.Complete(["x"]));
        Assert.Throws<ObjectDisposedException>(() => core.Subscribe(new Recorder()));
    }

    [Fact]
    public void DisposingCoreReleasesItsListeners()
    {
        var weak = SubscribeAndDispose();
        ForceGc();
        // Rust 侧丢掉了 Arc<dyn ChangeListener>，C# 的句柄表也删了它，GC 才能回收
        Assert.False(weak.IsAlive);
        Assert.Equal(0, LiveListenerHandles());
    }

    [Fact]
    public void ThousandCreateDisposeCyclesDoNotLeak()
    {
        const int cycles = 1000;
        // 预热：让 SQLite、JIT 和分配器先到稳态
        RunCycles(100, out _);
        ForceGc();
        var before = Measure();

        RunCycles(cycles, out var weakListeners);
        ForceGc();
        var after = Measure();

        // 对照组：同样的核心但不释放，证明这个测量能看出泄漏
        var held = new List<ErrandCore>();
        for (var i = 0; i < 200; i++) held.Add(UseCore(i, out _));
        ForceGc();
        var whileHeld = Measure();
        held.ForEach(c => c.Dispose());
        ForceGc();
        var afterHeldDisposed = Measure();

        var perHeldCore = (whileHeld.Rss - after.Rss) / 200.0;
        output.WriteLine($"[A2-MEMORY] before {cycles} cycles: rss={before.Rss / 1024} KiB managed={before.Managed / 1024} KiB handles={before.Handles}");
        output.WriteLine($"[A2-MEMORY] after  {cycles} cycles: rss={after.Rss / 1024} KiB managed={after.Managed / 1024} KiB handles={after.Handles}");
        output.WriteLine($"[A2-MEMORY] delta  {cycles} cycles: rss={(after.Rss - before.Rss) / 1024} KiB managed={(after.Managed - before.Managed) / 1024} KiB");
        output.WriteLine($"[A2-MEMORY] control 200 undisposed cores: rss={(whileHeld.Rss - after.Rss) / 1024} KiB (~{perHeldCore / 1024:F1} KiB each), after disposing them rss={(afterHeldDisposed.Rss - after.Rss) / 1024} KiB");
        output.WriteLine($"[A2-MEMORY] listeners still alive after {cycles} cycles: {weakListeners.Count(w => w.IsAlive)}; live callback handles: {after.Handles}");

        Assert.DoesNotContain(weakListeners, w => w.IsAlive);
        Assert.Equal(0, after.Handles);
        Assert.Equal(0, afterHeldDisposed.Handles);
        // 1000 次创建/释放的增长要远小于"只泄漏 100 个核心"的量
        Assert.True(after.Rss - before.Rss < perHeldCore * 100,
            $"rss grew {(after.Rss - before.Rss) / 1024} KiB over {cycles} cycles; one undisposed core costs ~{perHeldCore / 1024:F1} KiB");
        Assert.True(after.Managed - before.Managed < 1024 * 1024, $"managed heap grew {(after.Managed - before.Managed) / 1024} KiB");
    }

    [Fact]
    public async Task DisposeWhileOtherThreadsCallNeverCrashes()
    {
        for (var round = 0; round < 50; round++)
        {
            var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
            core.Subscribe(new Recorder());
            var callers = Enumerable.Range(0, 4).Select(_ => Task.Run(() =>
            {
                for (var i = 0; i < 200; i++)
                {
                    try { core.CreateTodo("x"); }
                    catch (ObjectDisposedException) { return; }
                }
            })).ToArray();
            core.Dispose();
            await Task.WhenAll(callers);
            Assert.Throws<ObjectDisposedException>(() => core.Query(FfiView.Inbox));
        }
        ForceGc();
        Assert.Equal(0, LiveListenerHandles());
    }

    private static void RunCycles(int n, out List<WeakReference> listeners)
    {
        listeners = new List<WeakReference>(n);
        for (var i = 0; i < n; i++)
        {
            using var core = UseCore(i, out var listener);
            listeners.Add(listener);
        }
    }

    /// 打开核心、订阅、写两条、查询，覆盖跨边界的字符串、列表、记录和回调。
    [MethodImpl(MethodImplOptions.NoInlining)]
    private static ErrandCore UseCore(int i, out WeakReference listener)
    {
        var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var recorder = new Recorder();
        core.Subscribe(recorder);
        var id = core.CreateTodo($"任务 {i}");
        core.Complete([id]);
        if (core.Query(FfiView.Inbox).Length != 1 || recorder.Count != 2) throw new InvalidOperationException("core misbehaved");
        listener = new WeakReference(recorder);
        return core;
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static WeakReference SubscribeAndDispose()
    {
        var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var recorder = new Recorder();
        core.Subscribe(recorder);
        core.CreateTodo("a");
        core.Dispose();
        return new WeakReference(recorder);
    }

    private static (long Rss, long Managed, int Handles) Measure()
    {
        using var self = Process.GetCurrentProcess();
        return (self.WorkingSet64, GC.GetTotalMemory(forceFullCollection: true), LiveListenerHandles());
    }

    /// 生成代码里 C# 回调对象的句柄表：Rust 每持有一个 ChangeListener 就占一项。
    private static int LiveListenerHandles()
    {
        var map = FfiConverterTypeChangeListener.INSTANCE.handleMap;
        var field = map.GetType().GetField("_map", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance)!;
        return ((System.Collections.ICollection)field.GetValue(map)!).Count;
    }

    private static void ForceGc()
    {
        for (var i = 0; i < 3; i++)
        {
            GC.Collect();
            GC.WaitForPendingFinalizers();
        }
    }
}
