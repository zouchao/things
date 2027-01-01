// HTTP 客户端与退避（Jira/Teams 共用）。移植自 apps/macos/Sources/ErrandPlatform/HTTPClient.swift。
// 契约很小：发一个请求，回状态码＋头＋体，数据源在单测里用假的 performer 跑，不出网。
//
// 退避：只有 429 才重试，按 Retry-After（秒数或 HTTP-date）等；没有这个头就指数退避（1、2、4、8…上限 30 秒）；
// 到 maxAttempts 就放弃，把最后一次响应交回上层。400/401 一律不重试：Jira 连续失败会触发 CAPTCHA。
//
// 取消：Swift 的取消跟着 Task 走，这里每个异步方法都收 CancellationToken，取消时抛 OperationCanceledException。
using System.Globalization;
using System.Net;

namespace Errand.App.Platform;

/// 一个请求。不用 HttpRequestMessage：那个只能发一次，退避重试要把同一个请求再发一遍。
public sealed record HttpRequest(HttpMethod Method, Uri Url)
{
    public IReadOnlyDictionary<string, string> Headers { get; init; } = new Dictionary<string, string>();
    public byte[]? Body { get; init; }
}

/// 一次响应。头名规范化成小写（SystemHttpClient 那边），读取用 `Header` 做大小写无关的查找。
public sealed record HttpResponse(int Status, IReadOnlyDictionary<string, string> Headers, byte[] Body)
{
    public string? Header(string name) =>
        Headers.FirstOrDefault(h => h.Key.Equals(name, StringComparison.OrdinalIgnoreCase)).Value;

    public bool IsSuccess => Status is >= 200 and < 300;

    /// 服务端没给说明时的兜底文字（「Bad Request」）。对应 Swift 的 HTTPURLResponse.localizedString(forStatusCode:)。
    internal string StatusText
    {
        get
        {
            using var message = new HttpResponseMessage((HttpStatusCode)Status);
            return string.IsNullOrEmpty(message.ReasonPhrase) ? $"HTTP {Status}" : message.ReasonPhrase;
        }
    }
}

public interface IHttpPerforming
{
    Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellation = default);
}

/// 系统 HttpClient 的包装，对应 Mac 的 URLSessionHTTPClient。网络错误原样抛（HttpRequestException、TimeoutException），
/// 由上层映射成自己的错误类型。整个应用共用一个实例。
public sealed class SystemHttpClient : IHttpPerforming
{
    private readonly HttpClient client;

    public SystemHttpClient() : this(new HttpClient(new SocketsHttpHandler
    {
        AutomaticDecompression = DecompressionMethods.All,
        // 应用一开就是几天：定期换连接，换了网络或 DNS 之后不会一直连旧地址。
        PooledConnectionLifetime = TimeSpan.FromMinutes(5),
    })
    {
        Timeout = TimeSpan.FromSeconds(60),
        // URLSession 会自己带上应用名，.NET 默认什么都不发，有的网关会拒收。
        DefaultRequestHeaders = { { "User-Agent", "Errand" } },
    })
    { }

    public SystemHttpClient(HttpClient client) => this.client = client;

    public async Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellation = default)
    {
        using var message = new HttpRequestMessage(request.Method, request.Url);
        if (request.Body is { } body) message.Content = new ByteArrayContent(body);
        foreach (var (name, value) in request.Headers)
            // Content-Type 这类头只能放在内容上。
            if (!message.Headers.TryAddWithoutValidation(name, value)) message.Content?.Headers.TryAddWithoutValidation(name, value);
        try
        {
            using var response = await client.SendAsync(message, cancellation).ConfigureAwait(false);
            var bytes = await response.Content.ReadAsByteArrayAsync(cancellation).ConfigureAwait(false);
            Dictionary<string, string> headers = [];
            foreach (var (name, values) in response.Headers.Concat(response.Content.Headers))
                headers[name.ToLowerInvariant()] = string.Join(", ", values);
            return new HttpResponse((int)response.StatusCode, headers, bytes);
        }
        catch (OperationCanceledException e) when (!cancellation.IsCancellationRequested)
        {
            // HttpClient 把超时也报成「取消」。这是网络错误，不能让上层当成用户关掉了集成。
            throw new TimeoutException(e.InnerException?.Message ?? e.Message, e);
        }
    }
}

internal static class Cancellation
{
    /// 是调用方自己取消的，不是别的失败。取消原样往外抛，不包成「连不上」之类的错误。
    public static bool IsCancellation(this Exception e, CancellationToken cancellation) =>
        e is OperationCanceledException && cancellation.IsCancellationRequested;
}

/// 纯函数：这次响应之后该等多久再试，null = 不再试。
public static class RetryPolicy
{
    /// 没有 Retry-After 时的指数退避上限。
    public static readonly TimeSpan MaxBackoff = TimeSpan.FromSeconds(30);

    /// Task.Delay 能等的上限（约 24 天）。服务器给出更大的数时截到这里，不让它抛异常。
    private static readonly TimeSpan MaxDelay = TimeSpan.FromMilliseconds(int.MaxValue);

    public static TimeSpan? Delay(HttpResponse response, int attempt, int maxAttempts = 4)
    {
        if (response.Status != 429 || attempt >= maxAttempts) return null;
        if (response.Header("Retry-After")?.Trimmed() is { } header)
        {
            if (double.TryParse(header, NumberStyles.Float, CultureInfo.InvariantCulture, out var seconds)) return Clamp(seconds);
            if (HttpDate(header) is { } date) return Clamp((date - DateTimeOffset.UtcNow).TotalSeconds);
        }
        return TimeSpan.FromSeconds(Math.Min(Math.Pow(2, attempt), MaxBackoff.TotalSeconds));
    }

    /// 负数和 NaN 都算不等。
    private static TimeSpan Clamp(double seconds) =>
        !(seconds > 0) ? TimeSpan.Zero : seconds >= MaxDelay.TotalSeconds ? MaxDelay : TimeSpan.FromSeconds(seconds);

    /// RFC 1123（HTTP-date 的首选格式）：`Wed, 21 Oct 2015 07:28:00 GMT`。
    /// 星期几单独去掉：.NET 会因为它和日期对不上而拒收，Mac 不会。
    private static DateTimeOffset? HttpDate(string text) =>
        text.Split(", ", 2) is [{ Length: 3 }, var date]
        && DateTimeOffset.TryParseExact(date, "d MMM yyyy HH:mm:ss 'GMT'", CultureInfo.InvariantCulture,
            DateTimeStyles.AssumeUniversal, out var value) ? value : null;
}

/// 给任何 performer 加上 429 退避。`wait` 可注入：测试里记录等了多久，不真睡。
public sealed class RetryingHttpClient(
    IHttpPerforming inner, int maxAttempts = 4, Func<TimeSpan, CancellationToken, Task>? wait = null) : IHttpPerforming
{
    private readonly Func<TimeSpan, CancellationToken, Task> wait = wait ?? Task.Delay;

    public async Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellation = default)
    {
        for (var attempt = 0; ; attempt++)
        {
            var response = await inner.SendAsync(request, cancellation).ConfigureAwait(false);
            // 最后一次尝试之后不再等：maxAttempts 是总共发几次，不是重试几次。
            if (attempt + 1 >= maxAttempts || RetryPolicy.Delay(response, attempt, maxAttempts) is not { } delay) return response;
            await wait(delay, cancellation).ConfigureAwait(false);
            // 等的时候被取消了（集成关掉，N73）：不再发下一次。
            cancellation.ThrowIfCancellationRequested();
        }
    }
}
