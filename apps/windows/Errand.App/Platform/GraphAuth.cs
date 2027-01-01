// Microsoft Graph 的 OAuth：auth code ＋ PKCE(S256)，public client 没有 secret。
// 移植自 apps/macos/Sources/ErrandPlatform/GraphAuth.swift。只用系统浏览器（见 GraphAuthenticator）＋手动 PKCE，不引 MSAL。
//
// 几个来自 Entra 规范的硬约束：
// - authority＝`common`（工作/学校账号＋个人 Microsoft 账号都能登）；
// - scope 里必须有 `offline_access`，否则不发 refresh_token，过期就只能重新弹浏览器；
// - 只读日历用 delegated `Calendars.Read`，**不需要** OnlineMeetings.Read；
// - token 端点收 form-encoded，不是 JSON。
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Errand.App.Platform;

/// PKCE（RFC 7636）：verifier 留在本机，challenge＝BASE64URL(SHA256(verifier)) 发给授权端点。
public static class Pkce
{
    /// RFC 7636 的 unreserved 字符集（verifier 只能用这些）。
    private const string Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~";

    public static (string Verifier, string Challenge) Generate()
    {
        // 64 个字符：规范允许 43…128，取中间值，熵足够又不会顶到 URL 长度限制。
        var verifier = RandomNumberGenerator.GetString(Alphabet, 64);
        return (verifier, Challenge(verifier));
    }

    public static string Challenge(string verifier) => Base64Url(SHA256.HashData(Encoding.UTF8.GetBytes(verifier)));

    /// base64url：'+'→'-'，'/'→'_'，去掉 '=' padding。
    internal static string Base64Url(byte[] data) => System.Buffers.Text.Base64Url.EncodeToString(data);
}

/// 一个已注册的 Entra public client。client_id 由使用者在设置里填，建造期是占位；能不能拿去登录看 `IsConfigured`。
public sealed class OAuthConfig
{
    /// 占位 client_id：Entra 会拒绝它（AADSTS700038），所以占位时根本不开浏览器。全仓只有这一处定义。
    public const string PlaceholderClientId = "00000000-0000-0000-0000-000000000000";
    /// Mac 的自定义 scheme 回调。Windows 推荐用 loopback（http://localhost:端口），由外壳传进来，见 W1C-REPORT.md。
    public const string DefaultRedirectUri = "msauth.app.errand.dev://auth";
    /// `offline_access` 才发 refresh_token；只要 `Calendars.Read`（会议就在 calendarView 里）。
    public static readonly IReadOnlyList<string> DefaultScopes = ["openid", "profile", "offline_access", "Calendars.Read"];

    private readonly Func<string> clientId;
    private readonly Func<string> redirectUri;

    public string ClientId => clientId();
    public string Authority { get; }
    public string RedirectUri => redirectUri();
    public IReadOnlyList<string> Scopes { get; }

    public OAuthConfig(string clientId, string authority = "common", string redirectUri = DefaultRedirectUri, IReadOnlyList<string>? scopes = null)
        : this(() => clientId, () => redirectUri, authority, scopes) { }

    /// 两个值都是**用的时候**才读：
    /// client_id 来自偏好，用户在设置里填完，下一次授权 URL 和 token 请求就用新值，不用重启应用；
    /// 回调地址在用 loopback 时带着这次登录监听的端口。一次登录里（授权 URL 和换 token）它必须给同一个值，否则 Entra 拒绝。
    public OAuthConfig(Func<string> clientId, Func<string>? redirectUri = null, string authority = "common", IReadOnlyList<string>? scopes = null)
    {
        this.clientId = clientId;
        this.redirectUri = redirectUri ?? (() => DefaultRedirectUri);
        Authority = authority;
        Scopes = scopes ?? DefaultScopes;
    }

    /// 注册过的应用才能登录：空、纯空白、占位都不算配置好（防占位判据，只有这一处）。
    public bool IsConfigured => ClientId.TrimmedWithNewlines() is not ("" or PlaceholderClientId);

    /// 回调的 scheme（RedirectUri 的 scheme 部分）。
    public string CallbackScheme => Uri.TryCreate(RedirectUri, UriKind.Absolute, out var uri) ? uri.Scheme : "";

    /// scope 参数是空格分隔的一串。
    public string ScopeValue => string.Join(' ', Scopes);

    public Uri AuthorizeEndpoint => Endpoint("authorize");
    public Uri TokenEndpoint => Endpoint("token");

    private Uri Endpoint(string name) =>
        new($"https://login.microsoftonline.com/{Uri.EscapeDataString(Authority)}/oauth2/v2.0/{name}");
}

