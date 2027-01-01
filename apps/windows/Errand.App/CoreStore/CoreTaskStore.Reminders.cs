// 提醒（C4）：提醒命令、落实期次、提醒对账的规划。规则全在核心的 ReminderPlanner（design.md §4.6），这里只做类型转换。
// 移植自 apps/macos/Sources/ErrandCoreStore/CoreTaskStore+Reminders.swift。
using Errand.App.Store;
using Errand.Core;

namespace Errand.App.CoreStore;

/// 时区的一次偏移变化：什么时刻（UTC）起、偏移多少分钟。
public readonly record struct OffsetTransition(string Utc, int OffsetMinutes);

public sealed partial class CoreTaskStore
{
    public void SetReminder(IReadOnlyList<string> ids, string time) => Execute(new FfiCommand.SetReminder([.. ids], time));

    public void ClearReminder(IReadOnlyList<string> ids) => Execute(new FfiCommand.ClearReminder([.. ids]));

    /// 点预测期次的通知：按规则和期次键落实副本（不完成），返回副本 ID。规则以模板或副本的 ID 给出。
    public string MaterialiseOccurrence(string templateOrCopy, string day) =>
        Execute(new FfiCommand.MaterialiseOccurrence(templateOrCopy, day)).CreatedId ?? throw StoreError.Invalid("materialise created nothing");

    /// 规则 ID → 模板 ID（通知里只有期次键 `occurrence:<rule>:<date>`）。
    public string? TemplateOfRule(string rule) =>
        RepeatTemplates().FirstOrDefault(t => t.RepeatBadge is RepeatBadge.Template(var id) && id == rule)?.Id;

    /// 提醒对账（design.md §4.6）：`now` 本地墙钟，`offsetMinutes` 当前偏移，`transitions` 之后的切换点，
    /// `pending` 系统里属于我们的预约。只读业务数据，不进撤销栈、不发变更通知。
    public ReminderPlanSummary PlanReminders(
        string now, int offsetMinutes, IReadOnlyList<OffsetTransition> transitions, int capacity, IReadOnlyList<ReminderPlanEntry> pending)
    {
        var zone = new FfiTimeZone(offsetMinutes, [.. transitions.Select(t => new FfiTzTransition(t.Utc, t.OffsetMinutes))]);
        var p = Wrap(() => core.PlanReminders(
            now, zone, (ulong)Math.Max(0, capacity), [.. pending.Select(e => new FfiPendingReminder(e.Key, e.Fire, e.Title))]));
        static ValueList<ReminderPlanEntry> Entries(FfiReminderEntry[] entries) =>
            entries.Select(e => new ReminderPlanEntry(e.Key, e.Title, e.Fire)).ToValueList();
        return new ReminderPlanSummary(
            Entries(p.Add), p.Remove.ToValueList(), Entries(p.Update), (int)p.DesiredCount, (int)p.Covered, (int)p.UncoveredCount,
            p.EarliestUncovered, (int)p.BeyondCapacity, (int)p.MissedCount, p.EarliestMissed);
    }
}
