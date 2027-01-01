// 移植自 apps/macos/Sources/ErrandStore/Model.swift 的 LocalDay。
using System.Globalization;

namespace Errand.App.Store;

/// 本地日历日（design.md §3：日期按本地日存储，不带时区）。
public readonly record struct LocalDay(int Year, int Month, int Day) : IComparable<LocalDay>
{
    /// 解析 `YYYY-MM-DD`；null 和认不出的文字返回 null。
    public static LocalDay? Parse(string? text)
    {
        List<int> parts = [];
        foreach (var part in (text ?? "").Split('-', StringSplitOptions.RemoveEmptyEntries))
            if (int.TryParse(part, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var number)) parts.Add(number);
        return parts.Count == 3 ? new LocalDay(parts[0], parts[1], parts[2]) : null;
    }

    /// 只算日历日，不受夏令时影响。不存在的日子往后顺延（2 月 30 日算 3 月 2 日），同 Foundation。
    internal DateOnly Date => new DateOnly(Year, 1, 1).AddMonths(Month - 1).AddDays(Day - 1);

    private static LocalDay From(DateOnly date) => new(date.Year, date.Month, date.Day);

    public LocalDay AddingDays(int days) => From(Date.AddDays(days));

    /// 从这天到 `other` 有几天（`other` 在前时为负）。
    public int DaysUntil(LocalDay other) => other.Date.DayNumber - Date.DayNumber;

    public LocalDay AddingMonths(int months) => From(Date.AddMonths(months));

    public LocalDay FirstOfMonth => this with { Day = 1 };

    /// 1 = 周日 … 7 = 周六（与 Mac 一致，资源键 `date.weekday.N` 用它）。
    public int Weekday => (int)Date.DayOfWeek + 1;

    public int CompareTo(LocalDay other) => (Year, Month, Day).CompareTo((other.Year, other.Month, other.Day));
    public static bool operator <(LocalDay a, LocalDay b) => a.CompareTo(b) < 0;
    public static bool operator >(LocalDay a, LocalDay b) => a.CompareTo(b) > 0;
    public static bool operator <=(LocalDay a, LocalDay b) => a.CompareTo(b) <= 0;
    public static bool operator >=(LocalDay a, LocalDay b) => a.CompareTo(b) >= 0;

    public override string ToString() => string.Create(CultureInfo.InvariantCulture, $"{Year:D4}-{Month:D2}-{Day:D2}");

    /// 用户所在时区的今天。
    public static LocalDay Today(TimeZoneInfo? zone = null, DateTimeOffset? now = null)
    {
        var local = TimeZoneInfo.ConvertTime(now ?? DateTimeOffset.UtcNow, zone ?? TimeZoneInfo.Local);
        return new LocalDay(local.Year, local.Month, local.Day);
    }
}
