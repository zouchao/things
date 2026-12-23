// K1：Slim Mode（⌘/ 收起侧边栏）照 Things 3 的 Mac 版（文章 3238254「Show and Hide Things' Sidebar」的视频）：
// 大标题不变，窗口标题栏正中出现灰色的「列表名 ⌃⌄」，点它打开导航弹窗；标题下面不再有重复列表名的小按钮。
// 导航弹窗和移动菜单一样是没有箭头的深色面板（J3，L4 起所有弹窗都是 AnchoredPanel），上边贴着标题、左边和标题对齐；⇧⌘O 也挂在标题上。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList
@testable import DaybookSidebar

@MainActor
final class SlimModeTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 22)
    private var main: MainWindowController?

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        main?.window?.close()
        main = nil
        super.tearDown()
    }

    private func open(_ store: CoreTaskStore, _ view: ViewID) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: UserDefaults(suiteName: "slim.\(UUID())")!, frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.window?.orderFront(nil)
        main.show(view)
        main.window?.layoutIfNeeded()
        return main
    }

    private func project(_ store: CoreTaskStore) throws -> String {
        let p = try store.createProject("WDP 项目")
        try store.edit(p, title: nil, notes: "项目备注")
        return p
    }

    private func screenRect(_ view: NSView) throws -> NSRect {
        try XCTUnwrap(view.window).convertToScreen(view.convert(view.bounds, to: nil))
    }

    func testSlimModeHasNoChipUnderTheNotesAndTheTitlebarTitleIsTheNavigationControl() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = open(store, .project(try project(store)))
        XCTAssertTrue(main.slimTitle.isHidden, "with the sidebar visible there is no titlebar title")
        main.toggleSidebar(nil)
        main.window?.layoutIfNeeded()
        XCTAssertTrue(main.isSidebarCollapsed)
        XCTAssertFalse(main.headerBar.buttons.contains { $0.title.contains("WDP 项目") }, "no chip repeating the title")
        XCTAssertTrue(main.headerBar.buttons.isEmpty, "nothing else in the bar for a plain project")
        XCTAssertEqual(main.titleView.label.stringValue, "WDP 项目", "the big title stays")

        let title = main.slimTitle
        XCTAssertFalse(title.isHidden)
        XCTAssertEqual(title.title, "WDP 项目")
        let window = try XCTUnwrap(main.window)
        let frame = title.convert(title.bounds, to: nil)
        XCTAssertGreaterThanOrEqual(frame.minY, window.contentLayoutRect.maxY - 1, "in the titlebar, above the content")
        XCTAssertEqual(frame.midX, window.frame.width / 2, accuracy: 2, "centred in the window, like Things")
        // 标题栏透明、内容铺满：点击要真的落到这个按钮上，而不是拖窗口。
        let themeFrame = try XCTUnwrap(window.contentView?.superview)
        let hit = themeFrame.hitTest(themeFrame.convert(NSPoint(x: frame.midX, y: frame.midY), from: nil))
        XCTAssertTrue(hit === title || hit?.isDescendant(of: title) == true, "clicks reach the title, got \(String(describing: hit))")
        XCTAssertFalse(title.mouseDownCanMoveWindow)

        title.mouseEntered(with: NSEvent())
        XCTAssertTrue(title.isHovered, "hover highlight")
        title.mouseExited(with: NSEvent())
        XCTAssertFalse(title.isHovered)

        main.show(.today)
        XCTAssertEqual(title.title, "今天", "follows the list")
        main.toggleSidebar(nil)
        XCTAssertTrue(title.isHidden, "gone again with the sidebar")
    }

    func testClickingTheTitleDropsTheArrowlessNavigationPanelRightUnderIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try project(store)
        let main = open(store, .project(p))
        main.toggleSidebar(nil)
        main.window?.layoutIfNeeded()
        main.slimTitle.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .navigation)
        XCTAssertTrue(main.lastPopoverAnchorForTesting?.view === main.slimTitle, "anchored to the title")
        let panel = try XCTUnwrap(main.datePanelForTesting, "a child panel, not an NSPopover")
        XCTAssertFalse(NSApp.windows.contains { $0.className.contains("Popover") && $0.isVisible }, "no popover with an arrow")
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.parent === main.window)
        XCTAssertEqual(panel.contentView?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .darkAqua,
                       "dark like the Move menu")
        let title = try screenRect(main.slimTitle)
        XCTAssertEqual(panel.frame.maxY, title.minY, accuracy: 1, "touching the title (\(panel.frame) vs \(title))")
        XCTAssertEqual(panel.frame.minX, title.minX, accuracy: 1, "left edges aligned")

        // 打字直接进过滤框，回车跳过去，面板关掉。
        let nav = try XCTUnwrap(main.popoverControllerForTesting as? QuickMoveController)
        XCTAssertTrue(panel.firstResponder === nav.field.currentEditor(), "the filter field has focus")
        nav.field.stringValue = "今天"
        nav.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: nav.field))
        _ = nav.control(nav.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(main.currentView, .today)
        XCTAssertNil(main.datePanelForTesting)
        XCTAssertNil(main.isPopoverOpenForTesting)
    }

    func testShiftCommandOHangsTheNavigationUnderTheTitleWithOrWithoutTheSidebar() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = open(store, .today)
        main.handler.perform("nav.popover")
        XCTAssertEqual(main.isPopoverOpenForTesting, .navigation)
        XCTAssertTrue(main.lastPopoverAnchorForTesting?.view === main.titleView.label, "sidebar visible: the big title")
        var panel = try XCTUnwrap(main.datePanelForTesting)
        var title = try screenRect(main.titleView.label)
        XCTAssertEqual(panel.frame.maxY, title.minY, accuracy: 1)
        XCTAssertEqual(panel.frame.minX, title.minX, accuracy: 1)
        _ = (main.popoverControllerForTesting as? QuickMoveController)?
            .control(NSTextField(), textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(main.isPopoverOpenForTesting, "Esc closes it")

        main.toggleSidebar(nil)
        main.window?.layoutIfNeeded()
        main.handler.perform("nav.popover")
        XCTAssertTrue(main.lastPopoverAnchorForTesting?.view === main.slimTitle, "Slim Mode: the titlebar title")
        panel = try XCTUnwrap(main.datePanelForTesting)
        title = try screenRect(main.slimTitle)
        XCTAssertEqual(panel.frame.maxY, title.minY, accuracy: 1)
        XCTAssertEqual(panel.frame.minX, title.minX, accuracy: 1)
    }
}
