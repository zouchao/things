using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Errand.App.Platform;
using Errand.App.Platform.Models;

namespace Errand.App.Tests.Platform;

/// 译自 GraphEventMappingTests。钉住：时区/全天映射正确，已拒绝/已取消只打标（由 CalendarDay.Events 过滤掉）。
public class GraphEventMappingTests
{
    private static DateTimeOffset Utc(string iso) => DateTimeOffset.Parse(iso, CultureInfo.InvariantCulture);

    /// 一条字段齐全的 Teams 会议（Graph 回的形状：dateTime 无偏移＋独立的 timeZone）。
    private static JsonObject Json(string id = "AAkALgAAAA", string start = "2026-12-29T10:00:00.0000000", string end = "2026-12-29T10:30:00.0000000",
        string? zone = "UTC", bool allDay = false, bool cancelled = false, string response = "accepted") => new()
    {
        ["id"] = id,
        ["subject"] = "周会",
        ["start"] = new JsonObject { ["dateTime"] = start, ["timeZone"] = zone },
        ["end"] = new JsonObject { ["dateTime"] = end, ["timeZone"] = zone },
        ["isAllDay"] = allDay,
        ["isCancelled"] = cancelled,
        ["responseStatus"] = new JsonObject { ["response"] = response },
        ["onlineMeeting"] = new JsonObject { ["joinUrl"] = "https://teams.microsoft.com/l/meetup-join/abc" },
        ["webLink"] = "https://outlook.office.com/calendar/item/abc",
    };

    private static JsonObject With(Action<JsonObject> change, JsonObject? json = null)
    {
        json ??= Json();
        change(json);
        return json;
    }

    private static JsonElement Element(JsonNode json) => JsonSerializer.SerializeToElement(json);
    private static CalendarEvent? Map(JsonNode json) => GraphEventMapping.Event(Element(json));
    private static CalendarEvent Mapped(JsonNode json) => Map(json) ?? throw new InvalidOperationException("没有映射出来");

    // 时间

    [Fact]
    public void MapsTimedEventWithTimeZone() =>
        Assert.Equal(new CalendarEvent("AAkALgAAAA", "周会", Utc("2026-12-29T10:00:00Z"), Utc("2026-12-29T10:30:00Z"), false,
            "teams", "Teams", GraphCalendar.Color), Mapped(Json()));

    /// 前三行译自 testMapsPlainDateTimeWithoutFractionalSeconds、testMapsIANATimeZoneName、testUnknownTimeZoneNameFallsBackToUTC
    /// 和 testExplicitOffsetInDateTimeWins；其余是 C# 新增，期望值全部来自 Swift 的实际输出。null 表示这条会议被跳过。
    [Theory]
    [InlineData("2026-12-29T10:00:00", "UTC", "2026-12-29T10:00:00Z")]
    [InlineData("2026-12-29T10:00:00", "Asia/Shanghai", "2026-12-29T02:00:00Z")]
    [InlineData("2026-12-29T10:00:00", "China Standard Time", "2026-12-29T10:00:00Z")] // Windows 名按 UTC 算，不能丢掉
    [InlineData("2026-12-29T10:00:00+08:00", "UTC", "2026-12-29T02:00:00Z")]
    [InlineData("2026-12-29T10:00:00", null, "2026-12-29T10:00:00Z")]
    [InlineData("2026-12-29T10:00:00", "", "2026-12-29T10:00:00Z")]
    [InlineData("2026-12-29T10:00:00", "tzone://Microsoft/Utc", "2026-12-29T10:00:00Z")]
    [InlineData("2026-12-29T10:00:00", "Etc/GMT-8", "2026-12-29T02:00:00Z")]
    [InlineData(" 2026-12-29T10:00:00 ", "UTC", "2026-12-29T10:00:00Z")]
    [InlineData("2026-12-29T10:00:00Z", "Asia/Shanghai", "2026-12-29T10:00:00Z")]
    [InlineData("2026-12-29T10:00:00z", "UTC", "2026-12-29T10:00:00Z")]
    [InlineData("2026-12-29T10:00:00+0800", "UTC", "2026-12-29T02:00:00Z")]
    [InlineData("2026-12-29T10:00:00+08", "UTC", "2026-12-29T02:00:00Z")]
    [InlineData("2026-12-29T10:00:00-00:00", "UTC", "2026-12-29T10:00:00Z")]
    [InlineData("2026-12-29T10:00:00.1234567+08:00", "UTC", "2026-12-29T02:00:00.123Z")]
    [InlineData("2026-12-29T10:00:00.123456789Z", "UTC", "2026-12-29T10:00:00.123Z")]
    [InlineData("2026-11-01T01:30:00", "America/New_York", "2026-11-01T06:30:00Z")] // 夏令时结束，出现两次的那一小时
    [InlineData("2026-03-08T02:30:00", "America/New_York", null)] // 夏令时开始，不存在的那一小时
    [InlineData("2026-12-29T10:00", "UTC", null)]
    [InlineData("2026-12-29T10:00Z", "UTC", null)]
    [InlineData("2026-12-29", "UTC", null)]
    [InlineData("2026-02-30T10:00:00", "UTC", null)]
    public void ReadsTimesLikeTheMac(string start, string? zone, string? expected) =>
        Assert.Equal(expected is null ? null : Utc(expected), Map(Json(start: start, zone: zone))?.Start);

