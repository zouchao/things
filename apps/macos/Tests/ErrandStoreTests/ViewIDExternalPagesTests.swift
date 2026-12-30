// N65：搜索里的 Teams／日历两页和 Jira 一样，只是一个界面键——核心不服务它们
// （loadPage 短路、标题走 RowFormat.listTitle 的回退）。这里钉住字符串往返、只读标志，
// 以及「加了两个键不动原来的七个系统视图」。

import XCTest
@testable import ErrandStore

final class ViewIDExternalPagesTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)

    func testTeamsAndCalendarRoundTrip() throws {
        let teams = try XCTUnwrap(ViewID(key: "teams"), "teams 要能解析成一个界面键")
        let calendar = try XCTUnwrap(ViewID(key: "calendar"), "calendar 要能解析成一个界面键")
        XCTAssertEqual(teams.description, "teams")
        XCTAssertEqual(calendar.description, "calendar")
        XCTAssertEqual(ViewID(key: teams.description), teams)
        XCTAssertEqual(ViewID(key: calendar.description), calendar)
        XCTAssertNotEqual(teams, calendar)
        XCTAssertNotEqual(teams, .jira)
        XCTAssertNotEqual(calendar, .jira)
    }

    /// 只读：不能新建、不能手动排序，也不是拖放目标（照 .jira）。
    func testBothAreReadOnly() throws {
        for key in ["teams", "calendar"] {
            let view = try XCTUnwrap(ViewID(key: key), key)
            XCTAssertFalse(view.allowsCreate, "\(key) 不能新建")
            XCTAssertFalse(view.allowsManualOrder, "\(key) 不能手动排序")
            XCTAssertNil(MoveDestination(view), "\(key) 不是拖放目标")
            XCTAssertNil(view.day(today: d), "\(key) 不是某一天的页")
            XCTAssertFalse(view.hasLaterItems, "\(key) 没有「隐藏以后的项」")
        }
    }

    /// 不进 system 表：⌘1…⌘7 轮不到它们，侧边栏也不按系统视图那条强制解包的路构造它们。
    func testTheSevenSystemViewsAndTheirKeysAreUntouched() throws {
        XCTAssertEqual(ViewID.system.map(\.description),
                       ["inbox", "today", "upcoming", "anytime", "someday", "logbook", "trash"])
        let teams = try XCTUnwrap(ViewID(key: "teams"))
        let calendar = try XCTUnwrap(ViewID(key: "calendar"))
        XCTAssertFalse(ViewID.system.contains(teams))
        XCTAssertFalse(ViewID.system.contains(calendar))
    }

    /// 别的键照旧：新键不带参数，带参数的写法不认。
    func testOtherKeysStillParse() throws {
        XCTAssertEqual(ViewID(key: "today"), .today)
        XCTAssertEqual(ViewID(key: "jira"), .jira)
        XCTAssertEqual(ViewID(key: "project:p"), .project("p"))
        XCTAssertEqual(ViewID(key: "day:2026-12-29"), .day(d))
        XCTAssertNil(ViewID(key: "teams:meeting"))
        XCTAssertNil(ViewID(key: "calendar:work"))
        XCTAssertNil(ViewID(key: "nonsense"))
    }
}