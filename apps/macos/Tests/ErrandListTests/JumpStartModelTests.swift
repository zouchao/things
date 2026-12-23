// D2：Jump Start（When 弹窗）的纯 Swift 部分。月历按星期一开头排；当月从今天所在的那一周开始，
// 今天以前的格子空着；今天画成 ★；只有一个 `>` 翻到下个月，翻过去以后才有 `<`。
// 键盘：↑↓ 在 今天 → 今晚 → 日历 → 某天 → 添加提醒 → 清除 之间走，日历里 ←→ 按天、↑↓ 按周，←→ 能跨月。

import XCTest
import DaybookStore
@testable import DaybookList

final class JumpStartModelTests: XCTestCase {
    /// 2026-12-18 是星期五。
    private let today = LocalDay(year: 2026, month: 12, day: 18)
    private func day(_ y: Int, _ m: Int, _ d: Int) -> LocalDay { LocalDay(year: y, month: m, day: d) }

    // MARK: 月历

    func testCurrentMonthStartsAtTodaysWeekWithPastDaysBlank() {
        let grid = MonthGrid(today: today)
        XCTAssertTrue(grid.isCurrentMonth)
        XCTAssertFalse(grid.canGoBack)
        // 第一行：周一 12-14 … 周四 12-17 空着，周五 ★，周六 19，周日 20。
        XCTAssertEqual(Array(grid.cells.prefix(7)),
                       [.blank, .blank, .blank, .blank, .day(today), .day(day(2026, 12, 19)), .day(day(2026, 12, 20))])
        // 最后一行：28 … 31，然后是 `>`，剩下的空着。
        XCTAssertEqual(Array(grid.cells.suffix(7)),
                       [.day(day(2026, 12, 28)), .day(day(2026, 12, 29)), .day(day(2026, 12, 30)), .day(day(2026, 12, 31)),
                        .next, .blank, .blank])
        XCTAssertEqual(grid.cells.count % 7, 0)
        XCTAssertEqual(grid.days.first, today)
        XCTAssertEqual(grid.days.last, day(2026, 12, 31))
        XCTAssertEqual(grid.days.count, 14)
        XCTAssertTrue(grid.isToday(today))
        XCTAssertFalse(grid.contains(day(2026, 12, 17)), "yesterday is not selectable")
    }

    func testNextMonthIsAFullMondayFirstMonth() {
        let grid = MonthGrid(today: today).next()
        XCTAssertFalse(grid.isCurrentMonth)
        XCTAssertTrue(grid.canGoBack)
        XCTAssertEqual(grid.month, day(2027, 1, 1))
        // 2027-01-01 是星期五：前四格空着。
        XCTAssertEqual(Array(grid.cells.prefix(5)), [.blank, .blank, .blank, .blank, .day(day(2027, 1, 1))])
        XCTAssertEqual(grid.days.count, 31)
        XCTAssertNil(grid.days.first { grid.isToday($0) })
        XCTAssertEqual(grid.cells.filter { $0 == .next }.count, 1)
        XCTAssertEqual(grid.previous(), MonthGrid(today: today))
        XCTAssertEqual(MonthGrid(today: today).previous(), MonthGrid(today: today), "never before the current month")
    }

    func testArrowGetsItsOwnRowWhenTheMonthEndsOnSunday() {
        // 2027-02-28 是星期日：`>` 放到新的一行第一格。
        let grid = MonthGrid(today: today, month: day(2027, 2, 1))
        XCTAssertEqual(grid.cells.suffix(7), [.next, .blank, .blank, .blank, .blank, .blank, .blank])
        XCTAssertEqual(grid.cells.count, 35)
    }

    func testTodayOnMondayAndOnTheLastDay() {
        let monday = MonthGrid(today: day(2026, 12, 14))
        XCTAssertEqual(monday.cells.first, .day(day(2026, 12, 14)))
        let last = MonthGrid(today: day(2026, 12, 31))
        XCTAssertEqual(Array(last.cells.prefix(7)), [.blank, .blank, .blank, .day(day(2026, 12, 31)), .next, .blank, .blank])
        XCTAssertEqual(last.days, [day(2026, 12, 31)])
    }

    func testMonthTitleOnlyAwayFromTheCurrentMonth() {
        let zh = Locale(identifier: "zh-Hans")
        XCTAssertNil(MonthGrid(today: today).title(locale: zh))
        XCTAssertEqual(MonthGrid(today: today).next().title(locale: zh), "2027年1月")
        XCTAssertEqual(MonthGrid(today: today, month: day(2027, 1, 1)).title(locale: Locale(identifier: "en")), "January 2027")
    }

