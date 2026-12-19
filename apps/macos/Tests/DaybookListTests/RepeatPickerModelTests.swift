// C1：RepeatPicker（ui-design.md §5.7）的纯 Swift 部分：编辑状态 → 规则文本、规则描述、
// 预览文案（固定日程「接下来：…」最多 4 次并写明截止日；完成后「今天完成 → 下次出现在 X」）。

import XCTest
import DaybookCommands
import DaybookStore
@testable import DaybookList

final class RepeatPickerModelTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    func testWeeklyWithWeekdaysBuildsTheRule() {
        var m = RepeatPickerModel(today: d)
        m.unit = .week
        m.weekdays = [.monday, .wednesday]
        XCTAssertEqual(m.setting.rule, "FREQ=WEEKLY;BYDAY=MO,WE")
        XCTAssertEqual(m.setting.mode, .schedule)
        m.interval = 2
        XCTAssertEqual(m.setting.rule, "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE")
    }

    func testMonthlyDayLastDayAndNthWeekday() {
        var m = RepeatPickerModel(today: d)
        m.unit = .month
        m.monthDay = .day(31)
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYMONTHDAY=31")
        m.monthDay = .last
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYMONTHDAY=-1")
        m.monthDay = .weekday(ordinal: 2, .tuesday)
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYDAY=2TU")
        m.monthDay = .weekday(ordinal: -1, .friday)
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYDAY=-1FR")
    }

    func testEndAndLeadDaysAndAfterCompletion() {
        var m = RepeatPickerModel(today: d)
        m.unit = .day
        m.end = .count(3)
        XCTAssertEqual(m.setting.rule, "FREQ=DAILY;COUNT=3")
        m.end = .until(LocalDay(year: 2027, month: 1, day: 1))
        XCTAssertEqual(m.setting.rule, "FREQ=DAILY;UNTIL=20270101")
        m.leadDays = 5
        XCTAssertEqual(m.setting.leadDays, 5)
        m.mode = .afterCompletion
        XCTAssertNil(m.setting.leadDays, "lead days only for a fixed schedule")
        XCTAssertEqual(m.setting.rule, "FREQ=DAILY;UNTIL=20270101")
        // 星期几只用于「按日程 + 周」（§5.7）。
        m.unit = .week
        m.weekdays = [.monday]
        XCTAssertEqual(m.setting.rule, "FREQ=WEEKLY;UNTIL=20270101")
    }

    func testRoundTripsAnExistingRule() {
        let m = RepeatPickerModel(today: d, setting: RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;INTERVAL=3;BYDAY=-1FR", leadDays: 2),
                                  until: LocalDay(year: 2027, month: 6, day: 1), count: nil)
        XCTAssertEqual(m.unit, .month)
        XCTAssertEqual(m.interval, 3)
        XCTAssertEqual(m.monthDay, .weekday(ordinal: -1, .friday))
        XCTAssertEqual(m.leadDays, 2)
        XCTAssertEqual(m.end, .until(LocalDay(year: 2027, month: 6, day: 1)))
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;INTERVAL=3;BYDAY=-1FR;UNTIL=20270601")
    }

    func testDescriptionAndPreviewText() {
        let saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
        defer { L10n.current = saved }
        var m = RepeatPickerModel(today: d)
        m.unit = .week
        m.weekdays = [.monday, .wednesday]
        XCTAssertEqual(m.summary, "每周：周一、周三")
        let preview = [
            RepeatPreviewItem(occurrence: LocalDay(year: 2026, month: 12, day: 21), appear: LocalDay(year: 2026, month: 12, day: 21), deadline: nil),
            RepeatPreviewItem(occurrence: LocalDay(year: 2026, month: 12, day: 23), appear: LocalDay(year: 2026, month: 12, day: 23), deadline: nil),
        ]
        XCTAssertEqual(m.previewText(preview), "接下来：12月21日、12月23日")
        let lead = [RepeatPreviewItem(occurrence: LocalDay(year: 2027, month: 1, day: 15), appear: LocalDay(year: 2027, month: 1, day: 10),
                                      deadline: LocalDay(year: 2027, month: 1, day: 15))]
        XCTAssertEqual(m.previewText(lead), "接下来：1月10日（1月15日截止）")
        m.mode = .afterCompletion
        XCTAssertEqual(m.previewText([RepeatPreviewItem(occurrence: LocalDay(year: 2026, month: 12, day: 25),
                                                        appear: LocalDay(year: 2026, month: 12, day: 25), deadline: nil)]),
                       "今天完成 → 下次出现在 12月25日")
        m.mode = .schedule
        m.unit = .month
        m.monthDay = .last
        XCTAssertEqual(m.summary, "每月：最后一天")
        m.interval = 2
        m.monthDay = .weekday(ordinal: 2, .tuesday)
        XCTAssertEqual(m.summary, "每 2 个月：第 2 个周二")
        XCTAssertEqual(m.previewText([]), "没有接下来的日期")

        L10n.current = Localizer(languages: ["en"])
        m.mode = .schedule
        m.unit = .week
        m.interval = 1
        m.weekdays = [.monday, .wednesday]
        XCTAssertEqual(m.summary, "Every week on Mon, Wed")
    }

    func testRowBadgesForForecastCopyAndTemplate() {
        let day = LocalDay(year: 2026, month: 12, day: 21)
        var forecast = TaskRow(id: "t@2026-12-21", title: "例会", when: .on(day, evening: false))
        forecast.repeatBadge = .forecast(templateID: "t", occurrence: day)
        let row = TaskListModel.Row(forecast, view: .upcoming, today: d)
        XCTAssertEqual(row.repeatStyle, .forecast)
        var copy = TaskRow(id: "c", title: "例会")
        copy.repeatBadge = .copy(templateID: "t", occurrence: day)
        XCTAssertEqual(TaskListModel.Row(copy, view: .today, today: d).repeatStyle, .copy)
        var template = TaskRow(id: "t", title: "例会")
        template.repeatBadge = .template(ruleID: "r")
        XCTAssertEqual(TaskListModel.Row(template, view: .project("p"), today: d).repeatStyle, .template)
        XCTAssertEqual(TaskListModel.Row(TaskRow(id: "x", title: "x"), view: .today, today: d).repeatStyle, nil)
    }
}
