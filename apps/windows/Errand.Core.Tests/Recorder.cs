using Daybook.Core;

namespace Daybook.Core.Tests;

/// 收集回调。核心在调用命令的那个线程上同步回调，可能不是主线程，所以用锁保护。
internal sealed class Recorder : ChangeListener
{
    private readonly Lock _lock = new();
    private readonly List<(FfiChange Change, int ThreadId)> _changes = [];

    public void OnChange(FfiChange change)
    {
        lock (_lock) _changes.Add((change, Environment.CurrentManagedThreadId));
    }

    public int Count { get { lock (_lock) return _changes.Count; } }

    public FfiChange? Last() { lock (_lock) return _changes.Count == 0 ? null : _changes[^1].Change; }

    public (FfiChange Change, int ThreadId)[] Snapshot() { lock (_lock) return [.. _changes]; }
}
