// N43：Find Items 和三条补齐命令的绑定层——只验证类型转换（绝对时刻 ↔ 毫秒、提醒的本地墙上时间、
// 完成日期带本地日、上限钳到 500）。筛选和排序的规则在核心 tests/find.rs。

import ErrandStore
import XCTest
@testable import ErrandCoreStore

@MainActor
final class FindStoreTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    /// 本地时刻（ cores 的提醒按本地墙上时间比较）。
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var c = DateComponents()
        c.year = 2026; c.month = 12; c.day = day; c.hour = hour; c.minute = minute
        return Calendar.current.date(from: c)!
    }

    func testFindSortsByTitleAndClampsTheLimit() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        for title in ["banana", "Apple", "cherry"] {
            _ = try store.create(title: title, notes: "", in: .inbox, after: nil)
        }
        let sorted = try store.findItems(FindItemsQuery(sort: .title))
        XCTAssertEqual(try sorted.map { try store.task($0).title }, ["Apple", "banana", "cherry"])
        XCTAssertEqual(try store.findItems(FindItemsQuery(limit: 2)).count, 2)
        XCTAssertEqual(try store.findItems(FindItemsQuery(limit: 9999)).count, 3, "上限 500，库里只有 3 个")
        XCTAssertTrue(try store.findItems(FindItemsQuery(limit: 0)).isEmpty)
        XCTAssertEqual(try store.findItems(FindItemsQuery(kind: .project)).count, 0)
    }

    func testCreationAndCompletionRangesCrossTheBindingAsMilliseconds() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "甲", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "乙", notes: "", in: .inbox, after: nil)
        try store.setCreationDate([a], to: at(1, 10))
        try store.setCreationDate([b], to: at(3, 10))
        XCTAssertEqual(try store.itemInfo(a).createdAt, at(1, 10))
        let early = try store.findItems(FindItemsQuery(creation: .init(to: at(2, 0))))
        XCTAssertEqual(early, [a])
        let late = try store.findItems(FindItemsQuery(creation: .init(from: at(2, 0))))
        XCTAssertEqual(late, [b])
        // 完成日期带上本地日：日志分组跟着走。
        try store.setStatus([a], .completed)
        try store.setCompletionDate([a], to: at(1, 15, 30))
        XCTAssertEqual(try store.itemInfo(a).closedAt, at(1, 15, 30))
        XCTAssertEqual(try store.task(a).closedDay, LocalDay(year: 2026, month: 12, day: 1))
        XCTAssertEqual(try store.findItems(FindItemsQuery(completion: .init(from: at(1, 15, 30), to: at(1, 15, 30)))), [a])
        XCTAssertThrowsError(try store.setCompletionDate([b], to: at(1, 10)), "未关闭的项不能改完成时间")
    }

    func testReminderRangeUsesLocalWallClock() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let early = try store.create(title: "早上", notes: "", in: .inbox, after: nil)
        let late = try store.create(title: "晚上", notes: "", in: .inbox, after: nil)
        try store.setWhen([early, late], .on(d, evening: false))
        try store.setReminder([early], time: "09:00")
        try store.setReminder([late], time: "20:30")
        XCTAssertEqual(try store.findItems(FindItemsQuery(reminder: .init(from: at(18, 12)))), [late])
        XCTAssertEqual(try store.findItems(FindItemsQuery(reminder: .init(to: at(18, 12)))), [early])
        XCTAssertEqual(CoreTaskStore.localStamp(at(18, 20, 30)), "2026-12-18T20:30")
    }

    func testDeleteForeverIsOneUndoStepAndDuplicateTakesHeadings() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let h = try store.createHeading("打包", in: p)
        let box = try store.create(title: "订纸箱", notes: "", in: .heading(h), after: nil)
        let copy = try store.duplicate([h])
        XCTAssertEqual(try store.headings(in: p).count, 2)
        XCTAssertEqual(try store.headings(in: p)[1].id, copy)
        try store.undo()
        XCTAssertEqual(try store.headings(in: p).count, 1)

        try store.deleteForever([h])
        XCTAssertThrowsError(try store.task(box))
        XCTAssertTrue(try store.headings(in: p).isEmpty)
        XCTAssertEqual(store.history.undoCommandID, "todo.delete_forever")
        try store.undo()
        XCTAssertEqual(try store.task(box).title, "订纸箱")
    }
}