// 日历事件的应用层接线（N45）：持有事件库和本机偏好，按天给列表事件，把变更通知转给订阅者。
// 对账的时机：设置里改了开关或勾选、Calendar.app 里改了东西（EKEventStoreChanged）、过了零点 / 唤醒 / 时区变化。
//
// 权限只请求一次：功能默认关着；用户打开开关，或功能开着时第一次打开按天显示的列表 / 日历设置页，
// 才问系统。已经拒绝或受限的不再问，设置里说明状态并给一个用户自己点的「打开系统设置」。
//
// 点一行：打开 Apple「日历」里事件那一天（Things 一样，只读）。用系统的 ical:// 而不是 AppleScript，
// 免得再要一次「自动化」权限（Things 的排错文章 2978194 提到它要那个权限）。

import AppKit
import ErrandPlatform
import ErrandStore
import Foundation

@MainActor
public final class CalendarService: CalendarEventsProviding {
    private let events: CalendarEventStore
    public let preferences: CalendarPreferences
    private var subscribers: [UInt64: () -> Void] = [:]
    private var nextToken: UInt64 = 1
    /// 按天缓存；任何变更都整块作废（事件不多，重读一次比挑哪些天受影响简单）。
    private var cache: [LocalDay: [CalendarEvent]] = [:]
    /// 这一次运行里已经问过系统权限了：不管结果如何都不再问第二遍。
    private var asked = false
    public private(set) var isRequesting = false
    /// 权限或可用性变了：设置页据此重画。
    public var onStatus: (() -> Void)?
    /// 打开日历应用。测试替换掉，不真的启动别的应用、不抢前台。
    public var openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    public var log: (String) -> Void = { ErrandApplication.log($0) }
    private let clock: () -> Date

    /// 应用用这个：真实的 EKEventStore。`customLibrary` 是非默认库（ERRAND_DATA_DIR）：偏好另存一个域。
    public convenience init(customLibrary: URL? = nil, clock: @escaping () -> Date = Date.init) {
        self.init(events: SystemCalendarStore(),
                  preferences: CalendarPreferences(library: customLibrary), clock: clock)
    }

    /// 测试用：注入假的事件库和内存里的偏好。
    public init(events: CalendarEventStore, preferences: CalendarPreferences,
                clock: @escaping () -> Date = Date.init) {
        self.events = events
        self.preferences = preferences
        self.clock = clock
        events.onChange { [weak self] in self?.invalidate() }
    }

    // MARK: 列表要的

    public func events(on day: LocalDay) -> [CalendarEvent] {
        guard preferences.enabled, access.allowsReading else { return [] }
        if let hit = cache[day] { return hit }
        let (start, end) = CalendarDay.bounds(day)
        // 往前后各多读一天：跨进来的事件也要找到。
        let from = start.addingTimeInterval(-86_400), to = end.addingTimeInterval(86_400)
        let all = events.events(from: from, to: to).filter { preferences.isSelected($0.calendarID) }
        let rows = CalendarDay.events(all, on: day)
        cache[day] = rows
        return rows
    }

    public func subscribe(_ handler: @escaping () -> Void) -> UInt64 {
        let token = nextToken
        nextToken += 1
        subscribers[token] = handler
        return token
    }

    public func unsubscribe(_ token: UInt64) { subscribers[token] = nil }

    public func open(_ event: CalendarEvent) {
        guard let url = Self.calendarURL(event) else { return }
        log("opening calendar event \(event.id)")
        if !openURL(url) {
            // 系统不认这个链接时至少把日历打开（Things 的排错文章说点事件由系统决定打开哪个应用）。
            _ = openURL(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
        }
    }

    /// Apple「日历」注册的 ical:// 链接：显示这个事件那一天。
    public static func calendarURL(_ event: CalendarEvent) -> URL? {
        let key = event.id.split(separator: "|").first.map(String.init) ?? event.id
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._@")
        let escaped = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
        return URL(string: "ical://ekevent/\(escaped)?method=show&options=more")
    }

    public func dayListOpened() { requestIfNeeded() }

    // MARK: 设置页要的

    public var access: CalendarAccess { events.access }
    public var isEnabled: Bool { preferences.enabled }

    public func calendars() -> [CalendarInfo] { events.calendars() }

    /// 打开总开关。关着的时候不请求权限；打开时如果系统还没决定过，就问一次。
    public func setEnabled(_ on: Bool) {
        preferences.enabled = on
        if on {
            switch access {
            // 已经拒绝或受限：不再问，开关退回关着，设置里说明去哪儿打开。
            case .denied, .restricted: preferences.enabled = false
            case .notDetermined: requestIfNeeded()
            case .granted: break
            }
        }
        invalidate()
    }

    public func select(_ id: String, _ on: Bool) {
        preferences.select(id, on, all: calendars().map(\.id))
        invalidate()
    }

    /// 打开日历设置页：功能开着而系统还没决定过时问一次。
    public func settingsOpened() { requestIfNeeded() }

    /// 过了零点、唤醒、时区变化：缓存作废，列表重查。
    public func dayChanged() { invalidate() }

    /// 用户在设置里点「重新读取」，或从系统设置回来。
    public func reload() {
        invalidate()
    }

    private func requestIfNeeded() {
        guard preferences.enabled, !asked, events.access == .notDetermined else { return }
        asked = true
        isRequesting = true
        onStatus?()
        Task { [weak self] in
            guard let self else { return }
            let granted = await self.events.requestAccess()
            self.isRequesting = false
            self.log("calendar access: \(granted.rawValue)")
            // 用户没给：开关退回关着，设置里说明去哪儿打开（不再自动问）。
            if !granted.allowsReading { self.preferences.enabled = false }
            self.invalidate()
        }
    }

    private func invalidate() {
        cache.removeAll()
        onStatus?()
        for handler in subscribers.values { handler() }
    }
}