using System.Globalization;
using Errand.App.Platform;
using Errand.App.Platform.Models;

namespace Errand.App.Tests.Platform;

/// 译自 TeamsGraphStoreTests：GET /me/calendarView 抓进缓存，同步读缓存。
/// 钉住：401 抛错但缓存留着、@odata.nextLink 翻页到上限即停、429 退避不重复包装。
public class TeamsGraphStoreTests
{
    private const string NextLink = "https://graph.microsoft.com/v1.0/me/calendarView?$skiptoken=";
    private static readonly DateTimeOffset From = Utc("2026-12-29T00:00:00Z"), To = Utc("2026-12-30T00:00:00Z");
    private static readonly DateTimeOffset FarFrom = Utc("2027-01-05T00:00:00Z"), FarTo = Utc("2027-01-06T00:00:00Z");
    private static readonly TimeZoneInfo Shanghai = TimeZoneInfo.FindSystemTimeZoneById("Asia/Shanghai");

    private readonly InMemorySecretStore secrets = new();
    private readonly FakeWeb web = new();
    private FakeHttp http = new();
    private int changes;

    private static DateTimeOffset Utc(string iso) => DateTimeOffset.Parse(iso, CultureInfo.InvariantCulture);

    private TeamsGraphStore Store(params HttpResponse[] responses) => Store(responses, loggedIn: true);

    /// loggedIn 时直接塞一份有效 token（模拟上次登录留下来的）。token 端点单独应付，http.Requests 里只有 Graph 请求。
    private TeamsGraphStore Store(HttpResponse[] responses, bool loggedIn = true, int eventLimit = 1000, TimeZoneInfo? zone = null, bool retrying = false)
    {
        http = new FakeHttp(responses)
        {
            Route = request => request.Url.Host == "login.microsoftonline.com"
                ? Reply.Ok("""{"access_token":"tok","refresh_token":"ref","expires_in":3600}""") : null,
            FallbackBody = """{"value":[]}""",
        };
        if (loggedIn)
        {
            secrets.Set("tok", "teams", "access");
            secrets.Set("ref", "teams", "refresh");
            secrets.Set((DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 3600).ToString(CultureInfo.InvariantCulture), "teams", "expires");
        }
        var config = new OAuthConfig("client-123");
        var auth = new GraphAuthenticator(new GraphTokenClient(http, config), web, secrets, config);
        // retrying：调用方已经包过退避，数据源不该再包一层。
        IHttpPerforming performer = retrying ? new RetryingHttpClient(http, maxAttempts: 2) : http;
        var store = new TeamsGraphStore(performer, auth, zone ?? TimeZoneInfo.Utc, eventLimit);
        store.OnChange(() => changes++);
        return store;
    }

    private static string Event(string id, string start = "2026-12-29T10:00:00", string end = "2026-12-29T10:30:00",
        string subject = "周会", bool allDay = false, string response = "accepted") => $$"""
        {"id":"{{id}}","subject":"{{subject}}",
         "start":{"dateTime":"{{start}}.0000000","timeZone":"UTC"},
         "end":{"dateTime":"{{end}}.0000000","timeZone":"UTC"},
         "isAllDay":{{(allDay ? "true" : "false")}},"isCancelled":false,
         "responseStatus":{"response":"{{response}}"},
         "onlineMeeting":{"joinUrl":"https://teams.microsoft.com/l/meetup-join/{{id}}"},
         "webLink":"https://outlook.office.com/calendar/item/{{id}}"}
        """;

    private static string Far(string id) => Event(id, "2027-01-05T10:00:00", "2027-01-05T11:00:00");

    private static HttpResponse Page(string[] events, string? next = null) =>
        Reply.Ok($$"""{"value":[{{string.Join(',', events)}}]{{(next is null ? "" : $",\"@odata.nextLink\":\"{next}\"")}}}""");

    private static List<string> Ids(TeamsGraphStore store, DateTimeOffset? from = null, DateTimeOffset? to = null) =>
        [.. store.Events(from ?? From, to ?? To).Select(e => e.Id)];

    // 抓进缓存

