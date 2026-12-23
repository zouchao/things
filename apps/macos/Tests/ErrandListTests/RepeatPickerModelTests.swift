// RepeatPicker（Things 的 Repeat 对话框，I4）的纯 Swift 部分：先选「完成后」还是每天/每周/每月/每年；
// 每周、每月、每年下面是一列日期规则，＋ 加一条、– 去掉一条（周一…周五、每月第三个周二、每年 3月15日）；
// 结束：永不 / 于某天 / 重复 N 次后；「添加截止日期」+「提前 N 天」和说明行；提醒时刻；顶部的实时描述。
// 规则文本每条日期规则一行（核心取并集），预览由核心算，这里只排版。

import XCTest
import DaybookCommands
import DaybookStore
@testable import DaybookList

final class RepeatPickerModelTests: XCTestCase {
    /// 2026-12-18 是周五。
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func zh(_ body: () throws -> Void) rethrows {
        let saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
        defer { L10n.current = saved }
        try body()
    }

    private func en(_ body: () throws -> Void) rethrows {
        let saved = L10n.current
        L10n.current = Localizer(languages: ["en"])
        defer { L10n.current = saved }
        try body()
    }

    // MARK: 第一项选择

    func testTheFirstChoiceIsAfterCompletionOrDailyWeeklyMonthlyYearly() {
        var m = RepeatPickerModel(today: d)
        XCTAssertEqual(RepeatPickerModel.Kind.allCases, [.afterCompletion, .daily, .weekly, .monthly, .yearly])
        XCTAssertEqual(m.kind, .weekly, "a new repeat starts weekly on today's weekday, like Things")
        XCTAssertEqual(m.dayRules, [.weekday(.friday)])
        XCTAssertEqual(m.setting.rule, "FREQ=WEEKLY;BYDAY=FR")
        XCTAssertEqual(m.setting.mode, .schedule)

        m.kind = .afterCompletion
        XCTAssertEqual(m.setting.mode, .afterCompletion)
        XCTAssertEqual(m.setting.rule, "FREQ=WEEKLY", "after completion: every N units, no day rules")
        m.afterUnit = .day
        m.interval = 3
        XCTAssertEqual(m.setting.rule, "FREQ=DAILY;INTERVAL=3")
        XCTAssertFalse(m.showsDayRules)
        XCTAssertFalse(m.showsEnd, "Things offers an end date only on a regular schedule")
        XCTAssertFalse(m.showsDeadline)

        m.kind = .daily
        m.interval = 2
        XCTAssertEqual(m.setting.mode, .schedule)
        XCTAssertEqual(m.setting.rule, "FREQ=DAILY;INTERVAL=2")
        XCTAssertFalse(m.showsDayRules)
        XCTAssertTrue(m.showsEnd)
        XCTAssertTrue(m.showsDeadline)
    }

    // MARK: 日期规则列表

    func testWeeklyDayRulesAddWithPlusAndRemoveWithMinus() {
        var m = RepeatPickerModel(today: d)
        m.dayRules = [.weekday(.monday)]
        // ＋：加下一天（周一之后是周二）……加到周五就是工作日。
        for _ in 0..<4 { m.addDayRule(after: m.dayRules.count - 1) }
        XCTAssertEqual(m.dayRules, [.weekday(.monday), .weekday(.tuesday), .weekday(.wednesday), .weekday(.thursday), .weekday(.friday)])
        XCTAssertEqual(m.setting.rule, "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR")
        // –：去掉一条；最后一条不能去掉（Things 的 – 只在多于一条时可用）。
        m.removeDayRule(at: 2)
        XCTAssertEqual(m.setting.rule, "FREQ=WEEKLY;BYDAY=MO,TU,TH,FR")
        XCTAssertTrue(m.canRemoveDayRule)
        m.dayRules = [.weekday(.monday)]
        XCTAssertFalse(m.canRemoveDayRule)
        m.removeDayRule(at: 0)
        XCTAssertEqual(m.dayRules, [.weekday(.monday)])
        m.interval = 2
        XCTAssertEqual(m.setting.rule, "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO")
    }

