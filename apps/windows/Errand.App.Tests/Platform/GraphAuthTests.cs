using System.Text;
using Errand.App.Platform;

namespace Errand.App.Tests.Platform;

/// 译自 GraphAuthTests：PKCE、authorize URL、token 换取/刷新。不出网、不弹浏览器。
public class GraphAuthTests
{
    private static readonly DateTimeOffset Now = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);
    private static readonly OAuthConfig Config = new("client-123", redirectUri: "msauth.app.errand.dev://auth");

    private static GraphTokenClient Client(IHttpPerforming http, OAuthConfig? config = null) => new(http, config ?? Config, () => Now);

    // PKCE

    /// RFC7636 附录 B 的向量。
    [Fact]
    public void ChallengeIsBase64UrlSha256() =>
        Assert.Equal("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", Pkce.Challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"));

    /// challenge 没有 padding、'+'、'/'；verifier 在 43…128 之间，只用 unreserved 字符，每次不同。
    /// 合并 Swift 的 testChallengeHasNoPadding…、testGenerateVerifierLength、…UsesUnreservedCharacters、testGenerateIsRandom。
    [Fact]
    public void GeneratedPairsAreWellFormedAndRandom()
    {
        var pairs = Enumerable.Range(0, 64).Select(_ => Pkce.Generate()).ToList();
        Assert.All(pairs, pair =>
        {
            Assert.Matches("^[A-Za-z0-9_-]{43}$", pair.Challenge);
            Assert.Matches("^[A-Za-z0-9._~-]{43,128}$", pair.Verifier);
            Assert.Equal(pair.Challenge, Pkce.Challenge(pair.Verifier));
        });
        Assert.Equal(64, pairs.Select(pair => pair.Verifier).Distinct().Count());
    }

    // 配置与 authorize URL

    [Fact]
    public void DefaultConfigIsCommonWithOfflineAccessAndCalendarsRead()
    {
        var defaults = new OAuthConfig("c");
        Assert.Equal("common", defaults.Authority);
        Assert.Equal(["openid", "profile", "offline_access", "Calendars.Read"], defaults.Scopes);
    }

    [Theory]
    [InlineData("msauth.app.errand.dev://auth", "msauth.app.errand.dev")]
    [InlineData("http://localhost", "http")]
    [InlineData("not a url", "")] // C# 新增，同 Swift 的实际输出
    public void CallbackSchemeComesFromRedirectUri(string redirectUri, string scheme) =>
        Assert.Equal(scheme, new OAuthConfig("c", redirectUri: redirectUri).CallbackScheme);

    [Fact]
    public void AuthorizeUrlHasPkceAndScope()
    {
        var url = GraphAuthUrl.Authorize(Config, "chal", "st");
        Assert.Equal("https://login.microsoftonline.com/common/oauth2/v2.0/authorize", url.GetLeftPart(UriPartial.Path));
        Assert.Equal(new Dictionary<string, string>
        {
            ["client_id"] = "client-123",
            ["response_type"] = "code",
            ["redirect_uri"] = "msauth.app.errand.dev://auth",
            ["response_mode"] = "query",
            ["scope"] = "openid profile offline_access Calendars.Read",
            ["state"] = "st",
            ["code_challenge"] = "chal",
            ["code_challenge_method"] = "S256",
        }, UrlQuery.Of(url));
    }

    [Theory]
    [InlineData("organizations", "/organizations/oauth2/v2.0/authorize")]
    [InlineData("a/b", "/a%2Fb/oauth2/v2.0/authorize")] // C# 新增，同 Swift 的实际输出
    public void AuthorizeUrlFollowsAuthority(string authority, string path) =>
        Assert.Equal(path, GraphAuthUrl.Authorize(new OAuthConfig("c", authority), "chal", "st").AbsolutePath);

    // 换取 token

    [Fact]
    public async Task ExchangeParsesToken()
    {
        var http = new FakeHttp(Reply.Ok("""{"access_token":"acc","refresh_token":"ref","expires_in":3600}"""));
        Assert.Equal(new GraphToken("acc", "ref", Now.AddSeconds(3600)), await Client(http).ExchangeAsync("code-1", "ver-1"));
    }

    [Fact]
    public async Task ExchangePostsFormEncodedAuthorizationCodeGrant()
    {
        var http = new FakeHttp(Reply.Ok("""{"access_token":"acc","expires_in":3600}"""));
        await Client(http).ExchangeAsync("code-1", "ver-1");
        var request = Assert.Single(http.Requests);
        Assert.Equal("https://login.microsoftonline.com/common/oauth2/v2.0/token", request.Url.AbsoluteUri);
        Assert.Equal(HttpMethod.Post, request.Method);
        Assert.Equal("application/x-www-form-urlencoded", request.Headers["Content-Type"]);
        Assert.Equal(new Dictionary<string, string> // public client 没有 secret
        {
            ["grant_type"] = "authorization_code",
            ["code"] = "code-1",
            ["code_verifier"] = "ver-1",
            ["client_id"] = "client-123",
            ["redirect_uri"] = "msauth.app.errand.dev://auth",
            ["scope"] = "openid profile offline_access Calendars.Read",
        }, UrlQuery.Form(request));
    }

    [Fact]
    public async Task RefreshSendsRefreshGrant()
    {
        var http = new FakeHttp(Reply.Ok("""{"access_token":"acc2","refresh_token":"ref2","expires_in":7200}"""));
        Assert.Equal(new GraphToken("acc2", "ref2", Now.AddSeconds(7200)), await Client(http).RefreshAsync("ref-1"));
        Assert.Equal(new Dictionary<string, string>
        {
            ["grant_type"] = "refresh_token",
            ["refresh_token"] = "ref-1",
            ["client_id"] = "client-123",
            ["scope"] = "openid profile offline_access Calendars.Read",
        }, UrlQuery.Form(http.Requests[0]));
    }

    [Fact]
    public async Task RefreshResponseWithoutRefreshTokenIsNull() =>
        Assert.Null((await Client(new FakeHttp(Reply.Ok("""{"access_token":"acc2","expires_in":60}"""))).RefreshAsync("ref-1")).RefreshToken);

    [Fact]
    public async Task FormEncodingEscapesSpecialCharacters()
    {
        var http = new FakeHttp(Reply.Ok("""{"access_token":"acc","expires_in":60}"""));
        await Client(http).ExchangeAsync("a&b=c+d e", "v~._-1");
        var body = Encoding.UTF8.GetString(http.Requests[0].Body!);
        Assert.Contains("code=a%26b%3Dc%2Bd%20e&", body);
        Assert.Contains("code_verifier=v~._-1&", body);
    }

    [Theory]
    [InlineData("""{"access_token":"acc"}""", 3600)]
    [InlineData("""{"access_token":"acc","expires_in":"120"}""", 120)] // C# 新增
    [InlineData("""{"access_token":"acc","expires_in":null}""", 3600)] // C# 新增
    public async Task MissingExpiresInFallsBackToOneHour(string body, int seconds) =>
        Assert.Equal(Now.AddSeconds(seconds), (await Client(new FakeHttp(Reply.Ok(body))).ExchangeAsync("c", "v")).ExpiresAt);

    // 出错

    [Theory]
    [InlineData(400, """{"error":"invalid_grant","error_description":"AADSTS70000: 提供的授权码已过期"}""", "AADSTS70000: 提供的授权码已过期")]
    [InlineData(500, """{"error":"server_error"}""", "server_error")]
    [InlineData(503, "", "Service Unavailable")] // C# 新增
    public async Task NonSuccessThrowsWithServerDescription(int status, string body, string message)
    {
        var http = new FakeHttp(Reply.With(status, body));
        var error = await Assert.ThrowsAsync<GraphTokenError.Http>(() => Client(http).ExchangeAsync("c", "v"));
        Assert.Equal((status, message), (error.Status, error.ServerMessage));
        Assert.Equal(1, http.CallCount); // 不重试
    }

    [Theory]
    [InlineData("""{"expires_in":3600}""")]
    [InlineData("""{"access_token":""}""")] // C# 新增
    [InlineData("not json")]
    public async Task MissingAccessTokenOrBadJsonThrowsDecoding(string body) =>
        await Assert.ThrowsAsync<GraphTokenError.Decoding>(() => Client(new FakeHttp(Reply.Ok(body))).RefreshAsync("ref"));

    [Fact]
    public void TokenIsAValueTypeThatDoesNotPrintItsSecrets()
    {
        var token = new GraphToken("access-secret", "refresh-secret", Now);
        Assert.Equal(new GraphToken("access-secret", "refresh-secret", Now), token);
        Assert.NotEqual(token with { AccessToken = "b" }, token);
        Assert.DoesNotContain("secret", $"{token}"); // C# 新增：record 默认会打印每个字段
    }

    // client_id 有没有真的注册过

    [Theory]
    [InlineData(OAuthConfig.PlaceholderClientId, false)]
    [InlineData("", false)]
    [InlineData("   ", false)]
    [InlineData("  " + OAuthConfig.PlaceholderClientId + "  ", false)]
    [InlineData("client-123", true)]
    [InlineData("  client-123  ", true)]
    public void ThePlaceholderAndBlankClientIdsAreNotConfigured(string clientId, bool configured)
    {
        Assert.Equal("00000000-0000-0000-0000-000000000000", OAuthConfig.PlaceholderClientId);
        Assert.Equal(configured, new OAuthConfig(clientId).IsConfigured);
    }

    /// client_id 是**用的时候**才读的：用户在设置里填完，授权 URL 和 token 请求下一次就用新值，不用重启应用。
    /// C# 新增：回调地址也一样，loopback 的端口每次登录才知道。
    [Fact]
    public async Task TheClientIdAndRedirectUriAreReadWhenTheyAreUsed()
    {
        var (clientId, redirect) = ("first-id", "http://localhost:5001");
        var config = new OAuthConfig(() => clientId, () => redirect);
        var http = new FakeHttp { FallbackBody = """{"access_token":"a","expires_in":3600}""" };
        async Task Check()
        {
            var query = UrlQuery.Of(GraphAuthUrl.Authorize(config, "ch", "st"));
            Assert.Equal((clientId, redirect), (query["client_id"], query["redirect_uri"]));
            await Client(http, config).ExchangeAsync("c", "v");
            var form = UrlQuery.Form(http.Requests[^1]);
            Assert.Equal((clientId, redirect), (form["client_id"], form["redirect_uri"]));
        }
        await Check();
        (clientId, redirect) = ("second-id", "http://localhost:5002");
        await Check();
        Assert.True(config.IsConfigured);
        clientId = OAuthConfig.PlaceholderClientId;
        Assert.False(config.IsConfigured); // 不是构造时算一次的
    }
}
