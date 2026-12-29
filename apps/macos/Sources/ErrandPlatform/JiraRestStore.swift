// Jira 数据源（N50）：POST /rest/api/3/search/jql（旧的 /search 已废弃，CHANGE-2046）。
// 只读：这里只搜索，不建、不改、不转状态。工单不进核心库——映射成 JiraIssue 交给应用层的 JiraService。
//
// 几个来自 Jira 官方规范的硬约束：
// - fields 必须显式列，否则只回 id；
// - 翻页靠 nextPageToken ＋ isLast，**没有 total**，所以自己设上限（默认 200 条）；
// - 认证是 preemptive Basic（base64(email:token)），没有 WWW-Authenticate 挑战；
// - 429 按 Retry-After 退避；400/401 一律不重试——连续失败会触发 CAPTCHA。

import ErrandStore
import Foundation

@MainActor
public final class JiraRestStore: JiraIssueStore {
    /// 秘密在 Keychain 里的位置：设置页写、这里读，两边用同一对常量。
    public static let secretService = "jira"
    public static let secretAccount = "token"

    private static let fields = ["summary", "status", "assignee", "duedate", "priority", "issuetype", "project"]
    /// Jira 单页上限 100。
    private static let maxPageSize = 100

    private let http: HTTPPerforming
    private let secrets: SecretStore
    private let preferences: JiraPreferences
    private let pageLimit: Int

    public init(http: HTTPPerforming, secrets: SecretStore, preferences: JiraPreferences, pageLimit: Int = 200) {
        // 调用方已经包过退避就别再包一层（两层会把尝试次数乘起来）。
        self.http = http is RetryingHTTPClient ? http : RetryingHTTPClient(inner: http)
        self.secrets = secrets
        self.preferences = preferences
        self.pageLimit = max(1, pageLimit)
    }

    public var isConfigured: Bool {
        guard !preferences.siteHost.isEmpty,
              !preferences.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !preferences.jql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !(token ?? "").isEmpty
    }

    private var token: String? {
        secrets.get(service: Self.secretService, account: Self.secretAccount)
    }

    public func fetchIssues() async throws -> [JiraIssue] {
        guard isConfigured, let token else { throw JiraError.notConfigured }
        guard let url = URL(string: "https://\(preferences.siteHost)/rest/api/3/search/jql") else {
            throw JiraError.network("站点地址无效：\(preferences.site)")
        }
        let authorization = "Basic " + Data("\(preferences.email):\(token)".utf8).base64EncodedString()

        var collected: [JiraIssue] = []
        var pageToken: String?
        while collected.count < pageLimit {
            let response = try await send(url: url, authorization: authorization, pageToken: pageToken)
            guard response.isSuccess else {
                throw JiraError.http(status: response.status, message: Self.serverMessage(response))
            }
            let page = try Self.decode(response.body)
            let issues = (page.issues ?? []).map(Self.issue)
            collected.append(contentsOf: issues)
            if page.isLast == true { break }
            // 没有下一页 token、token 不前进、或者这一页是空的：都停，别死循环。
            guard let next = page.nextPageToken, !next.isEmpty, next != pageToken, !issues.isEmpty else { break }
            pageToken = next
        }
        return Array(collected.prefix(pageLimit))
    }

    private func send(url: URL, authorization: String, pageToken: String?) async throws -> HTTPResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        var body: [String: Any] = [
            "jql": preferences.jql,
            "maxResults": min(Self.maxPageSize, pageLimit),
            "fields": Self.fields,
        ]
        if let pageToken { body["nextPageToken"] = pageToken }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            return try await http.send(request)
        } catch let error as JiraError {
            throw error
        } catch {
            throw JiraError.network(error.localizedDescription)
        }
    }

    // MARK: 响应

    private static func decode(_ body: Data) throws -> SearchPage {
        do {
            return try JSONDecoder().decode(SearchPage.self, from: body)
        } catch {
            throw JiraError.decoding(error.localizedDescription)
        }
    }

    /// 设置页要显示 Jira 自己的话（JQL 写错时尤其重要）；没有 errorMessages 就退回状态码的标准说明。
    private static func serverMessage(_ response: HTTPResponse) -> String {
        if let json = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] {
            if let messages = json["errorMessages"] as? [String], !messages.isEmpty {
                return messages.joined(separator: "；")
            }
            if let errors = json["errors"] as? [String: String], !errors.isEmpty {
                return errors.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "；")
            }
        }
        return HTTPURLResponse.localizedString(forStatusCode: response.status)
    }

    private static func issue(_ raw: SearchPage.Issue) -> JiraIssue {
        let fields = raw.fields
        return JiraIssue(
            id: raw.id ?? raw.key,
            key: raw.key,
            summary: fields.summary ?? "",
            statusName: fields.status?.name ?? "",
            statusCategory: fields.status?.statusCategory?.key ?? "",
            assignee: fields.assignee?.displayName,
            dueDate: fields.duedate.flatMap(localDay),
            priority: fields.priority?.name,
            issueType: fields.issuetype?.name,
            projectKey: fields.project?.key)
    }

    /// duedate 是纯日期（yyyy-MM-dd），按 UTC 解析成 LocalDay：不带时刻，也不受本机时区影响。
    private static func localDay(_ text: String) -> LocalDay? {
        guard let date = dueDateFormatter.date(from: text) else { return nil }
        let parts = dueCalendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return LocalDay(year: year, month: month, day: day)
    }

    private static let dueDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        f.isLenient = false
        return f
    }()

    private static let dueCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    // MARK: JSON 形状（只取我们要的字段）

    private struct SearchPage: Decodable {
        let issues: [Issue]?
        let isLast: Bool?
        let nextPageToken: String?

        struct Issue: Decodable {
            let id: String?
            let key: String
            let fields: Fields
        }

        struct Fields: Decodable {
            let summary: String?
            let status: Status?
            let assignee: Person?
            let duedate: String?
            let priority: Named?
            let issuetype: Named?
            let project: Project?
        }

        struct Status: Decodable {
            let name: String?
            let statusCategory: Category?
        }

        struct Category: Decodable { let key: String? }
        struct Person: Decodable { let displayName: String? }
        struct Named: Decodable { let name: String? }
        struct Project: Decodable { let key: String? }
    }
}