    func testMonthlyDayRulesCoverDayNumbersNthWeekdaysLastWeekdayAndUnion() {
        var m = RepeatPickerModel(today: d)
        m.kind = .monthly
        XCTAssertEqual(m.dayRules, [.monthDay(18)], "monthly starts on today's day of month")
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYMONTHDAY=18")
        m.dayRules = [.nth(3, .weekday(.tuesday))]
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYDAY=3TU")
        m.dayRules = [.nth(-1, .weekday(.friday))]
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYDAY=-1FR")
        m.dayRules = [.monthDay(-1)]
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYMONTHDAY=-1")
        m.dayRules = [.nth(-1, .workday)]
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1")
        m.dayRules = [.nth(1, .weekendDay)]
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYDAY=SA,SU;BYSETPOS=1")
        m.dayRules = [.nth(2, .day)]
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYMONTHDAY=2", "the 2nd day is day 2")
        m.dayRules = [.nth(-1, .day)]
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYMONTHDAY=-1")
        // 几条：每条一行，核心取并集；数字日合在一行。
        m.dayRules = [.nth(3, .weekday(.tuesday)), .monthDay(1), .monthDay(15), .nth(-1, .workday)]
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYDAY=3TU\nFREQ=MONTHLY;BYMONTHDAY=1,15\nFREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1")
        // ＋ 在当前行后面加一条同类的下一个。
        m.dayRules = [.nth(3, .weekday(.tuesday))]
        m.addDayRule(after: 0)
        XCTAssertEqual(m.dayRules, [.nth(3, .weekday(.tuesday)), .nth(4, .weekday(.tuesday))])
        m.dayRules = [.monthDay(15)]
        m.addDayRule(after: 0)
        XCTAssertEqual(m.dayRules, [.monthDay(15), .monthDay(16)])
    }

    func testYearlyDayRulesNameTheMonth() {
        var m = RepeatPickerModel(today: d)
        m.kind = .yearly
        XCTAssertEqual(m.dayRules, [.yearDay(month: 12, .monthDay(18))])
        m.dayRules = [.yearDay(month: 3, .monthDay(15))]
        XCTAssertEqual(m.setting.rule, "FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=15")
        m.dayRules = [.yearDay(month: 11, .nth(4, .weekday(.thursday)))]
        XCTAssertEqual(m.setting.rule, "FREQ=YEARLY;BYMONTH=11;BYDAY=4TH")
        m.dayRules = [.yearDay(month: 3, .nth(-1, .workday))]
        XCTAssertEqual(m.setting.rule, "FREQ=YEARLY;BYMONTH=3;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1")
        m.dayRules = [.yearDay(month: 3, .monthDay(15)), .yearDay(month: 9, .monthDay(1))]
        XCTAssertEqual(m.setting.rule, "FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=15\nFREQ=YEARLY;BYMONTH=9;BYMONTHDAY=1")
        m.addDayRule(after: 1)
        XCTAssertEqual(m.dayRules.last, .yearDay(month: 10, .monthDay(1)), "＋ adds the next month")
    }

    /// 切换种类时日期规则换成新种类的默认值（不把「周一」带进每月）。
    func testChangingTheKindResetsTheDayRulesToThatKindsDefault() {
        var m = RepeatPickerModel(today: d)
        m.dayRules = [.weekday(.monday), .weekday(.tuesday)]
        m.kind = .monthly
        XCTAssertEqual(m.dayRules, [.monthDay(18)])
        m.kind = .weekly
        XCTAssertEqual(m.dayRules, [.weekday(.friday)])
    }

    // MARK: 结束、截止日、提醒

    func testEndDateFirstThenCountAndDeadlineWithLeadDays() {
        var m = RepeatPickerModel(today: d)
        XCTAssertEqual(RepeatPickerModel.EndChoice.allCases, [.never, .onDate, .afterCount], "end date before the count")
        m.kind = .daily
        m.end = .until(LocalDay(year: 2027, month: 1, day: 1))
        XCTAssertEqual(m.setting.rule, "FREQ=DAILY;UNTIL=20270101")
        m.end = .count(3)
        XCTAssertEqual(m.setting.rule, "FREQ=DAILY;COUNT=3")
        // 多条日期规则：结束条件写在每一行（核心要求一致）。
        m.kind = .monthly
        m.dayRules = [.monthDay(1), .nth(3, .weekday(.tuesday))]
        m.end = .until(LocalDay(year: 2027, month: 6, day: 1))
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;BYMONTHDAY=1;UNTIL=20270601\nFREQ=MONTHLY;BYDAY=3TU;UNTIL=20270601")

        XCTAssertNil(m.setting.leadDays)
        m.addsDeadline = true
        XCTAssertEqual(m.setting.leadDays, 0, "deadline on the repeat day, 0 days earlier")
        m.leadDays = 5
        XCTAssertEqual(m.setting.leadDays, 5)
        m.reminderTime = "09:30"
        XCTAssertEqual(m.setting.reminderTime, "09:30")
        m.kind = .afterCompletion
        XCTAssertNil(m.setting.leadDays, "deadlines only on a regular schedule")
        XCTAssertEqual(m.setting.reminderTime, "09:30", "reminders work in both modes")
        XCTAssertFalse(m.setting.rule.contains("UNTIL"), "no end in after-completion mode")
    }

