// Jira 数据源：POST /rest/api/3/search/jql（旧的 /search 已废弃，CHANGE-2046）。
// 移植自 apps/macos/Sources/ErrandPlatform/JiraRestStore.swift。只读：这里只搜索，不建、不改、不转状态。
//
// 几个来自 Jira 官方规范的硬约束：
// - fields 必须显式列，否则只回 id；
// - 翻页靠 nextPageToken ＋ isLast，**没有 total**，所以自己设上限（默认 200 条）；
// - 认证是 preemptive Basic（base64(email:token)），没有 WWW-Authenticate 挑战；
// - 429 按 Retry-After 退避；400/401 一律不重试：连续失败会触发 CAPTCHA。
//
// N63：企业自定义域名（cloud.jira.example.com 这种）的转发层对部分 api3 端点不转发凭据：
// 搜索回 200 但静默空、myself 401。所以 REST 请求前先问 serverInfo 要规范主机（见 RestHostAsync）。
using System.Globalization;
using System.Text;
using System.Text.Json;
using Errand.App.Platform.Models;

namespace Errand.App.Platform;

/// 在界面线程上用（Mac 是 @MainActor）：await 之后回到界面线程，所以这里不写 ConfigureAwait(false)。
public sealed class JiraRestStore : IJiraIssueStore
{
    /// 秘密在 ISecretStore 里的位置：设置页写、这里读，两边用同一对常量。
    public const string SecretService = "jira";
    public const string SecretAccount = "token";

    private static readonly string[] Fields = ["summary", "status", "assignee", "duedate", "priority", "issuetype", "project"];
    /// Jira 单页上限 100。
    private const int MaxPageSize = 100;

    private readonly IHttpPerforming http;
    private readonly ISecretStore secrets;
    private readonly JiraPreferences preferences;
    private readonly int pageLimit;
    /// 规范 REST 主机，**按配置的 site 缓存**（进程内，不落盘）：site 变了就失效；探测失败不缓存，下一次取数再探。
    private (string Site, string Host)? canonical;
    /// 探测撞上的凭证错误（401/403）。退回 SiteHost 之后若搜索「成功但一条都没有」，抛它：
    /// 不然用户看到的是「0 条」的假成功，正是自定义域名静默吞请求的样子。
    private JiraError? probeAuthError;

    public JiraRestStore(IHttpPerforming http, ISecretStore secrets, JiraPreferences preferences, int pageLimit = 200)
    {
        // 调用方已经包过退避就别再包一层（两层会把尝试次数乘起来）。
        this.http = http as RetryingHttpClient ?? new RetryingHttpClient(http);
        this.secrets = secrets;
        this.preferences = preferences;
        this.pageLimit = Math.Max(1, pageLimit);
    }

    public bool IsConfigured =>
        preferences.SiteHost.Length > 0
        && preferences.Email.TrimmedWithNewlines().Length > 0
        && preferences.Jql.TrimmedWithNewlines().Length > 0
        && !string.IsNullOrEmpty(Token);

    private string? Token => secrets.Get(SecretService, SecretAccount);

    public async Task<IReadOnlyList<JiraIssue>> FetchIssuesAsync(CancellationToken cancellation = default)
    {
        if (!IsConfigured || Token is not { } token) throw new JiraError.NotConfigured();
        var authorization = "Basic " + Convert.ToBase64String(Encoding.UTF8.GetBytes($"{preferences.Email}:{token}"));
        var host = await RestHostAsync(authorization, cancellation);
        if (!Uri.TryCreate($"https://{host}/rest/api/3/search/jql", UriKind.Absolute, out var url))
            throw new JiraError.Network($"站点地址无效：{preferences.Site}");

        List<JiraIssue> collected = [];
        string? pageToken = null;
        while (collected.Count < pageLimit)
        {
            var response = await SendAsync(url, authorization, pageToken, cancellation);
            if (!response.IsSuccess) throw new JiraError.Http(response.Status, ServerMessage(response));
            var page = Decode(response.Body);
            var issues = page.Issues ?? [];
            collected.AddRange(issues.Select(Issue));
            if (page.IsLast == true) break;
            // 没有下一页 token、token 不前进、或者这一页是空的：都停，别死循环。
            if (string.IsNullOrEmpty(page.NextPageToken) || page.NextPageToken == pageToken || issues.Count == 0) break;
            pageToken = page.NextPageToken;
        }
        if (collected.Count == 0 && probeAuthError is not null) throw probeAuthError;
        return [.. collected.Take(pageLimit)];
    }

