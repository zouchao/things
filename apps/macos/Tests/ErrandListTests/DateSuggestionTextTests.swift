// I3：When / 截止日输入框的建议行怎么写（docs/things-reference/move-and-dates-mac-detail.jpg、natural-language-mac-sheet.jpg）：
// - 左边是识别出的结果：「10w」写「10 周后」，「er mar 10」写「周二 3月17日 2026」（带年份的日期）；今天、明天、今晚、某天写词；
// - 右边灰字是另一种写法：日期配「127 天后」，相对的配「2026年1月19日 周一」；
// - 带时间时左边跟着时间；截止日丢掉的时间在右边说明。

import DaybookCommands
import DaybookStore
import XCTest
@testable import DaybookList

@MainActor
final class DateSuggestionTextTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    override func tearDown() {
        L10n.current = Localizer(languages: ["zh-Hans"])
        super.tearDown()
    }

    private func on(_ y: Int, _ m: Int, _ day: Int) -> When { .on(LocalDay(year: y, month: m, day: day), evening: false) }

    private func text(_ c: DateCandidate) -> [String] {
        let t = DateSuggestionText(c, today: d)
        return [t.title, t.detail]
    }

    func testChinese() {
        L10n.current = Localizer(languages: ["zh-Hans"])
        XCTAssertEqual(text(DateCandidate(when: on(2027, 3, 16), time: nil, label: .date, text: "", timeIgnored: false))[0],
                       "周二 3月16日 2027")
        XCTAssertEqual(text(DateCandidate(when: on(2027, 3, 16), time: nil, label: .date, text: "", timeIgnored: false))[1], "88 天后")
        let weeks = text(DateCandidate(when: on(2027, 2, 26), time: nil, label: .offset(count: 10, unit: "week"), text: "",
                                       timeIgnored: false))
        XCTAssertEqual(weeks[0], "10 周后")
        XCTAssertEqual(weeks[1], "2027年2月26日 周五")
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 18), time: nil, label: .today, text: "", timeIgnored: false))[0], "今天")
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 18), time: nil, label: .today, text: "", timeIgnored: false))[1],
                       "12月18日 周五")
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 19), time: nil, label: .tomorrow, text: "", timeIgnored: false))[0], "明天")
        XCTAssertEqual(text(DateCandidate(when: .on(d, evening: true), time: nil, label: .evening, text: "", timeIgnored: false))[0], "今晚")
        XCTAssertEqual(text(DateCandidate(when: .someday, time: nil, label: .someday, text: "", timeIgnored: false)), ["某天", ""])
        XCTAssertEqual(text(DateCandidate(when: .anytime, time: nil, label: .anytime, text: "", timeIgnored: false)), ["随时", ""])
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 19), time: nil, label: .date, text: "", timeIgnored: false))[1], "1 天后")
        // 带时间：左边跟着时间（Things「Tomorrow 10:00」）。
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 19), time: "10:00", label: .tomorrow, text: "", timeIgnored: false))[0],
                       "明天 10:00")
        // 截止日丢掉的时间：右边说明。
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 22), time: nil, label: .date, text: "", timeIgnored: true))[1],
                       "4 天后 · 截止日期不带时间")
    }

    func testEnglishLikeThings() {
        L10n.current = Localizer(languages: ["en"])
        let t = text(DateCandidate(when: on(2026, 3, 17), time: nil, label: .date, text: "", timeIgnored: false))
        XCTAssertEqual(t[0], "Tue, Mar 17")
        let weeks = text(DateCandidate(when: on(2027, 2, 26), time: nil, label: .offset(count: 10, unit: "week"), text: "",
                                       timeIgnored: false))
        XCTAssertEqual(weeks, ["in 10 weeks", "Fri, Feb 26, 2027"])
        XCTAssertEqual(text(DateCandidate(when: on(2027, 3, 16), time: nil, label: .date, text: "", timeIgnored: false))[1], "in 88 days")
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 19), time: "10:00", label: .tomorrow, text: "", timeIgnored: false))[0],
                       "Tomorrow at 10:00")
        XCTAssertEqual(text(DateCandidate(when: on(2027, 1, 18), time: nil, label: .offset(count: 1, unit: "month"), text: "",
                                          timeIgnored: false))[0], "in 1 month")
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 25), time: nil, label: .offset(count: 1, unit: "week"), text: "",
                                          timeIgnored: false))[0], "in 1 week")
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 22), time: nil, label: .date, text: "", timeIgnored: true))[1],
                       "in 4 days · Deadlines have no time")
    }

    /// 年份只在不是今年时写（K2 复查）：今年的「周日 12月20日 15:00」，明年的「周二 1月5日 2027」；右边一列也一样。
    func testTheYearOnlyWhenItIsNotThisYear() {
        L10n.current = Localizer(languages: ["zh-Hans"])
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 20), time: "15:00", label: .date, text: "", timeIgnored: false)),
                       ["周日 12月20日 15:00", "2 天后"])
        XCTAssertEqual(text(DateCandidate(when: on(2027, 1, 5), time: nil, label: .date, text: "", timeIgnored: false))[0],
                       "周二 1月5日 2027")
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 25), time: nil, label: .offset(count: 1, unit: "week"), text: "",
                                          timeIgnored: false))[1], "12月25日 周五")
        XCTAssertEqual(text(DateCandidate(when: on(2027, 2, 26), time: nil, label: .offset(count: 10, unit: "week"), text: "",
                                          timeIgnored: false))[1], "2027年2月26日 周五")
        L10n.current = Localizer(languages: ["en"])
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 20), time: "15:00", label: .date, text: "", timeIgnored: false))[0],
                       "Sun, Dec 20 at 15:00")
        XCTAssertEqual(text(DateCandidate(when: on(2027, 1, 5), time: nil, label: .date, text: "", timeIgnored: false))[0],
                       "Tue, Jan 5, 2027")
        XCTAssertEqual(text(DateCandidate(when: on(2026, 12, 25), time: nil, label: .offset(count: 1, unit: "week"), text: "",
                                          timeIgnored: false))[1], "Fri, Dec 25")
    }

    /// 卡片的截止日期行（Things「Deadline: Jan 19, 2026  70 days left」）：带年份的日期。
    func testDeadlineRowTextLikeThings() {
        L10n.current = Localizer(languages: ["zh-Hans"])
        XCTAssertEqual(RowFormat.deadlineDate(LocalDay(year: 2027, month: 1, day: 19)), "2027年1月19日")
        L10n.current = Localizer(languages: ["en"])
        XCTAssertEqual(RowFormat.deadlineDate(LocalDay(year: 2026, month: 1, day: 19)), "Jan 19, 2026")
    }
}
