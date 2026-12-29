// N50 Task 3：Jira 契约。核心库不碰外部数据——这里只是界面和数据源之间传的值类型，
// 和 CalendarEvents.swift 一样（不入库、不同步、不算角标）。

import ErrandStore
import XCTest

final class JiraIssuesTests: XCTestCase {
    private func issue(_ key: String, summary: String = "做点什么") -> JiraIssue {
        JiraIssue(id: "10001", key: key, summary: summary, statusName: "In Progress",
                  statusCategory: "indeterminate", assignee: "我", dueDate: LocalDay(year: 2026, month: 12, day: 30),
                  priority: "High", issueType: "Task", projectKey: "PROJ")
    }

    func testIssueIsAValueWithIdentity() {
        let a = issue("PROJ-1")
        var b = a
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.id, "10001")
        b = issue("PROJ-2")
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a, issue("PROJ-1"), "同样的字段就是同一个值")
        XCTAssertEqual(Set([a, issue("PROJ-1")]).count, 1)
    }

    func testOptionalFieldsMayBeMissing() {
        let bare = JiraIssue(id: "1", key: "PROJ-9", summary: "无指派", statusName: "To Do", statusCategory: "new")
        XCTAssertNil(bare.assignee)
        XCTAssertNil(bare.dueDate)
        XCTAssertNil(bare.priority)
        XCTAssertNil(bare.issueType)
        XCTAssertNil(bare.projectKey)
    }

    // MARK: 错误文案

    func testCredentialErrorSaysCredentialsExpired() {
        for status in [401, 403] {
            let message = JiraError.http(status: status, message: "Unauthorized").userMessage
            XCTAssertTrue(message.contains("凭证") || message.contains("登录"),
                          "401/403 要说清是凭证问题，实际是：\(message)")
        }
    }

    func testBadRequestPassesServerMessageThrough() {
        let message = JiraError.http(status: 400, message: "JQL syntax error near 'foo'").userMessage
        XCTAssertEqual(message, "JQL syntax error near 'foo'", "JQL 错误要原样显示 Jira 的话")
    }

    func testOtherErrorsHaveAMessage() {
        XCTAssertFalse(JiraError.notConfigured.userMessage.isEmpty)
        XCTAssertFalse(JiraError.decoding("bad json").userMessage.isEmpty)
        XCTAssertTrue(JiraError.network("offline").userMessage.contains("offline"))
        XCTAssertTrue(JiraError.http(status: 500, message: "boom").userMessage.contains("500"))
        XCTAssertTrue(JiraError.http(status: 429, message: "slow down").userMessage.contains("429"))
    }

    func testStatusEquality() {
        XCTAssertEqual(JiraStatus.ready(count: 3), JiraStatus.ready(count: 3))
        XCTAssertNotEqual(JiraStatus.ready(count: 3), JiraStatus.ready(count: 4))
        XCTAssertNotEqual(JiraStatus.error("x"), JiraStatus.error("y"))
        XCTAssertNotEqual(JiraStatus.disabled, JiraStatus.needsConfiguration)
        XCTAssertNotEqual(JiraStatus.loading, JiraStatus.ready(count: 0))
    }
}