    /// 合并 testFetchPopulatesCacheAndFiresChange 和 testEventsReadsCacheSynchronously。
    [Fact]
    public async Task FetchPopulatesCacheAndFiresChange()
    {
        var store = Store(Page([Event("a")]));
        Assert.Empty(Ids(store)); // 抓之前是空的
        Assert.Equal(0, http.CallCount); // 读缓存不发请求
        await store.FetchAsync(From, To);
        var e = Assert.Single(store.Events(From, To));
        Assert.Equal(("a", "周会", "teams"), (e.Id, e.Title, e.CalendarId));
        Assert.Equal(1, changes);
        Assert.Equal(1, http.CallCount);
    }

    [Fact]
    public async Task EventsFiltersByRange()
    {
        var store = Store(Page([Event("in"), Far("later")]));
        await store.FetchAsync(From, To);
        Assert.Equal(["in"], Ids(store));
        Assert.Equal(["later"], Ids(store, FarFrom, FarTo));
        // C# 新增：跨进来的算，只碰到边的不算
        Assert.Equal(["in"], Ids(store, Utc("2026-12-29T10:15:00Z"), Utc("2026-12-29T10:20:00Z")));
        Assert.Empty(Ids(store, Utc("2026-12-29T10:30:00Z"), Utc("2026-12-29T11:00:00Z")));
        Assert.Empty(Ids(store, Utc("2026-12-29T09:00:00Z"), Utc("2026-12-29T10:00:00Z")));
    }

    [Fact]
    public async Task FetchSendsCalendarViewWithBearerAndUtcPrefer()
    {
        var store = Store(Page([]));
        await store.FetchAsync(From.ToOffset(TimeSpan.FromHours(8)), To); // 传进来什么偏移都按 UTC 发
        var request = Assert.Single(http.Requests);
        // 用 calendarView（展开实例），不是 /me/events
        Assert.Equal("https://graph.microsoft.com/v1.0/me/calendarView?startDateTime=2026-12-29T00:00:00Z&endDateTime=2026-12-30T00:00:00Z&$top=1000",
            request.Url.AbsoluteUri);
        Assert.Equal(HttpMethod.Get, request.Method);
        Assert.Equal("Bearer tok", request.Headers["Authorization"]);
        Assert.Equal("outlook.timezone=\"UTC\"", request.Headers["Prefer"]);
    }

    [Theory]
    [InlineData(5000, "1000")] // Graph 的 $top 上限是 1000
    [InlineData(50, "50")] // C# 新增
    public async Task PageSizeNeverExceedsGraphLimit(int eventLimit, string top)
    {
        await Store([Page([])], eventLimit: eventLimit).FetchAsync(From, To);
        Assert.Equal(top, UrlQuery.Of(http.Requests[0].Url)["$top"]);
    }

    // 翻页

    [Fact]
    public async Task PaginatesNextLink()
    {
        var store = Store(Page([Event("a")], NextLink + "page2"), Page([Event("b")]));
        await store.FetchAsync(From, To);
        Assert.Equal(["a", "b"], Ids(store));
        Assert.Equal(2, http.CallCount);
        Assert.Equal(NextLink + "page2", http.Requests[1].Url.AbsoluteUri);
        Assert.Equal("Bearer tok", http.Requests[1].Headers["Authorization"]); // 翻页也要带 token
        Assert.Equal(1, changes); // 全部翻完才通知一次
    }

    [Fact]
    public async Task StopsAtEventLimit()
    {
        // 每页的 nextLink 都不同：只有上限能让它停下来。
        var store = Store([Page([Event("a"), Event("b")], NextLink + "p2"), Page([Event("c"), Event("d")], NextLink + "p3"), Page([Event("e")])], eventLimit: 3);
        await store.FetchAsync(From, To);
        Assert.Equal(2, http.CallCount);
        Assert.Equal(["a", "b", "c"], Ids(store));
    }

    [Fact]
    public async Task StopsWhenNextLinkRepeats()
    {
        var store = Store(Page([Event("a")], NextLink + "same"), Page([Event("b")], NextLink + "same"), Page([Event("c")], NextLink + "same"));
        await store.FetchAsync(From, To);
        Assert.Equal(2, http.CallCount); // 同一个 nextLink 不重复请求
        Assert.Equal(["a", "b"], Ids(store));
    }

