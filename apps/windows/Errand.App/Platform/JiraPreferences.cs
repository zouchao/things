// Jira 的本机偏好：总开关、站点、邮箱、JQL。移植自 apps/macos/Sources/ErrandPlatform/JiraPreferences.swift。
// **没有 token**：API token 是秘密，存 ISecretStore，不进偏好明文，更不进会随库同步的核心 settings 表。
namespace Errand.App.Platform;

/// <param name="store">本机偏好。</param>
/// <param name="library">试用库的路径；正式库为 null。</param>
public sealed class JiraPreferences(IPreferenceStore store, string? library = null)
{
    private readonly string prefix = LibraryPrefix.For(library);

    /// 默认关：要先在设置里打开，侧边栏也才出现「Jira」。
    public bool Enabled
    {
        get => store.GetBool(prefix + "jira.enabled") ?? false;
        set => store.Set(prefix + "jira.enabled", value);
    }

    /// 站点，例如 `x.atlassian.net`。用户可能连 https:// 和末尾斜杠一起粘进来，读的时候统一用 SiteHost。
    public string Site
    {
        get => store.GetString(prefix + "jira.site") ?? "";
        set => store.Set(prefix + "jira.site", value);
    }

    public string Email
    {
        get => store.GetString(prefix + "jira.email") ?? "";
        set => store.Set(prefix + "jira.email", value);
    }

    public string Jql
    {
        get => store.GetString(prefix + "jira.jql") ?? "";
        set => store.Set(prefix + "jira.jql", value);
    }

    /// 规范化成主机名：去空白、去 scheme、去末尾斜杠。REST 数据源和 browse 链接共用它。
    public string SiteHost
    {
        get
        {
            var host = Site.TrimmedWithNewlines();
            foreach (var scheme in (string[])["https://", "http://"])
                if (host.StartsWith(scheme, StringComparison.OrdinalIgnoreCase)) host = host[scheme.Length..];
            return host.TrimEnd('/').TrimmedWithNewlines();
        }
    }
}
