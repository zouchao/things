// 系统预约通知的请求构建（design.md §4.6）。核心的 ReminderPlanner 算出"哪个任务、什么时刻"，
// 这里把它翻译成 UNNotificationRequest；真正交给系统的代码在 ReminderScheduler。

import ErrandStore
import Foundation
import UserNotifications

public struct ReminderRequest: Equatable, Sendable {
    public let taskID: String
    public let title: String
    /// 本地墙钟分量，不带时区：系统按当前时区的墙钟触发，时区变化后由对账重新预约。
    public let fireComponents: DateComponents

    public init(taskID: String, title: String, fireAt: Date, calendar: Calendar = .current) {
        self.taskID = taskID
        self.title = title
        fireComponents = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireAt)
    }

    /// 每个任务一个固定标识符：重新预约同一任务会替换旧预约，取消时也按它找。
    /// 重复任务的期次键在接入 ReminderPlanner 时再加（见报告）。
    public var identifier: String { "errand.reminder.\(taskID)" }

    public var userInfo: [String: String] {
        ["taskID": taskID, "url": DeepLink.show(taskID: taskID).absoluteString]
    }

    public func notificationRequest() -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.sound = .default
        content.userInfo = userInfo
        let trigger = UNCalendarNotificationTrigger(dateMatching: fireComponents, repeats: false)
        return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
    }

    public static func taskID(fromUserInfo userInfo: [AnyHashable: Any]) -> String? {
        guard let id = userInfo["taskID"] as? String, !id.isEmpty else { return nil }
        return id
    }
}

/// `errand://show?id=<uuid>`：通知、外部入口（design.md §9.1）共用的定位链接。
public enum DeepLink {
    /// 认得的 scheme（小写）。`daybook` 是改名前（N1）的旧名字：已有的通知、备注里的链接照样能用；只生成 `errand`。
    public static let schemes: Set<String> = ["errand", "daybook"]

    public static func isOurs(_ url: URL) -> Bool { url.scheme.map { schemes.contains($0.lowercased()) } ?? false }

    /// 列表的链接（N30）：项目、领域、标签用 ID，内置列表用 Things 的名字（`today`、`all-projects`…，文章 2803573）。
    public static func show(_ view: ViewID) -> URL {
        switch view {
        case .project(let id), .area(let id), .tag(let id), .heading(let id): show(taskID: id)
        // 某一天的页（N34）就是那个日期。
        case .day(let day): show(taskID: day.description)
        // 特殊列表（N44）：成员不是一个 ID，用 ids=。
        case .items(let ids): showItems(ids)
        default: show(taskID: view.description.replacingOccurrences(of: "_", with: "-"))
        }
    }

    public static func show(taskID: String) -> URL {
        var components = URLComponents()
        components.scheme = "errand"
        components.host = "show"
        components.queryItems = [URLQueryItem(name: "id", value: taskID)]
        return components.url!
    }

    /// 特殊列表的链接（N44）：`errand://show?ids=a,b`。
    public static func showItems(_ ids: [String]) -> URL {
        var components = URLComponents()
        components.scheme = "errand"
        components.host = "show"
        components.queryItems = [URLQueryItem(name: "ids", value: ids.joined(separator: ","))]
        return components.url!
    }

    public static func taskID(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              isOurs(url), components.host == "show",
              let id = components.queryItems?.first(where: { $0.name == "id" })?.value, !id.isEmpty
        else { return nil }
        return id
    }
}

/// 通知权限对预约的含义。被拒时必须明确告诉用户，不能静默不提醒。
public enum ReminderAuthorization: Equatable, Sendable {
    case allowed
    case mustAsk
    case denied

    public init(_ status: UNAuthorizationStatus) {
        switch status {
        case .authorized, .provisional: self = .allowed
        case .notDetermined: self = .mustAsk
        case .denied: self = .denied
        @unknown default: self = .denied
        }
    }

    public var explanation: String {
        switch self {
        case .allowed: "通知已允许"
        case .mustAsk: "尚未请求通知权限"
        case .denied: "通知权限被拒绝，提醒不会弹出。请在 系统设置 › 通知 › ErrandSpike 中允许通知。"
        }
    }
}
