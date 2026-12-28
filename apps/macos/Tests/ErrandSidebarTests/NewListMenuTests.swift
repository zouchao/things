// N14：侧边栏底栏「+ 新建列表」弹出的菜单照 Things（newlist-menu-mac-user.png）：按钮上面一个深色圆角面板，
// 和侧边栏差不多宽，两行：项目饼 / 领域立方体图标、粗体标题、下面换行的浅色说明。悬停、↑↓ 高亮一行（蓝底白字），
// 回车或点击执行（project.create / area.create），Esc、点到别处关掉。Things 的这个菜单不显示快捷键。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandSidebar

@MainActor
final class NewListMenuTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 23)
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        window?.childWindows?.forEach { $0.orderOut(nil) }
        window?.orderOut(nil)
        window = nil
        L10n.current = Localizer(languages: ["zh-Hans"])
        super.tearDown()
    }

    /// 侧边栏放在一个窗口里（默认是侧边栏最窄的 200），点「+ 新建列表」。
    private func open(width: CGFloat = 200, _ commands: @escaping (String) -> Void = { _ in }) throws
        -> (SidebarController, NewListMenuController) {
        let store = try RecordingTaskStore.inMemory(today: d)
        let sidebar = SidebarController(store: store, defaults: scratchDefaults())
        sidebar.onCommand = commands
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: width, height: 560), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentViewController = sidebar
        window.setFrame(NSRect(x: 200, y: 200, width: width, height: 560), display: true)
        window.contentView?.layoutSubtreeIfNeeded()
        window.orderFront(nil)
        self.window = window
        sidebar.newListButton.performClick(nil)
        let menu = try XCTUnwrap(sidebar.newListPanel.controller as? NewListMenuController, "the + New List popup is open")
        return (sidebar, menu)
    }

    private func key(_ code: UInt16, _ chars: String) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                       context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                       isARepeat: false, keyCode: code))
    }

    private func press(_ code: UInt16, _ chars: String, in menu: NewListMenuController) throws {
        menu.rowsView.keyDown(with: try key(code, chars))
    }

    private let down: (UInt16, String) = (125, "\u{F701}")
    private let up: (UInt16, String) = (126, "\u{F700}")
    private let enter: (UInt16, String) = (36, "\r")
    private let esc: (UInt16, String) = (53, "\u{1B}")

    // MARK: 行和文字

    func testRowsHaveTheSidebarIconsBoldTitlesAndDescriptionsWithoutShortcuts() throws {
        let (_, menu) = try open()
        XCTAssertEqual(menu.rows.map(\.command), ["project.create", "area.create"])
        XCTAssertEqual(menu.rows.map(\.icon), [.project, .area])
        XCTAssertEqual(menu.rows.map(\.title), ["新建项目", "新建领域"])
        XCTAssertEqual(menu.rows.map(\.detail), ["确定一个目标，然后一项一项地完成它。",
                                                 "按不同的职责（如家庭或工作）把项目和待办分组。"])
        XCTAssertTrue(NewListRowsView.titleFont.fontDescriptor.symbolicTraits.contains(.bold), "bold title")
        XCTAssertLessThan(NewListRowsView.detailFont.pointSize, NewListRowsView.titleFont.pointSize + 0.5)
        // Things 的弹窗不显示快捷键（⌥⌘N 还在文件菜单里）。
        XCTAssertFalse(menu.rows.contains { $0.title.contains("⌘") || $0.detail.contains("⌘") })
    }

    func testEnglishStringsFollowThings() throws {
        L10n.current = Localizer(languages: ["en"])
        let (_, menu) = try open()
        XCTAssertEqual(menu.rows.map(\.title), ["New Project", "New Area"])
        XCTAssertEqual(menu.rows.map(\.detail), [
            "Define a goal, then work towards it one to-do at a time.",
            "Group your projects and to-dos based on different responsibilities, such as Family or Work.",
        ])
    }

    func testDescriptionsWrapInsideThePanelAndEveryRowIsTallerThanOneLine() throws {
        let (_, menu) = try open()
        let rows = menu.rowsView
        for i in menu.rows.indices {
            let rect = rows.rowRect(i)
            XCTAssertGreaterThan(rect.height, 40, "title + at least one line of description")
            XCTAssertLessThanOrEqual(rect.maxX, rows.bounds.maxX)
        }
        // 领域的说明比较长，在侧边栏的宽度里要换行（Things 截图里三行）。
        XCTAssertGreaterThan(rows.detailLineCount(1), 1)
        XCTAssertEqual(menu.preferredContentSize.height, rows.contentHeight)
    }

    func testVoiceOverReadsEachRowsTitleAndDescription() throws {
        let (_, menu) = try open()
        let elements = try XCTUnwrap(menu.rowsView.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(elements.count, 2)
        XCTAssertEqual(elements.map { $0.accessibilityLabel() }, ["新建项目", "新建领域"])
        XCTAssertEqual(elements.map { $0.accessibilityHelp() }, menu.rows.map(\.detail))
        XCTAssertEqual(elements.map { $0.accessibilityRole() }, [.menuItem, .menuItem])
        XCTAssertEqual(menu.rowsView.accessibilityRole(), .menu)
    }

    // MARK: 键盘

    func testArrowKeysMoveTheHighlightAndReturnRunsTheHighlightedCommand() throws {
        var commands: [String] = []
        let (sidebar, menu) = try open { commands.append($0) }
        XCTAssertEqual(menu.highlightedIndex, 0, "the first row is highlighted, like Things' menus")
        XCTAssertTrue(sidebar.newListPanel.firstResponder === menu.rowsView, "the keys go to the rows")
        try press(down.0, down.1, in: menu)
        XCTAssertEqual(menu.highlightedIndex, 1)
        try press(down.0, down.1, in: menu)
        XCTAssertEqual(menu.highlightedIndex, 1, "stays on the last row")
        try press(up.0, up.1, in: menu)
        try press(down.0, down.1, in: menu)
        try press(enter.0, enter.1, in: menu)
        XCTAssertEqual(commands, ["area.create"])
        XCTAssertNil(sidebar.newListPanel.controller, "closed after running")
        XCTAssertFalse(sidebar.newListPanel.isVisible)
    }

    func testEscClosesWithoutRunningAnything() throws {
        var commands: [String] = []
        let (sidebar, menu) = try open { commands.append($0) }
        try press(esc.0, esc.1, in: menu)
        XCTAssertNil(sidebar.newListPanel.controller)
        XCTAssertFalse(sidebar.newListPanel.isVisible)
        XCTAssertEqual(commands, [])
    }

    func testClickingElsewhereClosesWithoutRunningAnything() throws {
        var commands: [String] = []
        let (sidebar, _) = try open { commands.append($0) }
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: sidebar.newListPanel)
        XCTAssertNil(sidebar.newListPanel.controller)
        XCTAssertEqual(commands, [])
    }

    // MARK: 鼠标

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, in view: NSView) throws -> NSEvent {
        let inWindow = view.convert(point, to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: 0,
                                                windowNumber: view.window?.windowNumber ?? 0, context: nil,
                                                eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func testHoverHighlightsTheRowUnderThePointer() throws {
        let (_, menu) = try open()
        let rows = menu.rowsView
        let second = rows.rowRect(1)
        rows.mouseMoved(with: try mouse(.mouseMoved, at: NSPoint(x: second.midX, y: second.midY), in: rows))
        XCTAssertEqual(menu.highlightedIndex, 1)
        let first = rows.rowRect(0)
        rows.mouseMoved(with: try mouse(.mouseMoved, at: NSPoint(x: first.midX, y: first.midY), in: rows))
        XCTAssertEqual(menu.highlightedIndex, 0)
    }

    func testClickingARowRunsItsCommand() throws {
        for (row, expected) in [(0, "project.create"), (1, "area.create")] {
            var commands: [String] = []
            let (sidebar, menu) = try open { commands.append($0) }
            let rows = menu.rowsView
            let rect = rows.rowRect(row)
            let point = NSPoint(x: rect.midX, y: rect.midY)
            rows.mouseDown(with: try mouse(.leftMouseDown, at: point, in: rows))
            rows.mouseUp(with: try mouse(.leftMouseUp, at: point, in: rows))
            XCTAssertEqual(commands, [expected])
            XCTAssertNil(sidebar.newListPanel.controller)
            tearDown()
        }
    }

    // MARK: 位置

    func testThePanelSitsAboveTheButtonAsWideAsTheSidebar() throws {
        for width in [CGFloat(200), 320] {
            try assertAboveTheButton(sidebarWidth: width)
            tearDown()
        }
    }

    private func assertAboveTheButton(sidebarWidth: CGFloat) throws {
        let (sidebar, _) = try open(width: sidebarWidth)
        let panel = sidebar.newListPanel
        let window = try XCTUnwrap(self.window)
        XCTAssertTrue(panel.parent === window, "a child of the main window")
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.style, .dark, "Things' menus are dark in both appearances")
        let button = window.convertToScreen(sidebar.newListButton.convert(sidebar.newListButton.bounds, to: nil))
        let side = window.convertToScreen(sidebar.view.convert(sidebar.view.bounds, to: nil))
        XCTAssertEqual(panel.frame.minY, button.maxY + AnchoredPanel.aboveGap, accuracy: 0.5,
                       "right above the button, a small gap between (Things)")
        XCTAssertGreaterThanOrEqual(panel.frame.minX, side.minX)
        XCTAssertLessThanOrEqual(panel.frame.maxX, side.maxX)
        XCTAssertGreaterThan(panel.frame.width, side.width - 24, "about as wide as the sidebar")
    }

    func testAboveFallsBackToBelowOnlyWhenThereIsNoRoom() {
        let area = NSRect(x: 0, y: 0, width: 800, height: 600)
        let anchor = NSRect(x: 10, y: 20, width: 100, height: 20)
        let up = AnchoredPanel.frame(size: NSSize(width: 200, height: 150), anchor: anchor, in: area, placement: .above)
        XCTAssertEqual(up.minY, anchor.maxY + AnchoredPanel.aboveGap)
        XCTAssertEqual(up.minX, anchor.minX)
        let high = NSRect(x: 10, y: 560, width: 100, height: 20)
        let down = AnchoredPanel.frame(size: NSSize(width: 200, height: 150), anchor: high, in: area, placement: .above)
        XCTAssertEqual(down.maxY, high.minY, "no room above: hangs below")
    }
}
