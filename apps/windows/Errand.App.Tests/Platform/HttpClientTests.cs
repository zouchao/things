using System.Diagnostics;
using System.Globalization;
using System.Net;
using System.Text;
using Errand.App.Platform;

namespace Errand.App.Tests.Platform;

/// 译自 HTTPClientTests。429 按 Retry-After 退避，到上限放弃，不 hammer。
public class HttpClientTests
{
    private static readonly HttpRequest Request = new(HttpMethod.Get, new Uri("https://example.com/x"));

    private readonly List<double> waits = [];

    private RetryingHttpClient Client(IHttpPerforming inner, int maxAttempts = 4) => new(inner, maxAttempts, (delay, _) =>
    {
        waits.Add(delay.TotalSeconds);
        return Task.CompletedTask;
    });

    private static HttpResponse Limited(string? retryAfter = null) =>
        retryAfter is null ? Reply.With(429) : Reply.With(429, "", ("Retry-After", retryAfter));

    private static double? Delay(HttpResponse response, int attempt, int maxAttempts = 4) =>
        RetryPolicy.Delay(response, attempt, maxAttempts)?.TotalSeconds;

    // 纯函数 RetryPolicy

    [Fact]
    public void RetryPolicyParsesRetryAfterSeconds() => Assert.Equal(7, Delay(Limited("7"), 0));

    [Theory]
    [InlineData(401)]
    [InlineData(400)]
    [InlineData(500)]
    [InlineData(200)]
    public void RetryPolicyNon429IsNull(int status) => Assert.Null(Delay(Reply.With(status), 0));

    [Fact]
    public void RetryPolicyGivesUpAtMax()
    {
        Assert.Null(Delay(Limited("1"), 4)); // maxAttempts = 4
        Assert.NotNull(Delay(Limited("1"), 3));
        Assert.Null(Delay(Limited("1"), 10, 10));
    }

    [Fact]
    public void RetryPolicyFallsBackToExponentialWithoutHeader()
    {
        Assert.Equal([1, 2, 4, 8], Enumerable.Range(0, 4).Select(attempt => Delay(Limited(), attempt)!.Value));
        // 上限 30 秒：等再久也不 hammer，也不无限等。
        Assert.Equal(30, Delay(Limited(), 8, 12));
    }

    [Fact]
    public void RetryPolicyParsesHttpDate()
    {
        var header = DateTimeOffset.UtcNow.AddSeconds(30).ToString("r", CultureInfo.InvariantCulture);
        Assert.InRange(Delay(Limited(header), 0)!.Value, 28, 32);
    }

    [Fact]
    public void RetryPolicyIgnoresUnparseableRetryAfter()
    {
        Assert.Equal(2, Delay(Limited("soon"), 1));
        // 过去的 HTTP-date 不等（也不回负数）。
        Assert.Equal(0, Delay(Limited("Wed, 21 Oct 2015 07:28:00 GMT"), 0));
        Assert.Equal(0, Delay(Limited("-5"), 0));
    }

    [Fact]
    public void HeaderLookupIsCaseInsensitive()
    {
        var response = Reply.With(429, "", ("retry-after", "3"));
        Assert.Equal("3", response.Header("Retry-After"));
        Assert.Equal(3, Delay(response, 0));
        Assert.Null(response.Header("missing"));
    }

    /// C# 新增。期望值来自 Swift 的实际输出；星期几和日期对不上时 .NET 默认会拒收。
    [Theory]
    [InlineData(" 7 ", 7)]
    [InlineData("7.5", 7.5)]
    [InlineData("nan", 0)]
    [InlineData("", 2)]
    [InlineData("21 Oct 2115 07:28:00 GMT", 2)]
    [InlineData("Thu, 21 Oct 2015 07:28:00 GMT", 0)]
    public void RetryAfterReadsLikeTheMac(string header, double seconds) => Assert.Equal(seconds, Delay(Limited(header), 1));