    [Fact]
    public void MapsAllDay()
    {
        var e = Mapped(Json(start: "2026-12-29T00:00:00.0000000", end: "2026-12-30T00:00:00.0000000", allDay: true));
        Assert.True(e.IsAllDay);
        Assert.Equal((Utc("2026-12-29T00:00:00Z"), Utc("2026-12-30T00:00:00Z")), (e.Start, e.End));
    }

    [Fact]
    public void MissingEndFallsBackToStart()
    {
        var e = Mapped(With(j => j.Remove("end")));
        Assert.Equal(e.Start, e.End);
    }

    // 已拒绝／已取消

    [Theory]
    [InlineData("declined", true)]
    [InlineData("accepted", false)]
    [InlineData("tentativelyAccepted", false)]
    [InlineData("notResponded", false)]
    [InlineData("organizer", false)]
    [InlineData("none", false)]
    public void DeclinedFlag(string response, bool declined)
    {
        var e = Mapped(Json(response: response));
        Assert.Equal((declined, false), (e.IsDeclined, e.IsCancelled));
    }

    [Fact]
    public void CancelledFlag()
    {
        var e = Mapped(Json(cancelled: true));
        Assert.Equal((false, true), (e.IsDeclined, e.IsCancelled));
    }

    [Fact]
    public void DeclinedAndCancelledAreHiddenByCalendarDay()
    {
        CalendarEvent[] all = [Mapped(Json("ok")), Mapped(Json("no", response: "declined")), Mapped(Json("gone", cancelled: true))];
        Assert.Equal(["ok"], CalendarDay.Events(all, new LocalDay(2026, 12, 29), TimeZoneInfo.Utc).Select(e => e.Id));
    }

    // 坏数据

    [Fact]
    public void SkipsMalformed()
    {
        Assert.All((JsonObject[])
        [
            With(j => j.Remove("subject")),
            With(j => j.Remove("start")),
            With(j => j.Remove("id")),
            With(j => j["start"] = new JsonObject { ["dateTime"] = "明天上午十点", ["timeZone"] = "UTC" }),
            With(j => j["start"] = "2026-12-29T10:00:00"),
            [],
            With(j => j["id"] = ""), // 以下 C# 新增
            With(j => j["id"] = 7),
            With(j => j["subject"] = null),
        ], json => Assert.Null(Map(json)));
        // 半个代理对：取值时才抛异常，不能让整页会议都丢掉。
        using var broken = JsonDocument.Parse("""{"id":"1","subject":"\ud83d","start":{"dateTime":"2026-12-29T10:00:00"}}""");
        Assert.Null(GraphEventMapping.Event(broken.RootElement));
    }

    private static List<string> Ids(JsonNode page) => [.. GraphEventMapping.Events(Element(page)).Select(e => e.Id)];

    /// 合并 testEventsParsesValueArrayAndSkipsBadOnes 和 testOccurrencesKeepTheirOwnIDs：重复会议的每一次出现各有自己的 id。
    [Fact]
    public void EventsParsesValueArrayAndSkipsBadOnes() =>
        Assert.Equal(["occ-1", "occ-2"], Ids(new JsonObject
        {
            ["value"] = new JsonArray(Json("occ-1"), With(j => j.Remove("start")), 7, null, Json("occ-2")),
        }));

    [Fact]
    public void EventsWithoutValueIsEmpty()
    {
        Assert.Empty(Ids(new JsonObject()));
        Assert.Empty(Ids(new JsonObject { ["value"] = "nope" }));
        Assert.Empty(Ids(new JsonObject { ["value"] = new JsonArray() }));
    }

