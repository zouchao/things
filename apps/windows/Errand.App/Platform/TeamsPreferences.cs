// Teams 的本机偏好：总开关，和 Entra 应用注册的 client_id。移植自 apps/macos/Sources/ErrandPlatform/TeamsPreferences.swift。
// **没有 token**：access/refresh token 是秘密，存 ISecretStore（见 GraphAuthenticator）。
// client_id **不是秘密**（登录时它就明摆在浏览器地址栏里），所以放偏好。
namespace Errand.App.Platform;

/// <param name="store">本机偏好。</param>
/// <param name="library">试用库的路径；正式库为 null。</param>
public sealed class TeamsPreferences(IPreferenceStore store, string? library = null)
{
    private readonly string prefix = LibraryPrefix.For(library);

    /// 默认关：要先在设置里打开。打开也**不**自动弹登录。
    public bool Enabled
    {
        get => store.GetBool(prefix + "teams.enabled") ?? false;
        set => store.Set(prefix + "teams.enabled", value);
    }

    /// Entra 应用注册里的「应用程序(客户端) ID」。空＝没填。
    /// 「能不能拿去登录」的判据在 `OAuthConfig.IsConfigured`，这里只管存取。
    public string ClientId
    {
        get => store.GetString(prefix + "teams.clientID") ?? "";
        set => store.Set(prefix + "teams.clientID", value);
    }
}