    [Fact]
    public async Task StopsWhenPageIsEmpty()
    {
        await Store(Page([], NextLink + "empty"), Page([Event("a")])).FetchAsync(From, To);
        Assert.Equal(1, http.CallCount);
    }

    // 登录状态与 ICalendarEventStore 形状

    [Fact]
    public async Task AccessReflectsLogin()
    {
        var store = Store([], loggedIn: false);
        Assert.Equal(CalendarAccess.NotDetermined, store.Access);
        Assert.Equal(CalendarAccess.Granted, await store.RequestAccessAsync());
        Assert.Equal(CalendarAccess.Granted, store.Access);
    }

    [Fact]
    public async Task RequestAccessCallsLoginAndSurvivesCancel()
    {
        var store = Store([], loggedIn: false);
        web.Respond = _ => throw new GraphAuthError.Cancelled();
        Assert.Equal(CalendarAccess.NotDetermined, await store.RequestAccessAsync()); // 用户取消不抛错、不崩
        Assert.Single(web.Urls);
    }

    [Fact]
    public void CalendarsIsTeams() =>
        Assert.Equal([new CalendarInfo("teams", "Teams", GraphCalendar.Color, "Microsoft Teams")], Store().Calendars());

    [Fact]
    public async Task FetchWithoutLoginThrowsAndSendsNothing()
    {
        var store = Store([Page([Event("a")])], loggedIn: false);
        await Assert.ThrowsAsync<GraphAuthError.NoRefreshToken>(() => store.FetchAsync(From, To));
        Assert.Equal(0, http.CallCount);
        Assert.Empty(web.Urls); // 取数不自动弹浏览器
        Assert.Equal(0, changes);
    }

    // 出错保留缓存

    [Fact]
    public async Task FetchUnauthorizedThrows()
    {
        var store = Store(Page([Event("a")]),
            Reply.With(401, """{"error":{"code":"InvalidAuthenticationToken","message":"Access token has expired."}}"""));
        await store.FetchAsync(From, To);
        var error = await Assert.ThrowsAsync<TeamsGraphError.Http>(() => store.FetchAsync(From, To));
        Assert.Equal((401, "Access token has expired."), (error.Status, error.ServerMessage));
        Assert.Equal(["a"], Ids(store)); // 抛错不清缓存
        Assert.Equal(1, changes); // 失败不通知变更
        Assert.Equal(2, http.CallCount); // 401 不重试
    }

    [Theory]
    [InlineData("not json")]
    [InlineData("[1]")] // C# 新增
    public async Task BadJsonThrowsDecoding(string body)
    {
        await Assert.ThrowsAsync<TeamsGraphError.Decoding>(() => Store(Reply.Ok(body)).FetchAsync(From, To));
        Assert.Equal(0, changes);
    }

    [Fact]
    public async Task TooManyRequestsBacksOffThenSucceeds()
    {
        var store = Store(Reply.With(429, "", ("Retry-After", "0")), Page([Event("a")]));
        await store.FetchAsync(From, To);
        Assert.Equal(2, http.CallCount);
        Assert.Equal(["a"], Ids(store));
    }

    [Fact]
    public async Task DoesNotDoubleWrapRetryingClient()
    {
        var limited = Reply.With(429, "", ("Retry-After", "0"));
        var store = Store([limited, limited, Page([Event("a")])], retrying: true);
        Assert.Equal(429, (await Assert.ThrowsAsync<TeamsGraphError.Http>(() => store.FetchAsync(From, To))).Status);
        Assert.Equal(2, http.CallCount); // 2 次而不是 4 次
    }

    [Fact]
    public void UserMessageExplainsExpiredLogin()
    {
        Assert.Contains("重新登录", new TeamsGraphError.Http(401, "expired").UserMessage);
        Assert.Contains("重新登录", new TeamsGraphError.Http(403, "no").UserMessage);
        Assert.Contains("限流", new TeamsGraphError.Http(429, "slow down").UserMessage);
        Assert.Contains("boom", new TeamsGraphError.Http(500, "boom").UserMessage);
        Assert.Contains("坏 JSON", new TeamsGraphError.Decoding("坏 JSON").UserMessage);
    }

