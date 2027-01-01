// Jira 工单的值类型和数据源契约。移植自 apps/macos/Sources/ErrandStore/JiraIssues.swift 里 JiraRestStore 要用的部分。
// W1b 落地后合并（见 Model.cs）。
//
// 只读：核心库不碰外部数据，工单只活在应用这一侧，不入库、不同步、不参与计数。
namespace Errand.App.Platform.Models;

/// 一条工单。Id 用 Jira 的数字 id（重启后不变），Key 是给人看的 PROJ-123。
/// StatusCategory 是 Jira 的状态类别 key：new / indeterminate / done，行上的状态色点按它取色。
/// DueDate 是纯日期，没有时刻，所以是 LocalDay。
public sealed record JiraIssue(
    string Id, string Key, string Summary, string StatusName, string StatusCategory,
    string? Assignee = null, LocalDay? DueDate = null, string? Priority = null, string? IssueType = null, string? ProjectKey = null);

/// 数据源契约（JiraRestStore 实现）。同步读配置、异步取数据：网络绝不阻塞界面线程。
public interface IJiraIssueStore
{
    /// 站点/邮箱/JQL 都填了，且秘密存储里有 token。
    bool IsConfigured { get; }
    Task<IReadOnlyList<JiraIssue>> FetchIssuesAsync(CancellationToken cancellation = default);
}

public abstract class JiraError : Exception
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

    /// 兜底文案（中文，由界面再本地化）。
    /// 400 原样透传 Jira 的 errorMessages：JQL 写错时用户要看 Jira 自己的话。
    public string UserMessage => this switch
    {
        NotConfigured => "还没配置 Jira：在设置里填站点、邮箱、API token 和 JQL。",
        Http { Status: 401 or 403 } => "Jira 凭证失效或过期：请在设置里更新 API token 后重新登录。",
        Http { Status: 400 } e => e.ServerMessage,
        Http { Status: 429 } => "Jira 限流（429）：已按服务器要求退避，稍后再试。",
        Http e => $"Jira 返回错误（{e.Status}）：{e.ServerMessage}",
        Decoding => $"读不懂 Jira 的响应：{Message}",
        _ => $"连不上 Jira：{Message}",
    };
}
