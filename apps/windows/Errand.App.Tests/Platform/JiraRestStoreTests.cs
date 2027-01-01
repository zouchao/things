using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Errand.App.Platform;
using Errand.App.Platform.Models;

namespace Errand.App.Tests.Platform;

/// 译自 JiraRestStoreTests。假的 performer 回 canned JSON，不出网。
/// 钉住两点：400 透传 Jira 的 errorMessages 且不重试；nextPageToken 翻页到 isLast／上限即停。
public class JiraRestStoreTests
{
    private const string Site = "x.atlassian.net", Custom = "cloud.jira.example.com", Acme = "acme.atlassian.net";
    private const string Jql = "project = PROJ ORDER BY updated DESC";

    private readonly InMemorySecretStore secrets = new();
    private readonly JiraPreferences preferences = new(new InMemoryPreferenceStore())
    {
        Enabled = true, Site = Site, Email = "me@example.com", Jql = Jql,
    };

    public JiraRestStoreTests() => secrets.Set("tok", "jira", "token");

    private JiraRestStore Store(IHttpPerforming http, int pageLimit = 200) => new(http, secrets, preferences, pageLimit);

    /// serverInfo 探测另走一条路：不占搜索脚本，也不进 Requests。默认回 404，走「探测失败 → 退回 SiteHost」。
    private static FakeHttp Http(params HttpResponse[] searches) => Http(Reply.With(404), searches);

    private static FakeHttp Http(HttpResponse serverInfo, HttpResponse[] searches) => new(searches)
    {
        Route = request => request.Url.AbsolutePath == "/rest/api/2/serverInfo" ? serverInfo : null,
        FallbackBody = """{"issues":[],"isLast":true}""",
    };

    /// 按完整 URL 路由：同一个路径在不同主机上回不同的东西，这正是企业自定义域名的形状。
    /// **没登记的 URL 一律 404**，登记成 null 的抛传输层错误。
    private sealed class RoutingHttp(Dictionary<string, HttpResponse?> routes) : IHttpPerforming
    {
        public Dictionary<string, HttpResponse?> Routes => routes;
        public List<HttpRequest> Requests { get; } = [];
        public List<string> Urls => [.. Requests.Select(r => r.Url.AbsoluteUri)];
        public List<HttpRequest> Searches => [.. Requests.Where(r => r.Url.AbsolutePath == "/rest/api/3/search/jql")];

