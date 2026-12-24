// C4：列表上方的未覆盖 / 错过提醒的提示文案（design.md §4.6：数量与最早时刻）。
// K2 删掉 ReminderPicker 以后，这部分从它的测试里搬过来。

import XCTest
import ErrandCommands
import ErrandStore
@testable import ErrandList

final class ReminderBannerTextTests: XCTestCase {
    override func setUp() {
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    func testBannerTextNamesTheCountAndTheEarliestTime() {
        let today = LocalDay(year: 2026, month: 12, day: 18)
        XCTAssertNil(ReminderBannerText.uncovered(count: 0, earliest: nil, reason: "rejected", today: today))
        XCTAssertEqual(ReminderBannerText.uncovered(count: 3, earliest: "2026-12-18T20:00", reason: "permission_off", today: today),
                       "系统里关掉了 Errand 的通知，3 个提醒不会弹出，最早 今天 20:00")
        XCTAssertEqual(ReminderBannerText.uncovered(count: 3, earliest: "2026-12-18T20:00", reason: "not_asked", today: today),
                       "还没有允许 Errand 发通知，3 个提醒不会弹出，最早 今天 20:00")
        XCTAssertEqual(ReminderBannerText.uncovered(count: 3, earliest: "2026-12-18T20:00", reason: "rejected", today: today),
                       "系统没有收下 3 个提醒，最早 今天 20:00")
        XCTAssertEqual(ReminderBannerText.uncovered(count: 1, earliest: "2026-12-19T09:00", reason: "rejected", today: today),
                       "系统没有收下 1 个提醒，最早 明天 09:00")
        XCTAssertEqual(ReminderBannerText.uncovered(count: 2, earliest: "2027-01-04T09:30", reason: "rejected", today: today),
                       "系统没有收下 2 个提醒，最早 1月4日 09:30")
        XCTAssertEqual(ReminderBannerText.missed(count: 2, earliest: "2026-12-18T09:00", today: today),
                       "错过了 2 个提醒，最早 今天 09:00")
        L10n.current = Localizer(languages: ["en"])
        XCTAssertEqual(ReminderBannerText.uncovered(count: 3, earliest: "2026-12-18T20:00", reason: "rejected", today: today),
                       "macOS did not accept 3 reminders; earliest Today 20:00")
    }
}
