// 日历事件的值类型、契约和按天摆放的规则。移植自 apps/macos/Sources/ErrandStore/CalendarEvents.swift 里 TeamsGraphStore 要用的部分。
// W1b 落地后合并（见 Model.cs）。
using System.Globalization;

namespace Errand.App.Platform.Models;

/// 日历的颜色（0…1 的分量）：行上的时间和全天的小竖条用它。
public readonly record struct CalendarColor(double Red, double Green, double Blue);

/// 设置 › 日历事件里的一行：一个日历。SourceTitle 是账户名，设置里按账户分组。
public sealed record CalendarInfo(string Id, string Title, CalendarColor Color, string SourceTitle);

/// 一个事件。时间用绝对时刻，按天显示时才换算成本地日。
/// IsDeclined（本人已拒绝）和 IsCancelled 只是标记，隐藏由 CalendarDay.Events 负责。
public sealed record CalendarEvent(
    string Id, string Title, DateTimeOffset Start, DateTimeOffset End, bool IsAllDay,
    string CalendarId, string CalendarTitle, CalendarColor Color, bool IsDeclined = false, bool IsCancelled = false);

/// 给不给读日历。
public enum CalendarAccess { NotDetermined, Granted, Denied, Restricted }

/// 事件库的契约。
public interface ICalendarEventStore
{
    CalendarAccess Access { get; }
    Task<CalendarAccess> RequestAccessAsync(CancellationToken cancellation = default);
    /// 全部日历。没有权限时是空的。
    IReadOnlyList<CalendarInfo> Calendars();
    /// 这段时间里的事件（含跨进来的）。
    IReadOnlyList<CalendarEvent> Events(DateTimeOffset from, DateTimeOffset to);
    void OnChange(Action handler);
}

/// 按天摆事件的规则。纯函数。
public static class CalendarDay
{
    /// 某个时刻在用户时区里是哪一天。
    public static LocalDay Day(DateTimeOffset date, TimeZoneInfo zone)
    {
        var local = TimeZoneInfo.ConvertTime(date, zone);
        return new LocalDay(local.Year, local.Month, local.Day);
    }

    /// 这一天在用户时区里的起止时刻。
    public static (DateTimeOffset Start, DateTimeOffset End) Bounds(LocalDay day, TimeZoneInfo zone)
    {
        var midnight = new DateTime(day.Year, day.Month, day.Day);
        return (Instant(midnight, zone), Instant(midnight.AddDays(1), zone));
    }

    /// 本地零点 → 绝对时刻。零点出现两次（夏令时在零点结束）时取第一次；
    /// 零点不存在（在零点开始）时 GetUtcOffset 给标准时偏移，正好是这一天真正开始的那一刻。
    private static DateTimeOffset Instant(DateTime local, TimeZoneInfo zone)
    {
        var offset = zone.IsAmbiguousTime(local) ? zone.GetAmbiguousTimeOffsets(local).Max() : zone.GetUtcOffset(local);
        return new DateTimeOffset(local, offset).ToUniversalTime();
    }

    /// 这一天显示哪些事件、按什么顺序：跨进来的也算；已取消、本人已拒绝的不显示；
    /// 全天和跨天的续日在最前面，其余按开始时间，再按标题。
    public static IReadOnlyList<CalendarEvent> Events(IEnumerable<CalendarEvent> all, LocalDay day, TimeZoneInfo zone)
    {
        var (start, end) = Bounds(day, zone);
        var titles = Comparer<string>.Create((a, b) =>
            CultureInfo.CurrentCulture.CompareInfo.Compare(a, b, CompareOptions.NumericOrdering));
        return
        [
            .. all.Where(e => !e.IsCancelled && !e.IsDeclined && e.Start < end && e.End > start)
                .OrderBy(e => e.IsAllDay || Day(e.Start, zone) != day ? 0 : 1)
                .ThenBy(e => e.Start)
                .ThenBy(e => e.Title, titles),
        ];
    }
}