    /// 说明行（Things 的例子：每月 15 日，提前 5 天 → 10 日出现、15 日截止）。
    func testTheDeadlineExplanationLine() {
        zh {
            var m = RepeatPickerModel(today: d)
            m.kind = .monthly
            m.dayRules = [.monthDay(15)]
            XCTAssertNil(m.deadlineExplanation)
            m.addsDeadline = true
            m.leadDays = 5
            XCTAssertEqual(m.deadlineExplanation, "每月 15 日截止，10 日出现")
            m.leadDays = 0
            XCTAssertEqual(m.deadlineExplanation, "截止日就是出现的那天")
            m.dayRules = [.nth(3, .weekday(.tuesday))]
            m.leadDays = 2
            XCTAssertEqual(m.deadlineExplanation, "在重复日截止，提前 2 天出现")
        }
        en {
            var m = RepeatPickerModel(today: d)
            m.kind = .monthly
            m.dayRules = [.monthDay(15)]
            m.addsDeadline = true
            m.leadDays = 5
            XCTAssertEqual(m.deadlineExplanation, "Due on the 15th, appears on the 10th")
        }
    }

    // MARK: 已有规则

    func testRoundTripsExistingRules() {
        let m = RepeatPickerModel(today: d, setting: RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;INTERVAL=3;BYDAY=-1FR", leadDays: 2,
                                                                   reminderTime: "08:00"),
                                  until: LocalDay(year: 2027, month: 6, day: 1), count: nil)
        XCTAssertEqual(m.kind, .monthly)
        XCTAssertEqual(m.interval, 3)
        XCTAssertEqual(m.dayRules, [.nth(-1, .weekday(.friday))])
        XCTAssertTrue(m.addsDeadline)
        XCTAssertEqual(m.leadDays, 2)
        XCTAssertEqual(m.reminderTime, "08:00")
        XCTAssertEqual(m.end, .until(LocalDay(year: 2027, month: 6, day: 1)))
        XCTAssertEqual(m.setting.rule, "FREQ=MONTHLY;INTERVAL=3;BYDAY=-1FR;UNTIL=20270601")

        for rule in ["FREQ=MONTHLY;BYDAY=3TU\nFREQ=MONTHLY;BYMONTHDAY=1,15\nFREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
                     "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR",
                     "FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=15\nFREQ=YEARLY;BYMONTH=11;BYDAY=4TH",
                     "FREQ=DAILY;INTERVAL=2"] {
            let again = RepeatPickerModel(today: d, setting: RepeatSetting(mode: .schedule, rule: rule), until: nil, count: nil)
            XCTAssertEqual(again.setting.rule, rule)
        }
        let after = RepeatPickerModel(today: d, setting: RepeatSetting(mode: .afterCompletion, rule: "FREQ=MONTHLY;INTERVAL=2"),
                                      until: nil, count: nil)
        XCTAssertEqual(after.kind, .afterCompletion)
        XCTAssertEqual(after.afterUnit, .month)
        XCTAssertEqual(after.interval, 2)
        // 次数：核心存剩余次数，编辑时照旧显示。
        let counted = RepeatPickerModel(today: d, setting: RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"), until: nil, count: 4)
        XCTAssertEqual(counted.end, .count(4))
        // 一周的规则没有 BYDAY：锚点的星期几（编辑时显示成一条）。
        let plainWeekly = RepeatPickerModel(today: d, setting: RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY", anchor: LocalDay(year: 2026, month: 12, day: 21)),
                                            until: nil, count: nil)
        XCTAssertEqual(plainWeekly.dayRules, [.weekday(.monday)])
    }

    // MARK: 顶部描述与预览