    // 点开用的链接

    private static string? Link(string? joinUrl, string? webLink) => GraphEventMapping.Link(Element(With(j =>
    {
        j["onlineMeeting"] = joinUrl is null ? null : new JsonObject { ["joinUrl"] = joinUrl };
        j["webLink"] = webLink;
    })))?.AbsoluteUri;

    /// 合并 testLinkPrefersJoinUrlOverWebLink、testLinkFallsBackToWebLink、testLinkIsNilForNonHTTPSOrMissing。
    [Theory]
    [InlineData("https://teams.microsoft.com/a", "https://outlook.office.com/b", "https://teams.microsoft.com/a")]
    [InlineData(null, "https://outlook.office.com/b", "https://outlook.office.com/b")]
    [InlineData(null, null, null)]
    [InlineData("file:///etc/passwd", "javascript:alert(1)", null)] // 只跟 https，别启动别的东西
    [InlineData("http://teams.microsoft.com/a", "https://outlook.office.com/b", "https://outlook.office.com/b")] // 以下 C# 新增
    [InlineData("https://teams.microsoft.com/l/19%3ameeting_Nz%40thread.v2/0?context=%7b%22Tid%22%3a%22x%22%7d", null,
        "https://teams.microsoft.com/l/19%3ameeting_Nz%40thread.v2/0?context=%7b%22Tid%22%3a%22x%22%7d")] // 转义原样保留
    public void LinkPrefersJoinUrlAndOnlyFollowsHttps(string? joinUrl, string? webLink, string? expected) =>
        Assert.Equal(expected, Link(joinUrl, webLink));

    [Fact]
    public void LinksMapsEventIdToUrl()
    {
        var noLink = With(j =>
        {
            j.Remove("onlineMeeting");
            j.Remove("webLink");
        }, Json("no-link"));
        var links = GraphEventMapping.Links(Element(new JsonObject { ["value"] = new JsonArray(Json("a"), noLink) }));
        Assert.Equal("https://teams.microsoft.com/l/meetup-join/abc", Assert.Single(links, l => l.Key == "a").Value.AbsoluteUri);
        Assert.Single(links);
    }

    [Fact]
    public void GraphCalendarConstants() =>
        Assert.Equal(("teams", "Teams", new CalendarColor(0.38, 0.40, 0.78)), (GraphCalendar.Id, GraphCalendar.Title, GraphCalendar.Color));
}

/// C# 新增：这里的 CalendarDay 是临时的一份，W1b 落地后随 Models 一起删。
public class CalendarDayTests
{
    /// 零点遇上夏令时切换的日子，起点期望值来自 Swift 的实际输出。
    [Theory]
    [InlineData("America/New_York", 2026, 11, 1, 1793505600)]
    [InlineData("America/Sao_Paulo", 2018, 11, 4, 1541300400)] // 这天没有零点，从 01:00 开始
    [InlineData("Africa/Cairo", 2026, 4, 24, 1776981600)]
    [InlineData("Asia/Beirut", 2026, 3, 29, 1774735200)]
    [InlineData("America/Havana", 2026, 11, 1, 1793505600)]
    [InlineData("Atlantic/Azores", 2026, 10, 25, 1792886400)] // 零点出现两次，取第一次
    public void DaysStartWhenTheMacSaysTheyDo(string zone, int year, int month, int day, long start) =>
        Assert.Equal(start, CalendarDay.Bounds(new LocalDay(year, month, day), TimeZoneInfo.FindSystemTimeZoneById(zone)).Start.ToUnixTimeSeconds());

    [Fact]
    public void AllDayAndContinuedEventsComeFirstThenByStartThenByTitle()
    {
        var day = new LocalDay(2026, 12, 29);
        var midnight = new DateTimeOffset(2026, 12, 29, 0, 0, 0, TimeSpan.Zero);
        CalendarEvent Event(string title, double from, double to, bool allDay = false) =>
            new(title, title, midnight.AddHours(from), midnight.AddHours(to), allDay, "c", "c", default);
        CalendarEvent[] all =
        [
            Event("明天", 24, 25), Event("昨天", -2, 0), Event("会 10", 9, 10), Event("会 2", 9, 10), Event("早", 8, 9),
            Event("全天", 0, 24, allDay: true), Event("跨夜", -2, 1),
        ];
        Assert.Equal(["跨夜", "全天", "早", "会 2", "会 10"], CalendarDay.Events(all, day, TimeZoneInfo.Utc).Select(e => e.Title));
    }
}
