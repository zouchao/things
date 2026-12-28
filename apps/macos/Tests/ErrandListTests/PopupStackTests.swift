// N21：所有弹出的东西（深色面板、卡片里的下拉列表、快速添加）点外面就关，一次只开一个，共用一个 PopupStack。
// - 点到弹出层外面（本应用的别的窗口、同一窗口的别处）：关掉，这一下不传给下面的控件（Things、系统菜单一样）；
//   快速添加这种「窗口」型的关掉，但点击照常传下去；
// - 点到别的应用、桌面：全部关掉；key 窗口挪到别处（⌘Tab、别的应用）：不再拥有 key 的都关掉；
// - 打开一个，别的（除了它的上层，比如快速添加）都关掉；关掉上层，它上面的都关掉；
// - 最后一个关掉时，事件监视器和通知都撤掉。
// 用屏幕外的普通窗口，不抢焦点。

import AppKit
import ErrandTestSupport
import XCTest
@testable import ErrandList

@MainActor
final class PopupStackTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        super.tearDown()
    }

    private func window() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 200, height: 200), styleMask: [.borderless],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        windows.append(w)
        return w
    }

    private final class Log {
        var closed: [String] = []
    }

    private func open(_ stack: PopupStack, _ name: String, _ w: NSWindow, kind: PopupStack.Kind = .popover,
                      over parent: PopupStack.Entry? = nil, log: Log) -> PopupStack.Entry {
        stack.open(windows: [w], kind: kind, over: parent) { [weak stack] entry in
            log.closed.append(name)
            stack?.remove(entry)
        }
    }

    func testAClickOutsideClosesThePopoverAndDoesNotReachTheControlUnderIt() {
        let stack = PopupStack(), log = Log()
        let main = window(), picker = window()
        _ = open(stack, "picker", picker, log: log)
        XCTAssertTrue(stack.mouseDown(in: main, at: .zero), "the click that closes a picker is swallowed (Things)")
        XCTAssertEqual(log.closed, ["picker"])
        XCTAssertTrue(stack.isEmpty)
        XCTAssertFalse(stack.mouseDown(in: main, at: .zero), "with nothing open, clicks go through")
    }

    func testAClickInsideKeepsItOpen() {
        let stack = PopupStack(), log = Log()
        let picker = window()
        _ = open(stack, "picker", picker, log: log)
        XCTAssertFalse(stack.mouseDown(in: picker, at: .zero))
        XCTAssertEqual(log.closed, [])
    }

    func testAWindowLikeQuickEntryClosesButLetsTheClickThrough() {
        let stack = PopupStack(), log = Log()
        let main = window(), quick = window()
        _ = open(stack, "quick", quick, kind: .window, log: log)
        XCTAssertFalse(stack.mouseDown(in: main, at: .zero))
        XCTAssertEqual(log.closed, ["quick"])
    }

    func testAClickOnTheParentClosesOnlyItsPicker() {
        let stack = PopupStack(), log = Log()
        let quick = window(), picker = window()
        let parent = open(stack, "quick", quick, kind: .window, log: log)
        _ = open(stack, "when", picker, over: parent, log: log)
        XCTAssertFalse(stack.mouseDown(in: picker, at: .zero), "using the picker keeps both")
        XCTAssertEqual(log.closed, [])
        XCTAssertTrue(stack.mouseDown(in: quick, at: .zero), "a click on Quick Entry closes its picker and is swallowed")
        XCTAssertEqual(log.closed, ["when"])
        XCTAssertEqual(stack.count, 1, "Quick Entry stays")
    }

    func testOpeningOneClosesTheOthersButNotItsParent() {
        let stack = PopupStack(), log = Log()
        let quick = window(), move = window(), when = window()
        let parent = open(stack, "quick", quick, kind: .window, log: log)
        _ = open(stack, "move", move, over: parent, log: log)
        _ = open(stack, "when", when, over: parent, log: log)
        XCTAssertEqual(log.closed, ["move"], "only one picker is ever open (the user's screenshot had two)")
        XCTAssertEqual(stack.count, 2)
        let other = window()
        _ = open(stack, "main", other, log: log)
        XCTAssertEqual(log.closed, ["move", "when", "quick"], "a popover elsewhere closes Quick Entry and its picker, child first")
    }

    func testAClickInAnotherAppClosesEverything() {
        let stack = PopupStack(), log = Log()
        let quick = window(), picker = window()
        let parent = open(stack, "quick", quick, kind: .window, log: log)
        _ = open(stack, "tags", picker, over: parent, log: log)
        stack.mouseDownInAnotherApp()
        XCTAssertEqual(log.closed, ["tags", "quick"])
        XCTAssertTrue(stack.isEmpty)
    }

    func testKeyMovingAwayClosesButMovingIntoAPickerKeepsItsParent() {
        let stack = PopupStack(), log = Log()
        let quick = window(), picker = window(), main = window()
        var key: NSWindow? = quick
        stack.keyWindow = { key }
        let parent = open(stack, "quick", quick, kind: .window, log: log)
        _ = open(stack, "when", picker, over: parent, log: log)
        key = picker
        stack.keyDidChange()
        XCTAssertEqual(log.closed, [], "Quick Entry handing key to its own picker is not leaving")
        key = main
        stack.keyDidChange()
        XCTAssertEqual(log.closed, ["when", "quick"])
        _ = open(stack, "again", quick, kind: .window, log: log)
        key = nil
        stack.keyDidChange()
        XCTAssertEqual(log.closed.last, "again", "another app took the key: close (the panel lost key status)")
    }

    func testNoKeyWindowKeepsQuickEntryWhileItsPickerIsOpen() {
        let stack = PopupStack(), log = Log()
        let quick = window(), picker = window()
        stack.keyWindow = { nil }
        let parent = open(stack, "quick", quick, kind: .window, log: log)
        _ = open(stack, "when", picker, over: parent, log: log)
        stack.keyDidChange()
        XCTAssertEqual(log.closed, [], "the picker may not have taken key yet while Errand is in the background")
        stack.anotherAppDidActivate()
        XCTAssertEqual(log.closed, ["when", "quick"], "another app coming to the front closes both")
    }

    func testAResignKeyNotificationChecksTheKeyWindowOnTheNextTurn() throws {
        let stack = PopupStack(), log = Log()
        let picker = window()
        stack.keyWindow = { nil }
        _ = open(stack, "picker", picker, log: log)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: picker)
        try RunLoopWait.until("the stack empties on the next turn") { stack.isEmpty }
        XCTAssertEqual(log.closed, ["picker"])
    }

    func testRemovingAParentClosesItsPickers() {
        let stack = PopupStack(), log = Log()
        let quick = window(), picker = window()
        let parent = open(stack, "quick", quick, kind: .window, log: log)
        _ = open(stack, "when", picker, over: parent, log: log)
        stack.remove(parent) // Esc / Save hid Quick Entry
        XCTAssertEqual(log.closed, ["when"])
        XCTAssertTrue(stack.isEmpty)
    }

    func testAPickerCanCountAViewInItsOwnerAsInside() {
        let stack = PopupStack(), log = Log()
        let main = window(), dropdown = window()
        let field = NSRect(x: 10, y: 10, width: 50, height: 20)
        _ = stack.open(windows: [dropdown], kind: .popover, takesKey: false, over: nil, contains: { w, p in
            w === dropdown || (w === main && field.contains(p))
        }) { [weak stack] entry in
            log.closed.append("date")
            stack?.remove(entry)
        }
        XCTAssertFalse(stack.mouseDown(in: main, at: NSPoint(x: 20, y: 20)), "typing in the date field")
        XCTAssertFalse(stack.mouseDown(in: dropdown, at: .zero))
        XCTAssertEqual(log.closed, [])
        XCTAssertNil(stack.entry(owning: main), "the card's window is not the dropdown's: a panel opened there is not over it")
        XCTAssertTrue(stack.mouseDown(in: main, at: NSPoint(x: 150, y: 150)))
        XCTAssertEqual(log.closed, ["date"])
    }

    func testTheMonitorsAreRemovedWhenTheLastOneCloses() {
        let stack = PopupStack(watchesOtherApps: true), log = Log()
        XCTAssertFalse(stack.isMonitoring)
        let a = open(stack, "a", window(), log: log)
        XCTAssertTrue(stack.isMonitoring)
        _ = open(stack, "b", window(), log: log)
        XCTAssertTrue(stack.isMonitoring)
        stack.mouseDownInAnotherApp()
        XCTAssertFalse(stack.isMonitoring, "no event monitor is left behind")
        stack.remove(a)
        XCTAssertFalse(stack.isMonitoring)
        _ = open(stack, "c", window(), log: log)
        stack.closeAll()
        XCTAssertFalse(stack.isMonitoring)
    }

    /// 系统说别的应用到了前台：全部关掉；说的是 Errand 自己就不关。通知是真发的，不是直接调它调的函数。
    func testTheSystemSayingAnotherAppCameForwardClosesEverything() throws {
        let stack = PopupStack(watchesOtherApps: true), log = Log()
        func activated(_ app: NSRunningApplication) {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification,
                                                       object: NSWorkspace.shared,
                                                       userInfo: [NSWorkspace.applicationUserInfoKey: app])
        }
        _ = open(stack, "when", window(), log: log)
        activated(.current)
        XCTAssertEqual(log.closed, [])
        activated(try XCTUnwrap(NSWorkspace.shared.runningApplications.first { $0 != .current }))
        XCTAssertEqual(log.closed, ["when"])
        XCTAssertFalse(stack.isMonitoring)
    }

    /// N23：`swift test` 不设 XCTestConfigurationFilePath，原来的判断从没生效：跑测试时用户切一下应用，测试开着的面板就被关掉。
    func testTheSharedStackDoesNotWatchOtherAppsWhileTestsRun() {
        XCTAssertFalse(PopupStack.shared.watchesOtherApps)
    }

    /// N23：两个窗口可以同时报告自己是 key（非激活面板拿了 key，主窗口的 isKeyWindow 还是 true）。
    /// 弹出层自己的窗口是 key 就不算离开，不管 NSApp.windows 里谁排在前面。
    func testAMainWindowThatStillReportsKeyDoesNotCloseThePickerThatHasIt() {
        let stack = PopupStack(), log = Log()
        let main = KeyWindow(), quick = window(), picker = KeyWindow()
        windows += [main, picker]
        let parent = open(stack, "quick", quick, kind: .window, log: log)
        _ = open(stack, "when", picker, over: parent, log: log)
        stack.keyDidChange()
        XCTAssertEqual(log.closed, [])
        picker.reportsKey = false
        stack.keyDidChange()
        XCTAssertEqual(log.closed, ["when", "quick"], "key really is in the main window: both close")
    }
}

/// 自己说是不是 key 的窗口（不上屏，不抢焦点）。
private final class KeyWindow: NSWindow {
    var reportsKey = true
    override var isKeyWindow: Bool { reportsKey }

    init() {
        super.init(contentRect: NSRect(x: -4000, y: -4000, width: 200, height: 200), styleMask: [.borderless],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
    }
}
