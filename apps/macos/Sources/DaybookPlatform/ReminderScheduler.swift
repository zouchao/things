// 把预约交给系统（design.md §4.6）。应用退出后由系统到点弹出；点击后系统启动应用，
// 通过通知代理的 didReceive 交回任务 ID。代理必须在 applicationWillFinishLaunching 之前设置，
// 否则冷启动时这次点击会丢。

import Foundation
import UserNotifications

public enum ScheduleOutcome: Equatable, Sendable {
    case scheduled(identifier: String)
    /// 权限不允许，没有预约。附带给用户看的原因。
    case notAllowed(ReminderAuthorization)
    case failed(String)
}

public struct PendingReminder: Sendable, CustomStringConvertible {
    public let identifier: String
    public let taskID: String?
    public let nextFire: Date?

    public var description: String {
        "\(identifier) taskID=\(taskID ?? "nil") nextFire=\(nextFire.map { "\($0)" } ?? "nil")"
    }
}

@MainActor
public final class ReminderScheduler: NSObject, UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter
    private let onOpen: @MainActor (String) -> Void

    /// - Parameter onOpen: 用户点击了带任务 ID 的通知。
    public init(center: UNUserNotificationCenter = .current(), onOpen: @escaping @MainActor (String) -> Void) {
        self.center = center
        self.onOpen = onOpen
        super.init()
        center.delegate = self
    }

    public func authorization() async -> ReminderAuthorization {
        ReminderAuthorization(await rawAuthorizationStatus())
    }

    /// 系统原始的权限值，写日志用：区分"真的被拒"和"未知的新状态被当作拒绝"。
    public func rawAuthorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    /// 没决定过就向用户请求一次；已拒绝则直接返回 `.denied`（系统不会再弹窗，只能去系统设置）。
    /// `onPrompt` 在系统弹出权限请求前调用：用户不点，请求就一直挂着，界面要能显示"等待授权"。
    public func ensureAuthorized(onPrompt: @MainActor () -> Void = {}) async -> ReminderAuthorization {
        let current = await authorization()
        guard current == .mustAsk else { return current }
        onPrompt()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            return granted ? .allowed : .denied
        } catch {
            return .denied
        }
    }

    public func schedule(_ request: ReminderRequest, onPrompt: @MainActor () -> Void = {}) async -> ScheduleOutcome {
        let auth = await ensureAuthorized(onPrompt: onPrompt)
        guard auth == .allowed else { return .notAllowed(auth) }
        do {
            try await center.add(request.notificationRequest())
            return .scheduled(identifier: request.identifier)
        } catch {
            return .failed(String(describing: error))
        }
    }

    public func pending() async -> [PendingReminder] {
        await center.pendingNotificationRequests().map { request in
            PendingReminder(
                identifier: request.identifier,
                taskID: ReminderRequest.taskID(fromUserInfo: request.content.userInfo),
                nextFire: (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
            )
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let taskID = ReminderRequest.taskID(fromUserInfo: response.notification.request.content.userInfo)
        else { return }
        await MainActor.run { onOpen(taskID) }
    }

    /// 应用在前台时也显示横幅，否则到点时正开着应用的用户看不到提醒。
    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