    /// REST 该发去哪台主机（N63）。`GET /rest/api/2/serverInfo` 带同样的 Basic 认证，取 `baseUrl` 的主机：
    /// 自定义域名和规范域名都答得出这个端点，`baseUrl` 是规范的那个。
    /// `displayUrl` 不用：浏览链接继续用用户配置的域名（浏览器里它是好的）。
    /// 探测失败、读不懂、没有 baseUrl：退回配置的 SiteHost。
    private async Task<string> RestHostAsync(string authorization, CancellationToken cancellation)
    {
        var site = preferences.SiteHost;
        // 先清掉上一个站点留下的：命中缓存时下面就直接返回了。
        probeAuthError = null;
        if (canonical is { } cached && cached.Site == site) return cached.Host;
        if (!Uri.TryCreate($"https://{site}/rest/api/2/serverInfo", UriKind.Absolute, out var url)) return site;
        HttpResponse response;
        try
        {
            // 走同一个（带 429 退避的）客户端。
            response = await http.SendAsync(new HttpRequest(HttpMethod.Get, url)
            {
                Headers = new Dictionary<string, string> { ["Accept"] = "application/json", ["Authorization"] = authorization },
            }, cancellation);
        }
        catch (Exception e) when (!e.IsCancellation(cancellation))
        {
            // 传输层失败就退回，错误由后面的搜索照旧报出去。取消则直接抛：不再发搜索。
            return site;
        }
        if (!response.IsSuccess)
        {
            if (response.Status is 401 or 403) probeAuthError = new JiraError.Http(response.Status, ServerMessage(response));
            return site;
        }
        if (JsonFields.ParseObject(response.Body)?.String("baseUrl") is not { } baseUrl
            || !Uri.TryCreate(baseUrl, UriKind.Absolute, out var uri) || uri.Host.Length == 0) return site;
        canonical = (site, uri.Host);
        return uri.Host;
    }

    private async Task<HttpResponse> SendAsync(Uri url, string authorization, string? pageToken, CancellationToken cancellation)
    {
        Dictionary<string, object> body = new()
        {
            ["jql"] = preferences.Jql,
            ["maxResults"] = Math.Min(MaxPageSize, pageLimit),
            ["fields"] = Fields,
        };
        if (pageToken is not null) body["nextPageToken"] = pageToken;
        try
        {
            return await http.SendAsync(new HttpRequest(HttpMethod.Post, url)
            {
                Headers = new Dictionary<string, string>
                {
                    ["Content-Type"] = "application/json",
                    ["Accept"] = "application/json",
                    ["Authorization"] = authorization,
                },
                Body = JsonSerializer.SerializeToUtf8Bytes(body),
            }, cancellation);
        }
        catch (Exception e) when (e is not JiraError && !e.IsCancellation(cancellation))
        {
            throw new JiraError.Network(e.Message, e);
        }
    }

    // 响应

    private static SearchPage Decode(byte[] body)
    {
        try
        {
            var page = JsonSerializer.Deserialize<SearchPage>(body, PageOptions);
            // 序列化器不管数组里的 null。
            return page is not null && page.Issues?.Contains(null!) != true ? page : throw new JsonException("unexpected null");
        }
        catch (JsonException e)
        {
            throw new JiraError.Decoding(e.Message, e);
        }
    }

    /// 设置页要显示 Jira 自己的话（JQL 写错时尤其重要）；没有 errorMessages 就退回状态码的标准说明。
    private static string ServerMessage(HttpResponse response)
    {
        if (JsonFields.ParseObject(response.Body) is { } json)
        {
            var messages = json.Array("errorMessages").Select(m => m.AsString()).ToList();
            if (messages.Count > 0 && !messages.Contains(null)) return string.Join("；", messages);
            var errors = json.Object("errors")?.EnumerateObject().Select(e => (e.Name, Text: e.Value.AsString())).ToList() ?? [];
            if (errors.Count > 0 && errors.TrueForAll(e => e.Text is not null))
                return string.Join("；", errors.OrderBy(e => e.Name, StringComparer.Ordinal).Select(e => $"{e.Name}: {e.Text}"));
        }
        return response.StatusText;
    }

    private static JiraIssue Issue(RawIssue raw)
    {
        var fields = raw.Fields;
        return new JiraIssue(
            Id: raw.Id ?? raw.Key,
            Key: raw.Key,
            Summary: fields.Summary ?? "",
            StatusName: fields.Status?.Name ?? "",
            StatusCategory: fields.Status?.StatusCategory?.Key ?? "",
            Assignee: fields.Assignee?.DisplayName,
            DueDate: LocalDay(fields.Duedate),
            Priority: fields.Priority?.Name,
            IssueType: fields.Issuetype?.Name,
            ProjectKey: fields.Project?.Key);
    }

    /// duedate 是纯日期（yyyy-MM-dd）：不带时刻，也不受本机时区影响。读不懂就当没有。
    private static LocalDay? LocalDay(string? text) =>
        DateOnly.TryParseExact(text, "yyyy-M-d", CultureInfo.InvariantCulture, DateTimeStyles.None, out var day)
            ? new LocalDay(day.Year, day.Month, day.Day) : null;

    // JSON 形状（只取我们要的字段）。没有默认值的是必需的，缺了就报解析错误（同 Swift 的 Decodable）。

    private static readonly JsonSerializerOptions PageOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        RespectRequiredConstructorParameters = true,
        RespectNullableAnnotations = true,
    };

    private sealed record SearchPage(List<RawIssue>? Issues = null, bool? IsLast = null, string? NextPageToken = null);
    private sealed record RawIssue(string Key, RawFields Fields, string? Id = null);
    private sealed record RawFields(
        string? Summary = null, RawStatus? Status = null, RawPerson? Assignee = null, string? Duedate = null,
        RawNamed? Priority = null, RawNamed? Issuetype = null, RawKeyed? Project = null);
    private sealed record RawStatus(string? Name = null, RawKeyed? StatusCategory = null);
    private sealed record RawPerson(string? DisplayName = null);
    private sealed record RawNamed(string? Name = null);
    private sealed record RawKeyed(string? Key = null);
}