    func testTheLiveSummaryReadsLikeThings() {
        zh {
            var m = RepeatPickerModel(today: d)
            m.dayRules = [.weekday(.monday), .weekday(.wednesday)]
            XCTAssertEqual(m.summary, "每周一、周三")
            m.dayRules = RepeatWeekday.allCases.filter { $0 < .saturday }.map(RepeatPickerModel.DayRule.weekday)
            XCTAssertEqual(m.summary, "每个工作日")
            m.interval = 2
            m.dayRules = [.weekday(.monday)]
            XCTAssertEqual(m.summary, "每 2 周的周一")
            m.interval = 1
            m.kind = .monthly
            m.dayRules = [.nth(3, .weekday(.tuesday))]
            XCTAssertEqual(m.summary, "每月第三个周二")
            m.dayRules = [.monthDay(1), .monthDay(15)]
            XCTAssertEqual(m.summary, "每月 1 日、15 日")
            m.dayRules = [.monthDay(-1)]
            XCTAssertEqual(m.summary, "每月最后一天")
            m.dayRules = [.nth(-1, .workday)]
            XCTAssertEqual(m.summary, "每月最后一个工作日")
            m.interval = 3
            m.dayRules = [.nth(1, .weekendDay)]
            XCTAssertEqual(m.summary, "每 3 个月的第一个周末日")
            m.interval = 1
            m.kind = .yearly
            m.dayRules = [.yearDay(month: 3, .monthDay(15))]
            XCTAssertEqual(m.summary, "每年 3月15日")
            m.dayRules = [.yearDay(month: 11, .nth(4, .weekday(.thursday)))]
            XCTAssertEqual(m.summary, "每年 11月第四个周四")
            m.kind = .daily
            XCTAssertEqual(m.summary, "每天")
            m.kind = .afterCompletion
            m.afterUnit = .week
            XCTAssertEqual(m.summary, "完成后 1 周")
            m.end = .until(LocalDay(year: 2027, month: 1, day: 31))
            XCTAssertEqual(m.summary, "完成后 1 周", "no end in after-completion mode")
            m.kind = .daily
            XCTAssertEqual(m.summary, "每天，到 2027年1月31日为止")
            m.end = .count(5)
            XCTAssertEqual(m.summary, "每天，共 5 次")
        }
        en {
            var m = RepeatPickerModel(today: d)
            m.kind = .monthly
            m.dayRules = [.nth(3, .weekday(.tuesday))]
            XCTAssertEqual(m.summary, "Every month on the third Tuesday")
            m.dayRules = [.weekday(.monday)]
            m.kind = .weekly
            m.dayRules = [.weekday(.monday), .weekday(.wednesday)]
            XCTAssertEqual(m.summary, "Every week on Monday, Wednesday")
            m.kind = .yearly
            m.dayRules = [.yearDay(month: 3, .monthDay(15))]
            XCTAssertEqual(m.summary, "Every year on March 15")
            m.kind = .afterCompletion
            m.afterUnit = .day
            m.interval = 3
            XCTAssertEqual(m.summary, "3 days after completion")
        }
    }

    func testPreviewText() {
        zh {
            var m = RepeatPickerModel(today: d)
            let preview = [
                RepeatPreviewItem(occurrence: LocalDay(year: 2026, month: 12, day: 21), appear: LocalDay(year: 2026, month: 12, day: 21), deadline: nil),
                RepeatPreviewItem(occurrence: LocalDay(year: 2026, month: 12, day: 23), appear: LocalDay(year: 2026, month: 12, day: 23), deadline: nil),
            ]
            XCTAssertEqual(m.previewText(preview), "接下来：12月21日、12月23日")
            m.addsDeadline = true
            m.leadDays = 5
            let lead = [RepeatPreviewItem(occurrence: LocalDay(year: 2027, month: 1, day: 15), appear: LocalDay(year: 2027, month: 1, day: 10),
                                          deadline: LocalDay(year: 2027, month: 1, day: 15))]
            XCTAssertEqual(m.previewText(lead), "接下来：1月10日（1月15日截止）")
            m.kind = .afterCompletion
            XCTAssertEqual(m.previewText([RepeatPreviewItem(occurrence: LocalDay(year: 2026, month: 12, day: 25),
                                                            appear: LocalDay(year: 2026, month: 12, day: 25), deadline: nil)]),
                           "今天完成 → 下次出现在 12月25日")
            XCTAssertEqual(m.previewText([]), "没有接下来的日期")
        }
    }

    /// 每个日期规则行的控件选项：给控制器用的标题和取值（序号、星期几、月份、几号）。
    func testDayRuleRowChoices() {
        zh {
            XCTAssertEqual(RepeatPickerModel.ordinalChoices, [1, 2, 3, 4, 5, -1])
            XCTAssertEqual(RepeatPickerModel.ordinalTitle(3), "第三个")
            XCTAssertEqual(RepeatPickerModel.ordinalTitle(-1), "最后一个")
            XCTAssertEqual(RepeatPickerModel.DayKind.allCases.map(\.title),
                           ["天", "工作日", "周末日", "周一", "周二", "周三", "周四", "周五", "周六", "周日"])
            XCTAssertEqual(RepeatPickerModel.monthDayTitle(15), "15 日")
            XCTAssertEqual(RepeatPickerModel.monthDayTitle(-1), "最后一天")
            XCTAssertEqual(RepeatPickerModel.monthTitle(3), "3月")
        }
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
