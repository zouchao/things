// Jira 工单（N50）。和 CalendarEvents.cs 一样：核心库不碰外部数据，工单只活在应用这一侧。
// 这里只放界面和数据源之间传的值类型和契约。只读：点一行跳浏览器 https://<site>/browse/<KEY>。
// 移植自 apps/macos/Sources/ErrandStore/JiraIssues.swift。
namespace Errand.App.Store;

/// 一条工单。
/// <param name="Id">Jira 的数字 id（重启后不变）。</param>
/// <param name="Key">给人看的 PROJ-123。</param>
/// <param name="Summary">标题。</param>
/// <param name="StatusName">状态名。</param>
/// <param name="StatusCategory">状态类别 key：new / indeterminate / done。行上的状态色点按它取色。</param>
/// <param name="DueDate">纯日期（yyyy-MM-dd），没有时刻。</param>
public sealed record JiraIssue(
    string Id, string Key, string Summary, string StatusName, string StatusCategory,
    string? Assignee = null, LocalDay? DueDate = null, string? Priority = null, string? IssueType = null, string? ProjectKey = null);

/// 数据源契约（JiraRestStore 实现）。同步读配置、异步取数据：网络绝不阻塞主线程。
public interface IJiraIssueStore
{
    /// 站点/邮箱/JQL 都填了，且凭据管理器里有 token。
    bool IsConfigured { get; }
    /// 失败抛 JiraError。
    Task<IReadOnlyList<JiraIssue>> FetchIssuesAsync(CancellationToken cancellation = default);
}

/// 列表要的只读接口，形状照 ICalendarEventsProviding。
public interface IJiraIssuesProviding
{
    /// 功能开没开（N65）：没开时这一页是引导去设置的空态。默认 true：不关心这件事的替身照旧。
    bool IsEnabled => true;
    IReadOnlyList<JiraIssue> Issues();
    ulong Subscribe(Action handler);
    void Unsubscribe(ulong token);
    void Open(JiraIssue issue);
    void ListOpened();
}

/// 设置页状态行的真相来源（F3：出错时列表保留上次缓存，这里必须说清出了什么错）。
public closed record JiraStatus
{
    public sealed record Disabled : JiraStatus;
    public sealed record NeedsConfiguration : JiraStatus;
    public sealed record Loading : JiraStatus;
    public sealed record Ready(int Count) : JiraStatus;
    public sealed record Error(string Message) : JiraStatus;
}

/// 出了什么错。
public closed class JiraError : Exception
{
    private JiraError(string message, Exception? inner = null) : base(message, inner) { }

    public sealed class NotConfigured() : JiraError("Jira is not configured");

    public sealed class Http(int status, string serverMessage) : JiraError($"HTTP {status}: {serverMessage}")
    {
        public int Status { get; } = status;
        public string ServerMessage { get; } = serverMessage;
    }

    public sealed class Decoding(string detail, Exception? inner = null) : JiraError(detail, inner);

    public sealed class Network(string detail, Exception? inner = null) : JiraError(detail, inner);

    /// 兜底文案（中文，和核心错误码一样由界面再本地化）。
    /// 400 原样透传 Jira 的 errorMessages：JQL 写错时用户要看 Jira 自己的话。
    public string UserMessage => this switch
    {
        NotConfigured => "还没配置 Jira：在设置里填站点、邮箱、API token 和 JQL。",
        Http { Status: 401 or 403 } => "Jira 凭证失效或过期：请在设置里更新 API token 后重新登录。",
        Http { Status: 400 } e => e.ServerMessage,
        Http { Status: 429 } => "Jira 限流（429）：已按服务器要求退避，稍后再试。",
        Http e => $"Jira 返回错误（{e.Status}）：{e.ServerMessage}",
        Decoding => $"读不懂 Jira 的响应：{Message}",
        Network => $"连不上 Jira：{Message}",
    };
}