    /// C# 新增：Task.Delay 收到太大的数会抛异常，取数就会莫名失败。
    [Theory]
    [InlineData("1e30")]
    [InlineData("inf")]
    [InlineData("99999999")]
    public async Task AnAbsurdRetryAfterIsStillADelayTheTimerAccepts(string header)
    {
        using var cancel = new CancellationTokenSource();
        var sleeping = Task.Delay(RetryPolicy.Delay(Limited(header), 0)!.Value, cancel.Token);
        Assert.False(sleeping.IsCompleted);
        cancel.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => sleeping);
    }

    // RetryingHttpClient

    [Fact]
    public async Task RetryingClientRetries429ThenSucceeds()
    {
        var http = new FakeHttp(Limited("0"), Reply.With(200));
        Assert.Equal(200, (await Client(http).SendAsync(Request)).Status);
        Assert.Equal(2, http.CallCount);
        Assert.Equal([0], waits);
    }

    [Fact]
    public async Task RetryingClientDoesNotRetry400()
    {
        var refused = Reply.With(400, """{"errorMessages":["JQL syntax error"]}""");
        var http = new FakeHttp(refused);
        Assert.Same(refused, await Client(http).SendAsync(Request)); // 错误体原样交给上层
        Assert.Equal(1, http.CallCount);
        Assert.Empty(waits);
    }

    [Fact]
    public async Task RetryingClientDoesNotRetry401()
    {
        var http = new FakeHttp(Reply.With(401), Reply.With(200));
        Assert.Equal(401, (await Client(http).SendAsync(Request)).Status);
        Assert.Equal(1, http.CallCount); // 凭证失效重试只会招来 CAPTCHA
    }

    [Fact]
    public async Task RetryingClientGivesUpAfterMaxAttempts()
    {
        var http = new FakeHttp(Limited("1"), Limited("1"), Limited("1"), Limited("1"));
        Assert.Equal(429, (await Client(http).SendAsync(Request)).Status); // 放弃时把最后一次响应交回去
        Assert.Equal(4, http.CallCount);
        Assert.Equal(0, http.ExtraCalls);
        Assert.Equal([1, 1, 1], waits); // 最后一次失败后不再等
    }

    [Fact]
    public async Task RetryingClientPropagatesNetworkErrorWithoutRetrying()
    {
        var http = new FailingHttp(new HttpRequestException("boom"));
        await Assert.ThrowsAsync<HttpRequestException>(() => Client(http).SendAsync(Request));
        Assert.Equal(1, http.CallCount);
    }

    /// N73：退避等着的时候集成被关掉：不再发下一次，直接抛取消。
    [Fact]
    public async Task RetryingClientStopsWhenCancelledWhileBackingOff()
    {
        using var cancel = new CancellationTokenSource();
        var http = new IgnoresCancellation(new FakeHttp(Limited("60"), Reply.With(200)));
        var client = new RetryingHttpClient(http, wait: (_, _) =>
        {
            cancel.Cancel();
            return Task.CompletedTask;
        });
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => client.SendAsync(Request, cancel.Token));
        Assert.Equal(1, http.Inner.CallCount); // 关了以后不再发请求
    }

    /// 取消检查必须在退避客户端自己这里：内层不看 token 也不能再发。
    private sealed class IgnoresCancellation(FakeHttp inner) : IHttpPerforming
    {
        public FakeHttp Inner => inner;
        public Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellation = default) => inner.SendAsync(request);
    }

    /// C# 新增：默认的等待真的能被取消打断，不用等满 60 秒。
    [Fact]
    public async Task TheDefaultWaitIsInterruptedByCancellation()
    {
        using var cancel = new CancellationTokenSource();
        var http = new FakeHttp(Limited("60"), Reply.With(200))
        {
            Route = _ =>
            {
                cancel.CancelAfter(50);
                return null;
            },
        };
        var clock = Stopwatch.StartNew();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => new RetryingHttpClient(http).SendAsync(Request, cancel.Token));
        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(20));
        Assert.Equal(1, http.CallCount);
    }

    // SystemHttpClient（本地假 handler，不出网）

    private sealed class StubHandler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> handler) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellation) => handler(request, cancellation);
    }

    private static async Task<HttpResponseMessage> Hang(HttpRequestMessage request, CancellationToken cancellation)
    {
        await Task.Delay(Timeout.Infinite, cancellation);
        throw new InvalidOperationException();
    }

    [Fact]
    public async Task SystemClientMapsStatusHeadersAndBody()
    {
        var client = new SystemHttpClient(new HttpClient(new StubHandler((_, _) =>
        {
            var message = new HttpResponseMessage(HttpStatusCode.Created) { Content = new StringContent("hi", Encoding.UTF8, "application/json") };
            message.Headers.Add("X-Mixed-Case", "v");
            return Task.FromResult(message);
        })));
        var response = await client.SendAsync(Request);
        Assert.Equal(201, response.Status);
        Assert.Equal("hi"u8.ToArray(), response.Body);
        Assert.StartsWith("application/json", response.Headers["content-type"]); // 头名规范化成小写
        Assert.Equal("v", response.Headers["x-mixed-case"]);
    }

    /// C# 新增：请求这一侧。Content-Type 要落到内容头上，同一个请求能发两次（退避要用）。
    [Fact]
    public async Task SystemClientSendsMethodHeadersAndBodyEveryTime()
    {
        List<string> sent = [];
        var client = new SystemHttpClient(new HttpClient(new StubHandler(async (message, _) =>
        {
            sent.Add($"{message.Method} {message.RequestUri} {message.Content!.Headers.ContentType} "
                     + $"{string.Join(",", message.Headers.GetValues("Prefer"))} {await message.Content.ReadAsStringAsync(CancellationToken.None)}");
            return new HttpResponseMessage(HttpStatusCode.OK);
        })));
        var request = new HttpRequest(HttpMethod.Post, new Uri("https://example.invalid/x"))
        {
            Headers = new Dictionary<string, string> { ["Content-Type"] = "application/json", ["Prefer"] = "outlook.timezone=\"UTC\"" },
            Body = "{}"u8.ToArray(),
        };
        await client.SendAsync(request);
        await client.SendAsync(request);
        const string expected = "POST https://example.invalid/x application/json outlook.timezone=\"UTC\" {}";
        Assert.Equal([expected, expected], sent);
    }

    /// C# 新增：HttpClient 把超时也报成取消，要分得清，不然「连不上」会被当成用户关掉了集成。
    [Fact]
    public async Task SystemClientReportsATimeoutAsAnErrorAndACancellationAsACancellation()
    {
        var slow = new SystemHttpClient(new HttpClient(new StubHandler(Hang)) { Timeout = TimeSpan.FromMilliseconds(50) });
        await Assert.ThrowsAsync<TimeoutException>(() => slow.SendAsync(Request));

        using var cancel = new CancellationTokenSource(50);
        var patient = new SystemHttpClient(new HttpClient(new StubHandler(Hang)));
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => patient.SendAsync(Request, cancel.Token));
    }
}
