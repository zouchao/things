using System.Text;
using Errand.App.Platform;

namespace Errand.App.Tests.Platform;

/// 按脚本回应的假 performer，记下每一个请求。不出网。Swift 的每个测试文件各写了一份，这里合成一份。
internal sealed class FakeHttp(params HttpResponse[] responses) : IHttpPerforming
{
    private readonly Queue<HttpResponse> script = new(responses);

    public List<HttpRequest> Requests { get; } = [];
    public int CallCount => Requests.Count;
    /// 脚本用完还被调用：记一笔，让「不该再请求」的断言看得见。
    public int ExtraCalls { get; private set; }
    public string FallbackBody { get; init; } = "";

    /// 先问它；返回 null 的走脚本，返回响应的不占脚本、也不进 Requests（记在 RoutedRequests）。
    public Func<HttpRequest, HttpResponse?> Route { get; init; } = _ => null;
    public List<HttpRequest> RoutedRequests { get; } = [];

    public Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellation = default)
    {
        cancellation.ThrowIfCancellationRequested();
        if (Route(request) is { } routed)
        {
            RoutedRequests.Add(request);
            return Task.FromResult(routed);
        }
        Requests.Add(request);
        if (script.TryDequeue(out var response)) return Task.FromResult(response);
        ExtraCalls++;
        return Task.FromResult(Reply.Ok(FallbackBody));
    }
}

/// 每次都抛同一个错误。
internal sealed class FailingHttp(Exception error) : IHttpPerforming
{
    public int CallCount { get; private set; }

    public Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellation = default)
    {
        CallCount++;
        return Task.FromException<HttpResponse>(error);
    }
}

internal static class Reply
{
    public static HttpResponse Ok(string body) => With(200, body);

    public static HttpResponse With(int status, string body = "", params (string Name, string Value)[] headers) =>
        new(status, headers.ToDictionary(h => h.Name, h => h.Value), Encoding.UTF8.GetBytes(body));
}

/// 假的浏览器会话：记下打开过的 authorize URL。默认照抄发起来的 state，回一个 code。
internal sealed class FakeWeb : IWebAuthenticating
{
    public List<Uri> Urls { get; } = [];
    public Func<Uri, string> Respond { get; set; } = url => $"msauth.app.errand.dev://auth?code=code-1&state={UrlQuery.Of(url)["state"]}";

    public Task<Uri> AuthenticateAsync(Uri url, string callbackScheme, CancellationToken cancellation = default)
    {
        cancellation.ThrowIfCancellationRequested();
        Urls.Add(url);
        try
        {
            return Task.FromResult(new Uri(Respond(url)));
        }
        catch (GraphAuthError e)
        {
            return Task.FromException<Uri>(e);
        }
    }
}

internal static class UrlQuery
{
    public static IReadOnlyDictionary<string, string> Of(Uri url) => Parse(url.Query.TrimStart('?'));

    /// 表单请求体。
    public static IReadOnlyDictionary<string, string> Form(HttpRequest request) => Parse(Encoding.UTF8.GetString(request.Body ?? []));

    private static Dictionary<string, string> Parse(string text) =>
        text.Split('&', StringSplitOptions.RemoveEmptyEntries).Select(p => p.Split('=', 2))
            .ToDictionary(p => Uri.UnescapeDataString(p[0]), p => Uri.UnescapeDataString(p[1]));
}
