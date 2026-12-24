// N23：面板打开时不能把自己关掉。发起它的窗口还没上屏时，makeKeyAndOrderFront 先给面板 key，再把整组窗口排出来，
// AppKit 这时把 key 交给父窗口，面板「丢了 key」就关了。要先排到前面，再拿 key：显示的过程里一次都不丢。
// 屏幕关着或锁着时谁也拿不到 key，这几个测试照样过，但那时测不出这个问题。

import AppKit
import XCTest
@testable import ErrandList

@MainActor
final class AnchoredPanelKeyTests: XCTestCase {
    private var parent: NSWindow!
    private let panel = AnchoredPanel(stack: PopupStack())

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        parent = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 400, height: 300), styleMask: [.titled],
                          backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
    }

    override func tearDown() {
        panel.hide()
        parent.orderOut(nil)
        super.tearDown()
    }

    /// 显示面板，数显示的过程里它丢了几次 key。
    private func resignsWhileShowing() -> Int {
        let count = Counter()
        let token = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: nil) { _ in
            MainActor.assumeIsolated { count.value += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let content = NSViewController()
        content.view = NSView()
        content.preferredContentSize = NSSize(width: 120, height: 80)
        panel.show(content, in: parent, placement: .leftAligned) { NSRect(x: 220, y: 400, width: 40, height: 20) }
        return count.value
    }

    func testOpeningOverAWindowThatIsNotOnScreenYetKeepsThePanelOpen() {
        XCTAssertFalse(parent.isVisible)
        XCTAssertEqual(resignsWhileShowing(), 0, "key is taken once, after the windows are ordered")
        XCTAssertNotNil(panel.controller, "the panel did not close itself while opening")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNotNil(panel.controller, "and stays open once key has settled")
    }

    func testReopeningOverAWindowThatWasHiddenKeepsThePanelOpen() {
        parent.orderFront(nil)
        parent.orderOut(nil)
        XCTAssertEqual(resignsWhileShowing(), 0)
        XCTAssertNotNil(panel.controller)
    }

    func testLosingKeyAfterItOpenedStillClosesIt() {
        parent.orderFront(nil)
        XCTAssertEqual(resignsWhileShowing(), 0)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        XCTAssertNil(panel.controller, "N21: key moving away closes the panel")
    }
}

@MainActor private final class Counter { var value = 0 }
