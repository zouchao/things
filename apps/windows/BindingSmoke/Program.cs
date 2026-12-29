// 最小冒烟：C# 调用 Rust 核心，对应 apps/macos/BindingSmoke/main.swift。
using Errand.Core;

using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
var recorder = new Recorder();
core.Subscribe(recorder);

var id = core.CreateTodo("买猫粮");
core.Complete([id]);
var rows = core.Query(FfiView.Inbox);

Check(rows.Length == 1 && rows[0].Status == FfiStatus.Completed && rows[0].ClosedDay == "2026-12-18", "query after complete");
Check(recorder.Revisions.SequenceEqual([1UL, 2UL]), "change revisions");

try
{
    core.Complete(["missing"]);
    Check(false, "expected not_found");
}
catch (FfiException.Failed err)
{
    Check(err.code == "not_found" && !err.retryable, "not_found error");
}

Console.WriteLine($"C# 调用 Rust 核心成功：{rows[0].Title} -> {rows[0].Status}，收到 {recorder.Revisions.Count} 次变更通知");

static void Check(bool ok, string what)
{
    if (!ok) throw new InvalidOperationException($"smoke check failed: {what}");
}

sealed class Recorder : ChangeListener
{
    private readonly Lock _lock = new();
    private readonly List<ulong> _revisions = [];

    public IReadOnlyList<ulong> Revisions { get { lock (_lock) return [.. _revisions]; } }

    public void OnChange(FfiChange change)
    {
        lock (_lock) _revisions.Add(change.Revision);
    }
}