    func testWeekdaySymbolsStartOnMonday() {
        XCTAssertEqual(MonthGrid.weekdaySymbols(locale: Locale(identifier: "en")),
                       ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        XCTAssertEqual(MonthGrid.weekdaySymbols(locale: Locale(identifier: "zh-Hans")).first, "周一")
        XCTAssertEqual(MonthGrid.weekdaySymbols(locale: Locale(identifier: "zh-Hans")).last, "周日")
    }

    // MARK: 键盘选择

    func testWhenModeStartsOnTodayAndWalksDownTheColumn() {
        var m = JumpStartModel(mode: .when, today: today, hasDate: true)
        XCTAssertEqual(m.selection, .today)
        m.moveUp()
        XCTAssertEqual(m.selection, .today, "nothing above Today")
        m.moveDown()
        XCTAssertEqual(m.selection, .evening)
        m.moveDown()
        XCTAssertEqual(m.selection, .day(today), "into the calendar at its first day")
        m.moveDown()
        XCTAssertEqual(m.selection, .day(day(2026, 12, 25)), "↓ is a week in the calendar")
        m.moveDown()
        XCTAssertEqual(m.selection, .someday, "past the last row: leaves the calendar")
        m.moveDown()
        XCTAssertEqual(m.selection, .addReminder)
        m.moveDown()
        XCTAssertEqual(m.selection, .clear)
        m.moveDown()
        XCTAssertEqual(m.selection, .clear, "nothing below Clear")
        m.moveUp()
        m.moveUp()
        m.moveUp()
        XCTAssertEqual(m.selection, .day(day(2026, 12, 31)), "back into the calendar at its last day")
        m.moveUp()
        XCTAssertEqual(m.selection, .day(day(2026, 12, 24)))
        m.moveUp()
        XCTAssertEqual(m.selection, .evening, "a week back would be before today")
    }

    func testClearOnlyWhenThereIsADate() {
        var m = JumpStartModel(mode: .when, today: today, hasDate: false)
        XCTAssertEqual(m.items, [.today, .evening, .calendar, .someday, .addReminder])
        m.select(.addReminder)
        m.moveDown()
        XCTAssertEqual(m.selection, .addReminder)
        XCTAssertEqual(JumpStartModel(mode: .when, today: today, hasDate: true).items.last, .clear)
    }

    func testLeftAndRightMoveByDayAcrossMonthEdges() {
        var m = JumpStartModel(mode: .when, today: today, hasDate: false)
        m.moveRight()
        XCTAssertEqual(m.selection, .today, "←→ do nothing outside the calendar")
        m.select(.day(today))
        m.moveLeft()
        XCTAssertEqual(m.selection, .day(today), "not before today")
        m.select(.day(day(2026, 12, 31)))
        m.moveRight()
        XCTAssertEqual(m.selection, .day(day(2027, 1, 1)))
        XCTAssertEqual(m.grid.month, day(2027, 1, 1), "the calendar follows to January")
        m.moveLeft()
        XCTAssertEqual(m.selection, .day(day(2026, 12, 31)))
        XCTAssertTrue(m.grid.isCurrentMonth)
    }

    func testUpAndDownInALaterMonthStayInsideIt() {
        var m = JumpStartModel(mode: .when, today: today, hasDate: false)
        m.showNextMonth()
        m.select(.day(day(2027, 1, 5)))
        m.moveUp()
        XCTAssertEqual(m.selection, .evening)
        m.select(.day(day(2027, 1, 28)))
        m.moveDown()
        XCTAssertEqual(m.selection, .someday)
        m.moveUp()
        XCTAssertEqual(m.selection, .day(day(2027, 1, 31)))
        XCTAssertEqual(m.grid.month, day(2027, 1, 1))
    }

    func testChangingMonthMovesADaySelectionIntoTheNewMonth() {
        var m = JumpStartModel(mode: .when, today: today, hasDate: false)
        m.select(.day(day(2026, 12, 20)))
        m.showNextMonth()
        XCTAssertEqual(m.selection, .day(day(2027, 1, 1)))
        m.showPreviousMonth()
        XCTAssertEqual(m.selection, .day(today))
        m.select(.evening)
        m.showNextMonth()
        XCTAssertEqual(m.selection, .evening, "a row selection is kept")
    }

    func testDeadlineModeIsJustTheCalendarAndClear() {
        var m = JumpStartModel(mode: .deadline, today: today, hasDate: true)
        XCTAssertEqual(m.items, [.calendar, .clear])
        XCTAssertEqual(m.selection, .day(today))
        m.moveUp()
        XCTAssertEqual(m.selection, .day(today))
        m.moveDown()
        m.moveDown()
        XCTAssertEqual(m.selection, .clear)
        XCTAssertEqual(JumpStartModel(mode: .deadline, today: today, hasDate: false).items, [.calendar])
    }

    func testOutcomes() {
        let when = JumpStartModel(mode: .when, today: today, hasDate: true)
        XCTAssertEqual(when.outcome(.today), .when(.on(today, evening: false)))
        XCTAssertEqual(when.outcome(.evening), .when(.on(today, evening: true)))
        XCTAssertEqual(when.outcome(.day(day(2026, 12, 19))), .when(.on(day(2026, 12, 19), evening: false)))
        XCTAssertEqual(when.outcome(.someday), .when(.someday))
        XCTAssertEqual(when.outcome(.addReminder), .addReminder, "the time step of the same panel")
        XCTAssertEqual(when.outcome(.clear), .when(.anytime), "Things: Clear sends the item to Anytime")
        let deadline = JumpStartModel(mode: .deadline, today: today, hasDate: true)
        XCTAssertEqual(deadline.outcome(.day(today)), .deadline(today))
        XCTAssertEqual(deadline.outcome(.clear), .deadline(nil))
    }
}
