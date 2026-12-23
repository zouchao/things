// C4：列表上方的未覆盖 / 错过提醒的提示文案（design.md §4.6：数量与最早时刻）。
// K2 删掉 ReminderPicker 以后，这部分从它的测试里搬过来。

import XCTest
import DaybookCommands
import DaybookStore
@testable import DaybookList

final class ReminderBannerTextTests: XCTestCase {
    override func setUp() {
        L10n.current = Localizer(languages: ["zh-Hans"])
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
