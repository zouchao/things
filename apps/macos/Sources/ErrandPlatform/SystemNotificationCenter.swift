// NotificationCenterClient 的真实实现：UNUserNotificationCenter，同时是通知代理。
// 代理必须在 applicationWillFinishLaunching 返回前装上（design.md §4.6），否则冷启动时这次点击会丢：
// 应用在那时构造它，点击先存起来，ReminderCoordinator 就绪后再交过去。

import Foundation
import UserNotifications

@MainActor
public final class SystemNotificationCenter: NSObject, NotificationCenterClient, UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter
    private var clickHandler: (([AnyHashable: Any]) -> Void)?
    private var earlyClicks: [[AnyHashable: Any]] = []

    public init(center: UNUserNotificationCenter = .current()) {
        self.center = center
        super.init()
        center.delegate = self
    }

    /// 点击的去处。之前到达的点击（冷启动）按顺序补交。
    public func onClick(_ handler: @escaping ([AnyHashable: Any]) -> Void) {
        clickHandler = handler
        let early = earlyClicks
        earlyClicks.removeAll()
        for userInfo in early { handler(userInfo) }
    }

    public func permission() async -> NotificationPermission {
        NotificationPermission(await center.notificationSettings().authorizationStatus)
    }

    /// 角标也要一起要（N36）：有通知权限却没要过角标时，系统不显示 Dock 图标上的数字。
    /// 早先授权时没要角标的，由设置里选角标时再要一次；系统不给的话，设置里有说明（SettingsWindow.badgeBlocked）。
    public func requestPermission() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    public func badgeAllowed() async -> Bool {
        let settings = await center.notificationSettings()
        return settings.authorizationStatus == .notDetermined || settings.badgeSetting == .enabled
    }

    public func pendingNotifications() async -> [ScheduledNotification] {
        await center.pendingNotificationRequests().map { r in
            ScheduledNotification(
                identifier: r.identifier, title: r.content.title,
                fire: (r.trigger as? UNCalendarNotificationTrigger)?.dateComponents ?? DateComponents(),
                userInfo: r.content.userInfo.reduce(into: [:]) { out, pair in
                    if let k = pair.key as? String, let v = pair.value as? String { out[k] = v }
                })
        }
    }

    public func add(_ n: ScheduledNotification) async throws {
        let content = UNMutableNotificationContent()
        content.title = n.title
        content.sound = ReminderPreferences.sound ? .default : nil
        content.userInfo = n.userInfo
        // 不带时区的墙钟分量：系统按当前时区触发；时区变化由对账重算（design.md §4.6）。
        let trigger = UNCalendarNotificationTrigger(dateMatching: n.fire, repeats: false)
        try await center.add(UNNotificationRequest(identifier: n.identifier, content: content, trigger: trigger))
    }

    public func remove(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    // MARK: UNUserNotificationCenterDelegate

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let info = response.notification.request.content.userInfo
        let strings: [String: String] = info.reduce(into: [:]) { out, pair in
            if let k = pair.key as? String, let v = pair.value as? String { out[k] = v }
        }
        await MainActor.run { deliver(strings) }
    }

    func deliver(_ userInfo: [AnyHashable: Any]) {
        if let clickHandler { clickHandler(userInfo) } else { earlyClicks.append(userInfo) }
    }

    /// 应用在前台时也显示横幅，否则到点时正开着应用的用户看不到提醒。
    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

/// 设置 › 提醒：通知开关与声音（ui-design §5.10）。是本机偏好，不进库、不同步。
@MainActor
public enum ReminderPreferences {
    /// 测试换成内存里的，不碰标准域。
    public static var defaults: UserDefaults = .standard

    /// 关闭时不预约任何通知（已有的预约在下次对账时取消），状态按未覆盖显示。
    public static var enabled: Bool {
        get { defaults.object(forKey: "reminders.enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "reminders.enabled") }
    }

    public static var sound: Bool {
        get { defaults.object(forKey: "reminders.sound") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "reminders.sound") }
    }
}
