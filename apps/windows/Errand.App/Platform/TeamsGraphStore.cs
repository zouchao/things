// Teams 会议的数据源：GET /me/calendarView 抓进缓存，列表同步读缓存。
// 移植自 apps/macos/Sources/ErrandPlatform/TeamsGraphStore.swift。Events(from, to) 不发请求：网络绝不阻塞界面线程。
//
// 几个硬约束：
// - 用 calendarView（展开后的实例），**不用** /me/events（那给 seriesMaster）；
// - `Prefer: outlook.timezone="UTC"` 让 start/end 回 UTC，解析简单；$top ≤ 1000；
// - @odata.nextLink 翻页到上限即停（重复的链接、空页也停，别死循环）；
// - 429 走 RetryingHttpClient 退避；**调用方已经包过就不再包**；
// - 401 抛错，**不清缓存**（上层保留上次数据＋设置页报错）；
// - RequestAccessAsync 会开浏览器，服务**不自动调它**（登录只由设置页按钮触发）。
using System.Globalization;
using Errand.App.Platform.Models;

namespace Errand.App.Platform;

/// Graph 请求自己的错误。UserMessage 是给设置页的兜底文案（由界面再本地化）。
public abstract class TeamsGraphError : Exception
{
    private TeamsGraphError(string message) : base(message) { }

    public sealed class Http(int status, string serverMessage) : TeamsGraphError($"HTTP {status}: {serverMessage}")
    {
        public int Status { get; } = status;
        public string ServerMessage { get; } = serverMessage;
    }

    public sealed class Decoding(string detail) : TeamsGraphError(detail);

    public string UserMessage => this switch
    {
        Http { Status: 401 or 403 } => "Microsoft 登录已过期或权限不足，请在设置里重新登录。",
        Http { Status: 429 } => "Teams 请求被限流，稍后再试。",
        Http e => $"读取 Teams 日历失败（HTTP {e.Status}）：{e.ServerMessage}",
        _ => $"Teams 返回的数据无法解析：{Message}",
    };
}

/// 在界面线程上用（Mac 是 @MainActor）：缓存在 await 之后改，要回到界面线程，所以这里不写 ConfigureAwait(false)。
public sealed class TeamsGraphStore : ICalendarEventStore
{
    /// Graph 单页上限。
    private const int MaxPageSize = 1000;

    private readonly IHttpPerforming http;
    private readonly GraphAuthenticator auth;
    private readonly TimeZoneInfo zone;
    private readonly int eventLimit;
    /// 抓到的会议（按开始时间排）。读它是同步的。
    private List<CalendarEvent> cache = [];
    /// event id → 点开用的链接。CalendarEvent 没有 URL 字段，所以链接存在这里。
    private Dictionary<string, Uri> links = [];
    private Action? changeHandler;

    public TeamsGraphStore(IHttpPerforming http, GraphAuthenticator auth, TimeZoneInfo? zone = null, int eventLimit = 1000)
    {
        // 调用方已经包过退避就别再包一层（两层会把尝试次数乘起来）。
        this.http = http as RetryingHttpClient ?? new RetryingHttpClient(http);
        this.auth = auth;
        this.zone = zone ?? TimeZoneInfo.Local;
        this.eventLimit = Math.Max(1, eventLimit);
    }

    // ICalendarEventStore

    /// 登录了就算「有权限」。没登录是 NotDetermined（不是 Denied：用户还没决定过）。
    public CalendarAccess Access => auth.IsLoggedIn ? CalendarAccess.Granted : CalendarAccess.NotDetermined;

    /// 唯一的浏览器入口。**只应由设置页的登录按钮显式调用**；登录不成不抛错，照旧 NotDetermined。
    public async Task<CalendarAccess> RequestAccessAsync(CancellationToken cancellation = default)
    {
        try
        {
            await auth.LoginAsync(cancellation);
        }
        catch (Exception e) when (!e.IsCancellation(cancellation))
        {
        }
        return Access;
    }

    /// 只有一个虚拟日历。
    public IReadOnlyList<CalendarInfo> Calendars() =>
        [new CalendarInfo(GraphCalendar.Id, GraphCalendar.Title, GraphCalendar.Color, "Microsoft Teams")];

    /// 读缓存：跨进这段范围的也算。已拒绝/已取消**只打标**，隐藏交给 CalendarDay.Events。
    public IReadOnlyList<CalendarEvent> Events(DateTimeOffset from, DateTimeOffset to) => [.. cache.Where(e => Overlaps(e, from, to))];

    public void OnChange(Action handler) => changeHandler = handler;

    // 取数