    // 按范围合并缓存

    [Fact]
    public async Task RefetchKeepsOtherWindowsAndReplacesItsOwn()
    {
        var store = Store(Page([Event("a")]), Page([Far("far")]), Page([Event("b")]));
        await store.FetchAsync(From, To);
        await store.FetchAsync(FarFrom, FarTo);
        Assert.Equal(["a"], Ids(store)); // 补抓别的窗口不清掉这个窗口
        Assert.NotNull(store.JoinUrl("a")); // C# 新增：链接跟着会议走
        // 再抓同一个窗口：旧的没了就该消失（会议被取消/挪走）。
        await store.FetchAsync(From, To);
        Assert.Equal(["b"], Ids(store));
        Assert.Equal(["far"], Ids(store, FarFrom, FarTo));
        Assert.Null(store.JoinUrl("a"));
        Assert.NotNull(store.JoinUrl("far"));
    }

    [Fact]
    public async Task RefetchUpdatesTheSameEventInPlace()
    {
        var store = Store(Page([Event("a", subject: "旧标题")]), Page([Event("a", subject: "新标题")]));
        await store.FetchAsync(From, To);
        await store.FetchAsync(From, To);
        Assert.Equal("新标题", Assert.Single(store.Events(From, To)).Title); // 同一个 id 不重复
    }

    /// C# 新增：按开始时间、再按 id 排，不看服务器给的顺序。
    [Fact]
    public async Task TheCacheIsSortedByStartThenId()
    {
        var store = Store(Page([Event("b"), Event("a"), Event("early", "2026-12-29T08:00:00", "2026-12-29T09:00:00")]));
        await store.FetchAsync(From, To);
        Assert.Equal(["early", "a", "b"], Ids(store));
    }

    // 全天事件按用户时区落到那一天

    [Fact]
    public async Task AllDayEventIsAnchoredToTheUserZone()
    {
        var store = Store([Page([Event("holiday", "2026-12-29T00:00:00", "2026-12-30T00:00:00", "元旦假期", allDay: true)])], zone: Shanghai);
        await store.FetchAsync(From, To);
        var e = Assert.Single(store.Events(Utc("2026-12-28T00:00:00Z"), Utc("2026-12-31T00:00:00Z")));
        Assert.True(e.IsAllDay);
        // 用户时区 12-29 的午夜，而不是 UTC 午夜（否则 +08 会跨到两天里）。
        Assert.Equal((Utc("2026-12-28T16:00:00Z"), Utc("2026-12-29T16:00:00Z")), (e.Start, e.End));
        Assert.Single(CalendarDay.Events([e], new LocalDay(2026, 12, 29), Shanghai));
        Assert.Empty(CalendarDay.Events([e], new LocalDay(2026, 12, 30), Shanghai));
    }

    [Fact]
    public async Task TimedEventIsNotReAnchored()
    {
        var store = Store([Page([Event("a")])], zone: Shanghai);
        await store.FetchAsync(From, To);
        Assert.Equal(Utc("2026-12-29T10:00:00Z"), Assert.Single(store.Events(From, To)).Start);
    }

    // 点开用的链接

    [Fact]
    public async Task JoinUrlForEvent()
    {
        var store = Store(Page([Event("a")]));
        await store.FetchAsync(From, To);
        Assert.Equal("https://teams.microsoft.com/l/meetup-join/a", store.JoinUrl("a")?.AbsoluteUri);
        Assert.Null(store.JoinUrl("unknown"));
    }

    [Fact]
    public async Task DeclinedAndCancelledAreOnlyFlaggedNotDropped()
    {
        var store = Store(Page([Event("ok"), Event("no", response: "declined")]));
        await store.FetchAsync(From, To);
        Assert.Equal([("no", true), ("ok", false)], store.Events(From, To).Select(e => (e.Id, e.IsDeclined)));
    }
}
