// Jira 工单（N50）。和 CalendarEvents.swift 一样：核心库不碰外部数据——工单只活在应用这一侧，
// 不入库、不同步、不参与计数/角标/小组件、不进核心查询/搜索/撤销。这里只放界面和数据源之间传的
// 值类型和契约；真实的 REST 数据源在 ErrandPlatform（JiraRestStore），接线在 ErrandApp（JiraService）。
//
// 只读：点一行跳浏览器 https://<site>/browse/<KEY>，Errand 里不编辑、不完成外部项。

import Foundation

/// 一条工单。id 用 Jira 的数字 id（重启后不变），key 是给人看的 PROJ-123。
public struct JiraIssue: Hashable, Sendable, Identifiable {
    public let id: String
    public let key: String
    public let summary: String
    public let statusName: String
    /// Jira 的状态类别 key：new / indeterminate / done。行上的状态色点按它取色。
    public let statusCategory: String
    public let assignee: String?
    /// Jira 的 duedate 是纯日期（yyyy-MM-dd），没有时刻，所以是 LocalDay 而不是 Date。
    public let dueDate: LocalDay?
    public let priority: String?
    public let issueType: String?
    public let projectKey: String?

    public init(id: String, key: String, summary: String, statusName: String, statusCategory: String,
                assignee: String? = nil, dueDate: LocalDay? = nil, priority: String? = nil,
                issueType: String? = nil, projectKey: String? = nil) {
        self.id = id
        self.key = key
        self.summary = summary
        self.statusName = statusName
        self.statusCategory = statusCategory
        self.assignee = assignee
        self.dueDate = dueDate
        self.priority = priority
        self.issueType = issueType
        self.projectKey = projectKey
    }
}

/// 数据源契约（JiraRestStore 实现）。同步读配置、异步取数据：网络绝不阻塞主线程。
@MainActor
public protocol JiraIssueStore: AnyObject {
    /// 站点/邮箱/JQL 都填了，且 Keychain 里有 token。
    var isConfigured: Bool { get }
    func fetchIssues() async throws -> [JiraIssue]
}

/// 列表要的只读接口（JiraService 实现），形状照 CalendarEventsProviding。
@MainActor
public protocol JiraIssuesProviding: AnyObject {
    /// 功能开没开（N65）：没开时这一页是引导去设置的空态。入口本身照旧显示（可发现性）。
    /// 默认 true：不关心这件事的替身照旧。
    var isEnabled: Bool { get }
    func issues() -> [JiraIssue]
    func subscribe(_ handler: @escaping () -> Void) -> UInt64
    func unsubscribe(_ token: UInt64)
    func open(_ issue: JiraIssue)
    func listOpened()
}

public extension JiraIssuesProviding {
    var isEnabled: Bool { true }
}

/// 设置页状态行的真相来源（F3：出错时列表保留上次缓存，这里必须说清出了什么错）。
public enum JiraStatus: Equatable, Sendable {
    case disabled
    case needsConfiguration
    case loading
    case ready(count: Int)
    case error(String)
}

public enum JiraError: Error, Equatable {
    case notConfigured
    case http(status: Int, message: String)
    case decoding(String)
    case network(String)

    /// 兜底文案（中文，和核心错误码一样由界面再本地化）。
    /// 400 原样透传 Jira 的 errorMessages：JQL 写错时用户要看 Jira 自己的话（Review Focus 2）。
    /// N51 的设置页应当把这些情形接到 L10n（en/zh-Hans），这里只保证没有空白状态行。
    public var userMessage: String {
        switch self {
        case .notConfigured:
            return "还没配置 Jira：在设置里填站点、邮箱、API token 和 JQL。"
        case let .http(status, message):
            switch status {
            case 401, 403:
                return "Jira 凭证失效或过期：请在设置里更新 API token 后重新登录。"
            case 400:
                return message
            case 429:
                return "Jira 限流（429）：已按服务器要求退避，稍后再试。"
            default:
                return "Jira 返回错误（\(status)）：\(message)"
            }
        case let .decoding(detail):
            return "读不懂 Jira 的响应：\(detail)"
        case let .network(detail):
            return "连不上 Jira：\(detail)"
        }
    }
}
