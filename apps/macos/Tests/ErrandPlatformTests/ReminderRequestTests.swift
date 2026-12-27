// 通知请求的构建：触发时间（本地墙钟分量）、标识符、userInfo、回跳链接、权限状态。

import ErrandStore
import UserNotifications
import XCTest
@testable import ErrandPlatform

final class ReminderRequestTests: XCTestCase {
    private let taskID = "0193f1a2-7b3c-7def-8123-456789abcdef"

    private var shanghai: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func date(_ string: String) -> Date {
        let formatter = ISO8601DateFormatter()
        return formatter.date(from: string)!
    }

    func testFireComponentsAreLocalWallClockWithoutTimeZone() {
        let request = ReminderRequest(taskID: taskID, title: "买猫粮", fireAt: date("2026-12-19T01:00:30Z"), calendar: shanghai)

        let c = request.fireComponents
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute, c.second], [2026, 12, 19, 9, 0, 30])
        // 不带时区：系统按本地墙钟触发，时区变化后由对账重算（design.md §4.6）
        XCTAssertNil(c.timeZone)
    }

    func testIdentifierIsStableForTheTask() {
        let a = ReminderRequest(taskID: taskID, title: "a", fireAt: Date(), calendar: shanghai)
        let b = ReminderRequest(taskID: taskID, title: "b", fireAt: Date().addingTimeInterval(600), calendar: shanghai)
        XCTAssertEqual(a.identifier, "errand.reminder.\(taskID)")
        XCTAssertEqual(a.identifier, b.identifier, "rescheduling the same task replaces, not duplicates")
    }

    func testUserInfoCarriesTaskIDAndShowLink() {
        let request = ReminderRequest(taskID: taskID, title: "买猫粮", fireAt: Date(), calendar: shanghai)
        XCTAssertEqual(request.userInfo, [
            "taskID": taskID,
            "url": "errand://show?id=\(taskID)",
        ])
    }

    func testNotificationRequestUsesNonRepeatingCalendarTrigger() throws {
        let request = ReminderRequest(taskID: taskID, title: "买猫粮", fireAt: date("2026-12-19T01:00:30Z"), calendar: shanghai)

        let un = request.notificationRequest()

        XCTAssertEqual(un.identifier, request.identifier)
        XCTAssertEqual(un.content.title, "买猫粮")
        XCTAssertEqual(ReminderRequest.taskID(fromUserInfo: un.content.userInfo), taskID)
        let trigger = try XCTUnwrap(un.trigger as? UNCalendarNotificationTrigger)
        XCTAssertFalse(trigger.repeats)
        XCTAssertEqual(trigger.dateComponents, request.fireComponents)
    }

    /// N30：列表的链接用 Things 的名字（文章 2803573），领域、标签、项目用 ID。
    func testListLinksUseTheNamesOfTheThingsURLScheme() {
        let links: [(ViewID, String)] = [(.today, "today"), (.allProjects, "all-projects"), (.loggedProjects, "logged-projects"),
                                         (.deadlines, "deadlines"), (.tomorrow, "tomorrow"), (.notes, "notes"),
                                         (.day(LocalDay(year: 2027, month: 1, day: 1)), "2027-01-01"), (.area("A1"), "A1"), (.tag("T1"), "T1"), (.project("P1"), "P1")]
        for (view, id) in links { XCTAssertEqual(DeepLink.show(view).absoluteString, "errand://show?id=\(id)") }
    }

    func testTaskIDFromUserInfoRejectsMissingOrWrongType() {
        XCTAssertNil(ReminderRequest.taskID(fromUserInfo: [:]))
        XCTAssertNil(ReminderRequest.taskID(fromUserInfo: ["taskID": 42]))
        XCTAssertNil(ReminderRequest.taskID(fromUserInfo: ["taskID": ""]))
    }

    func testShowLinkRoundTrips() throws {
        let url = DeepLink.show(taskID: taskID)
        XCTAssertEqual(url.absoluteString, "errand://show?id=\(taskID)")
        XCTAssertEqual(DeepLink.taskID(from: url), taskID)
    }

    /// N1：旧通知和旧备注里的 `daybook://show?id=` 仍然认得；新生成的只有 `errand://`。
    func testShowLinkAcceptsTheOldDaybookScheme() {
        XCTAssertEqual(DeepLink.taskID(from: URL(string: "daybook://show?id=\(taskID)")!), taskID)
        XCTAssertEqual(DeepLink.taskID(from: URL(string: "ERRAND://show?id=\(taskID)")!), taskID)
        XCTAssertEqual(ReminderRequest(taskID: taskID, title: "t", fireAt: Date()).userInfo["url"],
                       "errand://show?id=\(taskID)")
    }

    func testShowLinkRejectsOtherSchemesHostsAndMissingID() {
        for string in ["https://show?id=x", "errand://open?id=x", "errand://show", "errand://show?id="] {
            XCTAssertNil(DeepLink.taskID(from: URL(string: string)!), string)
        }
    }

    func testAuthorizationStatusMapsToExplicitScheduleDecision() {
        XCTAssertEqual(ReminderAuthorization(.authorized), .allowed)
        XCTAssertEqual(ReminderAuthorization(.provisional), .allowed)
        XCTAssertEqual(ReminderAuthorization(.notDetermined), .mustAsk)
        XCTAssertEqual(ReminderAuthorization(.denied), .denied)
    }

    func testDeniedHasUserFacingExplanation() {
        XCTAssertFalse(ReminderAuthorization.denied.explanation.isEmpty)
    }
}