        public Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellation = default)
        {
            Requests.Add(request);
            if (!routes.TryGetValue(request.Url.AbsoluteUri, out var response)) return Task.FromResult(Reply.With(404));
            return response is null ? Task.FromException<HttpResponse>(new HttpRequestException("offline")) : Task.FromResult(response);
        }
    }

    private static string Issue(string key) => """
        {"id":"10001","key":"KEY","fields":{
          "summary":"修一下登录",
          "status":{"name":"In Progress","statusCategory":{"key":"indeterminate"}},
          "assignee":{"displayName":"张三"},
          "duedate":"2026-12-30",
          "priority":{"name":"High"},
          "issuetype":{"name":"Task"},
          "project":{"key":"PROJ"}}}
        """.Replace("KEY", key);

    private static HttpResponse Page(IEnumerable<string> keys, bool isLast = true, string? next = null) => Reply.Ok(
        $$"""{"issues":[{{string.Join(',', keys.Select(Issue))}}],"isLast":{{(isLast ? "true" : "false")}},"nextPageToken":{{(next is null ? "null" : $"\"{next}\"")}}}""");

    private static HttpResponse ServerInfo(string baseUrl, string? displayUrl = null) =>
        Reply.Ok(JsonSerializer.Serialize(new { baseUrl, displayUrl = displayUrl ?? baseUrl, deploymentType = "Cloud" }));

    private static string ProbeUrl(string host) => $"https://{host}/rest/api/2/serverInfo";
    private static string SearchUrl(string host) => $"https://{host}/rest/api/3/search/jql";
    private static List<string> Keys(IEnumerable<JiraIssue> issues) => [.. issues.Select(i => i.Key)];
    private static string Basic(string credentials) => "Basic " + Convert.ToBase64String(Encoding.UTF8.GetBytes(credentials));

    /// 整个搜索请求逐字对照：URL、方法、全部头、请求体的每个键。
    private static void AssertSearchRequest(HttpRequest request, string host = Site, string? pageToken = null)
    {
        Assert.Equal(SearchUrl(host), request.Url.AbsoluteUri);
        Assert.Equal(HttpMethod.Post, request.Method);
        Assert.Equal(new Dictionary<string, string>
        {
            ["Content-Type"] = "application/json", ["Accept"] = "application/json", ["Authorization"] = Basic("me@example.com:tok"),
        }, request.Headers);
        JsonObject expected = new()
        {
            ["jql"] = Jql,
            ["maxResults"] = 100,
            // 必须显式列，否则 Jira 只回 id
            ["fields"] = new JsonArray("summary", "status", "assignee", "duedate", "priority", "issuetype", "project"),
        };
        if (pageToken is not null) expected["nextPageToken"] = pageToken; // 第一页不带
        var body = JsonNode.Parse(request.Body);
        Assert.True(JsonNode.DeepEquals(expected, body), body?.ToJsonString());
    }

    // 映射

    [Fact]
    public async Task MapsFieldsAndDueDate()
    {
        var issue = Assert.Single(await Store(Http(Page(["PROJ-1"]))).FetchIssuesAsync());
        Assert.Equal(new JiraIssue("10001", "PROJ-1", "修一下登录", "In Progress", "indeterminate",
            "张三", new LocalDay(2026, 12, 30), "High", "Task", "PROJ"), issue);
    }

    [Fact]
    public async Task MissingOptionalFieldsBecomeNull()
    {
        var json = """{"issues":[{"id":"2","key":"PROJ-2","fields":{"summary":"没指派","status":{"name":"To Do","statusCategory":{"key":"new"}},"assignee":null,"duedate":null}}],"isLast":true}""";
        var issue = Assert.Single(await Store(Http(Reply.Ok(json))).FetchIssuesAsync());
        Assert.Equal(new JiraIssue("2", "PROJ-2", "没指派", "To Do", "new"), issue);
    }

    /// C# 新增：没有 id 用 key 顶上；duedate 读不懂就当没有，期望值来自 Swift 的实际输出。
    [Theory]
    [InlineData("2026-1-5", "2026-01-05")]
    [InlineData("2026-02-30", null)]
    [InlineData("2026-12-30T00:00", null)]
    [InlineData("", null)]
    public async Task OddIssuesStillMap(string due, string? day)
    {
        var json = $$$"""{"issues":[{"key":"PROJ-3","fields":{"duedate":"{{{due}}}"}}]}""";
        var issue = Assert.Single(await Store(Http(Reply.Ok(json))).FetchIssuesAsync());
        Assert.Equal(("PROJ-3", "", "", ""), (issue.Id, issue.Summary, issue.StatusName, issue.StatusCategory));
        Assert.Equal(day, issue.DueDate?.ToString());
    }

    [Fact]
    public async Task EmptyResultIsNotAnError() => Assert.Empty(await Store(Http(Page([]))).FetchIssuesAsync());

    // 请求形状

    [Fact]
    public async Task SendsExplicitFieldsAndBasicAuth()
    {
        var http = Http(Page(["PROJ-1"]));
        await Store(http).FetchIssuesAsync();
        AssertSearchRequest(Assert.Single(http.Requests));
    }

    [Fact]
    public async Task SiteWithSchemeAndSlashStillBuildsOneUrl()
    {
        preferences.Site = "https://x.atlassian.net/";
        var http = Http(Page([]));
        await Store(http).FetchIssuesAsync();
        Assert.Equal(SearchUrl(Site), http.Requests[0].Url.AbsoluteUri);
    }

    // 翻页

    [Fact]
    public async Task PaginatesUntilIsLast()
    {
        var http = Http(Page(["PROJ-1"], isLast: false, next: "t2"), Page(["PROJ-2"]));
        Assert.Equal(["PROJ-1", "PROJ-2"], Keys(await Store(http).FetchIssuesAsync()));
        Assert.Equal(2, http.CallCount);
        AssertSearchRequest(http.Requests[0]);
        AssertSearchRequest(http.Requests[1], pageToken: "t2");
    }

    [Fact]
    public async Task IsLastStopsEvenWhenATokenComesBack()
    {
        var http = Http(Page(["PROJ-1"], isLast: true, next: "t2"), Page(["PROJ-2"]));
        Assert.Equal(["PROJ-1"], Keys(await Store(http).FetchIssuesAsync()));
        Assert.Equal(1, http.CallCount);
    }

    [Theory]
    [InlineData(120, 3)] // 50+50 还不够 120，第三页取完就停并截断
    [InlineData(100, 2)] // 正好落在上限：不再多请求一页
    public async Task StopsAtPageLimit(int limit, int calls)
    {
        var endless = Enumerable.Range(1, 50).Select(i => $"PROJ-{i}").ToList();
        var http = Http([.. Enumerable.Range(1, 20).Select(i => Page(endless, isLast: false, next: $"more{i}"))]);
        Assert.Equal(limit, (await Store(http, limit).FetchIssuesAsync()).Count);
        Assert.Equal(calls, http.CallCount);
    }

    [Fact]
    public async Task StopsWhenServerRepeatsTheSameToken()
    {
        var http = Http([.. Enumerable.Repeat(Page(["PROJ-1"], isLast: false, next: "same"), 10)]);
        Assert.Equal(2, (await Store(http).FetchIssuesAsync()).Count);
        Assert.Equal(2, http.CallCount); // token 不前进就停，别死循环
    }

    [Fact]
    public async Task StopsWhenPageIsEmpty()
    {
        var http = Http([.. Enumerable.Repeat(Page([], isLast: false, next: "t"), 10)]);
        await Store(http).FetchIssuesAsync();
        Assert.Equal(1, http.CallCount);
    }

    // 错误

    private static Task<JiraError.Http> HttpError(JiraRestStore store) => Assert.ThrowsAsync<JiraError.Http>(() => store.FetchIssuesAsync());

    [Fact]
    public async Task BadRequestThrowsServerMessage()
    {
        var http = Http(Reply.With(400, """{"errorMessages":["JQL syntax error near 'foo'"],"errors":{}}"""));
        var error = await HttpError(Store(http));
        Assert.Equal((400, "JQL syntax error near 'foo'"), (error.Status, error.ServerMessage));
        Assert.Equal("JQL syntax error near 'foo'", error.UserMessage);
        Assert.Equal(1, http.CallCount); // 400 不重试：狂重试会招来 CAPTCHA
    }

    [Fact]
    public async Task UnauthorizedThrowsWithoutRetrying()
    {
        var http = Http(Reply.With(401, "Unauthorized"));
        Assert.Equal(401, (await HttpError(Store(http))).Status);
        Assert.Equal(1, http.CallCount);
    }

    /// 第一行译自 testErrorWithoutMessagesFallsBackToStatusText；其余是 C# 新增：按字段给的错误、几条消息、认不出的形状。
    [Theory]
    [InlineData(500, "", "Internal Server Error")]
    [InlineData(599, "", "HTTP 599")]
    [InlineData(500, """{"errorMessages":["a","b"]}""", "a；b")]
    [InlineData(500, """{"errorMessages":[],"errors":{"b":"2","a":"1"}}""", "a: 1；b: 2")]
    [InlineData(500, """{"errorMessages":[1],"errors":{"a":1}}""", "Internal Server Error")]
    [InlineData(500, "[1]", "Internal Server Error")]
    public async Task ErrorWithoutMessagesFallsBackToStatusText(int status, string body, string message) =>
        Assert.Equal(message, (await HttpError(Store(Http(Reply.With(status, body))))).ServerMessage);

    [Fact]
    public async Task TooManyRequestsBacksOffThenSucceeds()
    {
        var http = Http(Reply.With(429, "", ("Retry-After", "0")), Page(["PROJ-1"]));
        Assert.Equal(["PROJ-1"], Keys(await Store(http).FetchIssuesAsync()));
        Assert.Equal(2, http.CallCount);
    }

    /// 第一行译自 testUnparseableBodyIsADecodingError；其余是 C# 新增：别让空引用之类的异常漏出去。
    [Theory]
    [InlineData("not json at all")]
    [InlineData("null")]
    [InlineData("""{"issues":[null]}""")]
    [InlineData("""{"issues":[{"id":"1","fields":{}}]}""")]
    [InlineData("""{"issues":[{"key":"P-1"}]}""")]
    [InlineData("""{"issues":[{"key":"P-1","fields":null}]}""")]
    [InlineData("""{"issues":[{"key":"P-1","fields":{"summary":"\ud83d"}}]}""")]
    public async Task UnparseableBodyIsADecodingError(string body) =>
        await Assert.ThrowsAsync<JiraError.Decoding>(() => Store(Http(Reply.Ok(body))).FetchIssuesAsync());

    /// C# 新增：Swift 没有单独测。
    [Fact]
    public async Task TransportFailureIsANetworkError()
    {
        var error = await Assert.ThrowsAsync<JiraError.Network>(() => Store(new FailingHttp(new HttpRequestException("no route"))).FetchIssuesAsync());
        Assert.Equal("连不上 Jira：no route", error.UserMessage);
    }

    /// C# 新增：Swift 的取消跟着 Task 走，这里是显式的 token。取消不是「连不上」，也不再发搜索。
    [Fact]
    public async Task CancellationStopsTheFetchInsteadOfBecomingANetworkError()
    {
        using var cancel = new CancellationTokenSource();
        var http = new CancelsItself(cancel);
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => Store(http).FetchIssuesAsync(cancel.Token));
        Assert.Equal([ProbeUrl(Site)], http.Urls);

        using var during = new CancellationTokenSource();
        var searching = new FakeHttp
        {
            Route = request =>
            {
                if (request.Method == HttpMethod.Get) return Reply.With(404);
                during.Cancel();
                throw new OperationCanceledException(during.Token);
            },
        };
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => Store(searching).FetchIssuesAsync(during.Token));
    }

    /// 收到第一个请求就取消，之后不看 token：不再发搜索这一条要由数据源自己保证。
    private sealed class CancelsItself(CancellationTokenSource source) : IHttpPerforming
    {
        public List<string> Urls { get; } = [];

        public Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellation = default)
        {
            Urls.Add(request.Url.AbsoluteUri);
            source.Cancel();
            return Task.FromException<HttpResponse>(new OperationCanceledException(source.Token));
        }
    }

    // 配置

    [Fact]
    public async Task NotConfiguredThrows()
    {
        secrets.Delete("jira", "token");
        var http = Http(Page([]));
        Assert.False(Store(http).IsConfigured);
        await Assert.ThrowsAsync<JiraError.NotConfigured>(() => Store(http).FetchIssuesAsync());
        Assert.Equal(0, http.CallCount);
        Assert.Empty(http.RoutedRequests); // 没配置连 serverInfo 也不发
    }

    [Theory]
    [InlineData(Site, "me@example.com", "q", true)]
    [InlineData("   ", "me@example.com", "q", false)]
    [InlineData(Site, "", "q", false)]
    [InlineData(Site, "me@example.com", "", false)]
    public void MissingSiteOrEmailOrJqlIsNotConfigured(string site, string email, string jql, bool configured)
    {
        (preferences.Site, preferences.Email, preferences.Jql) = (site, email, jql);
        Assert.Equal(configured, Store(Http()).IsConfigured);
    }

    // 规范主机（N63）

    [Fact]
    public async Task SearchUsesServerInfoBaseUrlHost()
    {
        preferences.Site = $"https://{Custom}/";
        var http = new RoutingHttp(new()
        {
            [ProbeUrl(Custom)] = ServerInfo($"https://{Acme}", $"https://{Custom}"),
            [SearchUrl(Custom)] = Page([]), // 转发层对 api3 搜索不转发凭据：200 但静默空
            [SearchUrl(Acme)] = Page(["PROJ-1"]),
        });
        Assert.Equal(["PROJ-1"], Keys(await Store(http).FetchIssuesAsync()));
        Assert.Equal([ProbeUrl(Custom), SearchUrl(Acme)], http.Urls);
        Assert.Equal(HttpMethod.Get, http.Requests[0].Method);
        Assert.Equal(Basic("me@example.com:tok"), http.Requests[0].Headers["Authorization"]); // 探测带同样的认证
        AssertSearchRequest(http.Requests[1], Acme);
    }

    /// 探测失败的各种形状：都退回 SiteHost，搜索请求与没有探测时逐字相同。null 是连不上。
    public static TheoryData<string, int, string?> ProbeFailures => new()
    {
        { "404", 404, "" },
        { "500", 500, "" },
        { "坏 JSON", 200, "not json at all" },
        { "没有 baseUrl", 200, """{"deploymentType":"Cloud"}""" },
        { "baseUrl 空", 200, """{"baseUrl":""}""" },
        { "baseUrl 不是 URL", 200, """{"baseUrl":"not a url"}""" },
        { "baseUrl 没有主机", 200, """{"baseUrl":"https://"}""" },
        { "连不上", 0, null },
    };

    [Theory]
    [MemberData(nameof(ProbeFailures))]
    public async Task ServerInfoFailureFallsBackToSiteHostVerbatim(string name, int status, string? body)
    {
        var http = new RoutingHttp(new()
        {
            [ProbeUrl(Site)] = body is null ? null : Reply.With(status, body),
            [SearchUrl(Site)] = Page(["PROJ-1"]),
        });
        Assert.Equal(["PROJ-1"], Keys(await Store(http).FetchIssuesAsync()));
        Assert.True(http.Urls.SequenceEqual([ProbeUrl(Site), SearchUrl(Site)]), name);
        AssertSearchRequest(http.Requests[1]);
    }

    [Fact]
    public async Task ServerInfoSameHostLeavesSearchUrlAlone()
    {
        var http = new RoutingHttp(new() { [ProbeUrl(Site)] = ServerInfo($"https://{Site}"), [SearchUrl(Site)] = Page(["PROJ-1"]) });
        await Store(http).FetchIssuesAsync();
        Assert.Equal([ProbeUrl(Site), SearchUrl(Site)], http.Urls);
        AssertSearchRequest(http.Requests[1]);
    }

    [Fact]
    public async Task CanonicalHostIsCachedAcrossFetches()
    {
        var http = Http(ServerInfo($"https://{Acme}"), [Page(["PROJ-1"]), Page(["PROJ-2"])]);
        var store = Store(http);
        await store.FetchIssuesAsync();
        await store.FetchIssuesAsync();
        Assert.Single(http.RoutedRequests); // 同一 site 只探一次
        Assert.Equal([Acme, Acme], http.Requests.Select(r => r.Url.Host));
        Assert.Equal(0, http.ExtraCalls);
    }

    [Fact]
    public async Task CacheIsInvalidatedWhenSiteChanges()
    {
        const string other = "other.jira.example.com", otherCanonical = "other.atlassian.net";
        var http = new RoutingHttp(new()
        {
            [ProbeUrl(Custom)] = ServerInfo($"https://{Acme}"),
            [SearchUrl(Acme)] = Page(["PROJ-1"]),
            [ProbeUrl(other)] = ServerInfo($"https://{otherCanonical}"),
            [SearchUrl(otherCanonical)] = Page(["PROJ-2"]),
        });
        preferences.Site = Custom;
        var store = Store(http);
        Assert.Equal(["PROJ-1"], Keys(await store.FetchIssuesAsync()));
        preferences.Site = other;
        Assert.Equal(["PROJ-2"], Keys(await store.FetchIssuesAsync()));
        Assert.Equal([ProbeUrl(Custom), SearchUrl(Acme), ProbeUrl(other), SearchUrl(otherCanonical)], http.Urls);
    }

    [Fact]
    public async Task CacheKeyIsTheNormalizedSite()
    {
        // 用户把 scheme/斜杠补上或去掉：还是同一个站点，不该再探一次。
        var http = Http(ServerInfo($"https://{Acme}"), [Page(["PROJ-1"]), Page(["PROJ-2"])]);
        preferences.Site = $"https://{Site}/";
        var store = Store(http);
        await store.FetchIssuesAsync();
        preferences.Site = Site;
        await store.FetchIssuesAsync();
        Assert.Equal(ProbeUrl(Site), Assert.Single(http.RoutedRequests).Url.AbsoluteUri);
    }

    [Fact]
    public async Task ProbeFailureIsNotCached()
    {
        var http = new RoutingHttp(new() { [SearchUrl(Site)] = Page(["PROJ-1"]) });
        var store = Store(http);
        Assert.Equal(["PROJ-1"], Keys(await store.FetchIssuesAsync()));
        http.Routes[ProbeUrl(Site)] = ServerInfo($"https://{Acme}");
        http.Routes[SearchUrl(Acme)] = Page(["PROJ-2"]);
        Assert.Equal(["PROJ-2"], Keys(await store.FetchIssuesAsync()));
        Assert.Equal([ProbeUrl(Site), SearchUrl(Site), ProbeUrl(Site), SearchUrl(Acme)], http.Urls);
    }

    private RoutingHttp RejectedProbe(string host, HttpResponse search, int status = 401) => new(new()
    {
        [ProbeUrl(host)] = Reply.With(status, """{"errorMessages":["token rejected"]}"""),
        [SearchUrl(host)] = search,
    });

    [Theory]
    [InlineData(401)]
    [InlineData(403)] // C# 新增
    public async Task ServerInfo401WithSilentlyEmptySearchThrowsCredentials(int status)
    {
        // 探测说凭据不行，退回后搜索又是「200 但空」：不能报成「0 条」。
        preferences.Site = Custom;
        var http = RejectedProbe(Custom, Page([]), status);
        var error = await HttpError(Store(http));
        Assert.Equal((status, "token rejected"), (error.Status, error.ServerMessage));
        Assert.Equal(new JiraError.Http(401, "").UserMessage, error.UserMessage);
        Assert.Single(http.Searches); // 仍然退回 SiteHost 试了一次
    }

    [Fact]
    public async Task ProbeAuthErrorDoesNotLeakIntoLaterFetches()
    {
        preferences.Site = Custom;
        var http = RejectedProbe(Custom, Page([]));
        var store = Store(http);
        Assert.Equal(401, (await HttpError(store)).Status);
        // 探测通了、搜索确实是空：这就是真的 0 条，不能再拿上一次的 401 报错。
        http.Routes[ProbeUrl(Custom)] = ServerInfo($"https://{Acme}");
        http.Routes[SearchUrl(Acme)] = Page([]);
        Assert.Empty(await store.FetchIssuesAsync());
    }

    [Fact]
    public async Task ProbeAuthErrorIsClearedWhenReturningToACachedSite()
    {
        // A 正常（主机已缓存）→ B 凭证无效 → 换回 A：A 命中缓存、不再探测，B 的 401 也不能算到它头上。
        var http = RejectedProbe(Custom, Page([]));
        http.Routes[ProbeUrl(Site)] = ServerInfo($"https://{Acme}");
        http.Routes[SearchUrl(Acme)] = Page([]);
        var store = Store(http);
        Assert.Empty(await store.FetchIssuesAsync());
        preferences.Site = Custom;
        Assert.Equal(401, (await HttpError(store)).Status);
        preferences.Site = Site;
        Assert.Empty(await store.FetchIssuesAsync()); // 真的 0 条，不是凭证失效
        Assert.Equal([ProbeUrl(Site), SearchUrl(Acme), ProbeUrl(Custom), SearchUrl(Custom), SearchUrl(Acme)], http.Urls);
    }

    [Fact]
    public async Task ServerInfo401ThenSearch401ReportsSearchError()
    {
        var http = RejectedProbe(Site, Reply.With(401, """{"errorMessages":["search said no"]}"""));
        Assert.Equal("search said no", (await HttpError(Store(http))).ServerMessage); // 搜索自己的错误优先
        Assert.Equal([ProbeUrl(Site), SearchUrl(Site)], http.Urls); // 401 都不重试
    }

    [Fact]
    public async Task ServerInfo401WithWorkingSearchStillReturnsIssues() =>
        Assert.Equal(["PROJ-1"], Keys(await Store(RejectedProbe(Site, Page(["PROJ-1"]))).FetchIssuesAsync()));

    [Fact]
    public async Task PaginationStaysOnCanonicalHost()
    {
        var http = Http(ServerInfo($"https://{Acme}"), [Page(["PROJ-1"], isLast: false, next: "t2"), Page(["PROJ-2"])]);
        Assert.Equal(["PROJ-1", "PROJ-2"], Keys(await Store(http).FetchIssuesAsync()));
        Assert.Single(http.RoutedRequests); // 翻页不再探、也不换主机
        AssertSearchRequest(http.Requests[0], Acme);
        AssertSearchRequest(http.Requests[1], Acme, "t2");
    }

    [Fact]
    public async Task ProbeBacksOffOn429ThenFallsBack()
    {
        var http = Http(Reply.With(429, "", ("Retry-After", "0")), [Page(["PROJ-1"])]);
        Assert.Equal(["PROJ-1"], Keys(await Store(http).FetchIssuesAsync()));
        Assert.Equal(4, http.RoutedRequests.Count); // maxAttempts=4
        Assert.Equal(SearchUrl(Site), http.Requests[0].Url.AbsoluteUri);
    }

    /// C# 新增：调用方已经包过退避就不再包一层（Swift 只在 Teams 那边测了）。
    [Fact]
    public async Task DoesNotDoubleWrapRetryingClient()
    {
        var http = Http([.. Enumerable.Repeat(Reply.With(429, "", ("Retry-After", "0")), 10)]);
        Assert.Equal(429, (await HttpError(Store(new RetryingHttpClient(http, maxAttempts: 2)))).Status);
        Assert.Equal(2, http.CallCount);
    }
}
