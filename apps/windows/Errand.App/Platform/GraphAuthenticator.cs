// Microsoft 登录的会话层：开系统浏览器 → 校验回调 → 换 token → 存秘密 → 过期静默刷新。
// 移植自 apps/macos/Sources/ErrandPlatform/GraphAuthenticator.swift，去掉 ASWebAuthenticationSession。
//
// 两条硬约束：
// - 读 token 绝不弹浏览器。过期就用 refresh_token 静默换新的；刷新也失败就抛错，
//   **不清掉已有 token**、不自动开浏览器：上层保留上次缓存并在设置页给「重新登录」，由用户点。
// - 用户取消、回调带 error 都优雅抛错（IsLoggedIn 仍为 false），不崩、不死循环。
using System.Globalization;

namespace Errand.App.Platform;

/// 一次浏览器会话：打开 authorize URL，回回调 URL。真实实现留给 A2w（系统浏览器＋loopback 监听，见 W1C-REPORT.md）。
/// 用户放弃时抛 GraphAuthError.Cancelled；打不开浏览器、没有回调抛 GraphAuthError.Callback。
public interface IWebAuthenticating
{
    Task<Uri> AuthenticateAsync(Uri url, string callbackScheme, CancellationToken cancellation = default);
}

public abstract class GraphAuthError : Exception
{
    private GraphAuthError(string message, Exception? inner = null) : base(message, inner) { }

    /// 用户放弃了登录。
    public sealed class Cancelled() : GraphAuthError("sign-in cancelled");

    /// 回调本身有问题：带 error、state 不匹配、没有 code。Swift 的 `.callbackError`。
    public sealed class Callback(string detail) : GraphAuthError(detail);

    /// 换取或刷新 token 失败（服务端的话原样带上）。
    public sealed class TokenExchange(string detail, Exception? inner = null) : GraphAuthError(detail, inner);

    /// 没有 refresh_token：只能由用户重新登录。
    public sealed class NoRefreshToken() : GraphAuthError("no refresh token");
}

/// 登录状态与 access token。token 存 ISecretStore（service "teams"，account access/refresh/expires）。
/// 在界面线程上用（Mac 是 @MainActor），所以这里不写 ConfigureAwait(false)。
public sealed class GraphAuthenticator(
    GraphTokenClient tokenClient, IWebAuthenticating web, ISecretStore secrets, OAuthConfig config, Func<DateTimeOffset>? now = null)
{
    public const string SecretService = "teams";
    public const string AccessAccount = "access";
    public const string RefreshAccount = "refresh";
    public const string ExpiresAccount = "expires";

    private readonly Func<DateTimeOffset> now = now ?? (() => DateTimeOffset.UtcNow);

    /// client_id 是不是注册过的应用（占位/空都不算）。判据在 `OAuthConfig.IsConfigured`，
    /// 这里只转出去：服务据此决定要不要开浏览器。
    public bool IsConfigured => config.IsConfigured;

    /// 有 access token，且要么还没过期、要么有 refresh_token 能静默续。
    /// 刷新失败后这里仍是 true：凭证还在，设置页据此给「重新登录」，列表继续显示上次缓存。
    public bool IsLoggedIn =>
        !string.IsNullOrEmpty(Secret(AccessAccount)) && (ExpiresAt > now() || !string.IsNullOrEmpty(Secret(RefreshAccount)));

    /// 唯一的浏览器入口：只由设置页的「登录 Microsoft」按钮显式调用。
    public async Task LoginAsync(CancellationToken cancellation = default)
    {
        var (verifier, challenge) = Pkce.Generate();
        var state = GraphAuthUrl.RandomState();
        var url = GraphAuthUrl.Authorize(config, challenge, state);
        var callback = await web.AuthenticateAsync(url, config.CallbackScheme, cancellation);
        var items = QueryItems(callback);
        if (items.GetValueOrDefault("error") is { Length: > 0 } error)
            throw new GraphAuthError.Callback($"{error} {items.GetValueOrDefault("error_description")}".TrimEnd());
        if (items.GetValueOrDefault("state") != state) throw new GraphAuthError.Callback("回调的 state 与本次登录不一致，已丢弃");
        if (items.GetValueOrDefault("code") is not { Length: > 0 } code) throw new GraphAuthError.Callback("回调里没有授权码");
        await StoreAsync(() => tokenClient.ExchangeAsync(code, verifier, cancellation), cancellation);
    }

    /// 有效的 access token。过期→静默刷新；没有 refresh_token 或刷新失败→抛错（不清 token、不开浏览器）。
    public async Task<string> AccessTokenAsync(CancellationToken cancellation = default)
    {
        if (Secret(AccessAccount) is { Length: > 0 } access && ExpiresAt > now()) return access;
        if (Secret(RefreshAccount) is not { Length: > 0 } refresh) throw new GraphAuthError.NoRefreshToken();
        return (await StoreAsync(() => tokenClient.RefreshAsync(refresh, cancellation), cancellation)).AccessToken;
    }

    public void Logout()
    {
        foreach (var account in (string[])[AccessAccount, RefreshAccount, ExpiresAccount])
        {
            try
            {
                secrets.Delete(SecretService, account);
            }
            catch (SecretStoreError)
            {
                // 一份删不掉也要接着删另外两份。
            }
        }
    }

    // 秘密存储里的三份

    private string? Secret(string account) => secrets.Get(SecretService, account);

    private DateTimeOffset? ExpiresAt =>
        double.TryParse(Secret(ExpiresAccount), NumberStyles.Float, CultureInfo.InvariantCulture, out var seconds)
            ? DateTimeOffset.UnixEpoch.AddSeconds(seconds) : null;

    /// 换取（或刷新）并存下来。除了取消，失败一律映射成 GraphAuthError.TokenExchange。
    private async Task<GraphToken> StoreAsync(Func<Task<GraphToken>> request, CancellationToken cancellation)
    {
        try
        {
            var token = await request();
            secrets.Set(token.AccessToken, SecretService, AccessAccount);
            secrets.Set((token.ExpiresAt - DateTimeOffset.UnixEpoch).TotalSeconds.ToString(CultureInfo.InvariantCulture), SecretService, ExpiresAccount);
            // 响应没带新的 refresh_token 就留着旧的：清掉会让下一次过期只能重新弹浏览器。
            if (!string.IsNullOrEmpty(token.RefreshToken)) secrets.Set(token.RefreshToken, SecretService, RefreshAccount);
            return token;
        }
        catch (Exception e) when (!e.IsCancellation(cancellation))
        {
            // GraphTokenError 的 Message 就是 Entra 自己的话（AADSTS… 码对排错有用）。
            throw new GraphAuthError.TokenExchange(e.Message, e);
        }
    }

    /// 只解百分号转义，'+' 照原样（同 URLComponents.queryItems）。重名的以最后一个为准。
    private static Dictionary<string, string> QueryItems(Uri url)
    {
        Dictionary<string, string> result = [];
        foreach (var pair in url.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var parts = pair.Split('=', 2);
            result[Uri.UnescapeDataString(parts[0])] = parts.Length > 1 ? Uri.UnescapeDataString(parts[1]) : "";
        }
        return result;
    }
}
