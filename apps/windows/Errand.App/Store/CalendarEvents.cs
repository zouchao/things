// 日历事件（N45）。核心库不碰系统数据：事件只活在应用这一侧，不入库、不同步、不参与计数。
// 这里只放界面和数据源之间传的值类型和契约；Windows 上的事件来自 Microsoft Graph 或 ICS（windows-plan.md §1）。
// 移植自 apps/macos/Sources/ErrandStore/CalendarEvents.swift。
using System.Globalization;

namespace Errand.App.Store;

/// 日历的颜色分量（0…1）：行上的时间和全天的小竖条用它。
public readonly record struct CalendarColor(double Red, double Green, double Blue)
{
    /// 拿不到颜色时的灰。
    public static readonly CalendarColor Fallback = new(0.42, 0.45, 0.50);
}

/// 设置 › 日历事件里的一行：一个日历。`SourceTitle` 是账户名（「工作」）：设置里按账户分组。
public sealed record CalendarInfo(string Id, string Title, CalendarColor Color, string SourceTitle);

/// 一个事件。时间用绝对时刻，按天显示时才换算成本地日。
/// `Id`：重复事件的每一次出现各不相同，重启后不变。
/// <param name="Start">开始时刻。</param>
/// <param name="End">结束时刻。</param>
/// <param name="IsDeclined">本人已拒绝：不显示。</param>
public sealed record CalendarEvent(
    string Id, string Title, DateTimeOffset Start, DateTimeOffset End, bool IsAllDay,
    string CalendarId, string CalendarTitle, CalendarColor Color, bool IsDeclined = false, bool IsCancelled = false);

/// 系统给不给读日历。
public enum CalendarAccess { NotDetermined, Granted, Denied, Restricted }

/// 事件库的契约。
public interface ICalendarEventStore
{
    /// `Granted` 才能读。
    CalendarAccess Access { get; }
    /// 唯一的权限请求。已经决定过的不再弹。
    Task<CalendarAccess> RequestAccessAsync(CancellationToken cancellation = default);
    /// 全部日历（按账户、名字排）。没有权限时是空的。
    IReadOnlyList<CalendarInfo> Calendars();
    /// 这段时间里的事件（含跨进来的）。没有权限时是空的。
    IReadOnlyList<CalendarEvent> Events(DateTimeOffset from, DateTimeOffset to);
    /// 别处改了日历。
    void OnChange(Action handler);
}

/// 列表要的日历事件。实现在应用层，列表只读它、订阅它、把点击交给它。
public interface ICalendarEventsProviding
{
    /// 功能开没开（N65）：没开时外部页是引导去设置的空态。默认 true：不关心这件事的替身照旧。
    bool IsEnabled => true;
    /// 这一天要显示的事件，已经排好序（全天、跨天的续日在前，其余按开始时间）。关着或没权限时是空的。
    IReadOnlyList<CalendarEvent> Events(LocalDay day);
    ulong Subscribe(Action handler);
    void Unsubscribe(ulong token);
    /// 点一行：打开日历应用里的那一天（只读，Errand 不改事件）。
    void Open(CalendarEvent calendarEvent);
    /// 打开了一个按天显示的列表。功能开着而系统还没决定过时，在这里请求一次权限。
    void DayListOpened();
}

/// 外部事件页（N65：搜索里的 Teams／日历）显示的时间窗口：今天往前 1 天、往后 8 天。
/// Teams 的默认滚动窗口用的就是它，所以打开这两页不会触发窗口外的按需补抓。
public static class ExternalEventWindow
{
    public const int Before = 1;
    public const int After = 8;

    /// 窗口里的日子，按日期升序（昨天、今天、往后八天）。
    public static IReadOnlyList<LocalDay> Days(LocalDay today) =>
        [.. Enumerable.Range(-Before, Before + 1 + After).Select(today.AddingDays)];
}

/// 按天摆事件的规则。纯函数，方便单测。`zone` 不传是系统时区。
public static class CalendarDay
{
    /// 某个时刻在用户时区里是哪一天。
    public static LocalDay Day(DateTimeOffset date, TimeZoneInfo? zone = null) => LocalDay.Today(zone, date);

    /// 这一天在用户时区里的起止时刻。
    public static (DateTimeOffset Start, DateTimeOffset End) Bounds(LocalDay day, TimeZoneInfo? zone = null) =>
        (StartOf(day, zone ?? TimeZoneInfo.Local), StartOf(day.AddingDays(1), zone ?? TimeZoneInfo.Local));

    private static DateTimeOffset StartOf(LocalDay day, TimeZoneInfo zone)
    {
        var time = day.Date.ToDateTime(TimeOnly.MinValue);
        // 有的时区在零点拨快（圣保罗）：这一天从拨快之后的第一个时刻开始。
        while (zone.IsInvalidTime(time)) time = time.AddMinutes(1);
        // 在零点之后拨慢的（哈瓦那）零点有两次，取早的那次，也就是偏移大的。
        var offset = zone.IsAmbiguousTime(time) ? zone.GetAmbiguousTimeOffsets(time).Max() : zone.GetUtcOffset(time);
        return new DateTimeOffset(time, offset);
    }

    /// 事件在这一天是不是第一天。跨天的后面几天不写时间，画和全天一样的小竖条。
    public static bool StartsOn(CalendarEvent e, LocalDay day, TimeZoneInfo? zone = null) => Day(e.Start, zone) == day;

    /// 这一天显示哪些事件、按什么顺序：跨进来的也算；已取消、本人已拒绝的不显示；
    /// 全天和跨天的续日在最前面，其余按开始时间，再按标题。
    public static IReadOnlyList<CalendarEvent> Events(IEnumerable<CalendarEvent> all, LocalDay day, TimeZoneInfo? zone = null)
    {
        var (start, end) = Bounds(day, zone);
        return
        [
            .. all.Where(e => !e.IsCancelled && !e.IsDeclined && e.Start < end && e.End > start)
                .OrderBy(e => e.IsAllDay || !StartsOn(e, day, zone) ? 0 : 1)
                .ThenBy(e => e.Start)
                .ThenBy(e => e.Title, TitleOrder),
        ];
    }

    /// 资源管理器那样的名字顺序，同 Foundation 的 localizedStandardCompare：数字按大小，不分大小写和全角半角。
    private static StringComparer TitleOrder => StringComparer.Create(
        CultureInfo.CurrentCulture, CompareOptions.NumericOrdering | CompareOptions.IgnoreCase | CompareOptions.IgnoreWidth);
}
