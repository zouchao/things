// Graph calendarView 的 event JSON → CalendarEvent。移植自 apps/macos/Sources/ErrandPlatform/GraphEventMapping.swift。
// 会议复用日历的事件行，所以这里只把 Graph 的形状翻成现有的值类型：日历 "teams"、日历名 "Teams"、Teams 紫。
//
// 时区：Graph 的 start/end 是**无偏移**的 dateTime ＋独立的 timeZone 字段。数据源总带 `Prefer: outlook.timezone="UTC"`，
// 所以正常情况 timeZone=="UTC"；这里仍兼容 IANA 名（Asia/Shanghai）和 dateTime 自带偏移的写法。
// Windows 名（"China Standard Time"）按 UTC 算，与 Mac 一致：.NET 其实认得它们，这里特意不用。
//
// 已拒绝/已取消**只打标**：隐藏是 CalendarDay.Events 的事。
using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;
using Errand.App.Platform.Models;

namespace Errand.App.Platform;

/// Teams 会议在日历里的身份：只有一个虚拟日历。
public static class GraphCalendar
{
    public const string Id = "teams";
    public const string Title = "Teams";
    public static readonly CalendarColor Color = new(0.38, 0.40, 0.78);
}

public static partial class GraphEventMapping
{
    /// 一条会议。缺 id/subject/start 或时间解析不出来 → null（跳过，不崩）。
    public static CalendarEvent? Event(JsonElement json)
    {
        if (json.String("id") is not { Length: > 0 } id
            || json.String("subject") is not { } subject
            || Instant(json.Object("start")) is not { } start) return null;
        return new CalendarEvent(
            // Graph 的 event id：重复会议的每一次出现各不相同，别按 seriesMaster 合并。
            Id: id, Title: subject, Start: start, End: Instant(json.Object("end")) ?? start,
            IsAllDay: json.Bool("isAllDay") ?? false,
            CalendarId: GraphCalendar.Id, CalendarTitle: GraphCalendar.Title, Color: GraphCalendar.Color,
            IsDeclined: json.Object("responseStatus")?.String("response") == "declined",
            IsCancelled: json.Bool("isCancelled") ?? false);
    }

    /// 一页响应里的 `value[]`。
    public static IReadOnlyList<CalendarEvent> Events(JsonElement json) => [.. json.Array("value").Select(Event).OfType<CalendarEvent>()];

    /// 点开用的链接：优先 Teams 的 joinUrl，没有就退回 Outlook 的 webLink。
    /// 只跟 https：不认的 scheme 一律不跟，免得点了行去启动别的东西。
    public static Uri? Link(JsonElement json)
    {
        foreach (var text in (string?[])[json.Object("onlineMeeting")?.String("joinUrl"), json.String("webLink")])
            if (Uri.TryCreate(text, UriKind.Absolute, out var url) && url.Scheme == Uri.UriSchemeHttps) return url;
        return null;
    }

    /// 一页响应里 event id → 链接（没有链接的会议不进表）。
    public static IReadOnlyDictionary<string, Uri> Links(JsonElement json)
    {
        Dictionary<string, Uri> result = [];
        foreach (var raw in json.Array("value"))
            if (raw.String("id") is { Length: > 0 } id && Link(raw) is { } url) result[id] = url;
        return result;
    }

    // 时间

    /// `{dateTime, timeZone}` → 绝对时刻。
    private static DateTimeOffset? Instant(JsonElement? field)
    {
        if (field?.String("dateTime")?.TrimmedWithNewlines() is not { Length: > 0 } text) return null;
        // dateTime 自己带偏移（Z 或 ±HH:mm）时以它为准，忽略 timeZone 字段。
        if (Offset().IsMatch(text))
        {
            // 小数秒只留三位：.NET 最多认七位，Graph 可能给更多。
            var trimmed = ExtraFraction().Replace(text, "$1").ToUpperInvariant();
            return DateTimeOffset.TryParseExact(trimmed, OffsetFormats, CultureInfo.InvariantCulture, DateTimeStyles.None, out var value)
                ? value.ToUniversalTime() : null;
        }
        // 无偏移：按 timeZone 字段解释。秒的小数部分对会议显示没有意义，直接去掉（Graph 常回 ".0000000"）。
        if (!DateTime.TryParseExact(text.Split('.')[0], "yyyy-M-d'T'H:m:s", CultureInfo.InvariantCulture, DateTimeStyles.None, out var local))
            return null;
        var zone = Zone(field?.String("timeZone"));
        // 夏令时跳过去的那一小时不存在，和 Mac 一样不要这一条。
        return zone.IsInvalidTime(local) ? null : new DateTimeOffset(local, zone.GetUtcOffset(local)).ToUniversalTime();
    }

    private static readonly string[] OffsetFormats = ["yyyy-MM-dd'T'HH:mm:ss.FFFK", "yyyy-MM-dd'T'HH:mm:ss.FFFzz"];

    [GeneratedRegex(@"[Tt].*([Zz]$|[+-])")]
    private static partial Regex Offset();

    [GeneratedRegex(@"(\.\d{3})\d+")]
    private static partial Regex ExtraFraction();

    private static TimeZoneInfo Zone(string? name) =>
        name is { Length: > 0 }
        && !TimeZoneInfo.TryConvertWindowsIdToIanaId(name, out _)
        && TimeZoneInfo.TryFindSystemTimeZoneById(name, out var zone) ? zone : TimeZoneInfo.Utc;
}
