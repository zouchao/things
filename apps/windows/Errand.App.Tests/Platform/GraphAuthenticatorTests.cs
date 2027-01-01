using System.Globalization;
using Errand.App.Platform;

namespace Errand.App.Tests.Platform;

/// 译自 GraphAuthenticatorTests：浏览器会话、秘密持久化、静默刷新。假浏览器＋假 http＋内存秘密。
/// 钉住：过期→静默刷新；刷新失败→抛错但不清 token、不弹浏览器；用户取消／回调带 error→优雅抛错。
public class GraphAuthenticatorTests
{
    private const string Login = """{"access_token":"acc","refresh_token":"ref","expires_in":3600}""";
    private static readonly DateTimeOffset Now = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);

    private readonly InMemorySecretStore secrets = new();
    private readonly FakeWeb web = new();

    private GraphAuthenticator Authenticator(IHttpPerforming http, string clientId = "client-123")
    {
        var config = new OAuthConfig(clientId, redirectUri: "msauth.app.errand.dev://auth");
        return new GraphAuthenticator(new GraphTokenClient(http, config, () => Now), web, secrets, config, () => Now);
    }

    private string? Stored(string account) => secrets.Get("teams", account);
    private (string?, string?, string?) AllStored => (Stored("access"), Stored("refresh"), Stored("expires"));

    /// 直接塞一份 token（模拟上次运行留下来的）。expires 是相对现在的秒数。
    private void Seed(string access, int? expires, string? refresh)
    {
        secrets.Set(access, "teams", "access");
        if (expires is { } seconds) secrets.Set((Now.ToUnixTimeSeconds() + seconds).ToString(CultureInfo.InvariantCulture), "teams", "expires");
        if (refresh is not null) secrets.Set(refresh, "teams", "refresh");
    }

    // 登录

    /// 合并 testLoginStoresTokens 和 testTokensLiveUnderTeamsServiceAccounts。
    [Fact]
    public async Task LoginStoresTokens()
    {
        var http = new FakeHttp(Reply.Ok(Login));
        var auth = Authenticator(http);
        await auth.LoginAsync();
        Assert.Equal(("acc", "ref", "1800003600"), AllStored);
        Assert.Null(secrets.Get("jira", "token")); // 别写进 Jira 的位置
        Assert.True(auth.IsLoggedIn);
        Assert.Equal("acc", await auth.AccessTokenAsync());
        Assert.Equal(1, http.CallCount); // 有效期内不再请求
    }

    [Fact]
    public async Task LoginUsesPkceAndRandomState()
    {
        var http = new FakeHttp(Reply.Ok(Login));
        await Authenticator(http).LoginAsync();
        var url = Assert.Single(web.Urls);
        Assert.Equal("https://login.microsoftonline.com/common/oauth2/v2.0/authorize", url.GetLeftPart(UriPartial.Path));
        var query = UrlQuery.Of(url);
        var form = UrlQuery.Form(http.Requests[0]);
        Assert.Equal(Pkce.Challenge(form["code_verifier"]), query["code_challenge"]); // 换取时那个 verifier 的 S256
        Assert.Equal("S256", query["code_challenge_method"]);
        Assert.NotEmpty(query["state"]);
        Assert.Equal("code-1", form["code"]);
    }

    [Fact]
    public async Task LoginStateIsFreshEachTime()
    {
        var auth = Authenticator(new FakeHttp(Reply.Ok(Login), Reply.Ok(Login)));
        await auth.LoginAsync();
        await auth.LoginAsync();
        Assert.Equal(2, web.Urls.Select(url => UrlQuery.Of(url)["state"]).Distinct().Count());
    }

    /// C# 新增：授权码里的转义要解开，'+' 照原样（不当成空格），否则换取会失败。
    [Fact]
    public async Task TheCodeIsUnescapedOnce()
    {
        web.Respond = url => $"http://localhost:5001/?code=a%2Bb+c%2541%26d&state={UrlQuery.Of(url)["state"]}&session_state=x";
        var http = new FakeHttp(Reply.Ok(Login));
        await Authenticator(http).LoginAsync();
        Assert.Equal("a+b+c%41&d", UrlQuery.Form(http.Requests[0])["code"]);
    }

    private async Task<T> LoginFails<T>(FakeHttp http, int calls = 0) where T : GraphAuthError
    {
        var auth = Authenticator(http);
        var error = await Assert.ThrowsAsync<T>(() => auth.LoginAsync());
        Assert.Equal((null, null, null), AllStored);
        Assert.False(auth.IsLoggedIn);
        Assert.Equal(calls, http.CallCount);
        return error;
    }

    [Fact]
    public async Task LoginStateMismatchThrows()
    {
        web.Respond = _ => "msauth.app.errand.dev://auth?code=code-1&state=someone-elses-state";
        await LoginFails<GraphAuthError.Callback>(new FakeHttp(Reply.Ok(Login))); // 不该拿 code 去换 token
    }

    [Fact]
    public async Task UserCancelThrowsCancelled()
    {
        web.Respond = _ => throw new GraphAuthError.Cancelled();
        await LoginFails<GraphAuthError.Cancelled>(new FakeHttp(Reply.Ok(Login)));
    }

    [Fact]
    public async Task CallbackErrorThrows()
    {
        web.Respond = url => $"msauth.app.errand.dev://auth?error=access_denied&error_description=user+declined&state={UrlQuery.Of(url)["state"]}";
        var error = await LoginFails<GraphAuthError.Callback>(new FakeHttp(Reply.Ok(Login)));
        Assert.Equal("access_denied user+declined", error.Message); // 带上服务端给的 error
    }

    [Fact]
    public async Task CallbackWithoutCodeThrows()
    {
        web.Respond = url => $"msauth.app.errand.dev://auth?state={UrlQuery.Of(url)["state"]}";
        await LoginFails<GraphAuthError.Callback>(new FakeHttp());
    }

    [Fact]
    public async Task LoginExchangeFailureStoresNothing()
    {
        var error = await LoginFails<GraphAuthError.TokenExchange>(
            new FakeHttp(Reply.With(400, """{"error":"invalid_grant","error_description":"bad code"}""")), calls: 1);
        Assert.Equal("bad code（HTTP 400）", error.Message);
    }

    // access token

    [Fact]
    public async Task AccessTokenReturnsCachedWhenValid()
    {
        Seed("cached", 600, "ref");
        var http = new FakeHttp();
        Assert.Equal("cached", await Authenticator(http).AccessTokenAsync());
        Assert.Equal(0, http.CallCount); // 没过期就不该刷新
        Assert.Empty(web.Urls);
    }

    [Theory]
    [InlineData(-1)]
    [InlineData(0)] // C# 新增：正好到期也算过期
    [InlineData(null)] // testAccessTokenRefreshesWhenExpiresIsMissing
    public async Task AccessTokenRefreshesWhenExpired(int? expires)
    {
        Seed("old", expires, "ref-1");
        var http = new FakeHttp(Reply.Ok("""{"access_token":"fresh","refresh_token":"ref-2","expires_in":3600}"""));
        Assert.Equal("fresh", await Authenticator(http).AccessTokenAsync());
        var form = UrlQuery.Form(Assert.Single(http.Requests));
        Assert.Equal(("refresh_token", "ref-1"), (form["grant_type"], form["refresh_token"]));
        Assert.Equal(("fresh", "ref-2", "1800003600"), AllStored);
        Assert.Empty(web.Urls); // 静默刷新，不开浏览器
    }

    [Fact]
    public async Task RefreshFailureThrowsAndKeepsTokens()
    {
        Seed("old", -1, "ref-1");
        var auth = Authenticator(new FakeHttp(Reply.With(400, """{"error":"invalid_grant","error_description":"refresh token expired"}""")));
        await Assert.ThrowsAsync<GraphAuthError.TokenExchange>(() => auth.AccessTokenAsync());
        // 不清 token：上层保留上次数据＋设置页报错，由用户显式重新登录。
        Assert.Equal(("old", "ref-1", "1799999999"), AllStored);
        Assert.True(auth.IsLoggedIn);
        Assert.Empty(web.Urls); // 刷新失败不自动弹浏览器
    }

    /// C# 新增：断网也映射成 TokenExchange；取消原样抛出去，两种都不动 token。
    [Fact]
    public async Task ANetworkErrorIsMappedButACancellationIsNot()
    {
        Seed("old", -1, "ref-1");
        var error = await Assert.ThrowsAsync<GraphAuthError.TokenExchange>(
            () => Authenticator(new FailingHttp(new HttpRequestException("no route"))).AccessTokenAsync());
        Assert.Equal("no route", error.Message);
        await Assert.ThrowsAnyAsync<OperationCanceledException>(
            () => Authenticator(new FakeHttp()).AccessTokenAsync(new CancellationToken(canceled: true)));
        Assert.Equal(("old", "ref-1", "1799999999"), AllStored);
    }

    [Fact]
    public async Task RefreshKeepsOldRefreshTokenWhenResponseOmitsIt()
    {
        Seed("old", -1, "ref-1");
        await Authenticator(new FakeHttp(Reply.Ok("""{"access_token":"fresh","expires_in":3600}"""))).AccessTokenAsync();
        Assert.Equal(("fresh", "ref-1", "1800003600"), AllStored);
    }

    [Fact]
    public async Task ExpiredWithoutRefreshTokenThrowsNoRefreshToken()
    {
        Seed("old", -1, null);
        var http = new FakeHttp();
        var auth = Authenticator(http);
        await Assert.ThrowsAsync<GraphAuthError.NoRefreshToken>(() => auth.AccessTokenAsync());
        Assert.Equal(0, http.CallCount);
        Assert.False(auth.IsLoggedIn);
    }

    [Fact]
    public async Task NoTokensThrowsAndIsNotLoggedIn()
    {
        var auth = Authenticator(new FakeHttp());
        Assert.False(auth.IsLoggedIn);
        await Assert.ThrowsAsync<GraphAuthError.NoRefreshToken>(() => auth.AccessTokenAsync());
    }

    // 登出

    [Fact]
    public async Task LogoutClears()
    {
        var auth = Authenticator(new FakeHttp(Reply.Ok(Login)));
        await auth.LoginAsync();
        auth.Logout();
        Assert.Equal((null, null, null), AllStored);
        Assert.False(auth.IsLoggedIn);
        auth.Logout(); // 没有 token 时再登出也没事（testLogoutWithoutTokensIsHarmless）
    }

    /// C# 新增：一份删不掉，也要接着删另外两份。
    [Fact]
    public void LogoutKeepsGoingWhenOneSecretCannotBeDeleted()
    {
        var stubborn = new StubbornStore();
        var config = new OAuthConfig("client-123");
        new GraphAuthenticator(new GraphTokenClient(new FakeHttp(), config), web, stubborn, config).Logout();
        Assert.Equal(["access", "refresh", "expires"], stubborn.Attempts);
    }

    private sealed class StubbornStore : ISecretStore
    {
        public List<string> Attempts { get; } = [];
        public void Set(string secret, string service, string account) { }
        public string? Get(string service, string account) => null;
        public void Delete(string service, string account)
        {
            Attempts.Add(account);
            throw new SecretStoreError(5);
        }
    }

    [Theory]
    [InlineData(OAuthConfig.PlaceholderClientId, false)]
    [InlineData("", false)]
    [InlineData("   ", false)]
    [InlineData("client-123", true)]
    public void IsConfiguredIsFalseForThePlaceholderAndBlank(string clientId, bool configured) =>
        Assert.Equal(configured, Authenticator(new FakeHttp(), clientId).IsConfigured);
}
