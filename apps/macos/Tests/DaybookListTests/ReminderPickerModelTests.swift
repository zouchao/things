// C4：ReminderPicker（ui-design.md §5.8）的纯 Swift 部分：时间输入的校验与规范化、常用时刻、
// 没有计划日期时的标题提示；以及列表上方的未覆盖 / 错过提示文案。

import XCTest
import DaybookCommands
import DaybookStore
@testable import DaybookList

final class ReminderPickerModelTests: XCTestCase {
    override func setUp() {
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func row(_ when: When, reminder: String? = nil) -> TaskRow {
        var r = TaskRow(id: UUID().uuidString, title: "t", when: when)
        r.reminderTime = reminder
        return r
    }

    func testPresetsMatchTheDesign() {
        XCTAssertEqual(ReminderPickerModel.presets, ["09:00", "12:00", "15:00", "18:00", "20:00"])
    }

    func testTypedTimesAreNormalisedOrRejected() {
        for (typed, want) in [("9:30", "09:30"), ("09:30", "09:30"), ("2000", "20:00"), ("0930", "09:30"), (" 7:05 ", "07:05"),
                              ("23:59", "23:59"), ("0:00", "00:00"), ("9", "09:00"), ("21", "21:00")] {
            XCTAssertEqual(ReminderPickerModel.normalise(typed), want, typed)
        }
        for bad in ["", "24:00", "9:60", "abc", "12:3", "123456", "-1:00", "９:３０x"] {
            XCTAssertNil(ReminderPickerModel.normalise(bad), bad)
        }
    }

    func testTitleWarnsWhenAnySelectedItemHasNoDate() {
        let today = LocalDay(year: 2026, month: 12, day: 18)
        let dated = ReminderPickerModel(rows: [row(.on(today, evening: false))])
        XCTAssertFalse(dated.schedulesForToday)
        XCTAssertEqual(dated.title, "提醒")
        for when in [When.inbox, .anytime, .someday] {
            let m = ReminderPickerModel(rows: [row(.on(today, evening: false)), row(when)])
            XCTAssertTrue(m.schedulesForToday, "\(when)")
            XCTAssertEqual(m.title, "提醒 · 同时安排到今天")
        }
    }

    func testStartsFromTheExistingSharedTime() {
        let today = LocalDay(year: 2026, month: 12, day: 18)
        XCTAssertEqual(ReminderPickerModel(rows: [row(.on(today, evening: false), reminder: "18:30")]).time, "18:30")
        let mixed = ReminderPickerModel(rows: [row(.on(today, evening: false), reminder: "18:30"), row(.anytime, reminder: "09:00")])
        XCTAssertEqual(mixed.time, "", "different times: start empty")
        XCTAssertTrue(mixed.canRemove)
        XCTAssertFalse(ReminderPickerModel(rows: [row(.anytime)]).canRemove)
    }

    func testBannerTextNamesTheCountAndTheEarliestTime() {
        let today = LocalDay(year: 2026, month: 12, day: 18)
        XCTAssertNil(ReminderBannerText.uncovered(count: 0, earliest: nil, today: today))
        XCTAssertEqual(ReminderBannerText.uncovered(count: 3, earliest: "2026-12-18T20:00", today: today),
                       "3 个提醒未能交给系统，最早 今天 20:00")
        XCTAssertEqual(ReminderBannerText.uncovered(count: 1, earliest: "2026-12-19T09:00", today: today),
                       "1 个提醒未能交给系统，最早 明天 09:00")
        XCTAssertEqual(ReminderBannerText.uncovered(count: 2, earliest: "2027-01-04T09:30", today: today),
                       "2 个提醒未能交给系统，最早 1月4日 09:30")
        XCTAssertEqual(ReminderBannerText.missed(count: 2, earliest: "2026-12-18T09:00", today: today),
                       "错过了 2 个提醒，最早 今天 09:00")
        L10n.current = Localizer(languages: ["en"])
        XCTAssertEqual(ReminderBannerText.uncovered(count: 3, earliest: "2026-12-18T20:00", today: today),
                       "3 reminders could not be handed to the system; earliest Today 20:00")
    }
}
