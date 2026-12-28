// 日历事件的平台部分（N45）：EKEventStore 的真实实现，和设置 › 日历事件的本机偏好。
// 核心库不碰系统数据，事件也不入库：这里只读，Errand 从不新建、修改、删除事件。
//
// Things 的做法（支持文章 2803583）：只和 Apple「日历」通信，数据不同步，每台设备各自打开。
// 所以偏好存在 UserDefaults（本机），不进核心的 settings 表——那张表会随库同步、备份、被别的平台读到，
// 而日历标识符只在这台 Mac 上有意义。

import AppKit
import CryptoKit
import ErrandStore
import EventKit
import Foundation

/// EKEventStore 的包装。macOS 14 起用「完全访问」（requestFullAccessToEvents）；
/// 13 上还是老的 requestAccess(to:)。只写入权限（writeOnly）读不到事件，按拒绝处理。
@MainActor
public final class SystemCalendarStore: CalendarEventStore {
    private let store = EKEventStore()
    private nonisolated(unsafe) var observer: NSObjectProtocol?
    private var changeHandler: (() -> Void)?

    public init() {}

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    public var access: CalendarAccess {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) {
            switch status {
            case .fullAccess: return .granted
            case .writeOnly: return .denied
            case .denied: return .denied
            case .restricted: return .restricted
            case .notDetermined: return .notDetermined
            @unknown default: return .notDetermined
            }
        }
        switch status {
        case .authorized: return .granted
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    /// 唯一会弹出系统权限请求的地方。已经决定过的系统不会再弹。
    public func requestAccess() async -> CalendarAccess {
        if #available(macOS 14.0, *) {
            _ = try? await store.requestFullAccessToEvents()
        } else {
            _ = try? await store.requestAccess(to: .event)
        }
        return access
    }

    public func calendars() -> [CalendarInfo] {
        guard access.allowsReading else { return [] }
        return store.calendars(for: .event).map { calendar in
            CalendarInfo(id: calendar.calendarIdentifier, title: calendar.title,
                         color: Self.color(calendar.cgColor), sourceTitle: calendar.source?.title ?? "")
        }.sorted {
            $0.sourceTitle == $1.sourceTitle
                ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : $0.sourceTitle.localizedStandardCompare($1.sourceTitle) == .orderedAscending
        }
    }

    public func events(from: Date, to: Date) -> [CalendarEvent] {
        guard access.allowsReading else { return [] }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate).map { event in
            CalendarEvent(
                // calendarItemIdentifier 对重复事件是整条规则的，加上开始时刻才分得清每一次出现。
                id: "\(event.calendarItemIdentifier)|\(event.startDate.timeIntervalSince1970)",
                title: event.title ?? "", start: event.startDate, end: event.endDate,
                isAllDay: event.isAllDay, calendarID: event.calendar?.calendarIdentifier ?? "",
                calendarTitle: event.calendar?.title ?? "",
                color: event.calendar.map { Self.color($0.cgColor) } ?? .fallback,
                isDeclined: Self.declined(event), isCancelled: event.status == .canceled)
        }
    }

    public func onChange(_ handler: @escaping () -> Void) {
        changeHandler = handler
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.storeChanged() }
        }
    }

    private func storeChanged() {
        // 系统建议变更后清掉缓存，否则读到的还是旧事件。
        store.reset()
        changeHandler?()
    }

    private static func color(_ cg: CGColor?) -> CalendarColor {
        guard let cg, let rgb = NSColor(cgColor: cg)?.usingColorSpace(.sRGB) else { return .fallback }
        return CalendarColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
    }

    /// 本人已拒绝的会议：Things 不显示（发布说明 3.0.3）。
    private static func declined(_ event: EKEvent) -> Bool {
        guard event.hasAttendees, let me = event.attendees?.first(where: { $0.isCurrentUser }) else { return false }
        return me.participantStatus == .declined
    }
}

/// 设置 › 日历事件（N45）：总开关和勾选的日历。本机偏好，不进库、不同步。
public struct CalendarPreferences {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 试用库（ERRAND_DATA_DIR）用自己的偏好域：冒烟测试和并排试用共用 bundle ID，
    /// 不能把试用时打开的日历留给用户的正式应用。命名和 ReminderNamespace 一样按库路径算。
    public static func defaults(library: URL?, bundleID: String) -> UserDefaults {
        guard let name = suiteName(library: library, bundleID: bundleID) else { return .standard }
        return UserDefaults(suiteName: name) ?? .standard
    }

    /// 非默认库的偏好域名；默认库为 nil（用标准域）。
    public static func suiteName(library: URL?, bundleID: String) -> String? {
        guard let library else { return nil }
        let path = library.standardizedFileURL.resolvingSymlinksInPath().path
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return "\(bundleID).lib-\(digest)"
    }

    /// 默认关（Things 一样：要先在设置里打开）。
    public var enabled: Bool {
        get { defaults.object(forKey: "calendar.enabled") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "calendar.enabled") }
    }

    /// 勾选的日历。nil = 还没勾过，按全选算：刚打开开关就该看到日程，不想要的再取消。
    /// 用户动过任何一个勾选框以后存的就是明确的集合，之后新加的日历默认不显示。
    public var selectedIDs: Set<String>? {
        get { (defaults.array(forKey: "calendar.selected") as? [String]).map(Set.init) }
        nonmutating set { defaults.set(newValue.map(Array.init), forKey: "calendar.selected") }
    }

    public func isSelected(_ id: String) -> Bool { selectedIDs?.contains(id) ?? true }

    /// 勾上 / 取消一个日历。第一次动的时候把「全选」落成明确的集合。
    public func select(_ id: String, _ on: Bool, all: [String]) {
        var current = selectedIDs ?? Set(all)
        if on { current.insert(id) } else { current.remove(id) }
        selectedIDs = current
    }
}