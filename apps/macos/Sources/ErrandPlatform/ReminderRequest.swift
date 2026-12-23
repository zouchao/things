// 系统预约通知的请求构建（design.md §4.6）。核心的 ReminderPlanner 算出"哪个任务、什么时刻"，
// 这里把它翻译成 UNNotificationRequest；真正交给系统的代码在 ReminderScheduler。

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
    public var identifier: String { "daybook.reminder.\(taskID)" }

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

/// `daybook://show?id=<uuid>`：通知、外部入口（design.md §9.1）共用的定位链接。
public enum DeepLink {
    public static func show(taskID: String) -> URL {
        var components = URLComponents()
        components.scheme = "daybook"
        components.host = "show"
        components.queryItems = [URLQueryItem(name: "id", value: taskID)]
        return components.url!
    }

    public static func taskID(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "daybook", components.host == "show",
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
        case .denied: "通知权限被拒绝，提醒不会弹出。请在 系统设置 › 通知 › DaybookSpike 中允许通知。"
        }
    }
}