    /// 抓 [from, to) 的会议进缓存，完成后通知一次。失败原样抛（缓存不动，也不通知）。
    public async Task FetchAsync(DateTimeOffset from, DateTimeOffset to, CancellationToken cancellation = default)
    {
        var token = await auth.AccessTokenAsync(cancellation);
        var url = ViewUrl(from, to);
        List<CalendarEvent> collected = [];
        Dictionary<string, Uri> freshLinks = [];
        HashSet<string> seenLinks = [];
        while (true)
        {
            var response = await SendAsync(url, token, cancellation);
            if (!response.IsSuccess) throw new TeamsGraphError.Http(response.Status, ServerMessage(response));
            if (JsonFields.ParseObject(response.Body) is not { } json) throw new TeamsGraphError.Decoding("calendarView 响应不是 JSON 对象");
            var page = GraphEventMapping.Events(json);
            collected.AddRange(page.Select(Anchored));
            foreach (var (id, link) in GraphEventMapping.Links(json)) freshLinks[id] = link;
            // 到上限、没有下一页、这一页是空的、或者服务器把同一个链接又给回来：都停。
            if (collected.Count >= eventLimit || page.Count == 0
                || json.String("@odata.nextLink") is not { } next || !seenLinks.Add(next)
                || !Uri.TryCreate(next, UriKind.Absolute, out var nextUrl)) break;
            url = nextUrl;
        }
        Merge(collected.Take(eventLimit), freshLinks, from, to);
        changeHandler?.Invoke();
    }

    /// 点开一行用哪个链接（Teams joinUrl，没有就 Outlook webLink）。
    public Uri? JoinUrl(string eventId) => links.GetValueOrDefault(eventId);

    // 缓存合并

    private static bool Overlaps(CalendarEvent e, DateTimeOffset from, DateTimeOffset to) => e.Start < to && e.End > from;

    /// 只替换这次抓的范围：别的天留着（上层会按需补抓窗口外的日期）。同一个 id 以新数据为准。
    private void Merge(IEnumerable<CalendarEvent> events, Dictionary<string, Uri> freshLinks, DateTimeOffset from, DateTimeOffset to)
    {
        Dictionary<string, CalendarEvent> byId = [];
        foreach (var e in cache.Where(e => !Overlaps(e, from, to)).Concat(events)) byId[e.Id] = e;
        cache = [.. byId.Values.OrderBy(e => e.Start).ThenBy(e => e.Id, StringComparer.Ordinal)];
        foreach (var (id, link) in links)
            if (byId.ContainsKey(id)) freshLinks.TryAdd(id, link);
        links = freshLinks;
    }

    /// 全天会议：Graph 按我们请求的 UTC 回午夜，那是「日历上的那一天」。换算成用户时区那一天的午夜，
    /// 否则在 +08 这样的时区里一条全天会议会跨进两天。有时刻的会议不动（绝对时刻本来就对）。
    private CalendarEvent Anchored(CalendarEvent e) => !e.IsAllDay ? e : e with { Start = LocalMidnight(e.Start), End = LocalMidnight(e.End) };

    private DateTimeOffset LocalMidnight(DateTimeOffset utcMidnight) =>
        CalendarDay.Bounds(CalendarDay.Day(utcMidnight, TimeZoneInfo.Utc), zone).Start;

    // 请求

    private Uri ViewUrl(DateTimeOffset from, DateTimeOffset to) =>
        new("https://graph.microsoft.com/v1.0/me/calendarView"
            + $"?startDateTime={Timestamp(from)}&endDateTime={Timestamp(to)}&$top={Math.Min(MaxPageSize, eventLimit)}");

    private Task<HttpResponse> SendAsync(Uri url, string token, CancellationToken cancellation) =>
        http.SendAsync(new HttpRequest(HttpMethod.Get, url)
        {
            Headers = new Dictionary<string, string>
            {
                ["Authorization"] = $"Bearer {token}",
                // 让 Graph 回 UTC：start/end 的 timeZone 就是 "UTC"，映射不用管 Windows 时区名。
                ["Prefer"] = "outlook.timezone=\"UTC\"",
                ["Accept"] = "application/json",
            },
        }, cancellation);

    private static string Timestamp(DateTimeOffset date) =>
        date.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);

    /// 设置页要显示 Graph 自己的话。
    private static string ServerMessage(HttpResponse response)
    {
        var error = JsonFields.ParseObject(response.Body)?.Object("error");
        if (error?.String("message") is { Length: > 0 } message) return message;
        if (error?.String("code") is { Length: > 0 } code) return code;
        return response.StatusText;
    }
}
