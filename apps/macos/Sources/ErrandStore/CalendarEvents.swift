// 日历事件（N45）。核心库不碰系统数据：事件只活在应用这一侧，不入库、不同步、不参与计数。
// 这里只放界面和数据源之间传的值类型和契约（和 TaskStore 一样）；真实的 EKEventStore 在 ErrandPlatform，
// 把它们接到列表和设置上的是应用层的 CalendarService。
//
// Things 的做法（支持文章 2803583「Connecting Your Calendars」、2978194「Troubleshooting Calendar Integration」、
// Mac 发布说明 3.0.0 / 3.0.3）：只读地显示 Apple 日历的事件，在今天最上面和计划的每一天里；不发给日历、
// 不进小组件、不算进角标；已拒绝的事件不显示。

import Foundation

/// 日历的颜色（EKCalendar 的 cgColor 分量）：行上的时间和全天的小竖条用它。
public struct CalendarColor: Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// 拿不到颜色时的灰（Things 的日历总有颜色，这只是兜底）。
    public static let fallback = CalendarColor(red: 0.42, green: 0.45, blue: 0.50)
}

/// 设置 › 日历事件里的一行：一个日历。
public struct CalendarInfo: Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let color: CalendarColor
    /// 账户名（「iCloud」「工作」）：设置里按账户分组，和 Apple 日历一样。
    public let sourceTitle: String

    public init(id: String, title: String, color: CalendarColor, sourceTitle: String) {
        self.id = id
        self.title = title
        self.color = color
        self.sourceTitle = sourceTitle
    }
}

/// 一个事件。时间用绝对时刻（Date），按天显示时才换算成本地日，跨时区、夏令时都由 Calendar 负责。
public struct CalendarEvent: Hashable, Sendable, Identifiable {
    /// EKEvent 的 calendarItemIdentifier：重复事件的每一次出现各不相同，重启后不变。
    public let id: String
    public let title: String
    public let start: Date
    public let end: Date
    public let isAllDay: Bool
    public let calendarID: String
    public let calendarTitle: String
    public let color: CalendarColor
    /// 本人已拒绝：Things 不显示（发布说明 3.0.3「We now hide Calendar events that have been declined」）。
    public var isDeclined: Bool
    /// 已取消。
    public var isCancelled: Bool

    public init(id: String, title: String, start: Date, end: Date, isAllDay: Bool = false,
                calendarID: String = "cal", calendarTitle: String = "", color: CalendarColor = .fallback,
                isDeclined: Bool = false, isCancelled: Bool = false) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.calendarID = calendarID
        self.calendarTitle = calendarTitle
        self.color = color
        self.isDeclined = isDeclined
        self.isCancelled = isCancelled
    }
}

/// 系统给不给读日历。macOS 14 起是「完全访问」（requestFullAccessToEvents）。
public enum CalendarAccess: String, Sendable {
    case notDetermined, granted, denied, restricted

    public var allowsReading: Bool { self == .granted }
}

/// 事件库的契约：真实实现是 EKEventStore，测试用假的。
@MainActor
public protocol CalendarEventStore: AnyObject {
    var access: CalendarAccess { get }
    /// 唯一的系统权限请求。已经决定过的不再弹。
    func requestAccess() async -> CalendarAccess
    /// 全部日历（按账户、名字排）。没有权限时是空的。
    func calendars() -> [CalendarInfo]
    /// 这段时间里的事件（含跨进来的）。没有权限时是空的。
    func events(from: Date, to: Date) -> [CalendarEvent]
    /// Calendar.app 里改了东西（EKEventStoreChanged）。
    func onChange(_ handler: @escaping () -> Void)
}

/// 列表要的日历事件。实现在应用层（CalendarService），列表只读它、订阅它、把点击交给它。
@MainActor
public protocol CalendarEventsProviding: AnyObject {
    /// 功能开没开（N65）：没开时外部页是引导去设置的空态。默认 true：不关心这件事的替身照旧。
    var isEnabled: Bool { get }
    /// 这一天要显示的事件，已经排好序（全天、跨天的续日在前，其余按开始时间）。关着或没权限时是空的。
    func events(on day: LocalDay) -> [CalendarEvent]
    func subscribe(_ handler: @escaping () -> Void) -> UInt64
    func unsubscribe(_ token: UInt64)
    /// 点一行：打开 Apple 日历里的那一天（Things 一样，只读，Errand 不改事件）。
    func open(_ event: CalendarEvent)
    /// 打开了一个按天显示的列表。功能开着而系统还没决定过时，在这里请求一次权限。
    func dayListOpened()
}

public extension CalendarEventsProviding {
    var isEnabled: Bool { true }
}

/// 外部事件页（N65：搜索里的 Teams／日历）显示的时间窗口：今天往前 1 天、往后 8 天。
/// **TeamsService 的默认滚动窗口用的就是它**，所以打开这两页不会触发窗口外的按需补抓；
/// Apple 日历按天读本来就支持任意一天。两边同一个来源，改一处两边一起动。
public enum ExternalEventWindow {
    public static let before = 1
    public static let after = 8

    /// 窗口里的日子，按日期升序（昨天、今天、往后八天）。
    public static func days(today: LocalDay) -> [LocalDay] {
        (-before...after).map { today.adding(days: $0) }
    }
}

/// 按天摆事件的规则。纯函数，方便单测。
public enum CalendarDay {
    /// 某个时刻在用户时区里是哪一天。
    public static func day(of date: Date, in zone: TimeZone = .current) -> LocalDay {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let p = c.dateComponents([.year, .month, .day], from: date)
        return LocalDay(year: p.year!, month: p.month!, day: p.day!)
    }

    /// 这一天在用户时区里的起止时刻。
    public static func bounds(_ day: LocalDay, in zone: TimeZone = .current) -> (start: Date, end: Date) {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let start = c.date(from: DateComponents(year: day.year, month: day.month, day: day.day))!
        return (start, c.date(byAdding: .day, value: 1, to: start)!)
    }

    /// 事件在这一天是不是第一天。跨天的后面几天不写时间，画和全天一样的小竖条。
    public static func startsOn(_ event: CalendarEvent, _ day: LocalDay, in zone: TimeZone = .current) -> Bool {
        self.day(of: event.start, in: zone) == day
    }

    /// 这一天显示哪些事件、按什么顺序：跨进来的也算；已取消、本人已拒绝的不显示；
    /// 全天和跨天的续日在最前面（list-today.jpg 里生日在时间之前），其余按开始时间，再按标题。
    public static func events(_ all: [CalendarEvent], on day: LocalDay,
                              in zone: TimeZone = .current) -> [CalendarEvent] {
        let (start, end) = bounds(day, in: zone)
        return all.filter { e in
            !e.isCancelled && !e.isDeclined && e.start < end && e.end > start
        }.sorted { a, b in
            let ka = sortKey(a, day, zone), kb = sortKey(b, day, zone)
            if ka.0 != kb.0 { return ka.0 < kb.0 }
            if ka.1 != kb.1 { return ka.1 < kb.1 }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    private static func sortKey(_ e: CalendarEvent, _ day: LocalDay, _ zone: TimeZone) -> (Int, Date) {
        (e.isAllDay || !startsOn(e, day, in: zone) ? 0 : 1, e.start)
    }
}