/// 授权端点的 URL（浏览器打开的那个）。
public static class GraphAuthUrl
{
    public static Uri Authorize(OAuthConfig config, string challenge, string state) =>
        new($"{config.AuthorizeEndpoint}?" + FormEncode(
        [
            ("client_id", config.ClientId),
            ("response_type", "code"),
            ("redirect_uri", config.RedirectUri),
            ("response_mode", "query"),
            ("scope", config.ScopeValue),
            ("state", state),
            ("code_challenge", challenge),
            ("code_challenge_method", "S256"),
        ]));

    /// 防 CSRF 的一次性 state：每次登录都不同，回调里必须原样回来。
    public static string RandomState() => Pkce.Base64Url(RandomNumberGenerator.GetBytes(24));

    /// 只留 unreserved 字符，其余百分号转义（空格变 %20）。不转义的话 code 里的 '&'、'=' 会把表单截断。
    internal static string FormEncode(IEnumerable<(string Name, string Value)> fields) =>
        string.Join('&', fields.Select(f => $"{Uri.EscapeDataString(f.Name)}={Uri.EscapeDataString(f.Value)}"));
}

/// 一次换取的结果。ExpiresAt 是绝对时刻（本机时钟 ＋ expires_in）。
public sealed record GraphToken(string AccessToken, string? RefreshToken, DateTimeOffset ExpiresAt)
{
    /// record 默认会把每个字段打出来：token 不能跟着进日志和异常信息。
    public override string ToString() => $"GraphToken {{ ExpiresAt = {ExpiresAt:O} }}";
}

/// token 端点自己的错误。上层（GraphAuthenticator）把它映射成 GraphAuthError.TokenExchange。
public abstract class GraphTokenError : Exception
{
    private GraphTokenError(string message) : base(message) { }

    public sealed class Http(int status, string serverMessage) : GraphTokenError($"{serverMessage}（HTTP {status}）")
    {
        public int Status { get; } = status;
        public string ServerMessage { get; } = serverMessage;
    }

    public sealed class Decoding(string detail) : GraphTokenError(detail);
}

/// 换取和刷新 token。form-encoded POST 到 `login.microsoftonline.com/<authority>/oauth2/v2.0/token`。
public sealed class GraphTokenClient(IHttpPerforming http, OAuthConfig config, Func<DateTimeOffset>? now = null)
{
    private readonly Func<DateTimeOffset> now = now ?? (() => DateTimeOffset.UtcNow);

    public Task<GraphToken> ExchangeAsync(string code, string verifier, CancellationToken cancellation = default) =>
        PostAsync([("grant_type", "authorization_code"), ("code", code), ("code_verifier", verifier), ("redirect_uri", config.RedirectUri)],
            cancellation);

    public Task<GraphToken> RefreshAsync(string refreshToken, CancellationToken cancellation = default) =>
        PostAsync([("grant_type", "refresh_token"), ("refresh_token", refreshToken)], cancellation);

    private async Task<GraphToken> PostAsync((string, string)[] fields, CancellationToken cancellation)
    {
        var form = GraphAuthUrl.FormEncode([.. fields, ("client_id", config.ClientId), ("scope", config.ScopeValue)]);
        var response = await http.SendAsync(new HttpRequest(HttpMethod.Post, config.TokenEndpoint)
        {
            Headers = new Dictionary<string, string>
            {
                ["Content-Type"] = "application/x-www-form-urlencoded",
                ["Accept"] = "application/json",
            },
            Body = Encoding.UTF8.GetBytes(form),
        }, cancellation).ConfigureAwait(false);
        if (!response.IsSuccess) throw new GraphTokenError.Http(response.Status, ServerMessage(response));
        if (JsonFields.ParseObject(response.Body) is not { } json) throw new GraphTokenError.Decoding("token 响应不是 JSON 对象");
        if (json.String("access_token") is not { Length: > 0 } access) throw new GraphTokenError.Decoding("token 响应里没有 access_token");
        return new GraphToken(access, json.String("refresh_token"), now().AddSeconds(ExpiresIn(json.Field("expires_in"))));
    }

    /// expires_in 是秒；没给就按 Entra 的默认一小时算（宁可早一点刷新，也不要拿着过期 token 去请求）。
    private static double ExpiresIn(JsonElement? raw) => raw switch
    {
        { ValueKind: JsonValueKind.Number } number => number.GetDouble(),
        { ValueKind: JsonValueKind.String } text
            when double.TryParse(text.AsString(), NumberStyles.Float, CultureInfo.InvariantCulture, out var seconds) => seconds,
        _ => 3600,
    };

    /// 设置页要显示 Entra 自己的话（AADSTS… 那些码对用户排错有用）。
    private static string ServerMessage(HttpResponse response)
    {
        var json = JsonFields.ParseObject(response.Body);
        if (json?.String("error_description") is { Length: > 0 } description) return description;
        if (json?.String("error") is { Length: > 0 } code) return code;
        return response.StatusText;
    }
}
