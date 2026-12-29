// C1：CoreTaskStore 的重复入口。业务规则由 core/errand-core/tests/repeat.rs 覆盖，这里只验证
// 类型转换、行的重复身份，以及「勾选预测行或模板 = 提前完成该期次」走对命令。

import XCTest
import ErrandStore
@testable import ErrandCoreStore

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

    // MARK: I4：「重复」列表

    /// 「重复」列表：分组像随时（先是不属于领域和项目的，再按侧栏顺序），组内按下一次出现，
    /// 暂停的在最后的「已暂停」组；行带下一次出现日。重复命令通知「重复」列表重查。
    func testTheRepeatingListIsGroupedOrderedAndHasAPausedSection() throws {
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 21))
        let family = try store.createArea("家庭")
        let late = try store.create(title: "交房租", notes: "", in: .anytime, after: nil)
        let soon = try store.create(title: "倒垃圾", notes: "", in: .anytime, after: nil)
        let checkup = try store.create(title: "体检", notes: "", in: .area(family), after: nil)
        let paused = try store.create(title: "浇花", notes: "", in: .anytime, after: nil)
        try store.setRepeat(late, RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;BYMONTHDAY=1"))
        try store.setRepeat(soon, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=TH"))
        try store.setRepeat(checkup, RepeatSetting(mode: .schedule, rule: "FREQ=YEARLY;BYMONTH=9;BYMONTHDAY=2"))
        try store.setRepeat(paused, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        var changed: [Set<ViewID>] = []
        _ = store.subscribe { changed.append($0.views) }
        try store.pauseRepeat([paused])
        XCTAssertTrue(changed.last?.contains(.repeating) == true, "repeat commands refresh the Repeating list")

        let result = try store.query(.repeating)
        XCTAssertEqual(result.view, .repeating)
        XCTAssertEqual(result.sections.map(\.kind), [.plain, .container(.area, id: family, title: "家庭"), .paused])
        XCTAssertEqual(result.sections.map { $0.rows.map(\.title) }, [["倒垃圾", "交房租"], ["体检"], ["浇花"]])
        let rows = Dictionary(uniqueKeysWithValues: result.rows.map { ($0.title, $0) })
        XCTAssertEqual(rows["倒垃圾"]?.nextAppear, LocalDay(year: 2026, month: 12, day: 24))
        XCTAssertEqual(rows["体检"]?.nextAppear, LocalDay(year: 2027, month: 9, day: 2))
        XCTAssertNil(rows["浇花"]?.nextAppear)
        XCTAssertTrue(result.rows.allSatisfy { $0.repeatBadge?.isTemplate == true })
        // 列表页（标签筛选）走同一个查询。
        XCTAssertEqual(try store.page(.repeating, filter: ListFilter()).result.rows.map(\.id), result.rows.map(\.id))
        XCTAssertEqual(ViewID(key: "repeating"), .repeating)
        XCTAssertFalse(ViewID.repeating.allowsCreate)
    }

    // MARK: N56 预测行的合成在核心（Swift 不再自己算 lead-day/deadline）

    private func rentTemplate(_ store: CoreTaskStore, leadDays: Int?) throws -> TaskID {
        let t = try store.create(title: "交房租", notes: "每月 15 日", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;BYMONTHDAY=15",
                                            leadDays: leadDays, reminderTime: "09:00"))
        return t
    }

    /// 预测行的当前值就是核心合成的那一行：与计划视图里同一期**逐字段**相同。
    func testRowOfAForecastRowIsTheCoreRowFieldForField() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try rentTemplate(store, leadDays: 5)
        let key = LocalDay(year: 2027, month: 1, day: 15)
        let id = "\(t)@\(key)"
        let row = try store.row(of: id)
        let plan = try XCTUnwrap(try store.query(.upcoming).rows.first { $0.id == id })
        XCTAssertEqual(row, plan, "one source of the forecast row")
        XCTAssertEqual(row.when, .on(LocalDay(year: 2027, month: 1, day: 10), evening: false))
        XCTAssertEqual(row.deadline, key)
        XCTAssertEqual(row.reminderTime, "09:00")
        XCTAssertEqual(row.repeatBadge, .forecast(templateID: t, occurrence: key))
        XCTAssertEqual(row.status, .open)
    }

    /// 没有提前天数：出现日就是期次，没有截止日（模板自己的截止日不留在预测行上）。
    func testRowOfAForecastRowWithoutLeadDaysHasNoDeadline() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try rentTemplate(store, leadDays: nil)
        let key = LocalDay(year: 2027, month: 1, day: 15)
        let id = "\(t)@\(key)"
        let row = try store.row(of: id)
        XCTAssertEqual(row, try XCTUnwrap(try store.query(.upcoming).rows.first { $0.id == id }))
        XCTAssertEqual(row.when, .on(key, evening: false))
        XCTAssertNil(row.deadline)
        XCTAssertEqual(row.reminderTime, "09:00")
    }

    /// revert-check：合成搬进核心之前 Swift 自己算的三个值（模板内容 + 期次 − 提前天数、
    /// 有提前天数时期次是截止日、提醒取自规则），搬走之后逐个仍然相同。
    func testRowOfAForecastRowKeepsTheMathsSwiftUsedToDo() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        for lead in [5, 0, nil] as [Int?] {
            let t = try rentTemplate(store, leadDays: lead)
            let key = LocalDay(year: 2027, month: 1, day: 15)
            let row = try store.row(of: "\(t)@\(key)")
            let template = try store.task(t)
            let setting = try store.repeatRule(t).setting
            XCTAssertEqual(row.when, .on(key.adding(days: -(setting.leadDays ?? 0)), evening: false), "lead \(lead as Any)")
            XCTAssertEqual(row.deadline, setting.leadDays == nil ? nil : key, "lead \(lead as Any)")
            XCTAssertEqual(row.reminderTime, setting.reminderTime, "lead \(lead as Any)")
            XCTAssertEqual(row.title, template.title)
            XCTAssertEqual(row.notes, template.notes)
            XCTAssertEqual(row.tagIDs, template.tagIDs)
            XCTAssertEqual(row.container, template.container)
            XCTAssertEqual(row.checklist, template.checklist)
        }
    }

    /// 模板的当前值：日子是它下一期的（N27 改日期作用于那一期）。落实或跳过一期后往后走一期，
    /// 和「重复」列表行首的日期块一致——读一条规则，不再为这一个值重查整张「重复」表。
    func testRowOfATemplateShowsItsNextOccurrence() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try rentTemplate(store, leadDays: 5)
        func listed() throws -> LocalDay? { try store.query(.repeating).rows.first { $0.id == t }?.nextAppear }
        XCTAssertEqual(try store.row(of: t).when, .on(LocalDay(year: 2027, month: 1, day: 10), evening: false))
        XCTAssertEqual(try store.row(of: t).when, .on(try XCTUnwrap(listed()), evening: false))
        _ = try store.createNextOccurrence(t)
        XCTAssertEqual(try store.row(of: t).when, .on(LocalDay(year: 2027, month: 2, day: 10), evening: false))
        XCTAssertEqual(try store.row(of: t).when, .on(try XCTUnwrap(listed()), evening: false))
        try store.skipOccurrence(t, on: LocalDay(year: 2027, month: 2, day: 15))
        XCTAssertEqual(try store.row(of: t).when, .on(LocalDay(year: 2027, month: 3, day: 10), evening: false))
        XCTAssertEqual(try store.row(of: t).when, .on(try XCTUnwrap(listed()), evening: false))
        // 暂停、完成后模式没有下一期：模板自己的日子不动。
        try store.pauseRepeat([t])
        let paused = try store.task(t)
        XCTAssertEqual(try store.row(of: t).when, paused.when)
        XCTAssertNil(try listed())
    }

    /// 普通行照旧走 `task(_:)`（同一个核心读法）。
    func testRowOfAPlainRowIsUnchanged() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let plain = try store.create(title: "买牛奶", notes: "", in: .anytime, after: nil)
        XCTAssertEqual(try store.row(of: plain), try store.task(plain))
    }
}
