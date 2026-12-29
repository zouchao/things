// N51 Task 6：ViewID.jira 只是一个界面键——核心不服务它（loadPage 短路、标题走 RowFormat 回退）。
// 这里钉住它的字符串往返和只读标志：不能新建、不能手动排序，也不是七个系统视图之一。

import XCTest
@testable import ErrandStore

final class ViewIDJiraTests: XCTestCase {
    func testJiraViewIDRoundTrip() {
        XCTAssertEqual(ViewID(key: "jira"), .jira)
        XCTAssertEqual(ViewID.jira.description, "jira")
    }

    func testJiraIsReadOnly() {
        XCTAssertFalse(ViewID.jira.allowsCreate)
        XCTAssertFalse(ViewID.jira.allowsManualOrder)
    }

    /// 它不是系统视图：⌘1…⌘7 轮不到它，侧边栏也不按系统视图那条强制解包的路构造它。
    func testJiraIsNotASystemView() {
        XCTAssertFalse(ViewID.system.contains(.jira))
        XCTAssertNil(ViewID.jira.day(today: LocalDay(year: 2026, month: 12, day: 29)))
        XCTAssertFalse(ViewID.jira.hasLaterItems)
    }

    /// 别的键照旧：加了 jira 不影响原来的解析。
    func testOtherKeysStillParse() {
        XCTAssertEqual(ViewID(key: "today"), .today)
        XCTAssertEqual(ViewID(key: "project:p"), .project("p"))
        XCTAssertNil(ViewID(key: "jira:PROJ-1"))
        XCTAssertNil(ViewID(key: "nonsense"))
    }
}