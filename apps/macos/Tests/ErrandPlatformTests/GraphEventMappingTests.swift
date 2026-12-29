// N52 Task 3：Graph calendarView 的 event JSON → CalendarEvent。
// 钉住 Review Focus 3：时区/全天映射正确，已拒绝/已取消只打标（由 CalendarDay.events 过滤掉）。

import ErrandPlatform
import ErrandStore
import Foundation
import XCTest

final class GraphEventMappingTests: XCTestCase {
    private func utc(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: iso)!
    }

    /// 一条字段齐全的 Teams 会议（Graph 回的形状：dateTime 无偏移＋独立的 timeZone）。
    private func eventJSON(id: String = "AAkALgAAAA", subject: String = "周会",
                           start: String = "2026-12-29T10:00:00.0000000",
                           end: String = "2026-12-29T10:30:00.0000000",
                           zone: String = "UTC", allDay: Bool = false, cancelled: Bool = false,
                           response: String = "accepted") -> [String: Any] {
        [
            "id": id,
            "subject": subject,
            "start": ["dateTime": start, "timeZone": zone],
            "end": ["dateTime": end, "timeZone": zone],
            "isAllDay": allDay,
            "isCancelled": cancelled,
            "responseStatus": ["response": response],
            "onlineMeeting": ["joinUrl": "https://teams.microsoft.com/l/meetup-join/abc"],
            "webLink": "https://outlook.office.com/calendar/item/abc",
        ]
    }

    // MARK: 时间

    func testMapsTimedEventWithTimeZone() throws {
        let event = try XCTUnwrap(GraphEventMapping.event(from: eventJSON()))
        XCTAssertEqual(event.id, "AAkALgAAAA")
        XCTAssertEqual(event.title, "周会")
        XCTAssertEqual(event.start, utc("2026-12-29T10:00:00Z"))
        XCTAssertEqual(event.end, utc("2026-12-29T10:30:00Z"))
        XCTAssertFalse(event.isAllDay)
        XCTAssertEqual(event.calendarID, "teams")
        XCTAssertEqual(event.calendarTitle, "Teams")
        XCTAssertEqual(event.color, GraphCalendar.color)
    }

    func testMapsPlainDateTimeWithoutFractionalSeconds() throws {
        let json = eventJSON(start: "2026-12-29T10:00:00", end: "2026-12-29T11:00:00")
        let event = try XCTUnwrap(GraphEventMapping.event(from: json))
        XCTAssertEqual(event.start, utc("2026-12-29T10:00:00Z"))
        XCTAssertEqual(event.end, utc("2026-12-29T11:00:00Z"))
    }

    func testMapsIANATimeZoneName() throws {
        // 保留 IANA 名的兼容（我们请求 UTC，但服务端/缓存里可能是别的名字）。
        let json = eventJSON(start: "2026-12-29T10:00:00", end: "2026-12-29T11:00:00", zone: "Asia/Shanghai")
        let event = try XCTUnwrap(GraphEventMapping.event(from: json))
        XCTAssertEqual(event.start, utc("2026-12-29T02:00:00Z"))
        XCTAssertEqual(event.end, utc("2026-12-29T03:00:00Z"))
    }

    func testUnknownTimeZoneNameFallsBackToUTC() throws {
        // Windows 时区名（"China Standard Time"）不认；我们总带 Prefer: outlook.timezone="UTC"，
        // 所以按 UTC 解析而不是丢掉这条会议。
        let json = eventJSON(start: "2026-12-29T10:00:00", end: "2026-12-29T11:00:00", zone: "China Standard Time")
        let event = try XCTUnwrap(GraphEventMapping.event(from: json))
        XCTAssertEqual(event.start, utc("2026-12-29T10:00:00Z"))
    }

    func testExplicitOffsetInDateTimeWins() throws {
        let json = eventJSON(start: "2026-12-29T10:00:00+08:00", end: "2026-12-29T11:00:00+08:00")
        let event = try XCTUnwrap(GraphEventMapping.event(from: json))
        XCTAssertEqual(event.start, utc("2026-12-29T02:00:00Z"))
        XCTAssertEqual(event.end, utc("2026-12-29T03:00:00Z"))
    }

    func testMapsAllDay() throws {
        let json = eventJSON(start: "2026-12-29T00:00:00.0000000", end: "2026-12-30T00:00:00.0000000", allDay: true)
        let event = try XCTUnwrap(GraphEventMapping.event(from: json))
        XCTAssertTrue(event.isAllDay)
        XCTAssertEqual(event.start, utc("2026-12-29T00:00:00Z"))
        XCTAssertEqual(event.end, utc("2026-12-30T00:00:00Z"))
    }

    func testMissingEndFallsBackToStart() throws {
        var json = eventJSON()
        json.removeValue(forKey: "end")
        let event = try XCTUnwrap(GraphEventMapping.event(from: json))
        XCTAssertEqual(event.end, event.start)
    }

    // MARK: 已拒绝／已取消（Review Focus 3）

    func testDeclinedFlag() throws {
        let declined = try XCTUnwrap(GraphEventMapping.event(from: eventJSON(response: "declined")))
        XCTAssertTrue(declined.isDeclined)
        XCTAssertFalse(declined.isCancelled)
        for response in ["accepted", "tentativelyAccepted", "notResponded", "organizer", "none"] {
            let event = try XCTUnwrap(GraphEventMapping.event(from: eventJSON(response: response)))
            XCTAssertFalse(event.isDeclined, "\(response) 不算已拒绝")
        }
    }

    func testCancelledFlag() throws {
        let cancelled = try XCTUnwrap(GraphEventMapping.event(from: eventJSON(cancelled: true)))
        XCTAssertTrue(cancelled.isCancelled)
        XCTAssertFalse(cancelled.isDeclined)
    }

    func testDeclinedAndCancelledAreHiddenByCalendarDay() throws {
        // 映射只打标，隐藏是 CalendarDay.events 的事（和 Apple 日历同一条规则）。
        let day = LocalDay(year: 2026, month: 12, day: 29)
        let normal = try XCTUnwrap(GraphEventMapping.event(from: eventJSON(id: "ok")))
        let declined = try XCTUnwrap(GraphEventMapping.event(from: eventJSON(id: "no", response: "declined")))
        let cancelled = try XCTUnwrap(GraphEventMapping.event(from: eventJSON(id: "gone", cancelled: true)))
        let shown = CalendarDay.events([normal, declined, cancelled], on: day, in: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(shown.map(\.id), ["ok"])
    }

    // MARK: 坏数据

    func testSkipsMalformed() {
        var noSubject = eventJSON()
        noSubject.removeValue(forKey: "subject")
        var noStart = eventJSON()
        noStart.removeValue(forKey: "start")
        var noID = eventJSON()
        noID.removeValue(forKey: "id")
        var badDate = eventJSON()
        badDate["start"] = ["dateTime": "明天上午十点", "timeZone": "UTC"]
        var startNotADictionary = eventJSON()
        startNotADictionary["start"] = "2026-12-29T10:00:00"
        for json in [noSubject, noStart, noID, badDate, startNotADictionary] {
            XCTAssertNil(GraphEventMapping.event(from: json))
        }
        XCTAssertNil(GraphEventMapping.event(from: [:]))
    }

    func testEventsParsesValueArrayAndSkipsBadOnes() {
        var broken = eventJSON(id: "broken")
        broken.removeValue(forKey: "start")
        let json: [String: Any] = ["value": [eventJSON(id: "a"), broken, eventJSON(id: "b")]]
        XCTAssertEqual(GraphEventMapping.events(from: json).map(\.id), ["a", "b"])
    }

    func testEventsWithoutValueIsEmpty() {
        XCTAssertEqual(GraphEventMapping.events(from: [:]).count, 0)
        XCTAssertEqual(GraphEventMapping.events(from: ["value": "nope"]).count, 0)
        XCTAssertEqual(GraphEventMapping.events(from: ["value": []]).count, 0)
    }

    func testOccurrencesKeepTheirOwnIDs() {
        // 重复会议的每一次出现 id 不同：不能按 seriesMaster 合并。
        let json: [String: Any] = ["value": [eventJSON(id: "occ-1"), eventJSON(id: "occ-2")]]
        XCTAssertEqual(GraphEventMapping.events(from: json).map(\.id), ["occ-1", "occ-2"])
    }

    // MARK: 点开用的链接（CalendarEvent 没有 URL 字段，所以单独给出）

    func testLinkPrefersJoinUrlOverWebLink() throws {
        let url = try XCTUnwrap(GraphEventMapping.link(from: eventJSON()))
        XCTAssertEqual(url.absoluteString, "https://teams.microsoft.com/l/meetup-join/abc")
    }

    func testLinkFallsBackToWebLink() throws {
        var json = eventJSON()
        json.removeValue(forKey: "onlineMeeting")
        let url = try XCTUnwrap(GraphEventMapping.link(from: json))
        XCTAssertEqual(url.absoluteString, "https://outlook.office.com/calendar/item/abc")
    }

    func testLinkIsNilForNonHTTPSOrMissing() {
        var json = eventJSON()
        json.removeValue(forKey: "onlineMeeting")
        json.removeValue(forKey: "webLink")
        XCTAssertNil(GraphEventMapping.link(from: json))
        var evil = eventJSON()
        evil["onlineMeeting"] = ["joinUrl": "file:///etc/passwd"]
        evil["webLink"] = "javascript:alert(1)"
        XCTAssertNil(GraphEventMapping.link(from: evil), "只跟 https 链接，别启动别的东西")
    }

    func testLinksMapsEventIDToURL() {
        var noLink = eventJSON(id: "no-link")
        noLink.removeValue(forKey: "onlineMeeting")
        noLink.removeValue(forKey: "webLink")
        let json: [String: Any] = ["value": [eventJSON(id: "a"), noLink]]
        let links = GraphEventMapping.links(from: json)
        XCTAssertEqual(links["a"]?.absoluteString, "https://teams.microsoft.com/l/meetup-join/abc")
        XCTAssertNil(links["no-link"])
    }

    // MARK: 日历常量

    func testGraphCalendarConstants() {
        XCTAssertEqual(GraphCalendar.id, "teams")
        XCTAssertEqual(GraphCalendar.title, "Teams")
        XCTAssertEqual(GraphCalendar.color, CalendarColor(red: 0.38, green: 0.40, blue: 0.78))
    }
}
