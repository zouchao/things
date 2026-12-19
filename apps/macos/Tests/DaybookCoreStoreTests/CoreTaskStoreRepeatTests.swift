// C1：CoreTaskStore 的重复入口。业务规则由 core/daybook-core/tests/repeat.rs 覆盖，这里只验证
// 类型转换、行的重复身份，以及「勾选预测行或模板 = 提前完成该期次」走对命令。

import XCTest
import DaybookStore
@testable import DaybookCoreStore

@MainActor
final class CoreTaskStoreRepeatTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private let monday = RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO")

    func testSettingARepeatMakesATemplateWithForecastRowsInUpcoming() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, monday)
        XCTAssertEqual(try store.task(t).repeatBadge, .template(ruleID: try store.repeatRule(t).id))
        XCTAssertFalse(try store.query(.anytime).rows.contains { $0.id == t }, "template is not a to-do")
        let rule = try store.repeatRule(t)
        XCTAssertEqual(rule.state, .active)
        XCTAssertEqual(rule.nextDate, LocalDay(year: 2026, month: 12, day: 21))
        let forecast = try XCTUnwrap(try store.query(.upcoming).rows.first { $0.repeatBadge?.isForecast == true })
        XCTAssertEqual(forecast.when, .on(LocalDay(year: 2026, month: 12, day: 21), evening: false))
        XCTAssertEqual(forecast.repeatBadge?.templateID, t)
        XCTAssertEqual(forecast.repeatBadge?.occurrence, LocalDay(year: 2026, month: 12, day: 21))
        XCTAssertEqual(try store.repeatTemplates().map(\.id), [t])
    }

    func testCheckingAForecastRowCompletesThatOccurrenceEarlyAsOneUndoStep() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, monday)
        let forecast = try XCTUnwrap(try store.query(.upcoming).rows.first { $0.repeatBadge?.isForecast == true })
        try store.setStatus([forecast.id], .completed)
        let copy = try XCTUnwrap(try store.query(.upcoming).rows.first { $0.repeatBadge?.isCopy == true })
        XCTAssertEqual(copy.status, .completed)
        XCTAssertEqual(copy.repeatBadge?.occurrence, LocalDay(year: 2026, month: 12, day: 21))
        XCTAssertEqual(store.history.undoCommandID, "repeat.complete_occurrence")
        try store.undo()
        XCTAssertFalse(try store.query(.upcoming).rows.contains { $0.id == copy.id })
    }

    func testCheckingTheTemplateCompletesTheNearestOccurrence() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, monday)
        try store.setStatus([t], .completed)
        XCTAssertEqual(try store.task(t).status, .open)
        let copies = try store.repeatCopies(of: t)
        XCTAssertEqual(copies.map(\.status), [.completed])
    }

    func testPauseResumeStopSkipAndCreateNext() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, monday)
        try store.skipOccurrence(t, on: LocalDay(year: 2026, month: 12, day: 21))
        let next = try store.createNextOccurrence(t)
        XCTAssertEqual(try store.task(next).repeatBadge?.occurrence, LocalDay(year: 2026, month: 12, day: 28))
        try store.pauseRepeat([t])
        XCTAssertEqual(try store.repeatRule(t).state, .paused)
        XCTAssertTrue(try store.query(.upcoming).rows.allSatisfy { $0.repeatBadge?.isForecast != true })
        try store.resumeRepeat([t])
        XCTAssertEqual(try store.repeatRule(t).state, .active)
        try store.stopRepeat([t])
        XCTAssertNil(try store.task(t).repeatBadge)
        XCTAssertEqual(try store.task(next).repeatBadge?.isCopy, true, "existing copy kept")
    }

    func testPreviewAndRuleEditing() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.repeatPreview(RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;BYMONTHDAY=15", leadDays: 5))
        XCTAssertEqual(p.count, 4)
        XCTAssertEqual(p[0].appear, LocalDay(year: 2027, month: 1, day: 10))
        XCTAssertEqual(p[0].deadline, LocalDay(year: 2027, month: 1, day: 15))
        let a = try store.repeatPreview(RepeatSetting(mode: .afterCompletion, rule: "FREQ=WEEKLY"))
        XCTAssertEqual(a.map(\.appear), [LocalDay(year: 2026, month: 12, day: 25)])
        XCTAssertThrowsError(try store.repeatPreview(RepeatSetting(mode: .schedule, rule: "FREQ=NOPE"))) {
            XCTAssertEqual(($0 as? StoreError)?.code, "invalid_argument")
        }
        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, monday)
        try store.editRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=WE"))
        XCTAssertEqual(try store.repeatRule(t).setting.rule, "FREQ=WEEKLY;BYDAY=WE")
        let o = try store.occurrences(from: d, to: LocalDay(year: 2026, month: 12, day: 31))
        XCTAssertEqual(o.map(\.occurrence), [LocalDay(year: 2026, month: 12, day: 23), LocalDay(year: 2026, month: 12, day: 30)])
    }

    func testDayClockReportsGeneratedCopies() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.notify(.launch)
        let t = try store.create(title: "每天", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        try store.setToday(LocalDay(year: 2026, month: 12, day: 20))
        XCTAssertEqual(try store.notify(.tick).generated.count, 2)
    }
}
