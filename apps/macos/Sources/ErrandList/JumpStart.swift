// Jump Start（When 弹窗，D2，照 Things 3）的纯 Swift 部分：月历的排法和键盘选择。
// 月历星期一开头；当月从今天所在的那一周开始，今天以前的格子空着（不能选），今天画成 ★；
// 月末后面一格是 `>`，翻到下个月；翻过去以后才能回来（`<`），不早于当月。
// 一列从上到下：今天、今晚、日历、某天、添加提醒、清除（已有日期时）。截止日模式只有日历和清除。
// 「添加提醒」不关弹窗（K2，Things：→ + Add Reminder → 输入时间）：同一个面板换成输入时间的那一步。

import ErrandStore
import Foundation

public struct MonthGrid: Equatable, Sendable {
    public enum Cell: Equatable, Sendable {
        case blank
        case day(LocalDay)
        /// 翻到下个月的 `>`。
        case next
    }

    public let today: LocalDay
    /// 显示的月份（1 号）；不早于今天所在的月。
    public let month: LocalDay
    /// 一行 7 格，星期一开头。
    public let cells: [Cell]

    public init(today: LocalDay, month: LocalDay? = nil) {
        self.today = today
        let first = (month ?? today).firstOfMonth
        self.month = max(first, today.firstOfMonth)
        cells = Self.layout(today: today, month: self.month)
    }

    public var isCurrentMonth: Bool { month == today.firstOfMonth }
    public var canGoBack: Bool { !isCurrentMonth }
    /// 能选的日子，按先后。
    public var days: [LocalDay] { cells.compactMap { if case .day(let d) = $0 { d } else { nil } } }

    public func isToday(_ day: LocalDay) -> Bool { day == today }
    public func contains(_ day: LocalDay) -> Bool { day >= today && day.firstOfMonth == month }

    public func next() -> MonthGrid { MonthGrid(today: today, month: month.adding(months: 1)) }
    public func previous() -> MonthGrid { MonthGrid(today: today, month: month.adding(months: -1)) }

    /// 月份名只在不是当月时显示（Things 没有年月标题栏）。
    public func title(locale: Locale) -> String? {
        guard !isCurrentMonth else { return nil }
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = TimeZone(identifier: "UTC")
        f.setLocalizedDateFormatFromTemplate("yMMMM")
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return f.string(from: c.date(from: DateComponents(year: month.year, month: month.month, day: 1))!)
    }

    /// 星期一 … 星期日的短名称。
    public static func weekdaySymbols(locale: Locale) -> [String] {
        let f = DateFormatter()
        f.locale = locale
        let symbols = f.shortWeekdaySymbols ?? []
        guard symbols.count == 7 else { return symbols }
        return Array(symbols[1...] + symbols[..<1])
    }

    /// 星期一 = 0 … 星期日 = 6。
    static func column(_ day: LocalDay) -> Int { (day.weekday + 5) % 7 }

    private static func layout(today: LocalDay, month: LocalDay) -> [Cell] {
        let start = month == today.firstOfMonth ? today : month
        var cells = [Cell](repeating: .blank, count: column(start))
        var day = start
        while day.firstOfMonth == month {
            cells.append(.day(day))
            day = day.adding(days: 1)
        }
        cells.append(.next)
        while cells.count % 7 != 0 { cells.append(.blank) }
        return cells
    }
}

public struct JumpStartModel: Equatable, Sendable {
    public enum Mode: Sendable { case when, deadline }

    /// 弹窗里的一行；日历算一行。
    public enum Item: Equatable, Sendable { case today, evening, calendar, someday, addReminder, clear }

    /// 键盘选中的是哪一行，日历里是哪一天。
    public enum Selection: Hashable, Sendable { case today, evening, day(LocalDay), someday, addReminder, clear }

    public enum Outcome: Equatable, Sendable {
        case when(When)
        case deadline(LocalDay?)
        /// 留在弹窗里，换成输入时间（输入框里打「3pm」设日期 + 提醒）。
        case addReminder
    }

    public let mode: Mode
    public let items: [Item]
    public private(set) var grid: MonthGrid
    public private(set) var selection: Selection

    /// `hasDate`：选中项已有计划日期（或截止日期），多一行「清除」。`offersReminder`：有「添加提醒」（笔记没有，N31）。
    public init(mode: Mode, today: LocalDay, hasDate: Bool, offersReminder: Bool = true) {
        self.mode = mode
        var items: [Item] = mode == .when ? [.today, .evening, .calendar, .someday, .addReminder] : [.calendar]
        if !offersReminder { items.removeAll { $0 == .addReminder } }
        if hasDate { items.append(.clear) }
        self.items = items
        grid = MonthGrid(today: today)
        selection = mode == .when ? .today : .day(today)
    }

    public var today: LocalDay { grid.today }

    public mutating func select(_ selection: Selection) {
        if case .day(let d) = selection {
            guard d >= today else { return }
            if !grid.contains(d) { grid = MonthGrid(today: today, month: d) }
        }
        self.selection = selection
    }

    public mutating func moveDown() {
        if case .day(let d) = selection, grid.contains(d.adding(days: 7)) {
            selection = .day(d.adding(days: 7))
        } else {
            step(by: 1)
        }
    }

    public mutating func moveUp() {
        if case .day(let d) = selection, grid.contains(d.adding(days: -7)) {
            selection = .day(d.adding(days: -7))
        } else {
            step(by: -1)
        }
    }

    public mutating func moveLeft() { moveDay(by: -1) }
    public mutating func moveRight() { moveDay(by: 1) }

    public mutating func showNextMonth() { changeMonth(grid.next()) }
    public mutating func showPreviousMonth() { changeMonth(grid.previous()) }

    public func outcome(_ selection: Selection) -> Outcome {
        switch (mode, selection) {
        case (_, .today): .when(.on(today, evening: false))
        case (_, .evening): .when(.on(today, evening: true))
        case (.when, .day(let d)): .when(.on(d, evening: false))
        case (.deadline, .day(let d)): .deadline(d)
        case (_, .someday): .when(.someday)
        case (_, .addReminder): .addReminder
        case (.when, .clear): .when(.anytime)
        case (.deadline, .clear): .deadline(nil)
        }
    }

    private var item: Item {
        switch selection {
        case .today: .today
        case .evening: .evening
        case .day: .calendar
        case .someday: .someday
        case .addReminder: .addReminder
        case .clear: .clear
        }
    }

    /// 移到上一行 / 下一行；进日历时从上面进选第一天，从下面进选最后一天。
    private mutating func step(by offset: Int) {
        guard let index = items.firstIndex(of: item), items.indices.contains(index + offset) else { return }
        switch items[index + offset] {
        case .today: selection = .today
        case .evening: selection = .evening
        case .calendar: selection = .day((offset > 0 ? grid.days.first : grid.days.last) ?? today)
        case .someday: selection = .someday
        case .addReminder: selection = .addReminder
        case .clear: selection = .clear
        }
    }

    /// ←→ 按天走，能跨月（日历跟着翻），不早于今天。
    private mutating func moveDay(by offset: Int) {
        guard case .day(let d) = selection else { return }
        select(.day(d.adding(days: offset)))
    }

    private mutating func changeMonth(_ next: MonthGrid) {
        grid = next
        if case .day = selection { selection = .day(grid.days.first ?? today) }
    }
}
