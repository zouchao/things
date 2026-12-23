// 订阅令牌：窗口销毁时取消订阅（design.md §2.1），之后不再收到通知。

import Foundation
import XCTest
@testable import DaybookCore

final class SubscriptionTests: XCTestCase {
    func testUnsubscribedListenerStopsHearingChanges() throws {
        let core = try DaybookCore.openInMemory(day: "2026-12-18", time: "09:00")
        let kept = Counter()
        let dropped = Counter()
        _ = core.subscribe(listener: kept)
        let token = core.subscribe(listener: dropped)

        _ = try core.createTodo(title: "第一条")
        XCTAssertTrue(core.unsubscribe(token: token))
        XCTAssertFalse(core.unsubscribe(token: token), "second unsubscribe is a no-op")
        _ = try core.createTodo(title: "第二条")

        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(dropped.count, 1)
    }
}

private final class Counter: ChangeListener, @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func onChange(change: FfiChange) { lock.withLock { value += 1 } }
}
